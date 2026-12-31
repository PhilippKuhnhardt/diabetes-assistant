import DiaryKit
import Foundation
import Observation
import UIKit

enum AppTab: Hashable { case today, history, analysis, more }
extension EntryKind: @retroactive Identifiable { public var id: String { rawValue } }

/// What the entry sheet opens with: the carb field, the meal chat, a dish or the dose for what was already eaten.
enum EntryStart { case carbs, chat, dose, dish(QuickPick), prepared(PreparedTaken) }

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
    /// When the server last answered, so a request older than that answer cannot show the offline banner.
    private var lastAnswer: Date?
    private(set) var loadError: String?
    private(set) var openDays: [OpenDay] = []
    private(set) var unsent: [UnsentEntry] = []
    /// Counts saved changes: a screen that shows another day reloads with it.
    private(set) var revision = 0
    var tab = ProcessInfo.processInfo.environment["STRIP"] == nil ? AppTab.today : .history
    var historyDay: String?
    var entryKind: EntryKind?
    private(set) var entryStart = EntryStart.carbs
    var quickAdd = false
    /// The last quick picks, shown until the new ones are there. Kept across launches, so the "+" sheet opens at
    /// its height and no tile moves under a finger when they arrive.
    private(set) var quickPicks: QuickPicks? = UserDefaults.standard.data(forKey: "quickPicks").flatMap {
        try? JSONDecoder.diary.decode(QuickPicks.self, from: $0)
    }
    let chat = MealChat()
    let health = Health()
    let locator = Locator()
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

    /// What this device calculates with; nil until the server answered once.
    private var core: LocalCore?
    private(set) var coreFrom: Date?
    /// Fresh inputs are on their way.
    private(set) var loadingInputs = false
    /// The app was opened with inputs older than a round of `follow`: their last reading says nothing about now.
    var inputsOld: Bool { coreFrom.map { Date.now.timeIntervalSince($0) > 120 } ?? true }
    /// Sent changes the core's inputs do not hold yet.
    private var changes: [Change] = []
    private struct Change {
        let pending: Pending
        var confirmed = false
    }
    /// Entries on their way. Only one at a time: insulin may complete the food entry sent before it.
    private var sending: Set<String> = []
    private var lastSend: Task<Answer?, Never>?
    /// Undone before the server's answer: no longer counted.
    private var undone: Set<String> = []
    private(set) var counted: Set<String> = []
    private var computing = 0
    /// Days seen since the app started, shown while the server is asked again.
    private(set) var days: [String: DayPayload] = [:]
    private let coreFile = DeviceFile(URL.applicationSupportDirectory.appending(path: "device.json"))
    private let settingsFile = DeviceFile(URL.applicationSupportDirectory.appending(path: "settings.json"))
    private let glucoseFile = DeviceFile(URL.applicationSupportDirectory.appending(path: "glucose.json"))

    init() {
        if let url = URL(string: serverAddress), url.host() != nil { api = API(base: url) } else { signedIn = false }
        do { unsent = try store.load() } catch {
            notice = Notice(text: "Nicht gesendete Einträge konnten nicht gelesen werden.")
        }
        restore()
        health.observe(self)
    }

    /// The last state, so the app opens with it instead of empty. It is recalculated for now; an unreadable
    /// file only means waiting for the server.
    private func restore() {
        guard signedIn, let saved = try? settingsFile.read(), let inputs = try? coreFile.read() else { return }
        settings = try? JSONDecoder.diary.decode(SettingsView.self, from: saved)
        // Shown with its age, so an old value is not mistaken for a new one.
        if let last = try? glucoseFile.read() { glucose = try? JSONDecoder.diary.decode(CurrentGlucose.self, from: last) }
        core = LocalCore(inputs: inputs)
        coreFrom = UserDefaults.standard.object(forKey: "deviceInputsAt") as? Date
        Task { await recompute() }
    }

    /// Entries listed as not saved: kept without an answer, not those on their way.
    var kept: [UnsentEntry] { unsent.filter { !sending.contains($0.id) } }
    private var pending: [Pending] {
        (unsent.map(\.pending) + changes.map(\.pending)).filter { !undone.contains($0.id) }
    }

    /// Today and "Wirkt noch" from the inputs on the device and everything entered since.
    private func recompute() async {
        guard let core else { return }
        computing += 1
        let (turn, pending) = (computing, pending)
        let result = await Task.detached(priority: .userInitiated) { try? core.today(pending: pending) }.value
        // A later calculation knows more.
        guard turn == computing, signedIn else { return }
        if let result { show(result.day, result.onBoard, result.counted) } else {
            // Yesterday's inputs after midnight: its day and forecast must not look like today's.
            onBoard = nil
            counted = []
            if today?.day != todayDay { today = nil }
        }
    }

    private func show(_ day: DayPayload, _ board: OnBoard?, _ counted: [String]) {
        (today, onBoard, self.counted) = (day, board, Set(counted))
        days[day.day] = day
    }

    /// What the entry form shows: calculated here, and by the server only while this device has no inputs.
    func preview(_ body: [String: JSONValue]) async throws -> EntryPreview {
        if let core {
            let pending = pending
            do { return try await Task.detached(priority: .userInitiated) { try core.preview(body, pending: pending) }.value }
            catch LocalCore.Failure.invalid(let message) { throw APIError.server(message: message, code: nil) }
            catch is LocalCore.Failure {}
        }
        return try await call { try await $0.post("/api/entry/preview", .object(body)) }
    }
    var calculatesHere: Bool { core != nil }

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
        core = nil
        changes = []
        days = [:]
        openDays = []
        quickPicks = nil
        UserDefaults.standard.removeObject(forKey: "quickPicks")
        prepared = []
        UserDefaults.standard.removeObject(forKey: "prepared")
        do {
            try coreFile.remove()
            try settingsFile.remove()
            try glucoseFile.remove()
        } catch { notice = Notice(text: "Die Daten auf dem Gerät konnten nicht gelöscht werden.") }
        entryKind = nil
        editing = nil
        deleting = nil
        quickAdd = false
        toast = nil
        chat.stop()
        forgetMarks()
    }

    /// Every call goes through here, so the offline banner and an ended session show everywhere.
    @discardableResult
    func call<T>(_ action: (API) async throws -> T) async throws -> T {
        guard let api else { throw APIError.unauthorized }
        let started = Date.now
        do {
            let result = try await action(api)
            offline = false
            lastAnswer = .now
            return result
        } catch let error as APIError {
            // A request that started before the last answer says nothing new: the server answers.
            if error.noAnswer { offline = lastAnswer.map { $0 < started } ?? true } else { offline = false }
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

    /// Everything at once; each answer shows as soon as it is there.
    func refresh() async {
        loadingInputs = true
        await recompute()
        async let settingsError = attempt { [self] in
            let fresh: SettingsView = try await call { try await $0.get("/api/settings") }
            settings = fresh
            try settingsFile.write(JSONEncoder.diary.encode(fresh))
        }
        async let glucoseError = attempt { [self] in
            let fresh: CurrentGlucose = try await call { try await $0.get("/api/glucose/current") }
            glucose = fresh
            try glucoseFile.write(JSONEncoder.diary.encode(fresh))
        }
        async let inputsError = attempt { [self] in try await loadInputs() }
        async let reviewError = attempt { [self] in
            let pending: PendingReview = try await call { try await $0.get("/api/review/pending") }
            openDays = pending.open ?? []
        }
        let results = await [settingsError, glucoseError, inputsError, reviewError]
        if results.contains(where: { $0 is CancellationError }) { return }
        loadError = results.compactMap { $0 }.first.map(message)
        if loadError == nil { showWorkouts() }
        checkFired()
        sendMarks()
    }

    private func attempt(_ action: @escaping @MainActor () async throws -> Void) async -> (any Error)? {
        do { try await action() } catch { return error }
        return nil
    }

    private func loadInputs() async throws {
        defer { loadingInputs = false }
        // Confirmed before this request started: the answer holds them.
        let held = Set(changes.filter(\.confirmed).map(\.pending.id))
        let loaded = try await call { try await $0.device() }
        core = loaded
        coreFrom = .now
        changes.removeAll { $0.confirmed && held.contains($0.pending.id) }
        await recompute()
        try coreFile.write(loaded.inputs)
        UserDefaults.standard.set(coreFrom, forKey: "deviceInputsAt")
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

    /// The dishes for this time of day and place. They are a shortcut: without an answer the tiles are enough.
    func loadQuickPicks() async {
        let position = await locator.soon()
        let body: JSONValue = ["position": position?.json ?? .null]
        if let fresh: QuickPicks = try? await call({ try await $0.post("/api/dishes/quick", body, timeout: 15) }) {
            quickPicks = fresh
            UserDefaults.standard.set(try? JSONEncoder.diary.encode(fresh), forKey: "quickPicks")
        }
    }

    /// The dishes cooked ahead, for "+"; kept like the quick picks so the sheet keeps its height.
    private(set) var prepared: [PreparedDish] = (UserDefaults.standard.data(forKey: "prepared").flatMap {
        try? JSONDecoder.diary.decode(PreparedList.self, from: $0)
    })?.dishes ?? []
    /// "Vorkochen": the meal chat for a whole pot, with a draft of its own.
    var preparing = false
    let prepareChat = MealChat(prepare: true)

    func takePrepared(_ list: PreparedList) {
        prepared = list.dishes
        UserDefaults.standard.set(try? JSONEncoder.diary.encode(list), forKey: "prepared")
    }

    /// Whether the meal agent can estimate; "Vorkochen" needs it. Kept for the height of "+".
    private(set) var agentAvailable = UserDefaults.standard.bool(forKey: "agentAvailable")

    func loadPrepared() async {
        if let info: AgentInfo = try? await call({ try await $0.get("/api/agent", timeout: 15) }) {
            agentAvailable = info.available
            UserDefaults.standard.set(info.available, forKey: "agentAvailable")
        }
        if let list: PreparedList = try? await call({ try await $0.get("/api/prepared", timeout: 15) }) { takePrepared(list) }
    }

    // MARK: "Nur eintragen"

    private let firedFile = DeviceFile(URL.applicationSupportDirectory.appending(path: "fired.json"))
    private var firedChecking: Task<Void, Never>?

    private func firedTurns() -> [FiredTurn] {
        (try? firedFile.read()).flatMap { try? JSONDecoder().decode([FiredTurn].self, from: $0) } ?? []
    }
    private func keepFired(_ turns: [FiredTurn]) {
        do { try turns.isEmpty ? firedFile.remove() : firedFile.write(JSONEncoder().encode(turns)) } catch {
            notice = Notice(text: "Der Stand von „Nur eintragen“ konnte nicht auf dem Gerät gesichert werden.")
        }
    }

    /// The server saves the meal on its own; the app asks for the outcome until it is known.
    func fired(_ turn: FiredTurn) {
        keepFired(firedTurns() + [turn])
        toast = Notice(text: "Wird eingeschätzt und eingetragen …")
        checkFired()
    }

    /// Asks every few seconds while a turn is open, also after a restart of the app.
    func checkFired() {
        guard firedChecking == nil, signedIn, !firedTurns().isEmpty else { return }
        firedChecking = Task {
            defer { firedChecking = nil }
            while !Task.isCancelled, signedIn {
                let open = firedTurns()
                if open.isEmpty { return }
                var left: [FiredTurn] = []
                var saved = false
                for fired in open {
                    let state: AgentJob
                    do { state = try await call { try await $0.get("/api/agent/job", ["id": fired.turn.id]) } } catch {
                        left.append(fired)
                        continue
                    }
                    switch state.status {
                    case "running": left.append(fired)
                    case "done":
                        saved = true
                        let carbs = state.saved?.carbs?.value ?? state.result?.estimate.carbsG
                        toast = Notice(text: carbs.map { "\(units.number($0, digits: 0)) g eingetragen, ohne Insulin" } ?? "Mahlzeit eingetragen")
                    default:
                        notice = Notice(text: (state.error ?? "Keine Antwort angekommen") + ". Der Text und die Fotos stehen wieder im Essens-Chat.")
                        await chat.restore(fired, self)
                    }
                }
                // Turns fired meanwhile stay.
                keepFired(left + firedTurns().filter { turn in !open.contains { $0.turn.id == turn.turn.id } })
                if saved { await changed() }
                if left.isEmpty { continue }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }

    /// One day: today from this device, another one from the server.
    func load(day: String) async throws -> DayPayload {
        let loaded: DayPayload = try await call { try await $0.get("/api/day", ["date": day]) }
        days[day] = loaded
        return loaded
    }

    /// The server's answer to a change already holds the changed day.
    func take(_ day: DayPayload?) {
        guard let day else { return }
        days[day.day] = day
        if day.day == todayDay { today = day }
    }

    func changed() async {
        revision += 1
        await refresh()
    }

    // MARK: Saving

    /// Returns once the entry is kept and counted on this device; it is sent in the background. Without inputs to
    /// calculate with the server's answer is awaited. Throws what is wrong with the entry.
    func save(_ form: EntryForm, day: String) async throws {
        let entry = UnsentEntry(path: form.savePath, payload: form.saveBody(day: day, now: .now))
        var local: LocalCore.Save?
        if let core {
            let pending = pending
            do { local = try await Task.detached(priority: .userInitiated) { try core.save(entry.pending, pending: pending) }.value }
            catch LocalCore.Failure.invalid(let message) { throw APIError.server(message: message, code: nil) }
            catch is LocalCore.Failure {}
        }
        if let changed = local?.changed { throw APIError.server(message: changed, code: "dose_changed") }
        do { try store.keep(entry) } catch {
            throw APIError.server(message: "Der Eintrag konnte nicht auf dem Gerät gesichert werden. Bitte notiere ihn.", code: nil)
        }
        unsent = unsent.filter { $0.id != entry.id } + [entry]
        let task = send(entry)
        if let local, let saved = local.saved, let day = local.day {
            computing += 1  // Newer than a calculation still running.
            show(day, local.onBoard, local.counted ?? [])
            savedNotice = Notice(text: describe(saved, carbs: form.carbGrams)) { [self] in
                undone.insert(entry.id)
                await recompute()
                await undo(task.value, entry)
            }
            return
        }
        guard let saved = await task.value else {
            // `send` has already said why; the entry is listed under "Heute".
            savedNotice = notice.map { Notice(text: $0.text, warning: true) }
            notice = nil
            return
        }
        savedNotice = Notice(text: describe(saved.local, carbs: form.carbGrams)) { [self] in await undo(task.value, entry) }
    }

    /// The answer to a sent entry: an entry's or a basal dose's.
    private enum Answer {
        case entry(EntrySaved), basal(BasalSaved)

        var local: LocalCore.Saved {
            switch self {
            case .entry(let saved): LocalCore.Saved(saved)
            case .basal: LocalCore.Saved(nil)
            }
        }

        var day: String? {
            switch self {
            case .entry(let saved): saved.day
            case .basal(let basal): basal.day
            }
        }
    }

    /// Sends an entry after those before it. nil: it stays on the device, and the user was told.
    private func send(_ entry: UnsentEntry) -> Task<Answer?, Never> {
        sending.insert(entry.id)
        let before = lastSend
        // Sent even when the app is closed right after the tap.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Eintrag senden")
        let task = Task { () -> Answer? in
            defer {
                sending.remove(entry.id)
                UIApplication.shared.endBackgroundTask(background)
            }
            _ = await before?.value
            do {
                let answer: Answer = if entry.path == "/api/basal" {
                    .basal(try await call { try await $0.post(entry.path, .object(entry.payload)) })
                } else { .entry(try await call { try await $0.post(entry.path, .object(entry.payload)) }) }
                changes.append(Change(pending: entry.pending, confirmed: true))
                dropUnsent(entry.id)
                if case .entry(let saved) = answer, let error = saved.basalError { notice = Notice(text: "Basal nicht gespeichert: \(error)") }
                Task { await changed() }
                return answer
            } catch let error as APIError {
                notice = Notice(text: reason(error) + " Er steht unter „Heute“, bis du ihn sendest oder verwirfst.")
            } catch { notice = Notice(text: "Der Eintrag ist noch nicht gesendet. Er steht unter „Heute“.") }
            // "Saved" no longer holds.
            toast = nil
            savedNotice = nil
            return nil
        }
        lastSend = task
        return task
    }

    private func reason(_ error: APIError) -> String {
        switch error {
        case .server(_, "dose_changed"): "Der Server rechnet inzwischen mit einer anderen Dosis, deshalb ist der Eintrag noch nicht gespeichert."
        case .server(let message, _): "Der Eintrag ist nicht gespeichert: \(message)"
        case .unauthorized: "Bitte neu anmelden, der Eintrag ist noch nicht gesendet."
        default: "\(message(error)). Der Eintrag ist vielleicht nicht gespeichert."
        }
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

    private func describe(_ saved: LocalCore.Saved, carbs: Double) -> String {
        guard let units = saved.insulin?.value, let kind = saved.kind else { return "Basal gespeichert" }
        let insulin = self.units.number(units, digits: 2)
        if let merged = saved.merged {
            return "\(insulin) IE zum Eintrag \(Day.clock(merged.at)) (\(self.units.number(merged.carbs.value, digits: 0)) g) ergänzt"
        }
        var parts = [carbs > 0 ? "\(self.units.number(carbs, digits: 0)) g KH" : "", units > 0 ? "\(insulin) IE" : ""]
        if kind == "exercise" { parts = ["Sport"] }
        if kind == "finger" { parts = ["BZ"] }
        if saved.basal != nil { parts.append("Basal") }
        var text = parts.filter { !$0.isEmpty }.joined(separator: " + ") + " gespeichert"
        if let split = saved.splitUnits { text += "\n2. Teil \(self.units.number(split.value)) IE vorgemerkt" }
        return text
    }

    /// Undo names the entry by the ids this phone gave it, not by the answer's Nightscout id: that is missing when
    /// Nightscout did not serve the new entry yet, and the undo then left it standing (2026-12-25, 01:41). Without
    /// an answer the entry may have been saved all the same, so the server deletes it too if it holds it.
    private func undo(_ answer: Answer?, _ entry: UnsentEntry) async {
        var failure: (any Error)?
        for removal in Self.removals(answer, entry) {
            do { try await remove(removal) } catch { failure = failure ?? error }
        }
        if let failure {
            // Counted again: the server may still hold it.
            undone.remove(entry.id)
            await recompute()
            let kept = answer == nil ? " Er steht unter „Heute“." : ""
            notice = Notice(text: "Rückgängig hat nicht geklappt: \(message(failure)).\(kept)")
        } else if answer == nil {
            dropUnsent(entry.id)
        }
        await changed()
    }

    private static func removals(_ answer: Answer?, _ entry: UnsentEntry) -> [Pending] {
        if entry.path == "/api/basal" { return [Pending(path: "/api/basal/delete", payload: ["id": .string(entry.id)])] }
        let day = JSONValue.string(answer?.day ?? entry.payload["day"]?.text ?? "")
        if case .entry(let saved) = answer, let merged = saved.merged {
            return [Pending(path: "/api/entry/unmerge", payload: [
                "id": .string(merged.id), "day": day, "event_id": .string(saved.eventId),
                "units": .string(EntryForm.plain(saved.insulin.value)),
            ])]
        }
        var removals: [Pending] = []
        if let basal = entry.payload["basal_event_id"]?.text {
            removals.append(Pending(path: "/api/basal/delete", payload: ["id": .string(basal)]))
        }
        // A blood glucose check alone is no Nightscout entry of its own.
        if case .entry(let saved) = answer, saved.kind == "finger" { return removals }
        removals.append(Pending(path: "/api/treatment/delete", payload: ["event_id": .string(entry.id), "day": day]))
        return removals
    }

    private func undo(_ path: String, _ body: [String: JSONValue]) async {
        do { try await remove(Pending(path: path, payload: body)) } catch {
            notice = Notice(text: "Rückgängig hat nicht geklappt: \(message(error))")
        }
        await changed()
    }

    /// A deletion counts at once and comes back when the server refuses it.
    private func remove(_ deletion: Pending) async throws {
        changes.append(Change(pending: deletion))
        await recompute()
        do { try await call { try await $0.send(deletion.path, .object(deletion.payload)) } } catch {
            changes.removeAll { $0.pending == deletion }
            throw error
        }
        for index in changes.indices where changes[index].pending == deletion { changes[index].confirmed = true }
    }

    func delete(_ target: EditTarget) async {
        do {
            try await remove(Self.deletion(of: target))
            toast = Notice(text: "Eintrag gelöscht")
        } catch { notice = Notice(text: "Löschen hat nicht geklappt: \(message(error))") }
        await changed()
    }

    private static func deletion(of target: EditTarget) -> Pending {
        target.item.kind == "basal"
            ? Pending(path: "/api/basal/delete", payload: ["id": .string(target.id)])
            : Pending(path: "/api/treatment/delete", payload: ["id": .string(target.id), "day": .string(target.day.day)])
    }

    func resend(_ entry: UnsentEntry) async {
        do {
            try await call { try await $0.send(entry.path, entry.resend) }
            changes.append(Change(pending: entry.pending, confirmed: true))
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
            Task { await recompute() }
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
    /// Minutes after midnight as a clock time (660 → 11:00).
    static func minuteClock(_ minute: Int) -> String { String(format: "%d:%02d", minute / 60, minute % 60) }
}
