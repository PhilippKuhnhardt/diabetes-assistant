import Charts
import DiaryKit
import SwiftUI

/// "Analyse" (web/ui/analysis.tsx): how the estimates held per meal, sport and basal, and how the Automatik
/// derives its factor with the alternatives it could take. Every number comes from GET /api/summary; the app
/// only draws it. "Übernehmen" posts the settings change the server attached, as the page does.
struct AnalysisView: View {
    enum Part: String, CaseIterable { case meals = "Mahlzeiten", sport = "Sport", basal = "Basal", automatik = "Automatik" }

    @Environment(AppModel.self) private var model
    @AppStorage("analysisDays") private var days = 7
    @AppStorage("analysisPart") private var part = Part.meals
    @State private var summary: Summary?
    @State private var error: String?
    @State private var applying = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Bereich", selection: $part) {
                        ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    Picker("Zeitraum", selection: $days) {
                        ForEach([1, 3, 7, 14, 30, 60, 90], id: \.self) { Text("\($0) Tage").tag($0) }
                    }
                    NavigationLink { DishCatalogView() } label: { Label("Gerichte", systemImage: "fork.knife") }
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let summary, summary.days == days {
                    notes(summary)
                    switch part {
                    case .meals: MealParts(data: summary)
                    case .sport: SportPart(analysis: summary.sportAnalysis, apply: apply)
                    case .basal: BasalParts(data: summary)
                    case .automatik: AutomatikParts(data: summary, apply: apply)
                    }
                } else if error == nil {
                    HStack { ProgressView(); Text("Analyse wird geladen …") }
                }
            }
            .disabled(applying)
            .navigationTitle("Analyse")
            .refreshable { await load() }
            .task(id: "\(days)#\(model.revision)") { await load() }
        }
    }

    @ViewBuilder private func notes(_ data: Summary) -> some View {
        if let error = data.profileSyncError {
            Text("Korrekturfaktor-Profil nicht aktualisiert: \(error)").foregroundStyle(.orange)
        }
        if !data.syncErrorDays.isEmpty {
            Text("\(data.syncErrorDays.count) \(data.syncErrorDays.count == 1 ? "Tag konnte" : "Tage konnten") nicht aus Nightscout geladen werden")
                .foregroundStyle(.orange)
        }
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

    /// Saves a change the analysis attached. An Automatik change can be undone from the banner: the values it
    /// replaced are read first and sent back.
    private func apply(_ change: JSONValue, _ done: String) {
        applying = true
        Task {
            defer { applying = false }
            var previous: [String: JSONValue] = [:]
            if case .object(let keys) = change, let raw: RawSettings = try? await model.call({ try await $0.get("/api/settings") }) {
                for key in keys.keys { if let value = raw.settings[key] { previous[key] = value } }
            }
            do {
                try await model.call { try await $0.send("/api/settings", change) }
                let restore = JSONValue.object(previous)
                let model = model
                let undo: @MainActor () async -> Void = {
                    do {
                        try await model.call { try await $0.send("/api/settings", restore) }
                        model.toast = Notice(text: "Vorherige Einstellung wiederhergestellt")
                        await model.changed()
                    } catch { model.toast = Notice(text: model.message(error), warning: true) }
                }
                model.toast = Notice(text: done, undo: previous.isEmpty ? nil : undo)
                await model.changed()
            } catch { model.toast = Notice(text: model.message(error), warning: true) }
        }
    }
}

typealias Apply = (JSONValue, String) -> Void

// MARK: Pieces

private let mealOrder: [MealKind] = [.breakfast, .lunch, .dinner]

/// A signed change in the user's unit: "+12", "−5", "±0".
private func signed(_ value: Double?, _ units: Units) -> String {
    guard let value else { return "—" }
    return units.change(value)
}

private func mealsText(_ count: Int) -> String { count == 1 ? "1 Mahlzeit" : "\(count) Mahlzeiten" }

private func shortDay(_ day: String) -> String {
    Day.date(day).formatted(.dateTime.weekday(.abbreviated).day().month(.twoDigits))
}

