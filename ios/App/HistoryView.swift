import DiaryKit
import SwiftUI

/// "Verlauf": a week to pick the day from, then its meals to check.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var day = ""
    @State private var payload: DayPayload?
    @State private var week: WeekView?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                Section { weekStrip }
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let payload, payload.day == day { content(payload) } else if error == nil { ProgressView().frame(maxWidth: .infinity) }
            }
            .navigationTitle(day.isEmpty ? "Verlauf" : Day.title(day))
            .inlineTitle()
            .toolbar {
                if day != model.todayDay { ToolbarItem { Button("Heute") { day = model.todayDay } } }
            }
            .refreshable { await load() }
            .onAppear {
                if let wanted = model.historyDay { day = wanted } else if day.isEmpty { day = model.pendingDays.first ?? model.todayDay }
                model.historyDay = nil
            }
            .onChange(of: model.historyDay) { _, wanted in
                if let wanted { day = wanted; model.historyDay = nil }
            }
            .task(id: "\(day)#\(model.revision)") { await load() }
        }
    }

    private var weekStrip: some View {
        VStack {
            HStack {
                Button("Woche zurück", systemImage: "chevron.left") { day = Day.shift(day, by: -7) }
                Spacer()
                if let week { Text("KW \(week.week)").font(.footnote).foregroundStyle(.secondary) }
                Spacer()
                Button("Woche vor", systemImage: "chevron.right") { day = min(Day.shift(day, by: 7), model.todayDay) }
                    .disabled(week?.days.contains { $0.day == model.todayDay } != false)
            }
            HStack {
                ForEach(week?.days ?? []) { item in
                    Button { day = item.day } label: {
                        VStack(spacing: 4) {
                            Text(Day.short(item.day)).font(.caption2)
                            Text(String(Int(item.day.suffix(2)) ?? 0)).font(.headline)
                            Circle().fill(dot(item)).frame(width: 6, height: 6)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(item.day == day ? Color.accentColor.opacity(0.2) : .clear, in: .rect(cornerRadius: 10))
                    }
                    .disabled(item.future)
                    .accessibilityLabel("\(Day.title(item.day))\(item.done == true ? ", geprüft" : (item.tasks ?? 0) > 0 ? ", Aufgabe offen" : "")")
                }
            }
        }
        .labelStyle(.iconOnly).buttonStyle(.plain)
    }

    private func dot(_ item: WeekDay) -> Color {
        if item.future || (item.meals ?? 0) == 0 { return .clear }
        return item.done == true ? .green : (item.tasks ?? 0) > 0 ? .orange : .gray
    }

    @ViewBuilder private func content(_ data: DayPayload) -> some View {
        let total = data.review.total ?? data.meals.count
        Section {
            LabeledContent("Geprüft", value: "\(total - (data.review.unchecked ?? 0)) von \(total)")
            if data.dayType != nil {
                Picker("Tagesart", selection: Binding(get: { data.dayType ?? "" }, set: { type in
                    post("/api/analysis/day-type", ["day": .string(data.day), "day_type": .string(type)])
                })) {
                    Text("Arbeit").tag("work")
                    Text("Frei").tag("free")
                }
            }
            if data.review.done != true, (data.review.unchecked ?? 0) > 0, data.review.checkable == true {
                Button("Tag als geprüft markieren", systemImage: "checkmark") {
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
        if data.timeline.isEmpty { Text("Für diesen Tag liegen noch keine Einträge vor.").foregroundStyle(.secondary) }
    }

    private func mealSection(_ meal: DayMeal, _ data: DayPayload) -> some View {
        let checked = meal.review.checked == true
        let window = meal.window
        return Section {
            LabeledContent {
                if let factor = meal.calculation.factorUnitsPerKe {
                    Text("\(model.units.factor(factor.value)) \(model.units.factorUnit)").font(.headline)
                } else { Text(meal.review.checkable == true ? "—" : "läuft") }
            } label: {
                Text("\(Day.clock(window.start))–\(Day.clock(window.end))" + (window.manual ? " · manuell" : ""))
                if let dish = meal.dish { Text(dish.name) }
                if meal.vacation { Text("Urlaub") }
            }
            if let reason = meal.calculation.reason { Text(reason).font(.footnote).foregroundStyle(.orange) }
            GlucoseChart(
                day: data, range: window.start.addingTimeInterval(-1800)...window.end.addingTimeInterval(1800), window: window
            ).frame(height: 150)
            ForEach(data.timeline.filter { $0.mealId == meal.id && $0.kind != "exercise" }) { EntryRow(item: $0, day: data) }
            HStack {
                if meal.review.checkable == true && !meal.excluded {
                    Button(checked ? "Geprüft" : "Passt", systemImage: checked ? "checkmark.circle.fill" : "checkmark") {
                        answer("/api/analysis/window-check", meal, data, ["checked": .bool(!checked)])
                    }
                }
                Spacer()
                if meal.excluded || (meal.review.excludable && !checked) {
                    Button(meal.excluded ? "Ausgeklammert" : "Ausklammern") {
                        answer("/api/analysis/exclusion", meal, data, ["excluded": .bool(!meal.excluded)])
                    }
                }
            }
            .buttonStyle(.bordered).disabled(busy)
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
                await model.changed()
            } catch { self.error = model.message(error) }
            busy = false
        }
    }

    private func load() async {
        guard !day.isEmpty else { return }
        let wanted = day
        do {
            async let week: WeekView = model.call { try await $0.get("/api/days/week", ["date": wanted]) }
            async let payload: DayPayload = model.call { try await $0.get("/api/day", ["date": wanted]) }
            let loaded = try await (week, payload)
            try Task.checkCancellation()
            (self.week, self.payload) = loaded
            error = nil
        } catch is CancellationError {
        } catch { self.error = model.message(error) }
    }
}
