import DiaryKit
import SwiftUI

// The settings of the web page, as native screens. Every rule and range stays on the server: a screen sends what
// was changed and shows the server's answer or refusal.

/// GET /api/settings as sent, for the screens that change it.
struct RawSettings: Decodable, Sendable {
    let version: Int
    let settings: [String: JSONValue]
    let connected: Bool
    let profileSyncAt: Date?
    let profileSyncError: String?
    let vacation: Vacation
    let travel: TravelState

    struct Vacation: Codable, Sendable {
        struct Period: Codable, Sendable { let startDay: String; let endDay: String?; let kind: String? }
        let active: Bool
        let since: String?
        let kind: String?
        let periods: [Period]
        let backdateDays: Int
    }
    struct TravelState: Codable, Sendable {
        struct Switch: Codable, Sendable { let at: Date }
        let home: String
        let current: String
        let switches: [Switch]
        let backdateDays: Int
    }
}

enum ModelPage: String, CaseIterable, Identifiable {
    case dose, meals, sport
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dose: "Spritzhilfe"
        case .meals: "Mahlzeiten"
        case .sport: "Sport"
        }
    }
    var icon: String {
        switch self {
        case .dose: "syringe"
        case .meals: "fork.knife"
        case .sport: "figure.run"
        }
    }

    func fields(_ units: Units) -> [SettingField] {
        let glucose = units.glucoseUnit
        switch self {
        case .dose:
            return [
                .init("glucose_unit", "Blutzucker in", .choice([.init("mgdl", "mg/dL"), .init("mmol", "mmol/L")])),
                .init("carb_unit", "Insulinfaktor als", .choice([.init("ke", "IE je KE (10 g)"), .init("be", "IE je BE (12 g)"), .init("g", "g KH je IE")])),
                .init("dose_target_mgdl", "Zielwert", .glucose, unit: glucose),
                .init("dose_cautious_target_mgdl", "Vorsichtiger Zielwert", .glucose, unit: glucose),
                .init("low_limit_mgdl", "Grenze tief", .glucose, unit: glucose),
                .init("high_limit_mgdl", "Grenze hoch", .glucose, unit: glucose),
                .init("auto_method", "Automatik-Methode", .choice([.init("percentile", "Perzentil"), .init("surcharge", "Perzentil + Mahlzeitzuschlag")])),
                .init("auto_surcharge_mgdl", "Mahlzeitzuschlag", .glucose, unit: glucose),
                .init("auto_fat_surcharge_mgdl", "Fett-Zuschlag", .glucose, unit: glucose),
                .init("fpe_surcharge_mgdl", "Zuschlag je FPE", .glucose, unit: glucose),
                .init("auto_percentile", "Automatik-Perzentil", .number(whole: false), unit: "%"),
                .init("auto_lookback_days", "Automatik-Zeitraum", .days([8, 15, 30])),
                .init("auto_half_life_days", "Halbwertszeit", .number(whole: false), unit: "Tage"),
                .init("auto_vacation", "Urlaub in der Automatik", .choice([
                    .init("separate", "Im Urlaub alle, danach ohne Urlaub"), .init("vacation_only", "Im Urlaub nur dieser Urlaub"),
                    .init("all", "Wie jeder andere Tag"),
                ])),
                .init("ski_factor_first_day", "Skiurlaub: erster Tag", .number(whole: false), unit: "×"),
                .init("ski_factor", "Skiurlaub: ab Tag 2", .number(whole: false), unit: "×"),
                .init("ski_factor_after", "Skiurlaub: Tag danach", .number(whole: false), unit: "×"),
                .init("basal_default_units", "Basal zum Frühstück", .number(whole: false), unit: "IE"),
                .init("split_min_grams", "Split-Bolus ab", .number(whole: true), unit: "g KH"),
                .init("split_min_units", "Split nur ab", .number(whole: false), unit: "IE"),
                .init("split_first_percent", "Split: Anteil jetzt", .number(whole: true), unit: "%"),
                .init("split_delay_minutes", "Split: 2. Teil nach", .number(whole: true), unit: "min"),
            ]
        case .meals:
            return [
                .init("breakfast_end_minute", "Frühstück endet um", .clock),
                .init("lunch_end_minute", "Mittagessen endet um", .clock),
                .init("window_minutes", "Auswertung nach", .number(whole: true), unit: "min"),
                .init("day_types", "Frühstück nach Arbeit und frei trennen", .toggle),
                .init("basal_drift", "Basal-Drift einrechnen", .toggle),
            ]
        case .sport:
            return [.init("sport_lookback_minutes", "Sport-Auswertung: Mahlzeiten bis", .number(whole: true), unit: "min danach")]
        }
    }
}

