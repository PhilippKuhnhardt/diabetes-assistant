import Charts
import DiaryKit
import SwiftUI

/// The counted window of one meal: both ends are dragged on the curve or moved by minutes. The server says what
/// the window counts, with the same rule as the factor.
struct WindowEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let meal: DayMeal
    let day: DayPayload
    let onSaved: () async -> Void
    private let opened: WindowDraft
    @State private var draft: WindowDraft
    @State private var active = WindowDraft.Handle.end
    /// Kept while a finger moves a handle, so the curve does not slide under it.
    @State private var view: ClosedRange<Date>
    @State private var dragging = false
    @State private var counted: WindowPreview?
    @State private var saving = false
    @State private var error: String?

    init(meal: DayMeal, day: DayPayload, limits: WindowLimits, onSaved: @escaping () async -> Void) {
        let draft = WindowDraft(meal: meal, limits: limits)
        (self.meal, self.day, self.onSaved, opened) = (meal, day, onSaved, draft)
        _draft = State(initialValue: draft)
        _view = State(initialValue: draft.view)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).card() }
                    VStack(spacing: 14) {
                        Picker("Griff", selection: $active) {
                            Text("Beginn \(Day.clock(draft.start))").tag(WindowDraft.Handle.start)
                            Text("Ende \(Day.clock(draft.end))").tag(WindowDraft.Handle.end)
                        }.pickerStyle(.segmented)
                        chart
                        HStack {
                            ForEach([-5, -1, 1, 5], id: \.self) { minutes in
                                Button("\(minutes > 0 ? "+" : "−")\(abs(minutes))") {
                                    draft.move(active, to: draft.at(active).addingTimeInterval(Double(minutes) * 60))
                                    view = draft.view
                                }
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel("\(abs(minutes)) Minuten \(minutes > 0 ? "später" : "früher")")
                            }
                        }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                        if let snap = draft.snapped { Text("Eingerastet: \(snap.label)").font(.footnote).foregroundStyle(.secondary) }
                    }.card()
                    facts.card()
                    if !draft.isAutomatic {
                        Button("Zurück zum Standard", systemImage: "arrow.uturn.backward") {
                            draft.reset()
                            view = draft.view
                        }.buttonStyle(.bordered)
                    }
                }.padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Zeitraum \(meal.meal.name)")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Speichern", action: save).disabled(saving || draft == opened || !savable)
                }
            }
            .interactiveDismissDisabled(draft != opened || saving)
            .sensoryFeedback(.selection, trigger: draft.snapped) { _, new in new != nil }
            .task(id: [draft.start, draft.end]) { await count() }
        }
    }

    /// Back to the automatic window always works; an own one needs both readings and the server's yes.
    private var savable: Bool { draft.isAutomatic || (counted?.missingGlucose == false && counted?.problem == nil) }

    private var chart: some View {
        let units = model.units
        let points = day.entries.filter { view.contains($0.at) }
        let top = units.glucoseValue(max(250, (points.map(\.sgv.value).max() ?? 0) + 20))
        return Chart {
            RectangleMark(xStart: .value("Beginn", draft.start), xEnd: .value("Ende", draft.end)).foregroundStyle(.blue.opacity(0.1))
            ForEach(points, id: \.at) {
                PointMark(x: .value("Zeit", $0.at), y: .value("BZ", units.glucoseValue($0.sgv.value))).symbolSize(12)
                    .foregroundStyle($0.tone == "low" ? .red : $0.tone == "in-range" ? .green : .orange)
            }
            ForEach(events, id: \.at) { event in
                RuleMark(x: .value("Eintrag", event.at)).foregroundStyle(.secondary.opacity(0.4)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3]))
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        Text(event.label).font(.caption2).foregroundStyle(.secondary)
                    }
            }
            ForEach(WindowDraft.Handle.allCases, id: \.self) { handle in
                RuleMark(x: .value("Griff", draft.at(handle))).foregroundStyle(handle == active ? Color.accentColor : .secondary)
                    .lineStyle(StrokeStyle(lineWidth: handle == active ? 3 : 2))
                PointMark(x: .value("Griff", draft.at(handle)), y: .value("BZ", units.glucoseValue(55)))
                    .symbolSize(handle == active ? 320 : 180).foregroundStyle(handle == active ? Color.accentColor : .secondary)
            }
        }
        .chartXScale(domain: view)
        .chartYScale(domain: units.glucoseValue(40)...top)
        .chartOverlay { proxy in
            GeometryReader { space in
                Rectangle().fill(.clear).contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { drag($0, proxy, space) }.onEnded { _ in
                        dragging = false
                        view = draft.view
                    })
            }
        }
        .frame(height: 260)
        .accessibilityLabel("Glukoseverlauf mit Beginn und Ende des Zeitraums")
    }

    private func drag(_ value: DragGesture.Value, _ proxy: ChartProxy, _ space: GeometryProxy) {
        guard let frame = proxy.plotFrame, space[frame].width > 0 else { return }
        let left = space[frame].minX
        let second = view.upperBound.timeIntervalSince(view.lowerBound) / space[frame].width
        func date(_ x: CGFloat) -> Date { view.lowerBound.addingTimeInterval((x - left) * second) }
        if !dragging {
            dragging = true
            // The nearest end is taken; a touch far from both moves the chosen one.
            func distance(_ handle: WindowDraft.Handle) -> TimeInterval { abs(draft.at(handle).timeIntervalSince(date(value.startLocation.x))) }
            let nearest: WindowDraft.Handle = distance(.start) <= distance(.end) ? .start : .end
            if distance(nearest) <= 32 * second { active = nearest }
        }
        let place = min(view.upperBound, max(view.lowerBound, date(value.location.x)))
        draft.move(active, to: place, targets: targets, tolerance: 12 * second)
    }

    private var events: [WindowDraft.Snap] {
        let units = model.units
        return day.timeline.filter { view.contains($0.at) && ["meal", "snack", "carbs", "correction", "exercise"].contains($0.kind) }
            .map { .init(at: $0.at, label: $0.kind == "exercise" ? model.sportName($0.sportKind) : $0.amounts(units)) }
    }
    private var targets: [WindowDraft.Snap] {
        [.init(at: draft.automatic.lowerBound, label: "Standardbeginn"), .init(at: draft.automatic.upperBound, label: "Standardende")] + events
            + day.timeline.filter { $0.kind == "exercise" }.map {
                .init(at: $0.at.addingTimeInterval(($0.durationMinutes?.value ?? 0) * 60), label: "\(model.sportName($0.sportKind)) Ende")
            }
    }

    private var facts: some View {
        let units = model.units
        let minutes = Int(draft.end.timeIntervalSince(draft.start) / 60)
        func glucose(_ reading: WindowPreview.Reading?) -> String { reading?.value.map { units.glucose($0.value) } ?? "–" }
        return VStack(spacing: 10) {
            LabeledContent("Dauer", value: "\(minutes / 60):\(String(format: "%02d", minutes % 60)) h")
            LabeledContent("BZ", value: "\(glucose(counted?.start)) → \(glucose(counted?.end)) \(units.glucoseUnit)")
            LabeledContent("KH im Fenster", value: counted.map { "\(units.number($0.carbsG.value, digits: 0)) g" } ?? "–")
            LabeledContent("Schnelles Insulin", value: counted.map { "\(units.number($0.rapidUnits.value)) IE" } ?? "–")
            if let problem = counted?.problem ?? (counted?.missingGlucose == true ? "An Beginn und Ende wird ein CGM-Wert benötigt." : nil) {
                Text(problem).font(.footnote).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.monospacedDigit()
    }

    private var request: [String: JSONValue] {
        ["meal_id": .string(meal.id), "day": .string(day.day), "start": .string(Instant.text(draft.start)), "end": .string(Instant.text(draft.end))]
    }

    private func count() async {
        // Numbers of another window must not be saved on.
        counted = nil
        do {
            try await Task.sleep(for: .milliseconds(150))
            let body = JSONValue.object(request)
            counted = try await model.call { try await $0.post("/api/analysis/window/preview", body) }
            error = nil
        } catch is CancellationError {
        } catch { if !Task.isCancelled { self.error = model.message(error) } }
    }

    private func save() {
        saving = true
        let body: JSONValue = draft.isAutomatic
            ? ["meal_id": .string(meal.id), "day": .string(day.day), "reset": true] : .object(request)
        Task {
            do {
                try await model.call { try await $0.send("/api/analysis/window", body) }
                await onSaved()
                dismiss()
            } catch { self.error = model.message(error) }
            saving = false
        }
    }
}
