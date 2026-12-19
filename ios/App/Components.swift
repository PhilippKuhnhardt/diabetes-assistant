import Charts
import DiaryKit
import SwiftUI

extension MealKind {
    var name: String {
        switch self {
        case .breakfast: "Frühstück"
        case .lunch: "Mittagessen"
        case .dinner: "Abendessen"
        }
    }
}
extension Certainty {
    var name: String {
        switch self {
        case .unsure: "Unsicher"
        case .known: "Halbwegs"
        case .weighed: "Sicher"
        }
    }
}
extension FatLevel {
    var name: String {
        switch self {
        case .none: "Nichts"
        case .normal: "Normal"
        case .fat: "Fett"
        }
    }
}

// The app is for the iPhone; the package and these views also type-check on a Mac without Xcode.
extension View {
    @ViewBuilder func decimalInput() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
    @ViewBuilder func urlInput() -> some View {
        #if os(iOS)
        keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }
    @ViewBuilder func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
    /// The glucose and "+" stay in sight above the tab bar on every tab.
    @ViewBuilder func glucoseAccessory() -> some View {
        #if os(iOS)
        tabViewBottomAccessory { GlucoseBar() }
        #else
        safeAreaInset(edge: .bottom) { GlucoseBar() }
        #endif
    }
}

/// The current glucose, its trend and age. A stale value is grey and says so.
struct GlucoseBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 6) {
                if let glucose = model.glucose, let value = glucose.glucoseMgdl, let at = glucose.glucoseAt {
                    let age = Int(context.date.timeIntervalSince(at) / 60)
                    let fresh = glucose.fresh && !model.offline && age <= 15
                    Text(model.units.glucose(value.value)).font(.title3.bold()).monospacedDigit()
                        .foregroundStyle(fresh ? Color.primary : .secondary)
                    if fresh, let arrow = Self.arrows[glucose.trendDirection ?? ""] { Image(systemName: arrow) }
                    Text(fresh ? "vor \(max(0, age)) min" : "veraltet, \(Day.clock(at))")
                        .font(.caption).foregroundStyle(fresh ? Color.secondary : .orange)
                } else {
                    Text("Kein aktueller Messwert").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private static let arrows = [
        "up_fast": "arrow.up", "up": "arrow.up.right", "flat": "arrow.right", "down": "arrow.down.right",
        "down_fast": "arrow.down",
    ]
}

struct GlucoseBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            GlucoseBadge()
            Spacer()
            Menu {
                Button("KH und Insulin", systemImage: "fork.knife") { model.entryKind = .meal }
                Button("Sport", systemImage: "figure.run") { model.entryKind = .exercise }
                Button("Basal", systemImage: "syringe") { model.entryKind = .basal }
            } label: {
                Label("Eintragen", systemImage: "plus.circle.fill").font(.headline)
            }
        }
        .padding(.horizontal)
    }
}

struct GlucoseChart: View {
    @Environment(AppModel.self) private var model
    let day: DayPayload
    let range: ClosedRange<Date>
    var window: MealWindow?

    var body: some View {
        let units = model.units
        let points = day.entries.filter { range.contains($0.at) }
        let items = day.timeline.filter { range.contains($0.at) }
        let top = units.glucoseValue(max(250, (points.map(\.sgv.value).max() ?? 0) + 20))
        if points.isEmpty {
            Text("Keine CGM-Werte in diesem Zeitraum.").font(.footnote).foregroundStyle(.secondary)
        } else {
            Chart {
                if let window {
                    RectangleMark(
                        xStart: .value("Beginn", max(window.start, range.lowerBound)),
                        xEnd: .value("Ende", min(window.end, range.upperBound))
                    ).foregroundStyle(.blue.opacity(0.1))
                }
                ForEach(day.targetBands.filter { $0.to > range.lowerBound && $0.from < range.upperBound }, id: \.self) {
                    RectangleMark(
                        xStart: .value("Von", max($0.from, range.lowerBound)), xEnd: .value("Bis", min($0.to, range.upperBound)),
                        yStart: .value("Ziel", units.glucoseValue($0.lowMgdl.value)),
                        yEnd: .value("Ziel", units.glucoseValue($0.highMgdl.value))
                    ).foregroundStyle(.green.opacity(0.15))
                }
                if let settings = model.settings?.settings {
                    RuleMark(y: .value("Grenze", units.glucoseValue(settings.lowLimitMgdl.value)))
                        .foregroundStyle(.red.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
                }
                ForEach(points, id: \.at) {
                    PointMark(x: .value("Zeit", $0.at), y: .value("BZ", units.glucoseValue($0.sgv.value)))
                        .symbolSize(12)
                        .foregroundStyle($0.tone == "low" ? .red : $0.tone == "in-range" ? .green : .orange)
                }
                ForEach(items.filter { ($0.insulin?.value ?? 0) > 0 || ($0.carbs?.value ?? 0) > 0 }) { item in
                    RuleMark(x: .value("Eintrag", item.at)).foregroundStyle(.secondary.opacity(0.4))
                        .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            VStack(spacing: 0) {
                                if let insulin = item.insulin?.value, insulin > 0 {
                                    Text("\(units.number(insulin)) IE").foregroundStyle(.blue)
                                }
                                if let carbs = item.carbs?.value, carbs > 0 {
                                    Text("\(units.number(carbs, digits: 0)) g").foregroundStyle(.brown)
                                }
                            }.font(.caption2)
                        }
                }
            }
            .chartXScale(domain: range)
            .chartYScale(domain: units.glucoseValue(40)...top)
            .accessibilityLabel("Glukoseverlauf")
        }
    }
}

struct EntryRow: View {
    @Environment(AppModel.self) private var model
    let item: TimelineItem
    let day: DayPayload

    var body: some View {
        Button { model.editing = EditTarget(item: item, day: day) } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(Day.clock(item.at)).monospacedDigit().foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text(item.title(in: day, model: model))
                    if let detail = [item.dish?.name, item.description, item.notes].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                        Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                Text(item.amounts(model.units)).monospacedDigit()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(item.kind == "other")
    }
}

extension TimelineItem {
    @MainActor func title(in day: DayPayload, model: AppModel) -> String {
        switch kind {
        case "meal": day.meals.first { $0.sourceId == id }?.meal.name ?? "Mahlzeit"
        case "snack": "Snack"
        case "carbs": "Kohlenhydrate"
        case "correction": "Korrektur"
        case "exercise": model.sportName(sportKind)
        case "basal": "Basal"
        case "finger": "BZ blutig"
        default: "Weiterer Eintrag"
        }
    }

    func amounts(_ units: Units) -> String {
        switch kind {
        case "basal": return "\(units.number(basalUnits?.value ?? 0)) IE"
        case "exercise": return "\(units.number(durationMinutes?.value ?? 0, digits: 0)) min"
        case "finger": return glucoseMgdl.map { "\(units.glucose($0.value)) \(units.glucoseUnit)" } ?? ""
        default:
            let carbs = carbs?.value ?? 0, insulin = insulin?.value ?? 0
            return [
                carbs > 0 ? "\(units.number(carbs, digits: 0)) g" : "",
                insulin > 0 ? "\(units.number(insulin, digits: 2)) IE" : "",
            ].filter { !$0.isEmpty }.joined(separator: " + ")
        }
    }
}