/// Where meals ended against the expectation: size of the typical miss and its direction.
private struct MissRow: View {
    @Environment(AppModel.self) private var model
    let label: String
    let count: Int
    let typical: Num?
    let median: Num?

    init(label: String, cell: MissCell) {
        (self.label, count, typical, median) = (label, cell.count, cell.medianAbsDeviationMgdl, cell.medianDeviationMgdl)
    }

    init(label: String, count: Int, typical: Num?, median: Num?) {
        (self.label, self.count, self.typical, self.median) = (label, count, typical, median)
    }

    var body: some View {
        let units = model.units
        LabeledContent {
            VStack(alignment: .trailing) {
                Text(typical.map { "\(units.glucose($0.value)) \(units.glucoseUnit)" } ?? "—").font(.headline)
                Text(direction).font(.caption).foregroundStyle(tone)
            }
        } label: {
            Text(label)
            Text(mealsText(count))
        }
    }

    private var direction: String {
        guard let value = median?.value.rounded() else { return "" }
        if abs(value) < 5 { return "keine klare Richtung" }
        return "landet meist \(model.units.glucose(abs(value))) \(value > 0 ? "höher" : "tiefer")"
    }

    private var tone: Color {
        guard let value = median?.value.rounded(), abs(value) >= 5 else { return .secondary }
        return value > 0 ? .orange : .blue
    }
}

/// Below 80, in range, above 160 as one bar, with the counts and the median below.
private struct RangeBar: View {
    @Environment(AppModel.self) private var model
    let range: RangeCounts

    var body: some View {
        let total = max(1, range.below + range.inRange + range.above)
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { box in
                HStack(spacing: 0) {
                    Rectangle().fill(.red.opacity(0.75)).frame(width: box.size.width * CGFloat(range.below) / CGFloat(total))
                    Rectangle().fill(.green.opacity(0.7)).frame(width: box.size.width * CGFloat(range.inRange) / CGFloat(total))
                    Rectangle().fill(.orange.opacity(0.75))
                }
            }
            .frame(height: 8).clipShape(.capsule)
            HStack(spacing: 4) {
                Text("\(range.below)").foregroundStyle(.red)
                Text("·")
                Text("\(range.inRange)").foregroundStyle(.green).bold()
                Text("·")
                Text("\(range.above)").foregroundStyle(.orange)
                if let median = range.medianGlucose {
                    Text("Median \(model.units.glucose(median.value))").foregroundStyle(.secondary)
                }
            }.font(.caption).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(range.below) unter 80, \(range.inRange) im Bereich, \(range.above) über 160")
    }
}

/// A row with a title and details on the left and the number on the right, which keeps its place however long the
/// details run.
private struct ValueRow: View {
    let title: String
    let details: String
    let value: String
    var note: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !details.isEmpty { Text(details).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(value).font(.headline).monospacedDigit()
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            }.fixedSize()
        }
    }
}

// MARK: Mahlzeiten

private struct MealParts: View {
    @Environment(AppModel.self) private var model
    let data: Summary
    @State private var showAll = false

    var body: some View {
        let units = model.units
        Section {
            ForEach(mealOrder, id: \.self) { kind in
                if let group = data.groups[kind.rawValue] {
                    MissRow(label: kind.name, count: group.expectedCount, typical: group.medianAbsDeviationMgdl,
                        median: group.medianDeviationMgdl)
                }
            }
        } header: { Text("Schätzung gegen Realität") } footer: { Text("Gemessen minus erwartet, typische Abweichung") }
        if let trend = data.trend, !trend.weeks.isEmpty { trendSection(trend) }
        if let misses = data.misses { missesSection(misses) }
        Section {
            let meals = mealOrder.flatMap { kind in (data.groups[kind.rawValue]?.calculations ?? []).map { (kind, $0) } }
                .sorted { ($0.1.at ?? .distantPast) > ($1.1.at ?? .distantPast) }
            if meals.isEmpty { Text("Für diesen Zeitraum sind keine Mahlzeiten im lokalen Datenbestand.").foregroundStyle(.secondary) }
            ForEach(showAll ? meals : Array(meals.prefix(12)), id: \.1.id) { kind, meal in
                Button {
                    model.historyDay = meal.day
                    model.tab = .history
                } label: { mealRow(kind, meal, units) }.buttonStyle(.plain)
            }
            if !showAll, meals.count > 12 { Button("Alle \(meals.count) anzeigen") { showAll = true } }
        } header: { Text("Einzelne Mahlzeiten") } footer: { Text("Plus = höher gelandet als erwartet") }
    }

