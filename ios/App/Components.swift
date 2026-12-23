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
    /// The number pad has no return key: "Fertig" sits in the navigation bar while it is open.
    @ViewBuilder func keyboardDone() -> some View {
        #if os(iOS)
        modifier(KeyboardDone())
        #else
        self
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

#if os(iOS)
private struct KeyboardDone: ViewModifier {
    @State private var open = false

    func body(content: Content) -> some View {
        content.scrollDismissesKeyboard(.interactively)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in open = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in open = false }
            .toolbar {
                if open {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Fertig") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                    }
                }
            }
    }
}
#endif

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
            MarkButton(screen: model.screenName).padding(.horizontal, 8)
            Button { model.quickAdd = true } label: { Label("Eintragen", systemImage: "plus.circle.fill").font(.headline) }
        }
        .padding(.horizontal)
    }
}

/// "+": one tap decides what to enter.
struct QuickAddView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let pick: (EntryKind, EntryStart) -> Void
    @State private var eating: PreparedDish?
    @State private var taken: PreparedTaken?

    private func height(picks: Bool) -> CGFloat {
        290 + (picks ? 100 : 0) + (model.agentAvailable ? 52 + CGFloat(min(model.prepared.count, 3)) * 64 : 0)
    }

    /// "Vorgekocht": the pots of the last week not eaten up, and "Vorkochen" for a new one.
    @ViewBuilder private var preparedRow: some View {
        HStack {
            Text("Vorgekocht").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button("Vorkochen", systemImage: "frying.pan") {
                model.preparing = true
                dismiss()
            }.chip()
        }
        if model.prepared.isEmpty {
            Text("Beim Kochen den ganzen Topf schätzen, später portionsweise eintragen").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(model.prepared.prefix(3)) { dish in
            Button { eating = dish } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(dish.name).font(.headline).lineLimit(1)
                    Text(left(dish)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16)).contentShape(.rect)
            }.buttonStyle(.plain)
        }
    }

    private func left(_ dish: PreparedDish) -> String {
        let units = model.units
        if let weight = dish.weightG, let left = dish.leftG {
            return "noch \(units.number(left, digits: 0)) von \(units.number(weight, digits: 0)) g · \(units.number(dish.carbsPer100G ?? 0, digits: 1)) g KH je 100 g"
        }
        return "noch \(units.number(dish.leftPortions)) von \(units.number(dish.portions)) Portionen · \(units.number(dish.carbsPerPortionG, digits: 0)) g KH je Portion"
    }

    var body: some View {
        let basalOpen = model.today?.basal.isEmpty == true && (model.settings?.settings.basalDefaultUnits.value ?? 0) > 0
        let picks = model.quickPicks?.picks ?? []
        VStack(alignment: .leading, spacing: 12) {
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                tile("Essen", "camera.fill", .green, detail: "Foto, Sprache, Text") { pick(.meal, .chat) }
                tile("KH & Insulin", "fork.knife", .blue, detail: "auch nur Korrektur") { pick(.meal, .carbs) }
            }
            GridRow {
                tile("Sport", "figure.run", .orange) { pick(.exercise, .carbs) }
                tile("Basal", "syringe.fill", .purple, detail: basalOpen ? "heute noch offen" : nil) { pick(.basal, .carbs) }
            }
        }
        .frame(height: 226)
        if !picks.isEmpty {
            Text((model.quickPicks?.place?.name).map { "Schnellauswahl · \($0)" } ?? "Schnellauswahl").font(.subheadline).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                HStack {
                    ForEach(picks) { dish in
                        Button {
                            pick(.meal, .dish(dish))
                            dismiss()
                        } label: {
                            VStack(alignment: .leading) {
                                Text(dish.name).font(.headline).lineLimit(1)
                                if let grams = dish.carbsG {
                                    Text("\(dish.reason == "recent" ? "zuletzt" : "meist") \(model.units.number(grams, digits: 0)) g")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 14).frame(maxWidth: 200, minHeight: 56, alignment: .leading)
                            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16)).contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                }
            }.scrollIndicators(.hidden).scrollClipDisabled()
        }
        if model.agentAvailable { preparedRow }
        }
        .padding()
        .task { await model.loadQuickPicks() }
        .task { await model.loadPrepared() }
        // "+" closes once the dish's sheet is gone: a dismiss while it is still closing is lost.
        .sheet(item: $eating, onDismiss: {
            guard let taken else { return }
            self.taken = nil
            pick(.meal, .prepared(taken))
            dismiss()
        }) { dish in PreparedEatView(dish: dish) { taken = $0; eating = nil } }
        .presentationDetents([.height(height(picks: !picks.isEmpty))])
        .presentationDragIndicator(.visible)
    }

    private func tile(_ title: String, _ symbol: String, _ color: Color, detail: String? = nil, action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: symbol).font(.title2).foregroundStyle(color)
                Spacer(minLength: 0)
                Text(title).font(.headline)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(color.opacity(0.12), in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }.buttonStyle(.plain)
    }
}

