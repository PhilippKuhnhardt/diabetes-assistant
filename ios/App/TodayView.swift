import DiaryKit
import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("overviewHours") private var hours = 3
    @State private var discarding: UnsentEntry?

    var body: some View {
        NavigationStack {
            List {
                if model.offline {
                    Label("Keine Verbindung zum Server. BZ, Dosishilfe und Speichern brauchen Verbindung.", systemImage: "wifi.slash")
                        .foregroundStyle(.orange)
                } else if let error = model.loadError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if let day = model.today {
                    if !day.connected { Text("Nightscout ist noch nicht verbunden.").foregroundStyle(.orange) }
                    ForEach([day.syncError, day.profileSyncError].compactMap { $0 }, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                unsent
                if let day = model.today {
                    Section {
                        Picker("Zeitraum", selection: $hours) {
                            Text("3 h").tag(3)
                            Text("6 h").tag(6)
                            Text("Tag").tag(24)
                        }.pickerStyle(.segmented)
                        GlucoseChart(day: day, range: range(day))
                    }
                    if let board = model.onBoard { OnBoardSection(board: board) }
                    Section("Einträge heute") {
                        if day.timeline.isEmpty { Text("Noch keine Einträge").foregroundStyle(.secondary) }
                        ForEach(day.timeline.sorted { $0.at > $1.at }) { EntryRow(item: $0, day: day) }
                    }
                } else if model.loadError == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Heute")
            .refreshable { await model.refresh() }
        }
    }

    private func range(_ day: DayPayload) -> ClosedRange<Date> {
        let end = max(Date.now.addingTimeInterval(600), day.dayStart.addingTimeInterval(3600))
        return max(day.dayStart, end.addingTimeInterval(-Double(hours) * 3600))...end
    }

    @ViewBuilder private var unsent: some View {
        if !model.unsent.isEmpty {
            Section {
                ForEach(model.unsent) { entry in
                    VStack(alignment: .leading) {
                        Text([entry.at.map(Day.clock) ?? "", describe(entry)].filter { !$0.isEmpty }.joined(separator: " · "))
                        HStack {
                            Button("Senden") { Task { await model.resend(entry) } }
                            Spacer()
                            Button("Verwerfen", role: .destructive) { discarding = entry }
                        }.buttonStyle(.borderless)
                    }
                }
            } header: { Text("Nicht gespeichert") } footer: {
                Text("Bis du sie sendest, fehlen sie womöglich in „Wirkt noch“ und in der Dosishilfe. Erneut senden legt nichts doppelt an.")
            }
            .confirmationDialog(
                "Nicht gespeicherten Eintrag verwerfen?",
                isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                titleVisibility: .visible, presenting: discarding
            ) { entry in
                Button("Verwerfen", role: .destructive) { model.dropUnsent(entry.id) }
            } message: { _ in Text("Ist er schon in Nightscout, bleibt er dort.") }
        }
    }

    private func describe(_ entry: UnsentEntry) -> String {
        func amount(_ key: String, _ unit: String) -> String? {
            entry.payload[key]?.double.flatMap { $0 > 0 ? "\(model.units.number($0, digits: 2)) \(unit)" : nil }
        }
        if entry.payload["mode"] == "exercise" { return "Sport" }
        let parts = [amount("carbs", "g"), amount("insulin", "IE"), amount("units", "IE Basal")].compactMap { $0 }
        return parts.isEmpty ? "Eintrag" : parts.joined(separator: " + ")
    }
}

/// "Wirkt noch": what still lowers and raises glucose, and where it is expected to land.
struct OnBoardSection: View {
    @Environment(AppModel.self) private var model
    let board: OnBoard

    var body: some View {
        let units = model.units
        Section("Wirkt noch") {
            row("Senkt noch", "−" + units.glucose(board.loweringMgdl.value), until: board.loweringUntil,
                detail: ["Insulin \(units.number(board.insulinUnits.value)) IE"]
                    + board.sports.filter { $0.remainingMgdl.value > 0 }.map {
                        "\(model.sportName($0.kind)) −\(units.glucose($0.remainingMgdl.value))"
                    }
                    + (board.driftMgdl.value <= -1 ? ["Basal-Drift \(units.change(board.driftMgdl.value))"] : []))
            row("Hebt noch", "+" + units.glucose(board.raisingMgdl.value), until: board.raisingUntil,
                detail: [
                    "KH \(units.number(board.carbsRemainingG.value, digits: 0)) g +\(units.glucose(board.carbsMgdl.value))",
                    "Fett/Eiweiß +\(units.glucose(board.surchargeMgdl.value))",
                ] + (board.driftMgdl.value >= 1 ? ["Basal-Drift \(units.change(board.driftMgdl.value))"] : []))
            LabeledContent {
                if let expected = board.expectedMgdl {
                    Text("≈ \(units.glucose(expected.value)) \(units.glucoseUnit)").font(.headline)
                } else { Text("—") }
            } label: {
                Text("Erwartet" + (board.expectedAt.map { " um \(Day.clock($0))" } ?? ""))
                if let low = board.expectedLowMgdl, let high = board.expectedHighMgdl {
                    Text("wahrscheinlich \(units.glucose(low.value))–\(units.glucose(high.value))")
                } else if board.expectedMgdl == nil { Text("kein aktueller CGM-Wert") }
            }
            if let plan = board.splitPlan {
                Text("2. Teil geplant: \(units.number(plan.units.value)) IE um \(Day.clock(plan.dueAt)), in der Prognose noch nicht enthalten\(SplitText.state(plan.state, plan.latestAt)). Die Menge kommt aus der Prognose.")
                    .font(.footnote)
            }
            if let meal = board.freshMealAt {
                Text("Mahlzeit um \(Day.clock(meal)): Die KH steigen noch, die Prognose ist hier am unsichersten.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ title: String, _ value: String, until: Date?, detail: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value) \(model.units.glucoseUnit)").font(.headline).foregroundStyle(.secondary)
            }
            Text((detail + [until.map { "bis \(Day.clock($0))" } ?? "wirkt nicht mehr"]).joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

enum SplitText {
    static func state(_ state: String?, _ latest: Date?) -> String {
        switch state {
        case "early": " (jetzt: BZ steigt schnell)"
        case "due": " (jetzt fällig)"
        case "wait": " (BZ tief oder fallend: lieber warten" + (latest.map { " bis \(Day.clock($0))" } ?? "") + ")"
        default: ""
        }
    }
}