    private func trendSection(_ trend: MissTrend) -> some View {
        Section {
            ForEach(mealOrder, id: \.self) { kind in
                if let row = trend.kinds[kind.rawValue] {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(kind.name).font(.headline)
                            Spacer()
                            Text(row.drift == "up" ? "seit 3 Wochen höher: zieht zu langsam nach"
                                : row.drift == "down" ? "seit 3 Wochen tiefer: zieht zu langsam nach" : "kein anhaltender Trend")
                                .font(.caption).foregroundStyle(row.drift == nil ? Color.secondary : row.drift == "up" ? Color.orange : Color.blue)
                        }
                        weekChart(trend.weeks, row.weeks)
                    }
                }
            }
        } header: { Text("Trend über die Wochen") } footer: { Text("Median je Woche, letzte \(trend.weeks.count) Wochen") }
    }

    private func weekChart(_ weeks: [MissTrend.Week], _ cells: [MissCell]) -> some View {
        let bars = zip(weeks, cells).map { week, cell in (Day.date(week.start), model.units.glucoseValue(cell.medianDeviationMgdl?.value ?? 0)) }
        return Chart(bars, id: \.0) { bar in
            BarMark(x: .value("Woche", bar.0, unit: .weekOfYear), y: .value("Abweichung", bar.1))
                .foregroundStyle(bar.1 > 0 ? Color.orange : Color.blue)
        }
        .chartYAxis(.hidden)
        .frame(height: 60)
    }

    @ViewBuilder private func missesSection(_ misses: Misses) -> some View {
        let certainty: [(String, MissCell)] = [("weighed", "Gewogen"), ("known", "Halbwegs"), ("unsure", "Unsicher"), ("none", "Ohne Angabe")]
            .compactMap { key, label in misses.certainty[key].map { (label, $0) } }
        let fast: [(String, MissCell)] = [("fast", "Wirkt schnell"), ("other", "Ohne")].compactMap { key, label in misses.fast[key].map { (label, $0) } }
        if !certainty.isEmpty || !fast.isEmpty {
            Section("Wo die Schätzung wackelt") {
                ForEach(certainty, id: \.0) { MissRow(label: "KH-Sicherheit: \($0.0)", cell: $0.1) }
                ForEach(fast, id: \.0) { MissRow(label: "Schnell: \($0.0)", cell: $0.1) }
            }
        }
    }

    private func mealRow(_ kind: MealKind, _ meal: MealItem, _ units: Units) -> some View {
        let facts: [String?] = meal.unitsPerKe == nil
            ? ["Nicht berechenbar: \(meal.reason ?? "Kein Faktor")"]
            : [meal.carbsTotal.map { "\(units.number($0.value, digits: 0)) g" }, meal.rapidUnitsInWindow.map { "\(units.number($0.value)) IE" },
               meal.unitsPerKe.map { "\(units.factor($0.value)) \(units.factorUnit)" + (meal.expectedUnitsPerKe.map { " (Automatik \(units.factor($0.value)))" } ?? "") }]
        let marks: [String?] = [meal.certainty?.name, meal.fast == true ? "Schnell" : nil, meal.excluded ? "ausgeklammert" : nil,
                                meal.strongOutlier == true ? "Stark abweichend" : nil, meal.manualWindow == true ? "Zeitraum manuell" : nil]
        let when = [meal.at.map { $0.formatted(.dateTime.weekday(.abbreviated).day().month(.twoDigits).hour().minute()) }, kind.name]
        return ValueRow(title: meal.dish ?? kind.name, details: (when + facts + marks).compactMap { $0 }.joined(separator: " · "),
                        value: meal.deviationMgdl.map { units.change($0.value) } ?? "—")
        .opacity(meal.unitsPerKe == nil || meal.excluded ? 0.55 : 1)
        .contentShape(.rect)
    }
}

