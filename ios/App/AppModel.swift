import DiaryKit
import Foundation
import Observation

enum AppTab: Hashable { case today, history, analysis, more }
extension EntryKind: @retroactive Identifiable { public var id: String { rawValue } }

/// What the entry sheet opens with: the carb field, the meal chat or the dose for what was already eaten.
enum EntryStart { case carbs, chat, dose }

struct Notice: Identifiable {
    let id = UUID()
    let text: String
    /// Needs a look, so it waits for a tap instead of fading.
    var warning = false
    var undo: (@MainActor () async -> Void)?
}

/// A saved entry opened for editing, with the day it belongs to.
struct EditTarget: Identifiable {
    let item: TimelineItem
    let day: DayPayload
    var id: String { item.id }
}

/// What every screen shares: the connection, the current glucose, today and the entries not sent.
@MainActor @Observable
final class AppModel {
    private(set) var api: API?
    private(set) var signedIn = UserDefaults.standard.bool(forKey: "signedIn")
    private(set) var serverAddress = UserDefaults.standard.string(forKey: "server") ?? ""
    private(set) var settings: SettingsView?
    private(set) var glucose: CurrentGlucose?
    private(set) var today: DayPayload?
    private(set) var onBoard: OnBoard?
    private(set) var offline = false
    private(set) var loadError: String?
    private(set) var openDays: [OpenDay] = []
    private(set) var unsent: [UnsentEntry] = []
    /// Counts saved changes: a screen that shows another day reloads with it.
    private(set) var revision = 0
    var tab = AppTab.today
    var historyDay: String?
    var entryKind: EntryKind?
    private(set) var entryStart = EntryStart.carbs
    var quickAdd = false
    let chat = MealChat()
    let health = Health()
    var editing: EditTarget?
    /// "Nachspritzen" on an entry's card: the form opens once the card is gone.
    var doseAfterEdit = false
    /// Asked once more before it is deleted.
    var deleting: EditTarget?
    var notice: Notice?
    /// A confirmation that fades by itself, with undo.
    var toast: Notice?
    /// Shown once the entry sheet is gone: an alert cannot open under a sheet.
    private var savedNotice: Notice?

    private let store = UnsentStore(file: URL.applicationSupportDirectory.appending(path: "unsent.json"))

    init() {
        if let url = URL(string: serverAddress), url.host() != nil { api = API(base: url) } else { signedIn = false }
        do { unsent = try store.load() } catch {
            notice = Notice(text: "Nicht gesendete Einträge konnten nicht gelesen werden.")
        }
        health.observe(self)
    }

    var units: Units { Units(glucose: settings?.settings.glucoseUnit ?? "mgdl", carbs: settings?.settings.carbUnit ?? "ke") }
    /// Days are counted in the zone the server calculates with.
    var todayDay: String { day(of: .now) }
    func day(of date: Date) -> String {
        Day.text(date, zone: settings.flatMap { TimeZone(identifier: $0.travel.current) } ?? .current)
    }

    func sportName(_ kind: String?) -> String {
        guard let kind else { return "Sport" }
        return SportKinds.builtIn.first { $0.key == kind }?.name ?? settings?.settings.sportCustom[kind] ?? "Sport"
    }
    var sportKinds: [String] {
        let hidden = Set(settings?.settings.sportHidden ?? [])
        let own = (settings?.settings.sportCustom ?? [:]).keys.sorted()
        return (SportKinds.builtIn.map(\.key) + own).filter { !hidden.contains($0) }
    }

    // MARK: Connection

