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
                    Label("Keine Verbindung zum Server", systemImage: "wifi.slash")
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
                    if let board = model.onBoard { OnBoardSection(board: board) }
                    Section {
                        Picker("Zeitraum", selection: $hours) {
                            Text("3 h").tag(3)
                            Text("6 h").tag(6)
                            Text("Tag").tag(24)
                        }.pickerStyle(.segmented)
                        GlucoseChart(day: day, range: range(day))
                    }
                    entries(day)
                } else if model.loadError == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Heute")
            .refreshable { await model.refresh() }
        }
    }

    /// Meals with everything the server counts to them, and between them what stands alone.
    @ViewBuilder private func entries(_ day: DayPayload) -> some View {
        let meals = Set(day.meals.map(\.id))
        let grouped = { (item: TimelineItem) in
            !["exercise", "basal"].contains(item.kind) && item.mealId.map(meals.contains) == true
        }
        let rows = (day.meals.map { Row(at: $0.at, meal: $0, item: nil) }
            + day.timeline.filter { !grouped($0) }.map { Row(at: $0.at, meal: nil, item: $0) }).sorted { $0.at > $1.at }
        Section("Mahlzeiten und Einträge") {
            if rows.isEmpty { Text("Noch keine Einträge").foregroundStyle(.secondary) }
            ForEach(rows) { row in
                if let meal = row.meal {
                    MealRow(meal: meal, items: day.timeline.filter { $0.mealId == meal.id && grouped($0) }, day: day)
                } else if let item = row.item { EntryRow(item: item, day: day) }
            }
        }
    }

    private struct Row: Identifiable {
        let at: Date
        let meal: DayMeal?
        let item: TimelineItem?
        var id: String { meal.map { "meal-" + $0.id } ?? item?.id ?? "" }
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
                Text("Fehlen womöglich noch in „Wirkt noch“ und in der Dosishilfe.")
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

/// One meal of today: its sums, and unfolded its entries and "Nachspritzen". The running one starts unfolded.
struct MealRow: View {
    @Environment(AppModel.self) private var model
    let meal: DayMeal
    let items: [TimelineItem]
    let day: DayPayload
    @State private var open: Bool

    init(meal: DayMeal, items: [TimelineItem], day: DayPayload) {
        (self.meal, self.items, self.day) = (meal, items, day)
        _open = State(initialValue: meal.window.end > .now)
    }

    var body: some View {
        let units = model.units
        let carbs = items.reduce(0) { $0 + ($1.carbs?.value ?? 0) }, insulin = items.reduce(0) { $0 + ($1.insulin?.value ?? 0) }
        DisclosureGroup(isExpanded: $open) {
            ForEach(items.sorted { $0.at < $1.at }) { EntryRow(item: $0, day: day) }
            Button(insulin > 0 ? "Nachspritzen" : "Jetzt spritzen", systemImage: "syringe") { model.enter(.meal, start: .dose) }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(Day.clock(meal.at)).monospacedDigit().foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text(meal.meal.name).font(.headline)
                    if let factor = meal.calculation.factorUnitsPerKe {
                        Text("\(units.factor(factor.value)) \(units.factorUnit)").font(.footnote).foregroundStyle(.secondary)
                    } else if meal.window.end > .now {
                        Text("läuft bis \(Day.clock(meal.window.end))").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text("\(units.number(carbs, digits: 0)) g" + (insulin > 0 ? " + \(units.number(insulin, digits: 2)) IE" : "")).monospacedDigit()
            }
        }
    }
}

/// "Wirkt noch": where glucose is expected to land, with what still lowers and raises it; a tap shows the parts.
struct OnBoardSection: View {
    @Environment(AppModel.self) private var model
    let board: OnBoard
    @State private var open = false

    var body: some View {
        let units = model.units
        Section {
            Button { withAnimation { open.toggle() } } label: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Erwartet" + (board.expectedAt.map { " um \(Day.clock($0))" } ?? "")).font(.subheadline).foregroundStyle(.secondary)
                            if let expected = board.expectedMgdl {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text("≈ \(units.glucose(expected.value))").font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                                    Text(units.glucoseUnit).foregroundStyle(.secondary)
                                }
                                if let low = board.expectedLowMgdl, let high = board.expectedHighMgdl {
                                    Text("wahrscheinlich \(units.glucose(low.value))–\(units.glucose(high.value))").font(.footnote).foregroundStyle(.secondary)
                                }
                            } else { Text("Kein aktueller CGM-Wert").font(.headline) }
                        }
                        Spacer()
                        Image(systemName: "chevron.down").rotationEffect(.degrees(open ? 180 : 0)).foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 10) {
                        effect("Senkt noch", "arrow.down", "−" + units.glucose(board.loweringMgdl.value), board.loweringUntil, .blue)
                        effect("Hebt noch", "arrow.up", "+" + units.glucose(board.raisingMgdl.value), board.raisingUntil, .orange)
                    }
                }.contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint("Zeigt, woraus es sich zusammensetzt")
            if open { ForEach(parts, id: \.0) { LabeledContent($0.0, value: $0.1).font(.subheadline) } }
            if let plan = board.splitPlan {
                HStack {
                    VStack(alignment: .leading) {
                        Text("2. Teil: \(units.number(plan.units.value)) IE um \(Day.clock(plan.dueAt))").font(.headline)
                        Text("noch nicht in der Prognose" + SplitText.state(plan.state, plan.latestAt)).font(.footnote)
                            .foregroundStyle(plan.state == "later" ? Color.secondary : .orange)
                    }
                    Spacer()
                    Button("Spritzen") { model.enter(.meal, start: .dose) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                }
            }
            if board.freshMealAt != nil {
                Label("Frische Mahlzeit, Prognose noch unsicher", systemImage: "clock").labelIconToTitleSpacing(6).labelReservedIconWidth(16).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func effect(_ title: String, _ symbol: String, _ value: String, _ until: Date?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).labelIconToTitleSpacing(4).labelReservedIconWidth(16).font(.caption).foregroundStyle(color)
            Text(value).font(.title3.bold()).monospacedDigit()
            Text(until.map { "bis \(Day.clock($0))" } ?? "wirkt nicht mehr").font(.caption).foregroundStyle(.secondary)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(color.opacity(0.1), in: .rect(cornerRadius: 14))
    }

    private var parts: [(String, String)] {
        let units = model.units
        return [("Insulin", "\(units.number(board.insulinUnits.value)) IE")]
            + board.sports.filter { $0.remainingMgdl.value > 0 }.map {
                ("\(model.sportName($0.kind)) \(Day.clock($0.at))", "−\(units.glucose($0.remainingMgdl.value))")
            }
            + [
                ("KH, noch \(units.number(board.carbsRemainingG.value, digits: 0)) g", "+\(units.glucose(board.carbsMgdl.value))"),
                ("Fett/Eiweiß", "+\(units.glucose(board.surchargeMgdl.value))"),
            ]
            + (abs(board.driftMgdl.value) >= 1 ? [("Basal-Drift", units.change(board.driftMgdl.value))] : [])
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