// MARK: Sport

private struct SportPart: View {
    @Environment(AppModel.self) private var model
    let analysis: SportAnalysis?
    let apply: Apply

    var body: some View {
        let units = model.units
        if let analysis, !analysis.sessions.isEmpty {
            ForEach(analysis.kinds) { kind in
                Section {
                    LabeledContent("Angenommen", value: signed(kind.medianAppliedMgdl?.value, units) + " " + units.glucoseUnit)
                    LabeledContent("Gemessen", value: signed(kind.medianEffectMgdl?.value, units) + " " + units.glucoseUnit)
                    if let change = kind.apply, case .object = change {
                        Button("Standard \(signed(kind.standardDropMgdl.map { -$0.value }, units)) → \(signed(kind.suggestedDropMgdl.map { -$0.value }, units)) übernehmen") {
                            apply(change, "Sportwirkung übernommen")
                        }
                    } else {
                        Text(kind.effectCount >= 2 ? "Passt: gemessen ungefähr wie angenommen." : "Ein Vorschlag kommt ab 2 auswertbaren Mahlzeiten ohne eigenen Wert.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text(kind.label)
                } footer: {
                    Text("\(kind.sessionCount) \(kind.sessionCount == 1 ? "Einheit" : "Einheiten") · \(kind.effectCount) von \(mealsText(kind.mealCount)) auswertbar")
                }
            }
            Section {
                ForEach(analysis.sessions) { session in
                    ForEach(session.meals) { meal in
                        ValueRow(title: session.label, details: [session.start.formatted(.dateTime.weekday(.abbreviated).day().month(.twoDigits).hour().minute()),
                                  session.durationMinutes.map { "\($0) min" }, meal.meal.map { "\($0.name) \(meal.start.formatted(date: .omitted, time: .shortened))" },
                                  meal.shared ? "Mehrere Einheiten" : nil, meal.excluded ? "ausgeklammert" : nil,
                                  meal.effectMgdl == nil ? (meal.reason ?? "Nicht berechenbar") : nil].compactMap { $0 }.joined(separator: " · "),
                                 value: signed(meal.effectMgdl?.value, units), note: "angenommen \(signed(meal.appliedMgdl?.value, units))")
                    }
                }
                let alone = analysis.sessions.filter(\.meals.isEmpty).count
                if alone > 0 {
                    Text("\(alone) ohne Mahlzeit im Einflussbereich (\(analysis.lookbackMinutes) min davor bis Mahlzeitende)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("Einheiten und Mahlzeiten") } footer: { Text("Gemessen gegen angenommen = von den Faktoren abgezogen, in \(units.glucoseUnit)") }
        } else {
            Text("Im Zeitraum sind keine Sport- oder Rennsport-Einträge im lokalen Datenbestand.").foregroundStyle(.secondary)
        }
    }
}

// MARK: Basal

private struct BasalParts: View {
    @Environment(AppModel.self) private var model
    let data: Summary
    @State private var allNights = false

    var body: some View {
        let units = model.units
        let drift = data.basalDrift
        let perHour = "\(units.glucoseUnit) pro h"
        Section {
            LabeledContent("Aktuell (\(drift.nightsPerDay ?? 3) Nächte)") {
                Text(drift.rateMgdlPerHour.map { rate in
                    signed(rate.value, units) + " " + perHour + (abs(rate.value) <= (drift.fitRateMgdlPerHour?.value ?? 0) ? " · ≈ passt" : "")
                } ?? "—")
            }
            if let dose = drift.doseMgdl, let minutes = drift.doseMinutes {
                LabeledContent("In \(minutes / 60) h", value: "\(signed(dose.value, units)) \(units.glucoseUnit) · \(drift.applied ? "eingerechnet" : "nicht eingerechnet")")
            }
            let nights = drift.nights.filter { $0.rateMgdlPerHour != nil }
            if nights.isEmpty {
                Text("Im Zeitraum gibt es keine Nacht mit mindestens 2 h ohne Bolus und Essen und vollständigen CGM-Werten.").foregroundStyle(.secondary)
            } else {
                Chart(nights) { night in
                    BarMark(x: .value("Nacht", Day.date(night.morning), unit: .day),
                        y: .value("pro h", units.glucoseValue(night.rateMgdlPerHour?.value ?? 0)))
                        .foregroundStyle(night.basalChanged == true ? .purple : (night.rateMgdlPerHour?.value ?? 0) < 0 ? .blue : .orange)
                }.frame(height: 120)
            }
        } header: { Text("Basal-Drift") } footer: {
            Text(drift.applied
                ? "Wie sich der BZ nachts ohne Bolus und Essen pro Stunde ändert. Der Median der letzten \(drift.nightsPerDay ?? 3) Nächte wird in Faktoren, Vorhersage und Dosis eingerechnet. Lila: Basal geändert."
                : "Wie sich der BZ nachts ohne Bolus und Essen pro Stunde ändert. Eingerechnet wird er erst, wenn „Basal-Drift einrechnen“ in den Einstellungen an ist. Lila: Basal geändert.")
        }
        Section {
            ForEach(drift.nights.prefix(allNights ? drift.nights.count : 7)) { night in
                LabeledContent {
                    Text(night.rateMgdlPerHour.map { signed($0.value, units) } ?? "—").monospacedDigit()
                } label: {
                    Text(shortDay(night.morning) + (night.basalChanged == true ? " · Basal geändert" : ""))
                    Text([night.rateMgdlPerHour == nil ? "keine 2 h ohne Bolus und Essen" : night.hours.map { "\(units.number($0.value)) h ohne Bolus und Essen" },
                          night.basalUnits.map { "Basal \(units.number($0.value)) IE" }].compactMap { $0 }.joined(separator: " · "))
                }
            }
            if !allNights, drift.nights.count > 7 { Button("Alle \(drift.nights.count) anzeigen") { allNights = true } }
        } header: { Text("Drift je Nacht, \(perHour)") }
        Section {
            let adjustments = drift.adjustments ?? []
            if adjustments.isEmpty { Text("Im Zeitraum wurde die Basaldosis nicht geändert.").foregroundStyle(.secondary) }
            ForEach(adjustments) { item in
                LabeledContent {
                    Text(verdict(item.verdict)).bold().foregroundStyle(item.verdict == "fits" ? .green : item.verdict == "early" ? .secondary : .orange)
                } label: {
                    Text("\(shortDay(item.day)) · \(units.number(item.fromUnits.value)) → \(units.number(item.toUnits.value)) IE")
                    Text("vorher \(signed(item.beforeRateMgdlPerHour?.value, units)) · "
                        + (item.afterCount < item.needed ? "nachher \(item.afterCount) von \(item.needed) Nächten" : "nachher \(signed(item.afterRateMgdlPerHour?.value, units))")
                        + " · \(perHour)")
                }
            }
        } header: { Text("Basal-Anpassungen") } footer: {
            Text("Je Änderung der Basaldosis: Drift der Nächte davor gegen die Nächte ab der 2. Nacht danach. Nur gemessen, keine Dosisempfehlung.")
        }
        nightSection(units)
    }

    private func verdict(_ key: String) -> String {
        switch key {
        case "fits": "Passt"
        case "too_little": "Zu wenig angepasst"
        case "too_much": "Zu stark angepasst"
        default: "Noch zu früh"
        }
    }

    @ViewBuilder private func nightSection(_ units: Units) -> some View {
        let night = data.night
        let rows = night.nights ?? []
        Section {
            LabeledContent("Fällt bis zum Tiefpunkt", value: "\(signed(night.medianDropMgdl?.value, units)) \(units.glucoseUnit)")
            LabeledContent("Steigt bis zum Morgen", value: "\(signed(night.medianRiseMgdl?.value, units)) \(units.glucoseUnit)")
            LabeledContent("Tiefpunkt", value: night.medianMinimumGlucose.map { "\(units.glucose($0.value)) \(units.glucoseUnit)" } ?? "—")
            ForEach(rows.filter(\.complete)) { item in
                ValueRow(title: shortDay(item.day), details: [item.basalUnits.map { "\(units.number($0.value)) IE Basal" },
                          item.minimumGlucose.map { "Tief \(units.glucose($0.value)) um \(item.minimumAt?.formatted(date: .omitted, time: .shortened) ?? "—")" },
                          item.morningDoseAt != nil ? "Morgendosis" : nil,
                          (item.carbsG?.value ?? 0) > 0 ? "\(units.number(item.carbsG?.value ?? 0, digits: 0)) g KH in der Nacht" : nil]
                        .compactMap { $0 }.joined(separator: " · "),
                         value: signed(item.dropMgdl?.value, units), note: "Anstieg \(signed(item.riseMgdl?.value, units))")
                .opacity((item.carbsG?.value ?? 0) > 0 ? 0.55 : 1)
            }
            let missing = rows.filter { !$0.complete }
            if !missing.isEmpty {
                DisclosureGroup("\(missing.count) \(missing.count == 1 ? "Nacht" : "Nächte") ohne Auswertung") {
                    ForEach(missing) { item in
                        LabeledContent(shortDay(item.day)) { Text(item.reason ?? "—").font(.footnote) }
                    }
                }
            }
        } header: { Text("Nächte · Median aus \(night.count)") } footer: { Text("Ab 3 h nach dem letzten Bolus bis zum Frühstück. Rechts der Abfall bis zum Tiefpunkt, darunter der Anstieg bis zum Morgen.") }
    }
}

// MARK: Automatik

private struct AutomatikParts: View {
    @Environment(AppModel.self) private var model
    let data: Summary
    let apply: Apply

    private static let names = ["percentile": "Perzentil", "surcharge": "Zuschlag", "half_life": "Halbwertszeit", "lookback": "Zeitraum", "basal_drift": "Basal-Drift"]
    private static let hints = [
        "basal_drift": "Rechnet den Drift der letzten Nächte aus den Faktoren und der Vorhersage heraus. Aus = wie bisher ohne Hintergrundtrend.",
        "half_life": "Nach dieser Zeit zählt eine Mahlzeit nur noch halb. Kürzer = neue Werte zählen stärker.",
        "lookback": "Wie viele Tage Vorgeschichte in den Vorschlag eingehen.",
        "percentile": "Welcher Wert aus den bisherigen Faktoren genommen wird. Tiefer = weniger Insulin.",
        "surcharge": "Fester BZ-Anstieg je Hauptmahlzeit für Fett und Eiweiß, als Insulin zusätzlich zu den KH. Aus = nur Perzentil.",
    ]

    var body: some View {
        if let d = data.suggestionDerivation {
            explain(d)
            if let trade = d.tradeoffs {
                if trade.mealCount > 0 {
                    tradeoffs(trade)
                    tuning(d)
                } else {
                    Text("In den letzten \(d.backtestDays) Tagen fehlen Mahlzeiten mit genug Vorgeschichte (mind. \(d.minMeals) derselben Art in den 8 Tagen davor).")
                        .foregroundStyle(.secondary)
                }
            }
            if let ratio = data.dayTypeRatio { stress(ratio) }
        } else {
            Text("Analyse nicht verfügbar.").foregroundStyle(.secondary)
        }
    }

    private func label(_ key: String, _ value: Double) -> String {
        let units = model.units
        switch key {
        case "basal_drift": return value != 0 ? "an" : "aus"
        case "percentile": return "\(units.number(value)) %"
        case "surcharge": return value != 0 ? "\(units.glucose(value)) \(units.glucoseUnit)" : "aus"
        case "half_life": return "\(units.number(value)) \(value == 1 ? "Tag" : "Tage")"
        default: return "\(units.number(value, digits: 0)) \(value == 1 ? "Tag" : "Tage")"
        }
    }

    private func optionValue(_ option: Derivation.Option, _ key: String) -> Double {
        switch key {
        case "percentile": option.percentile.value
        case "surcharge": option.surchargeMgdl.value
        case "half_life": option.halfLifeDays.value
        default: Double(option.lookbackDays)
        }
    }

    private func explain(_ d: Derivation) -> some View {
        let units = model.units
        let surcharge = d.activeSurchargeMgdl.value
        let weights = d.weights.map { ($0.ageDays == 1 ? "gestern" : "vor \($0.ageDays) Tagen") + " " + units.number($0.weight.value, digits: 2) }
            .joined(separator: " · ")
        return Section {
            LabeledContent("Perzentil", value: label("percentile", d.percentile.value))
            LabeledContent("Zuschlag", value: label("surcharge", surcharge))
            LabeledContent("Halbwertszeit", value: label("half_life", d.halfLifeDays.value))
            LabeledContent("Zeitraum", value: label("lookback", Double(d.lookbackDays)))
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Alle gültigen Mahlzeiten derselben Art aus den letzten \(d.lookbackDays) Tagen (Frühstück getrennt nach Arbeit und Frei). Ältere zählen weniger: \(weights).")
                if surcharge > 0 {
                    Text("2. Von jedem Faktor wird der Zuschlag abgezogen: \(units.glucose(surcharge)) \(units.glucoseUnit) je Hauptmahlzeit, umgerechnet in \(units.factorUnit) dieser Mahlzeit.")
                }
                Text("\(surcharge > 0 ? 3 : 2). Davon der gewichtete \(units.number(d.percentile.value))-%-Wert. Das ist der Faktor für die KH.")
                Text("\(surcharge > 0 ? 4 : 3). Dosis = KE × Faktor\(surcharge > 0 ? " + Zuschlag (÷ KF, einmal je Hauptmahlzeit)" : ""), dazu wie immer die Korrektur auf den Zielwert.")
            }.font(.footnote)
            ForEach(d.examples) { item in
                LabeledContent {
                    Text(item.totalUnits.map { "\(units.number($0.value)) IE" } ?? "—").bold()
                } label: {
                    Text(item.meal == .breakfast && item.dayType != nil ? "Frühstück \(item.dayType == "work" ? "Arbeit" : "Frei")" : item.meal.name)
                    if let factor = item.unitsPerKe, let carbs = item.carbsG, let parts = item.carbUnits {
                        Text("\(item.count) Mahlzeiten · \(units.factor(factor.value)) \(units.factorUnit) · typisch \(units.number(carbs.value, digits: 0)) g = \(units.number(parts.value)) IE"
                            + (surcharge > 0 ? " + \(units.number(item.surchargeUnits?.value ?? 0)) IE Zuschlag" : ""))
                    } else {
                        Text("\(item.count) Mahlzeiten · zu wenige (mind. \(item.minMeals))")
                    }
                }
            }
        } header: { Text("So rechnet die Automatik") } footer: {
            Text("Beispiel mit einer typischen Mahlzeit (Median der KH und des KF der verwendeten Mahlzeiten), ohne Korrektur.")
        }
    }

    private func tradeoffs(_ trade: Derivation.Tradeoffs) -> some View {
        let alternatives = trade.line.filter { !$0.changes.isEmpty }
        let onLine = trade.line.contains { $0.changes.isEmpty }
        return Section {
            Chart {
                ForEach(Array(trade.cloud.enumerated()), id: \.offset) { _, point in
                    PointMark(x: .value("unter 80", point.below), y: .value("über 160", point.above)).foregroundStyle(.gray.opacity(0.35)).symbolSize(20)
                }
                ForEach(trade.line) { option in
                    LineMark(x: .value("unter 80", option.below), y: .value("über 160", option.above)).foregroundStyle(.blue)
                    PointMark(x: .value("unter 80", option.below), y: .value("über 160", option.above)).foregroundStyle(.blue)
                }
                PointMark(x: .value("unter 80", trade.current.below), y: .value("über 160", trade.current.above))
                    .symbol(.circle).symbolSize(160).foregroundStyle(.primary)
            }
            .chartXAxisLabel("unter 80 →")
            .chartYAxisLabel("über 160 ↑")
            .frame(height: 200)
            VStack(alignment: .leading, spacing: 4) {
                Text("Aktuell").font(.headline)
                RangeBar(range: trade.current.range)
            }
            ForEach(alternatives) { option in
                VStack(alignment: .leading, spacing: 6) {
                    Text(option.changes.map { "\(Self.names[$0] ?? $0) \(label($0, optionValue(option, $0)))" }.joined(separator: " · ")).font(.headline)
                    Text(delta(option)).font(.caption).foregroundStyle(.secondary)
                    RangeBar(range: option.range)
                    if let change = option.apply {
                        Button("Übernehmen") { apply(change, "Automatik-Einstellung übernommen") }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
        } header: { Text("Aktuell und Alternativen · \(mealsText(trade.mealCount))") } footer: {
            Text("Jeder Punkt ist eine Kombination der vier Regler, alle auf denselben Mahlzeiten. Auf der Linie liegen die, die keine andere bei „unter 80“ und „über 160“ zugleich schlägt. \(onLine ? "Deine Einstellung liegt auf der Linie." : "Deine Einstellung (Ring) liegt nicht auf der Linie.") Unterschiede von 1–2 Mahlzeiten können Zufall sein.")
        }
    }

    private func delta(_ option: Derivation.Option) -> String {
        func sign(_ value: Int) -> String { value > 0 ? "+\(value)" : value < 0 ? "−\(-value)" : "±0" }
        var parts = ["\(sign(option.deltaBelow ?? 0)) zu tief", "\(sign(option.deltaAbove ?? 0)) zu hoch"]
        if let median = option.deltaMedianGlucose { parts.append("Median \(model.units.change(median.value))") }
        return parts.joined(separator: " · ")
    }

    private func tuning(_ d: Derivation) -> some View {
        ForEach(d.tuning) { row in
            Section {
                ForEach(row.options) { option in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(label(row.key, option.value.value)).bold(option.best)
                            if option.active { Text("aktiv").font(.caption).foregroundStyle(.secondary) }
                            if option.best { Image(systemName: "star.fill").font(.caption).foregroundStyle(.green) }
                            Spacer()
                            if !option.active, let change = option.apply {
                                Button("Übernehmen") { apply(change, "Automatik-Einstellung übernommen") }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                        RangeBar(range: option.range)
                    }
                }
            } header: {
                Text("\(Self.names[row.key] ?? row.key): \(verdict(row)) · \(mealsText(row.mealCount))")
            } footer: { Text(Self.hints[row.key] ?? "") }
        }
    }

    private func verdict(_ row: Derivation.Tuning) -> String {
        switch row.verdict {
        case "better": "besser: \(row.options.first(where: \.best).map { label(row.key, $0.value.value) } ?? "")"
        case "shift": "verschiebt tief ↔ hoch"
        default: "kein Unterschied"
        }
    }

    private func stress(_ ratio: DayTypeRatios) -> some View {
        let units = model.units
        func pct(_ value: Num?) -> String {
            guard let value else { return "—" }
            let percent = Int((value.value * 100).rounded())
            return (percent >= 0 ? "+" : "−") + "\(abs(percent)) %"
        }
        return Section {
            ForEach(mealOrder, id: \.self) { kind in
                if let row = ratio.meals[kind.rawValue] {
                    LabeledContent {
                        Text(pct(row.surcharge)).bold()
                    } label: {
                        Text(kind.name)
                        Text("Frei \(row.freeMedian.map { units.factor($0.value) } ?? "—") (\(row.freeCount)) · Arbeit \(row.workMedian.map { units.factor($0.value) } ?? "—") (\(row.workCount))")
                        if !row.singles.isEmpty {
                            Text("Je freiem Tag \(pct(row.singleMedian)) (\(row.singles.count), \(pct(row.singleMin)) bis \(pct(row.singleMax)))")
                        }
                    }
                }
            }
        } header: { Text("Stressaufschlag · \(units.factorUnit)") } footer: {
            Text("Frei ist die Basis: Arbeit = Frei × (1 + Stressaufschlag). „Je freiem Tag“ vergleicht jeden freien Tag mit den \(ratio.neighbours) Arbeitstagen davor und danach (höchstens \(ratio.referenceDays) Tage entfernt). Nur zur Info, der Vorschlag bleibt unverändert.")
        }
    }
}