    /// nil when signed in, else what went wrong.
    func signIn(address: String, password: String) async -> String? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host() else { return "Die Adresse ist ungültig." }
        // The password never travels unencrypted, except to the test server on the same Mac.
        guard url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)) else {
            return "Die Adresse muss mit https:// beginnen."
        }
        let api = API(base: url)
        do {
            switch try await api.login(password: password) {
            case .wrong: return "Das Passwort stimmt nicht."
            case .wait: return "Zu viele Versuche. Bitte in 15 Minuten erneut versuchen."
            case .ok: break
            }
        } catch { return message(error) }
        self.api = api
        serverAddress = text
        signedIn = true
        UserDefaults.standard.set(text, forKey: "server")
        UserDefaults.standard.set(true, forKey: "signedIn")
        await refresh()
        return nil
    }

    func signOut() async {
        do { try await api?.logout() } catch {
            notice = Notice(text: "Abmelden hat nicht geklappt: \(message(error))")
            return
        }
        forgetSession()
    }

    private func forgetSession() {
        signedIn = false
        UserDefaults.standard.set(false, forKey: "signedIn")
        settings = nil
        glucose = nil
        today = nil
        onBoard = nil
        entryKind = nil
        editing = nil
        deleting = nil
        quickAdd = false
        toast = nil
        chat.stop()
    }

    /// Every call goes through here, so the offline banner and an ended session show everywhere.
    @discardableResult
    func call<T>(_ action: (API) async throws -> T) async throws -> T {
        guard let api else { throw APIError.unauthorized }
        do {
            let result = try await action(api)
            offline = false
            return result
        } catch let error as APIError {
            offline = error.noAnswer
            if error == .unauthorized { forgetSession() }
            throw error
        }
    }

    func message(_ error: any Error) -> String {
        switch error as? APIError {
        case .offline: "Keine Verbindung zum Server"
        case .timeout: "Der Server antwortet nicht"
        case .badResponse(let status): "Unerwartete Antwort vom Server (HTTP \(status))"
        case .unauthorized: "Bitte neu anmelden"
        case .server(let message, _): message
        case nil: error.localizedDescription
        }
    }

    // MARK: Loading

    /// While the app is in front everything shown follows the server once a minute.
    func follow() async {
        while !Task.isCancelled {
            if signedIn { await refresh() }
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }

    func refresh() async {
        do {
            settings = try await call { try await $0.get("/api/settings") }
            let day = todayDay
            async let glucose: CurrentGlucose = call { try await $0.get("/api/glucose/current") }
            async let payload: DayPayload = call { try await $0.get("/api/day", ["date": day]) }
            async let pending: PendingReview = call { try await $0.get("/api/review/pending") }
            (self.glucose, today, openDays) = try await (glucose, payload, pending.open ?? [])
            let body = EntryForm().previewBody(day: day, now: .now)
            let preview: EntryPreview = try await call { try await $0.post("/api/entry/preview", .object(body)) }
            onBoard = preview.onBoard
            loadError = nil
            showWorkouts()
        } catch is CancellationError {
        } catch {
            // An old forecast must not look current.
            onBoard = nil
            loadError = message(error)
        }
    }

    /// Sport entered from Apple Health shows once, with undo. An alert cannot open over a sheet, so it waits.
    private func showWorkouts() {
        guard notice == nil, entryKind == nil, editing == nil, deleting == nil, !quickAdd else { return }
        let entered = health.takeUnseen()
        guard !entered.isEmpty else { return }
        notice = Notice(text: "Sport aus Apple Health eingetragen:\n" + entered.map(\.text).joined(separator: "\n")) { [self] in
            for entry in entered {
                await undo("/api/treatment/delete", ["id": .string(entry.id), "day": .string(entry.day)])
            }
        }
    }

    func changed() async {
        revision += 1
        await refresh()
    }

    // MARK: Saving

    /// Returns when the entry is on the server or, without an answer, kept on the device. Then the form closes too:
    /// left open it would lose its dose offline, and saving again would replace the kept entry with one without insulin.
    func save(_ form: EntryForm, day: String) async throws {
        let body = form.saveBody(day: day, now: .now)
        do {
            if form.kind == .basal {
                let saved: BasalSaved = try await call { try await $0.post(form.savePath, .object(body)) }
                report("Basal gespeichert" + (saved.nightscoutSynced ? "" : ", Nightscout folgt")) { [self] in
                    await undo("/api/basal/delete", ["id": .string(saved.id)])
                }
            } else {
                let saved: EntrySaved = try await call { try await $0.post(form.savePath, .object(body)) }
                report(describe(saved, carbs: form.carbGrams), warning: saved.basalError != nil) { [self] in await undo(saved) }
            }
        } catch let error as APIError where error.noAnswer {
            let entry = UnsentEntry(path: form.savePath, payload: body)
            do { try store.keep(entry) } catch {
                throw APIError.server(
                    message: "Keine Antwort, und der Eintrag konnte nicht auf dem Gerät gesichert werden. Bitte notiere ihn.",
                    code: nil)
            }
            unsent = unsent.filter { $0.id != entry.id } + [entry]
            savedNotice = Notice(
                text: "\(message(error)). Der Eintrag ist vielleicht nicht gespeichert. Er bleibt auf dem Gerät, bis du ihn unter „Heute“ sendest.", warning: true)
            Task { await refresh() }
            return
        }
        dropUnsent(form.kind == .basal ? form.basalEventID : form.eventID)
        Task { await changed() }
    }

    func enter(_ kind: EntryKind, start: EntryStart = .carbs) {
        toast = nil
        entryStart = start
        entryKind = kind
    }

    func entryClosed() {
        entryStart = .carbs
        if let savedNotice { if savedNotice.warning { notice = savedNotice } else { toast = savedNotice } }
        savedNotice = nil
    }

    private func report(_ text: String, warning: Bool = false, undo: @escaping @MainActor () async -> Void) {
        savedNotice = Notice(text: text, warning: warning, undo: undo)
    }

    private func describe(_ saved: EntrySaved, carbs: Double) -> String {
        let insulin = units.number(saved.insulin.value, digits: 2)
        if let merged = saved.merged {
            return "\(insulin) IE zum Eintrag \(Day.clock(merged.at)) (\(units.number(merged.carbs.value, digits: 0)) g) ergänzt"
        }
        var parts = [carbs > 0 ? "\(units.number(carbs, digits: 0)) g KH" : "", saved.insulin.value > 0 ? "\(insulin) IE" : ""]
        if saved.kind == "exercise" { parts = ["Sport"] }
        if saved.kind == "finger" { parts = ["BZ"] }
        if saved.basal != nil { parts.append("Basal") }
        var text = parts.filter { !$0.isEmpty }.joined(separator: " + ") + " gespeichert"
        if let split = saved.splitUnits { text += "\n2. Teil \(units.number(split.value)) IE vorgemerkt" }
        if let error = saved.basalError { text += "\nBasal nicht gespeichert: \(error)" }
        return text
    }

    private func undo(_ saved: EntrySaved) async {
        if let basal = saved.basal { await undo("/api/basal/delete", ["id": .string(basal.id)]) }
        if let merged = saved.merged {
            await undo("/api/entry/unmerge", [
                "id": .string(merged.id), "day": .string(saved.day), "event_id": .string(saved.eventId),
                "units": .string(EntryForm.plain(saved.insulin.value)),
            ])
        } else if let id = saved.id {
            await undo("/api/treatment/delete", ["id": .string(id), "day": .string(saved.day)])
        }
    }

    private func undo(_ path: String, _ body: JSONValue) async {
        do { try await call { try await $0.send(path, body) } } catch {
            notice = Notice(text: "Rückgängig hat nicht geklappt: \(message(error))")
        }
        await changed()
    }

    func delete(_ target: EditTarget) async {
        do {
            try await call { try await Self.delete(target, $0) }
            toast = Notice(text: "Eintrag gelöscht")
        } catch { notice = Notice(text: "Löschen hat nicht geklappt: \(message(error))") }
        await changed()
    }

    static func delete(_ target: EditTarget, _ api: API) async throws {
        if target.item.kind == "basal" { try await api.send("/api/basal/delete", ["id": .string(target.id)]) } else {
            try await api.send("/api/treatment/delete", ["id": .string(target.id), "day": .string(target.day.day)])
        }
    }

    func resend(_ entry: UnsentEntry) async {
        do {
            try await call { try await $0.send(entry.path, entry.resend) }
            dropUnsent(entry.id)
            toast = Notice(text: "Eintrag gespeichert")
            await changed()
        } catch { notice = Notice(text: message(error)) }
    }

    func dropUnsent(_ id: String) {
        guard unsent.contains(where: { $0.id == id }) else { return }
        do {
            try store.drop(id)
            unsent.removeAll { $0.id == id }
        } catch { notice = Notice(text: "Der Eintrag konnte nicht vom Gerät entfernt werden.") }
    }
}

enum SportKinds {
    static let builtIn: [(key: String, name: String)] = [
        ("jogging", "Joggen"), ("gym", "Gym"), ("light_cardio", "Leichtes Cardio"), ("racing", "Rennsport"),
    ]
}

/// Calendar days as the API names them (2026-12-19).
enum Day {
    static func text(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())
    }
    static func date(_ day: String) -> Date { Instant.parse(day + "T12:00:00Z") ?? .now }
    static func shift(_ day: String, by days: Int) -> String {
        text(date(day).addingTimeInterval(Double(days) * 86400), zone: .gmt)
    }
    /// Days since Monday.
    static func weekday(_ day: String) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return (calendar.component(.weekday, from: date(day)) + 5) % 7
    }
    static func monday(_ day: String) -> String { shift(day, by: -weekday(day)) }
    static func title(_ day: String) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        style.timeZone = .gmt
        return date(day).formatted(style)
    }
    static func short(_ day: String) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated)
        style.timeZone = .gmt
        return date(day).formatted(style)
    }
    static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}
