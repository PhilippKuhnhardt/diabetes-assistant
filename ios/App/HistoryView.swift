import DiaryKit
import SwiftUI

/// "Verlauf": a week to pick the day from, then its meals to check.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var day = ""
    @State private var payload: DayPayload?
    @State private var monday: String?
    @State private var choosing = false
    @State private var error: String?
    @State private var busy = false
    @State private var editingWindow: DayMeal?

    private let variant = ProcessInfo.processInfo.environment["STRIP"] ?? "0"

    var body: some View {
        NavigationStack {
            // Above the list, not a bar over it: iOS 26 blurs the list's edge over a bar that scrolls itself.
            VStack(spacing: 0) {
                if ["1", "4"].contains(variant) { Color.clear.frame(height: 1) }
                if variant != "3", !model.openDays.isEmpty { openDays }
                if variant == "2" { weekStrip.id(model.openDays.isEmpty) } else { weekStrip }
                if variant == "3", !model.openDays.isEmpty { openDays }
                List {
                    if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    if let payload, payload.day == day { content(payload) } else if error == nil { ProgressView().frame(maxWidth: .infinity) }
                }
                .modifier(Pull(on: ["4", "5"].contains(variant)) { await load() })
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(day.isEmpty ? "Verlauf" : Day.title(day))
            .inlineTitle()
            .toolbar {
                if day != model.todayDay { ToolbarItem(placement: .topBarLeading) { Button("Heute") { day = model.todayDay } } }
                ToolbarItem { Button("Datum wählen", systemImage: "calendar") { choosing = true } }
            }
            .modifier(Pull(on: !["4", "5"].contains(variant)) { await load() })
            .task { await repro() }
            .sheet(isPresented: $choosing) { dayPicker }
            .sheet(item: $editingWindow) { meal in
                if let payload, let limits = payload.windowLimits {
                    WindowEditorView(meal: meal, day: payload, limits: limits) {
                        await load()
                        Task { await model.changed() }
                    }
                }
            }
            .sensoryFeedback(.selection, trigger: day)
            .onChange(of: day) { monday = Day.monday(day) }
            // Another week keeps the weekday, like Apple's calendar.
            .onChange(of: monday) { old, new in
                guard old != nil, let new, Day.monday(day) != new else { return }
                day = min(Day.shift(new, by: Day.weekday(day)), model.todayDay)
            }
            .onAppear {
                if let wanted = model.historyDay { day = wanted } else if day.isEmpty { day = model.openDays.first?.day ?? model.todayDay }
                model.historyDay = nil
            }
            .onChange(of: model.historyDay) { _, wanted in
                if let wanted { day = wanted; model.historyDay = nil }
            }
            .task(id: "\(day)#\(model.revision)") { await load() }
        }
    }

    /// Every past day with something left to check, one tap away.
    private var openDays: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Text("Offen").font(.subheadline).foregroundStyle(.secondary)
                ForEach(model.openDays) { row in
                    Button { day = row.day } label: {
                        HStack(spacing: 6) {
                            Text("\(Day.short(row.day)) \(Int(row.day.suffix(2)) ?? 0).\(Int(row.day.dropFirst(5).prefix(2)) ?? 0).")
                            CountBadge(count: row.unchecked, filled: row.tasks > 0)
                        }
                    }
                    .chip(on: row.day == day)
                    .accessibilityLabel("\(Day.title(row.day)), \(row.unchecked) zu prüfen")
                    .accessibilityAddTraits(row.day == day ? .isSelected : [])
                }
            }.padding(.horizontal).padding(.vertical, 4)
        }
        .scrollIndicators(.hidden).scrollEdgeEffectHidden(true, for: .all)
    }

    private var mondays: [String] {
        let last = Day.monday(model.todayDay)
        return (0..<156).reversed().map { Day.shift(last, by: -7 * $0) }
    }

    /// Swiped week by week.
    private var weekStrip: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(mondays, id: \.self) { WeekPage(monday: $0, day: $day).containerRelativeFrame(.horizontal) }
            }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging).scrollPosition(id: $monday).scrollIndicators(.hidden)
        .defaultScrollAnchor(.trailing)
        // Its own edge blur would cover the days below the navigation bar.
        .scrollEdgeEffectHidden(true, for: .all)
        .frame(height: 84)
    }

    private var dayPicker: some View {
        DatePicker(
            "Tag", selection: Binding(get: { Day.date(day) }, set: { day = Day.text($0, zone: .gmt); choosing = false }),
            in: Day.date(mondays[0])...Day.date(model.todayDay), displayedComponents: .date
        )
        .datePickerStyle(.graphical).environment(\.timeZone, .gmt).padding()
        .presentationDetents([.medium])
    }

    @ViewBuilder private func content(_ data: DayPayload) -> some View {
        let total = data.review.total ?? data.meals.count
        Section {
            if total > 0 { LabeledContent("Geprüft", value: "\(total - (data.review.unchecked ?? 0)) von \(total)") }
            if data.dayType != nil {
                Picker("Tagesart", selection: Binding(get: { data.dayType ?? "" }, set: { type in
                    post("/api/analysis/day-type", ["day": .string(data.day), "day_type": .string(type)])
                })) {
                    Text("Arbeit").tag("work")
                    Text("Frei").tag("free")
                }.pickerStyle(.segmented)
            }
            if data.review.done != true, (data.review.unchecked ?? 0) > 0, data.review.checkable == true {
                Button("Alle passen", systemImage: "checkmark") {
                    post("/api/review/day", ["day": .string(data.day), "checked": true])
                }
            }
        }
        .disabled(busy)
        ForEach(data.meals.sorted { $0.at < $1.at }) { meal in mealSection(meal, data) }
        let grouped = Set(data.meals.map(\.id))
        let loose = data.timeline.filter { $0.kind == "exercise" || !($0.mealId.map(grouped.contains) ?? false) }
        if !loose.isEmpty {
            Section("Weitere Einträge") { ForEach(loose) { EntryRow(item: $0, day: data) } }
        }
        if data.timeline.isEmpty { Text("Keine Einträge").foregroundStyle(.secondary) }
    }

    private func mealSection(_ meal: DayMeal, _ data: DayPayload) -> some View {
        let checked = meal.review.checked == true
        let window = meal.window
        return Section {
            Button { if data.windowLimits != nil { editingWindow = meal } } label: {
            LabeledContent {
                if let factor = meal.calculation.factorUnitsPerKe {
                    Text("\(model.units.factor(factor.value)) \(model.units.factorUnit)").font(.headline)
                } else { Text(meal.review.checkable == true ? "—" : "läuft") }
            } label: {
                HStack(spacing: 6) {
                    Text("\(Day.clock(window.start))–\(Day.clock(window.end))" + (window.manual ? " · manuell" : ""))
                    Image(systemName: "slider.horizontal.below.rectangle").font(.footnote).foregroundStyle(Color.accentColor)
                }
                if let dish = meal.dish { Text(dish.name) }
                if meal.vacation { Text("Urlaub") }
            }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityHint("Zeitraum anpassen")
            if let reason = meal.calculation.reason { Text(reason).font(.footnote).foregroundStyle(.orange) }
            let range = window.start.addingTimeInterval(-1800)...window.end.addingTimeInterval(1800)
            if data.entries.contains(where: { range.contains($0.at) }) {
                GlucoseChart(day: data, range: range, window: window, height: 150)
            } else if meal.calculation.reason == nil { Text("Keine CGM-Werte").font(.footnote).foregroundStyle(.secondary) }
            ForEach(data.timeline.filter { $0.mealId == meal.id && $0.kind != "exercise" }) { EntryRow(item: $0, day: data) }
            let checkable = meal.review.checkable == true && !meal.excluded
            let excludable = meal.excluded || (meal.review.excludable && !checked)
            if checkable || excludable {
                HStack(spacing: 12) {
                    if checkable {
                        Button { answer("/api/analysis/window-check", meal, data, ["checked": .bool(!checked)]) } label: {
                            Label(checked ? "Geprüft" : "Passt", systemImage: checked ? "checkmark.circle.fill" : "checkmark")
                                .labelIconToTitleSpacing(8).foregroundStyle(.green).frame(maxWidth: .infinity)
                        }.tint(.green)
                    }
                    if excludable {
                        Button { answer("/api/analysis/exclusion", meal, data, ["excluded": .bool(!meal.excluded)]) } label: {
                            Text(meal.excluded ? "Ausgeklammert" : "Ausklammern").frame(maxWidth: .infinity)
                        }.tint(.secondary)
                    }
                }
                .buttonStyle(.bordered).controlSize(.large).disabled(busy).sensoryFeedback(.success, trigger: checked) { _, new in new }
            }
        } header: { Text("\(meal.meal.name) \(Day.clock(meal.at))") }
    }

    private func answer(_ path: String, _ meal: DayMeal, _ data: DayPayload, _ extra: [String: JSONValue]) {
        post(path, extra.merging(["meal_id": .string(meal.id), "day": .string(data.day)]) { $1 })
    }

    private func post(_ path: String, _ body: [String: JSONValue]) {
        busy = true
        Task {
            do {
                try await model.call { try await $0.send(path, .object(body)) }
                await load()
                Task { await model.changed() }
            } catch { self.error = model.message(error) }
            busy = false
        }
    }

    /// What is known shows at once, the server's answer replaces it.
    private func load() async {
        guard !day.isEmpty else { return }
        let wanted = day
        if payload?.day != wanted, let known = model.days[wanted] { payload = known }
        do {
            let loaded = try await model.load(day: wanted)
            guard wanted == day else { return }
            payload = loaded
            error = nil
        } catch is CancellationError {
        } catch { self.error = model.message(error) }
    }
}