/// "Einstellungen" under Mehr.
struct SettingsList: View {
    @Environment(AppModel.self) private var model
    @State private var raw: RawSettings?
    @State private var error: String?

    var body: some View {
        List {
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            Section("Allgemein") {
                link("Urlaub", "beach.umbrella") { VacationScreen(raw: $raw, reload: load) }
                link("Zeitzone", "globe") { TimezoneScreen(raw: $raw, reload: load) }
                link("Orte", "mappin.and.ellipse") { PlacesScreen() }
                link("Benachrichtigungen", "bell") { NotificationsScreen() }
                link("Essens-Agent", "sparkles") { AgentScreen() }
                link("Backup", "externaldrive") { BackupScreen() }
                link("Nightscout", "antenna.radiowaves.left.and.right") { NightscoutScreen(raw: $raw, reload: load) }
            }
            Section("Nightscout-Profil") {
                link("Korrekturfaktor", "drop") { ScheduleScreen(kind: .isf, raw: $raw, reload: load) }
                link("Insulinfaktor", "fork.knife.circle") { ScheduleScreen(kind: .ic, raw: $raw, reload: load) }
                link("Zielbereich", "target") { TargetScreen(raw: raw) }
            }
            Section {
                ForEach(ModelPage.allCases) { page in
                    link(page.title, page.icon) { ModelSettingsScreen(page: page, raw: $raw, reload: load) }
                }
            } header: { Text("Modell") } footer: { if let raw { Text("Einstellungsversion \(raw.version)") } }
        }
        .navigationTitle("Einstellungen")
        .refreshable { await load() }
        .task { if raw == nil { await load() } }
    }

    private func link(_ title: String, _ icon: String, @ViewBuilder _ screen: @escaping () -> some View) -> some View {
        NavigationLink { screen() } label: { Label(title, systemImage: icon) }
    }

    private func load() async {
        do {
            raw = try await model.call { try await $0.get("/api/settings") }
            error = nil
        } catch { self.error = model.message(error) }
    }
}

/// A screen's short-lived answer: what was saved or what the server refused.
struct Answer: Equatable {
    let text: String
    let failed: Bool
}

extension View {
    func answer(_ toast: Binding<Answer?>) -> some View {
        safeAreaInset(edge: .bottom) {
            if let shown = toast.wrappedValue {
                Label(shown.text, systemImage: shown.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.subheadline).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: .capsule)
                    .foregroundStyle(shown.failed ? .orange : .primary)
                    .padding(.bottom, 8)
                    .task(id: shown.text) {
                        try? await Task.sleep(for: .seconds(shown.failed ? 5 : 2.5))
                        toast.wrappedValue = nil
                    }
            }
        }
        .animation(.default, value: toast.wrappedValue)
    }
}

// MARK: Model

struct ModelSettingsScreen: View {
    @Environment(AppModel.self) private var model
    let page: ModelPage
    @Binding var raw: RawSettings?
    let reload: () async -> Void
    @State private var form: SettingsForm?
    @State private var fromLater = false
    @State private var from = Date.now
    @State private var saving = false
    @State private var toast: Answer?