// MARK: Building blocks

/// A confirmation at the top that fades after a few seconds.
private struct Toast: ViewModifier {
    @Binding var notice: Notice?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let shown = notice {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(shown.text).font(.subheadline)
                        if let undo = shown.undo {
                            Button("Rückgängig") {
                                notice = nil
                                Task { await undo() }
                            }.font(.subheadline.bold())
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    .padding(.horizontal)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: shown.id) {
                        AccessibilityNotification.Announcement(shown.text).post()
                        do { try await Task.sleep(for: .seconds(8)) } catch { return }
                        if notice?.id == shown.id { notice = nil }
                    }
                }
            }
            .animation(.snappy, value: notice?.id)
            .sensoryFeedback(.success, trigger: notice?.id) { _, new in new != nil }
    }
}

extension View {
    func toast(_ notice: Binding<Notice?>) -> some View { modifier(Toast(notice: notice)) }
    func card() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
    }
    /// A tappable chip; filled while it is on.
    func chip(on: Bool = false) -> some View {
        buttonStyle(.bordered).buttonBorderShape(.capsule).tint(on ? Color.accentColor : .secondary)
            .foregroundStyle(on ? Color.accentColor : .primary)
    }
    /// A value the app filled in by itself, as quiet text that opens its choices: lighter than a chip.
    func contextItem() -> some View {
        buttonStyle(.borderless).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 4)
            .contentShape(.rect)
    }
}

/// Lays chips out in lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = place(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.map(\.maxX).max() ?? 0, height: rows.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, place(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
    private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if x > 0, x + size.width > width { (x, y, line) = (0, y + line + spacing, 0) }
            defer {
                x += size.width + spacing
                line = max(line, size.height)
            }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

struct GlucoseChart: View {
    @Environment(AppModel.self) private var model
    let day: DayPayload
    let range: ClosedRange<Date>
    var window: MealWindow?
    var height: CGFloat = 220
    @State private var picked: Date?