/// One week of the strip; the marks come with the server's answer.
struct WeekPage: View {
    @Environment(AppModel.self) private var model
    let monday: String
    @Binding var day: String
    @State private var week: WeekView?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { offset in
                let date = Day.shift(monday, by: offset)
                let item = week?.days.first { $0.day == date }
                Button { day = date } label: {
                    VStack(spacing: 4) {
                        Text(Day.short(date)).font(.caption2).foregroundStyle(.secondary)
                        Text(String(Int(date.suffix(2)) ?? 0)).font(.headline)
                            .foregroundStyle(date == model.todayDay ? Color.accentColor : .primary)
                        ZStack { if let item { mark(item) } }.frame(height: 18)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(date == day ? Color.accentColor.opacity(0.2) : .clear, in: .rect(cornerRadius: 12))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(date > model.todayDay).opacity(date > model.todayDay ? 0.3 : 1)
                .accessibilityLabel("\(Day.title(date))\(item?.done == true ? ", geprüft" : (item?.unchecked ?? 0) > 0 ? ", \(item?.unchecked ?? 0) zu prüfen" : "")")
                .accessibilityAddTraits(date == day ? .isSelected : [])
            }
        }
        .padding(.horizontal)
        .task(id: model.revision) {
            // Without it only the marks are missing; the day below reports what went wrong.
            if let loaded: WeekView = try? await model.call({ try await $0.get("/api/days/week", ["date": monday]) }) { week = loaded }
        }
    }