    var body: some View {
        Form {
            if let raw, form != nil { fields(raw) } else { ProgressView() }
            if form != nil {
                Section {
                    Toggle("Erst ab einem Zeitpunkt", isOn: $fromLater)
                    if fromLater { DatePicker("Gültig ab", selection: $from) }
                } footer: {
                    Text("Ohne Zeitpunkt gilt die Änderung ab jetzt, ältere Tage rechnen mit ihrer Einstellungsversion.")
                }
            }
        }
        .navigationTitle(page.title)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Speichern", action: save).disabled(saving || form?.changed != true)
            }
        }
        .answer($toast)
        .onAppear { if form == nil { fill() } }
        .onChange(of: raw?.version) { fill() }
    }

    private func fill() {
        guard let raw else { return }
        form = SettingsForm(settings: raw.settings, fields: page.fields(model.units), units: model.units)
    }

    @ViewBuilder private func fields(_ raw: RawSettings) -> some View {
        if page == .sport { sports }
        Section {
            ForEach(page.fields(model.units)) { field in row(field) }
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding { form?.text[key] ?? "" } set: { form?.text[key] = $0 }
    }

    @ViewBuilder private func row(_ field: SettingField) -> some View {
        switch field.kind {
        case .glucose, .number:
            LabeledContent(field.label) {
                HStack {
                    TextField("", text: binding(field.key)).decimalInput().multilineTextAlignment(.trailing)
                    if let unit = field.unit { Text(unit).foregroundStyle(.secondary) }
                }
            }
        case .choice(let options):
            Picker(field.label, selection: binding(field.key)) {
                ForEach(options, id: \.key) { Text($0.label).tag($0.key) }
            }
        case .days(let days):
            Picker(field.label, selection: binding(field.key)) {
                ForEach(days, id: \.self) { Text("\($0) Tage").tag(String($0)) }
            }
        case .toggle:
            Toggle(field.label, isOn: Binding { form?.flags[field.key] ?? false } set: { form?.flags[field.key] = $0 })
        case .clock:
            DatePicker(field.label, selection: Binding { form?.clocks[field.key] ?? .now } set: { form?.clocks[field.key] = $0 },
                displayedComponents: .hourAndMinute)
                .environment(\.timeZone, .gmt)
        }
    }

    @ViewBuilder private var sports: some View {
        let units = model.units
        ForEach(Binding { form?.sports ?? [] } set: { form?.sports = $0 }) { $sport in
            Section {
                if sport.own {
                    TextField("Name der Sportart", text: $sport.name)
                } else {
                    Text(sport.name).font(.headline)
                }
                Toggle("Im Formular anbieten", isOn: $sport.shown)
                LabeledContent("Senkt um") {
                    HStack {
                        TextField("", text: $sport.drop).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                        Text(units.glucoseUnit).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Wirkdauer") {
                    HStack {
                        TextField("", text: $sport.minutes).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        Text("min").foregroundStyle(.secondary)
                    }
                }
                if form?.isNew(sport.key) == true {
                    Button("Entfernen", role: .destructive) { form?.dropSport(sport.key) }
                }
            } footer: {
                if sport.key == "racing" { Text("Eine negative Zahl hebt den BZ.") }
            }
        }
        Section { Button("Sportart hinzufügen", systemImage: "plus") { form?.addSport() } }
    }

    private func save() {
        guard let form else { return }
        var body: [String: JSONValue]
        do { body = try form.changes() } catch {
            toast = Answer(text: error.message, failed: true)
            return
        }
        body["effective_at"] = fromLater ? .string(Instant.text(from)) : .null
        saving = true
        let request = JSONValue.object(body)
        Task {
            do {
                try await model.call { try await $0.send("/api/settings", request) }
                toast = Answer(text: "Einstellungen gespeichert", failed: false)
                await reload()
                await model.changed()
            } catch { toast = Answer(text: model.message(error), failed: true) }
            saving = false
        }
    }
}

// MARK: Profile

struct ScheduleScreen: View {
    enum Kind { case isf, ic }
    @Environment(AppModel.self) private var model
    let kind: Kind
    @Binding var raw: RawSettings?
    let reload: () async -> Void
    @State private var rows: [(minute: Int, stored: JSONValue, text: String, opened: String)] = []
    @State private var saving = false
    @State private var toast: Answer?

    private var carbUnit: String { raw?.settings["carb_unit"]?.text ?? "ke" }

    var body: some View {
        Form {
            if rows.isEmpty {
                Text(kind == .isf ? "Kein Korrekturfaktor-Profil aus Nightscout." : "Kein I:C-Zeitplan aus Nightscout.").foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(rows.indices, id: \.self) { index in
                        LabeledContent("ab \(Day.minuteClock(rows[index].minute))") {
                            HStack {
                                TextField("", text: $rows[index].text).decimalInput().multilineTextAlignment(.trailing)
                                Text(unit).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: { Text("Wird im Nightscout-Profil gespeichert.") }
            }
        }
        .navigationTitle(kind == .isf ? "Korrekturfaktor" : "Insulinfaktor")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Speichern", action: save).disabled(saving || rows.allSatisfy { $0.text == $0.opened })
            }
        }
        .answer($toast)
        .onAppear(perform: fill)
        .onChange(of: raw?.version) { fill() }
    }

    private var unit: String { kind == .isf ? "\(model.units.glucoseUnit)/IE" : model.units.factorUnit }

    private func display(_ row: JSONValue) -> String {
        let units = model.units
        if kind == .isf { return units.glucose(row["mgdl_per_unit"]?.double ?? 0) }
        let grams = row["grams_per_unit"]?.double ?? 10
        return carbUnit == "g" ? units.number(grams, digits: 1) : units.factor(10 / grams)
    }

    private func fill() {
        guard case .array(let list)? = raw?.settings[kind == .isf ? "isf_schedule" : "ic_schedule"] else { return }
        rows = list.map { row in
            let text = display(row)
            return (Int(row["start_minute"]?.double ?? 0), row, text, text)
        }
    }

    private func save() {
        guard let profile = raw?.settings["nightscout_profile"]?["profile_id"]?.text else { return }
        var schedule: [JSONValue] = []
        for row in rows {
            var entry: [String: JSONValue] = ["start_minute": .int(row.minute)]
            if row.text == row.opened {
                // Unchanged rows keep Nightscout's own value, so a save rounds nothing.
                for key in ["mgdl_per_unit", "grams_per_unit"] where row.stored[key] != nil { entry[key] = row.stored[key] }
            } else {
                guard let value = Double(row.text.replacing(",", with: ".")), value > 0 else {
                    toast = Answer(text: "„\(row.text)“ ist keine Zahl", failed: true)
                    return
                }
                switch (kind, carbUnit) {
                case (.isf, _): entry["mgdl_per_unit"] = .string(EntryForm.plain((value * (model.units.mmol ? Units.mgdlPerMmol : 1) * 10).rounded() / 10))
                case (.ic, "g"): entry["grams_per_unit"] = .string(EntryForm.plain(value))
                case (.ic, "be"): entry["units_per_ke"] = .string(EntryForm.plain(value / 1.2))
                case (.ic, _): entry["units_per_ke"] = .string(EntryForm.plain(value))
                }
            }
            schedule.append(.object(entry))
        }
        let body: JSONValue = ["profile_id": .string(profile), (kind == .isf ? "isf_schedule" : "ic_schedule"): .array(schedule)]
        saving = true
        Task {
            do {
                let answer = try await model.call { try await $0.send("/api/profile/\(kind == .isf ? "isf" : "ic")", body) }
                toast = Answer(text: answer["message"]?.text ?? "Gespeichert", failed: false)
                await reload()
                await model.changed()
            } catch { toast = Answer(text: model.message(error), failed: true) }
            saving = false
        }
    }
}

struct TargetScreen: View {
    @Environment(AppModel.self) private var model
    let raw: RawSettings?

    var body: some View {
        Form {
            if case .array(let rows)? = raw?.settings["target_schedule"], !rows.isEmpty {
                Section {
                    ForEach(rows.indices, id: \.self) { index in
                        let row = rows[index]
                        LabeledContent("ab \(Day.minuteClock(Int(row["start_minute"]?.double ?? 0)))",
                            value: "\(model.units.glucose(row["low_mgdl"]?.double ?? 0))–\(model.units.glucose(row["high_mgdl"]?.double ?? 0)) \(model.units.glucoseUnit)")
                    }
                } footer: { Text("Aus dem Nightscout-Profil; dort änderbar.") }
            } else {
                Text("Kein Zielbereich im aktuellen Nightscout-Profil.").foregroundStyle(.secondary)
            }
        }.navigationTitle("Zielbereich")
    }
}

struct NightscoutScreen: View {
    @Environment(AppModel.self) private var model
    @Binding var raw: RawSettings?
    let reload: () async -> Void
    @State private var busy = false
    @State private var toast: Answer?

    var body: some View {
        Form {
            Section {
                LabeledContent("Verbindung", value: raw.map { $0.connected ? "eingerichtet" : "nicht eingerichtet" } ?? "—")
                if let profile = raw?.settings["nightscout_profile"], let name = profile["profile_name"]?.text {
                    LabeledContent("Profil", value: name)
                }
                if let at = raw?.profileSyncAt { LabeledContent("Synchronisiert", value: at.formatted(date: .abbreviated, time: .shortened)) }
                if let error = raw?.profileSyncError { Text(error).foregroundStyle(.orange) }
            }
            Section {
                Button("Verbindung prüfen") { run("/api/test-connection") }.disabled(busy)
                Button("Profil synchronisieren") { run("/api/profile/sync") }.disabled(busy)
            }
        }
        .navigationTitle("Nightscout")
        .answer($toast)
    }

    private func run(_ path: String) {
        busy = true
        Task {
            do {
                let answer = try await model.call { try await $0.send(path, [:]) }
                toast = Answer(text: answer["message"]?.text ?? "Erledigt", failed: false)
                await reload()
            } catch { toast = Answer(text: model.message(error), failed: true) }
            busy = false
        }
    }
}

// MARK: General

struct VacationScreen: View {
    @Environment(AppModel.self) private var model
    @Binding var raw: RawSettings?
    let reload: () async -> Void
    @State private var day = Date.now
    @State private var kind = "normal"
    @State private var busy = false
    @State private var toast: Answer?

    var body: some View {
        let vacation = raw?.vacation
        Form {
            Section {
                Toggle("Urlaub aktiv", isOn: Binding { vacation?.active ?? false } set: { set(active: $0) }).disabled(busy || vacation == nil)
                Picker("Art", selection: $kind) {
                    Text("Urlaub").tag("normal")
                    Text("Skiurlaub").tag("ski")
                }
                .disabled(busy)
                .onChange(of: kind) { _, new in if vacation?.active == true, new != vacation?.kind { set(active: true) } }
                DatePicker(vacation?.active == true ? "Erster Tag zurück" : "Erster Urlaubstag", selection: $day,
                    in: Date.now.addingTimeInterval(-Double(vacation?.backdateDays ?? 14) * 86400)...Date.now, displayedComponents: .date)
            } footer: {
                if let vacation {
                    Text(vacation.active ? "Aktiv seit \(Day.title(vacation.since ?? model.todayDay)). Jeder Tag zählt als frei." : "Mo–Fr zählt als Arbeitstag.")
                }
            }
            if kind == "ski" {
                Text("Skiurlaub: Faktor und KF tragen den Skifaktor (Modell → Spritzhilfe), auch am Tag nach dem Urlaub.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            let past = (vacation?.periods ?? []).filter { $0.endDay != nil }
            if !past.isEmpty {
                Section("Frühere Urlaube") {
                    ForEach(past, id: \.startDay) { period in
                        Text("\(Day.title(period.startDay)) – \(Day.title(period.endDay ?? ""))" + (period.kind == "ski" ? " (Ski)" : ""))
                    }
                }
            }
        }
        .navigationTitle("Urlaub")
        .answer($toast)
        .onAppear { kind = vacation?.kind ?? "normal" }
    }

    private func set(active: Bool) {
        busy = true
        let first = Day.text(day, zone: TimeZone(identifier: raw?.travel.current ?? "") ?? .current)
        let body: JSONValue = ["active": .bool(active), "day": .string(first), "kind": .string(kind)]
        Task {
            do {
                try await model.call { try await $0.send("/api/vacation", body) }
                toast = Answer(text: active ? "Urlaub aktiv" : "Urlaub beendet", failed: false)
                day = .now
                await reload()
                await model.changed()
            } catch { toast = Answer(text: model.message(error), failed: true) }
            busy = false
        }
    }
}

struct TimezoneScreen: View {
    @Environment(AppModel.self) private var model
    @Binding var raw: RawSettings?
    let reload: () async -> Void
    @State private var later = false
    @State private var at = Date.now
    @State private var busy = false
    @State private var toast: Answer?

    var body: some View {
        let device = TimeZone.current.identifier
        Form {
            if let travel = raw?.travel {
                Section {
                    LabeledContent("Rechnet mit", value: travel.current)
                    if travel.current != travel.home { LabeledContent("Heimat", value: travel.home) }
                    if let last = travel.switches.last { LabeledContent("Gewechselt", value: last.at.formatted(date: .abbreviated, time: .shortened)) }
                    LabeledContent("Dieses iPhone", value: device)
                }
                Section {
                    Toggle("Gilt ab einem früheren Zeitpunkt", isOn: $later)
                    if later {
                        DatePicker("Gilt ab", selection: $at, in: Date.now.addingTimeInterval(-Double(travel.backdateDays) * 86400)...Date.now)
                    }
                }
                Section {
                    if device != travel.current, device != travel.home {
                        Button("Auf \(device) umstellen") { run(["zone": .string(device)]) }
                    }
                    if travel.current != travel.home { Button("Zurück auf \(travel.home)") { run(["zone": ""]) } }
                    if !travel.switches.isEmpty { Button("Letzten Wechsel zurücknehmen", role: .destructive) { run(["undo": true]) } }
                }.disabled(busy)
            } else { ProgressView() }
        }
        .navigationTitle("Zeitzone")
        .answer($toast)
    }

    private func run(_ fields: [String: JSONValue]) {
        var body = fields
        if later, fields["undo"] == nil { body["at"] = .string(Instant.text(at)) }
        busy = true
        let request = JSONValue.object(body)
        Task {
            do {
                try await model.call { try await $0.send("/api/timezone", request) }
                toast = Answer(text: "Zeitzone geändert", failed: false)
                later = false
                await reload()
                await model.changed()
            } catch { toast = Answer(text: model.message(error), failed: true) }
            busy = false
        }
    }
}

struct PlacesScreen: View {
    struct Spot: Codable, Sendable, Identifiable { let id: Int; let lat: Double; let lon: Double }
    struct Factor: Codable, Sendable { let scale: Num?; let count: Int?; let days: Int?; let minMeals: Int? }
    struct Place: Codable, Sendable, Identifiable {
        let id: Int
        let name: String
        let quick: Bool
        let fallback: Bool
        let adjust: Bool
        let count: Int
        let factor: Factor?
        let spots: [Spot]
    }
    struct View: Codable, Sendable { let places: [Place]; let maxAccuracyM: Double }

    @Environment(AppModel.self) private var model
    @State private var data: View?
    @State private var name = ""
    @State private var toast: Answer?

    var body: some SwiftUI.View {
        Form {
            ForEach(data?.places ?? []) { place in
                Section {
                    NavigationLink("Umbenennen") { RenamePlace(place: place) { await act($0) } }
                    Toggle("Schnellauswahl", isOn: Binding { place.quick } set: { value in Task { await act(["action": "quick", "id": .int(place.id), "quick": .bool(value)]) } })
                    Toggle("Standard woanders", isOn: Binding { place.fallback } set: { value in Task { await act(["action": "fallback", "id": .int(place.id), "fallback": .bool(value)]) } })
                    ForEach(Array(place.spots.enumerated()), id: \.element.id) { index, spot in
                        HStack {
                            if let url = URL(string: "https://www.openstreetmap.org/?mlat=\(spot.lat)&mlon=\(spot.lon)#map=18/\(spot.lat)/\(spot.lon)") {
                                Link("Standort \(index + 1)", destination: url)
                            }
                            Spacer()
                            Button("Entfernen", role: .destructive) { Task { await act(["action": "delete_spot", "spot_id": .int(spot.id)]) } }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("Aktuellen Standort hinzufügen", systemImage: "location") { Task { await here(place) } }
                    Button("Ort löschen", role: .destructive) { Task { await act(["action": "delete", "id": .int(place.id)]) } }
                } header: {
                    Text("\(place.name) · \(place.count) Einträge")
                } footer: {
                    if place.spots.isEmpty { Text(place.fallback ? "Vorausgewählt, wenn du an keinem Standort bist." : "Ohne Standort: nur von Hand wählbar.") }
                }
            }
            Section("Neuer Ort") {
                TextField("z. B. Kantine", text: $name)
                Button("Anlegen") { Task { if await act(["action": "create", "name": .string(name)]) { name = "" } } }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .navigationTitle("Orte")
        .answer($toast)
        .task { await load() }
    }

    private func load() async {
        do { data = try await model.call { try await $0.get("/api/places") } } catch { toast = Answer(text: model.message(error), failed: true) }
    }

    @discardableResult
    private func act(_ body: [String: JSONValue]) async -> Bool {
        do {
            let request = JSONValue.object(body)
            data = try await model.call { try await $0.post("/api/places", request) }
            await model.changed()
            return true
        } catch {
            toast = Answer(text: model.message(error), failed: true)
            await load()
            return false
        }
    }

    private func here(_ place: Place) async {
        guard let fix = await model.locator.current() else {
            toast = Answer(text: "Standort nicht ermittelt oder nicht freigegeben", failed: true)
            return
        }
        if fix.accuracy > (data?.maxAccuracyM ?? 250) {
            toast = Answer(text: "Standort zu ungenau (± \(Int(fix.accuracy)) m)", failed: true)
            return
        }
        await act(["action": "add_spot", "place_id": .int(place.id), "lat": .number(fix.lat), "lon": .number(fix.lon)])
    }
}

private struct RenamePlace: View {
    let place: PlacesScreen.Place
    let act: ([String: JSONValue]) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        Form { TextField("Name des Orts", text: $name) }
            .navigationTitle("Umbenennen")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Speichern") {
                        Task { if await act(["action": "rename", "id": .int(place.id), "name": .string(name)]) { dismiss() } }
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || name == place.name)
                }
            }
            .onAppear { name = place.name }
    }
}

struct NotificationsScreen: View {
    struct Option: Codable, Sendable, Hashable { let value: Int; let label: String }
    struct Recent: Codable, Sendable { let sentAt: Date; let kind: String; let label: String; let message: String }
    struct State: Codable, Sendable {
        let configured: Bool
        let enabled: [String: Bool]
        let priorities: [String: Int]
        let pauses: [String: Int]
        let priorityOptions: [Option]
        let basalAfter: String
        let recent: [Recent]
    }
    static let kinds = [("basal", "Basal vergessen"), ("open", "Insulin offen"), ("low", "Tief droht"), ("high", "Hoch droht")]

    @Environment(AppModel.self) private var model
    @SwiftUI.State private var data: State?
    @SwiftUI.State private var toast: Answer?

    var body: some View {
        Form {
            if let data {
                Section {
                    Text(data.configured ? "Pushover ist eingerichtet." : "Pushover ist nicht eingerichtet: PUSHOVER_APP_TOKEN und PUSHOVER_USER_KEY im Deployment setzen.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Self.kinds, id: \.0) { kind, label in
                    Section {
                        Toggle(label, isOn: Binding { data.enabled[kind] ?? false } set: { value in save(kind, ["enabled": .bool(value)]) })
                        Picker("Stufe", selection: Binding { data.priorities[kind] ?? 0 } set: { value in save(kind, ["priority": .int(value)]) }) {
                            ForEach(data.priorityOptions, id: \.value) { Text($0.label).tag($0.value) }
                        }
                        if let pause = data.pauses[kind] {
                            Stepper("\(kind == "low" ? "Pause nach dem Essen" : "Pause nach einer Spritze"): \(pause) min", value: Binding { pause } set: { value in
                                save(kind, ["pause_minutes": .int(value)])
                            }, in: 0...180, step: 5)
                        }
                    } footer: {
                        if kind == "basal" { Text("Wenn bis \(data.basalAfter) (Frühstücksende) heute noch kein Basal erfasst ist.") }
                    }
                }
                Section {
                    Button("Testmeldung senden") { test() }.disabled(!data.configured)
                }
                if !data.recent.isEmpty {
                    Section("Zuletzt gesendet") {
                        ForEach(data.recent.indices, id: \.self) { index in
                            let item = data.recent[index]
                            VStack(alignment: .leading) {
                                Text("\(item.label) · \(item.sentAt.formatted(date: .abbreviated, time: .shortened))").font(.footnote).foregroundStyle(.secondary)
                                Text(item.message)
                            }
                        }
                    }
                }
            } else { ProgressView() }
        }
        .navigationTitle("Benachrichtigungen")
        .answer($toast)
        .task { await load() }
    }

    private func load() async {
        do { data = try await model.call { try await $0.get("/api/notifications") } } catch { toast = Answer(text: model.message(error), failed: true) }
    }

    private func save(_ kind: String, _ fields: [String: JSONValue]) {
        var body = fields
        body["kind"] = .string(kind)
        let request = JSONValue.object(body)
        Task {
            do { data = try await model.call { try await $0.post("/api/notifications", request) } } catch {
                toast = Answer(text: model.message(error), failed: true)
                await load()
            }
        }
    }

    private func test() {
        Task {
            do {
                let answer = try await model.call { try await $0.send("/api/notifications/test", [:]) }
                toast = Answer(text: answer["message"]?.text ?? "Gesendet", failed: false)
            } catch { toast = Answer(text: model.message(error), failed: true) }
        }
    }
}

struct AgentScreen: View {
    struct Provider: Codable, Sendable { let id: String; let label: String; let configured: Bool; let model: String? }
    struct Usage: Codable, Sendable { let kind: String; let model: String; let calls: Int; let inputTokens: Int?; let outputTokens: Int?; let costUsd: Double? }
    struct Info: Codable, Sendable {
        let available: Bool
        let provider: String?
        let providers: [Provider]
        let webSearch: Bool
        let transcribeModel: String
        let transcribeAvailable: Bool
        let usageMonth: [Usage]
    }
    struct Models: Codable, Sendable {
        struct Model: Codable, Sendable { let id: String; let name: String; let image: Bool?; let audio: Bool? }
        let models: [Model]
    }

    @Environment(AppModel.self) private var model
    @State private var info: Info?
    @State private var choices: [Models.Model] = []
    @State private var modelName = ""
    @State private var voice = ""
    @State private var toast: Answer?

    var body: some View {
        Form {
            if let info {
                Section {
                    Picker("Anbieter", selection: Binding { info.provider ?? "" } set: { value in save(["provider": .string(value)]) }) {
                        ForEach(info.providers, id: \.id) { Text($0.label + ($0.configured ? "" : " (kein Schlüssel)")).tag($0.id) }
                    }
                    LabeledContent("Modell") {
                        TextField("Modell", text: $modelName).multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit { if let provider = info.provider { save(["model_\(provider)": .string(modelName)]) } }
                    }
                    if !choices.isEmpty {
                        Picker("Aus der Liste", selection: Binding { modelName } set: { value in
                            modelName = value
                            if let provider = info.provider { save(["model_\(provider)": .string(value)]) }
                        }) {
                            ForEach(choices, id: \.id) { Text($0.name).tag($0.id) }
                        }
                    }
                    Button("Modelle des Anbieters laden") { Task { await loadModels(info) } }.disabled(info.provider == nil)
                    Toggle("Websuche erlauben", isOn: Binding { info.webSearch } set: { value in save(["web_search": .bool(value)]) })
                } footer: {
                    if info.providers.allSatisfy({ !$0.configured }) { Text("Noch kein Anbieter eingerichtet.") } else if !info.available { Text("Bitte ein Modell wählen.") }
                }
                Section {
                    LabeledContent("Sprachaufnahmen") {
                        TextField("Modell", text: $voice).multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit { save(["transcribe_model": .string(voice)]) }
                    }.disabled(!info.transcribeAvailable)
                } footer: { Text("Über OpenRouter.") }
                if !info.usageMonth.isEmpty {
                    Section("Diesen Monat") {
                        ForEach(info.usageMonth.indices, id: \.self) { index in
                            let row = info.usageMonth[index]
                            LabeledContent("\(row.calls) \(row.kind == "transcribe" ? "Transkriptionen" : "Einschätzungen")") {
                                Text(row.costUsd.map { String(format: "%.2f $", $0) } ?? "\(((row.inputTokens ?? 0) + (row.outputTokens ?? 0)) / 1000) Tsd. Token")
                            }
                            Text(row.model).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } else { ProgressView() }
        }
        .navigationTitle("Essens-Agent")
        .answer($toast)
        .task { await load() }
    }

    private func take(_ fresh: Info) {
        info = fresh
        modelName = fresh.providers.first { $0.id == fresh.provider }?.model ?? ""
        voice = fresh.transcribeModel
    }

    private func load() async {
        do { take(try await model.call { try await $0.get("/api/agent") }) } catch { toast = Answer(text: model.message(error), failed: true) }
    }

    private func save(_ body: [String: JSONValue]) {
        let request = JSONValue.object(body)
        Task {
            do {
                take(try await model.call { try await $0.post("/api/agent/settings", request) })
                toast = Answer(text: "Gespeichert", failed: false)
            } catch {
                toast = Answer(text: model.message(error), failed: true)
                await load()
            }
        }
    }

    private func loadModels(_ info: Info) async {
        guard let provider = info.provider else { return }
        do {
            let list: Models = try await model.call { try await $0.get("/api/agent/models", ["provider": provider]) }
            choices = list.models.filter { $0.image != false }
            toast = Answer(text: "\(list.models.count) Modelle geladen", failed: false)
        } catch { toast = Answer(text: model.message(error), failed: true) }
    }
}

struct BackupScreen: View {
    struct Run: Codable, Sendable { let ok: Bool?; let startedAt: Date?; let finishedAt: Date?; let error: String?; let uploaded: String?; let bytes: Int? }
    struct State: Codable, Sendable {
        let upload: Bool
        let storageMissing: Bool
        let keyMissing: Bool
        let hour: Int
        let running: Bool
        let lastOk: Run?
        let last: Run?
        let local: [JSONValue]
        let nightscoutMonths: Int
    }

    @Environment(AppModel.self) private var model
    @SwiftUI.State private var data: State?
    @SwiftUI.State private var toast: Answer?

    var body: some View {
        Form {
            if let data {
                Section {
                    Text(data.hour < 0 ? "Zeitplan aus, nur auf Knopfdruck." : "Jede Nacht ab \(data.hour) Uhr eine verschlüsselte Kopie außer Haus; die letzten 7 Kopien bleiben zusätzlich auf dem Server.")
                    if data.storageMissing { Text("Kein Speicher außer Haus eingerichtet: nur lokale Kopie.").foregroundStyle(.orange) } else if data.keyMissing {
                        Text("Öffentlicher age-Schlüssel fehlt: nur lokale Kopie.").foregroundStyle(.orange)
                    }
                }
                Section {
                    LabeledContent("Letztes erfolgreiches", value: (data.lastOk?.finishedAt ?? data.lastOk?.startedAt)?.formatted(date: .abbreviated, time: .shortened) ?? "noch keins")
                    if let last = data.last, last.ok == false { Text("Letzter Versuch: \(last.error ?? "fehlgeschlagen")").foregroundStyle(.orange) }
                    LabeledContent("Kopien auf dem Server", value: "\(data.local.count)")
                    if data.upload { LabeledContent("Nightscout-Monate außer Haus", value: "\(data.nightscoutMonths)") }
                }
                Section {
                    Button(data.running ? "Backup läuft …" : "Jetzt sichern") { run() }.disabled(data.running)
                }
            } else { ProgressView() }
        }
        .navigationTitle("Backup")
        .answer($toast)
        .task(id: data?.running) {
            if data == nil { await load() } else if data?.running == true {
                try? await Task.sleep(for: .seconds(3))
                await load()
            }
        }
    }

    private func load() async {
        do { data = try await model.call { try await $0.get("/api/backup") } } catch { toast = Answer(text: model.message(error), failed: true) }
    }

    private func run() {
        Task {
            do {
                data = try await model.call { try await $0.post("/api/backup", [:]) }
                toast = Answer(text: "Backup gestartet", failed: false)
            } catch { toast = Answer(text: model.message(error), failed: true) }
        }
    }
}
