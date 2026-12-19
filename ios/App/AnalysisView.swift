import Charts
import DiaryKit
import SwiftUI

/// "Analyse": how the estimates held, night by night and meal by meal.
struct AnalysisView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("analysisDays") private var days = 7
    @State private var summary: Summary?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Picker("Zeitraum", selection: $days) {
                    ForEach([1, 3, 7, 14, 30], id: \.self) { Text("\($0) T.").tag($0) }
                }.pickerStyle(.segmented)
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let summary, summary.days == days { content(summary) } else if error == nil {
                    HStack { ProgressView(); Text("Analyse wird geladen …") }
                }
            }
            .navigationTitle("Analyse")
            .refreshable { await load() }
            .task(id: "\(days)#\(model.revision)") { await load() }
        }
    }

    @ViewBuilder private func content(_ data: Summary) -> some View {
        let units = model.units
        if !data.syncErrorDays.isEmpty { Text("\(data.syncErrorDays.count) Tage konnten nicht aus Nightscout geladen werden").foregroundStyle(.orange) }
        Section {
            ForEach([MealKind.breakfast, .lunch, .dinner], id: \.self) { kind in
                if let group = data.groups[kind.rawValue] {
                    LabeledContent {
                        if let miss = group.medianAbsDeviationMgdl { Text("\(units.glucose(miss.value)) \(units.glucoseUnit)").font(.headline) } else { Text("—") }
                    } label: {
                        Text(kind.name)
                        Text(direction(group))
                        if let factor = group.suggestion?.autoUnitsPerKe {
                            Text("Automatik \(units.factor(factor.value)) \(units.factorUnit)")
                        }
                    }
                }
            }
        } header: { Text("Schätzung gegen Realität") } footer: { Text("Typische Abweichung, gemessen minus erwartet") }
        Section("Basal-Drift" + (data.basalDrift.applied ? "" : " (nicht eingerechnet)")) {
            if let rate = data.basalDrift.rateMgdlPerHour {
                LabeledContent("Aktuell", value: "\(rate.value < 0 ? "−" : "+")\(units.number(abs(units.glucoseValue(rate.value)))) \(units.glucoseUnit) pro h")
                Chart(data.basalDrift.nights.filter { $0.rateMgdlPerHour != nil }) {
                    BarMark(x: .value("Nacht", Day.date($0.morning), unit: .day), y: .value("pro h", units.glucoseValue($0.rateMgdlPerHour?.value ?? 0)))
                        .foregroundStyle(($0.rateMgdlPerHour?.value ?? 0) < 0 ? .blue : .orange)
                }.frame(height: 120)
            } else { Text("Keine auswertbare Nacht im Zeitraum").foregroundStyle(.secondary) }
        }
        Section("Nächte") {
            LabeledContent("Auswertbar", value: "\(data.night.count)")
            ForEach([("Abfall bis zum Tiefpunkt", data.night.medianDropMgdl), ("Anstieg bis zum Morgen", data.night.medianRiseMgdl)], id: \.0) { row in
                LabeledContent(row.0, value: row.1.map { "\(units.change($0.value)) \(units.glucoseUnit)" } ?? "—")
            }
            LabeledContent("Tiefpunkt", value: data.night.medianMinimumGlucose.map { "\(units.glucose($0.value)) \(units.glucoseUnit)" } ?? "—")
        }
        Section("Einzelne Mahlzeiten") {
            let meals = data.groups.values.flatMap(\.calculations).sorted { ($0.at ?? .distantPast) > ($1.at ?? .distantPast) }
            ForEach(meals) { meal in
                Button { model.historyDay = meal.day; model.tab = .history } label: {
                    LabeledContent {
                        VStack(alignment: .trailing) {
                            Text(meal.unitsPerKe.map { "\(units.factor($0.value)) \(units.factorUnit)" } ?? "Kein Faktor")
                            if let miss = meal.deviationMgdl { Text(units.change(miss.value)).font(.footnote) }
                        }
                    } label: {
                        Text(meal.dish ?? "Mahlzeit" + (meal.excluded ? " (ausgeklammert)" : ""))
                        if let at = meal.at { Text(at.formatted(date: .abbreviated, time: .shortened)) }
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
            }
        }
    }

    private func direction(_ group: MealGroup) -> String {
        guard let value = group.medianDeviationMgdl?.value else { return "\(group.validCount) auswertbar, noch kein Vergleich" }
        if value.rounded() == 0 { return "keine klare Richtung" }
        return "landet meist \(model.units.glucose(abs(value))) \(value > 0 ? "höher" : "tiefer")"
    }

    private func load() async {
        let wanted = days
        do {
            let loaded: Summary = try await model.call { try await $0.get("/api/summary", ["days": String(wanted)], timeout: 300) }
            try Task.checkCancellation()
            summary = loaded
            error = nil
        } catch is CancellationError {
        } catch { self.error = model.message(error) }
    }
}

struct MoreView: View {
    @Environment(AppModel.self) private var model
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            List {
                Section("Verbindung") {
                    LabeledContent("Server", value: URL(string: model.serverAddress)?.host() ?? "—")
                    LabeledContent("Nightscout", value: model.settings.map { $0.connected ? "verbunden" : "nicht verbunden" } ?? "—")
                    LabeledContent("Zeitzone", value: model.settings?.travel.current ?? "—")
                }
                if model.health.available {
                    NavigationLink { HealthSettingsView() } label: { Label("Apple Health", systemImage: "heart.fill") }
                }
                if let url = URL(string: model.serverAddress) {
                    Section {
                        Link("Einstellungen in der WebApp öffnen", destination: url.appending(queryItems: [URLQueryItem(name: "view", value: "settings")]))
                    } footer: { Text("Modell, Profil, Orte, Urlaub und Benachrichtigungen änderst du vorerst dort.") }
                }
                Button("Abmelden", role: .destructive) { confirm = true }
            }
            .navigationTitle("Mehr")
            .confirmationDialog("Abmelden?", isPresented: $confirm) {
                Button("Abmelden", role: .destructive) { Task { await model.signOut() } }
            }
        }
    }
}