    var body: some View {
        let units = model.units
        let points = day.entries.filter { range.contains($0.at) }
        let labels = labels
        let top = units.glucoseValue(max(250, (points.map(\.sgv.value).max() ?? 0) + 20))
        if points.isEmpty {
            Text("Keine CGM-Werte in diesem Zeitraum.").font(.footnote).foregroundStyle(.secondary)
        } else {
            Chart {
                // Outside the meal's window is shaded; its start and end are solid lines with a dot on the curve,
                // as on the page (web/ui/charts.tsx).
                if let window {
                    if window.start > range.lowerBound {
                        RectangleMark(xStart: .value("Von", range.lowerBound), xEnd: .value("Beginn", window.start))
                            .foregroundStyle(.gray.opacity(0.18))
                    }
                    if window.end < range.upperBound {
                        RectangleMark(xStart: .value("Ende", window.end), xEnd: .value("Bis", range.upperBound))
                            .foregroundStyle(.gray.opacity(0.18))
                    }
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
                if let window {
                    ForEach([window.start, window.end].filter { range.contains($0) }, id: \.self) { edge in
                        RuleMark(x: .value("Zeitraum", edge)).foregroundStyle(Color.primary.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1.5))
                        if let point = points.min(by: { abs($0.at.timeIntervalSince(edge)) < abs($1.at.timeIntervalSince(edge)) }) {
                            PointMark(x: .value("Zeit", point.at), y: .value("BZ", units.glucoseValue(point.sgv.value)))
                                .symbolSize(70).foregroundStyle(Color.primary)
                        }
                    }
                }
                if let picked, let point = points.min(by: { abs($0.at.timeIntervalSince(picked)) < abs($1.at.timeIntervalSince(picked)) }) {
                    RuleMark(x: .value("Auswahl", point.at)).foregroundStyle(.primary.opacity(0.5))
                        .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            Text("\(Day.clock(point.at))  \(units.glucose(point.sgv.value))").font(.caption.bold()).monospacedDigit()
                                .padding(6).background(.regularMaterial, in: .rect(cornerRadius: 8))
                        }
                }
                // Each entry: a dotted line down the plot and, above it, a syringe and a fork with the amounts. Entries
                // outside the meal's window are grey, so the next meal does not look like part of this one.
                ForEach(labels) { item in
                    let inside = window.map { item.at >= $0.start && item.at <= $0.end } ?? true
                    RuleMark(x: .value("Eintrag", item.at))
                        .foregroundStyle(Color.secondary.opacity(inside ? 0.8 : 0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            if picked == nil {
                                VStack(alignment: .leading, spacing: 1) {
                                    if item.insulin > 0 {
                                        Label("\(units.number(item.insulin)) IE", systemImage: "syringe.fill").foregroundStyle(.blue)
                                    }
                                    if item.carbs > 0 {
                                        Label("\(units.number(item.carbs, digits: 0)) g", systemImage: "fork.knife").foregroundStyle(.orange)
                                    }
                                }
                                .labelStyle(.tight)
                                .font(.caption2.weight(.semibold)).monospacedDigit()
                                .opacity(inside ? 1 : 0.45)
                            }
                        }
                }
            }
            .padding(.top, labels.contains { $0.insulin > 0 && $0.carbs > 0 } ? 34 : labels.isEmpty ? 0 : 18)
            .chartXScale(domain: range)
            .chartXSelection(value: $picked)
            .chartYScale(domain: units.glucoseValue(40)...top)
            .frame(height: height)
            .accessibilityLabel("Glukoseverlauf")
        }
    }

    private struct Mark: Identifiable {
        let at: Date
        var insulin: Double
        var carbs: Double
        var id: Date { at }
    }

    /// Entries too close for two labels share one with their sums; the list below names each.
    private var labels: [Mark] {
        let gap = range.upperBound.timeIntervalSince(range.lowerBound) / 8
        var result: [Mark] = []
        for item in day.timeline.filter({ range.contains($0.at) }).sorted(by: { $0.at < $1.at }) {
            let insulin = item.insulin?.value ?? 0, carbs = item.carbs?.value ?? 0
            guard insulin > 0 || carbs > 0 else { continue }
            if let last = result.last, item.at.timeIntervalSince(last.at) < gap {
                result[result.count - 1].insulin += insulin
                result[result.count - 1].carbs += carbs
            } else { result.append(Mark(at: item.at, insulin: insulin, carbs: carbs)) }
        }
        return result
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
        .disabled(item.kind == "other" || item.pending)
        .swipeActions(allowsFullSwipe: false) {
            if item.kind != "other" && !item.pending {
                Button("Löschen", systemImage: "trash") { model.deleting = EditTarget(item: item, day: day) }.tint(.red)
            }
        }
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

/// An icon tight to its text, for the chart's entry labels.
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

extension LabelStyle where Self == TightLabelStyle {
    static var tight: TightLabelStyle { TightLabelStyle() }
}