    /// A check for a finished day, else how many meals wait for a look; today's are still grey.
    @ViewBuilder private func mark(_ item: WeekDay) -> some View {
        if !item.future, (item.meals ?? 0) > 0 {
            if item.done == true {
                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.green)
            } else {
                CountBadge(count: item.unchecked ?? 0, filled: (item.tasks ?? 0) > 0, color: item.day == model.todayDay ? .secondary : .orange)
            }
        }
    }
}

/// How many meals wait for a look; filled when one of them has no factor.
struct CountBadge: View {
    let count: Int
    let filled: Bool
    var color = Color.orange

    var body: some View {
        Text("\(count)").font(.caption2.bold()).monospacedDigit()
            .foregroundStyle(filled ? AnyShapeStyle(.black) : AnyShapeStyle(color))
            .frame(minWidth: 18, minHeight: 18)
            .background(filled ? color : .clear, in: .capsule)
            .overlay(Capsule().strokeBorder(color, lineWidth: 1.5))
    }
}

extension HistoryView {
    /// Temporary: checks each open day as "Alle passen" does and logs what the top of the screen shows.
    private func repro() async {
        guard ProcessInfo.processInfo.environment["STRIP"] != nil else { return }
        print("STRIP variant \(variant)")
        for _ in 0..<60 where model.openDays.isEmpty { try? await Task.sleep(for: .seconds(0.5)) }
        try? await Task.sleep(for: .seconds(2))
        look("start, open \(model.openDays.map(\.day))")
        for row in model.openDays {
            day = row.day
            try? await Task.sleep(for: .seconds(3))
            look("\(row.day) before")
            post("/api/review/day", ["day": .string(row.day), "checked": true])
            for wait in [1, 4] {
                try? await Task.sleep(for: .seconds(wait))
                look("\(row.day) after +\(wait) s, open \(model.openDays.count), monday \(monday ?? "nil")")
            }
        }
        print("STRIP done")
        exit(0)
    }

    private func look(_ name: String) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow) else { return }
        let (w, h) = (Int(window.bounds.width), 300)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        var pixels = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            if let cg = image.cgImage { context?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        }
        print("STRIP \(name), presented \(window.rootViewController?.presentedViewController.map { "\(type(of: $0))" } ?? "nothing")")
        print("STRIP   bright per 10 pt: " + (0..<30).map { band in
            String(pixels[(band * 10 * w)..<((band + 1) * 10 * w)].count { $0 > 110 })
        }.joined(separator: " "))
        func walk(_ view: UIView) {
            if let s = view as? UIScrollView {
                let text = s.subviews.map { "\(type(of: $0)) \($0.frame)" }.prefix(3).joined(separator: "; ")
                print("STRIP   \(type(of: s)) \(s.frame) offset \(s.contentOffset) size \(s.contentSize) adjusted \(s.adjustedContentInset) | \(text)")
            }
            view.subviews.forEach(walk)
        }
        walk(window)
    }
}

/// Temporary.
private struct Pull: ViewModifier {
    let on: Bool
    let action: @MainActor () async -> Void
    func body(content: Content) -> some View {
        if on { content.refreshable { await action() } } else { content }
    }
}
