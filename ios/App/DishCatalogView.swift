import DiaryKit
import SwiftUI

/// "Gerichte": every dish with how its main meals turned out, and renaming, categories, archiving, merging and
/// deleting (web/ui/analysis.tsx `Dishes`). The numbers come from the server; the app only draws them.
struct DishCatalogView: View {
    @Environment(AppModel.self) private var model
    @State private var catalog: DishCatalog?
    @State private var error: String?

    var body: some View {
        List {
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if let catalog {
                if catalog.dishes.isEmpty {
                    Text("Noch keine Gerichte. Sie entstehen, wenn der Essens-Agent eine Mahlzeit einschätzt oder du im Verlauf an einem Eintrag ein Gericht einträgst.")
                        .foregroundStyle(.secondary)
                }
                let active = catalog.dishes.filter { !$0.archived }
                let archived = catalog.dishes.filter(\.archived)
                Section {
                    ForEach(active) { row($0) }
                } footer: {
                    Text("\(catalog.dishes.count) \(catalog.dishes.count == 1 ? "Gericht" : "Gerichte") · letzte \(catalog.days) Tage")
                }
                if !archived.isEmpty {
                    Section("Archiviert") { ForEach(archived) { row($0) } }
                }
            } else if error == nil {
                HStack { ProgressView(); Text("Gerichte werden geladen …") }
            }
        }
        .navigationTitle("Gerichte")
        .refreshable { await load() }
        .task { await load() }
    }

    private func row(_ dish: CatalogDish) -> some View {
        NavigationLink {
            DishDetailView(dish: dish, catalog: $catalog)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(dish.name).font(.headline)
                    if let category = dish.category, !category.isEmpty {
                        Text(category).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: .capsule)
                    }
                }
                if !dish.hint.isEmpty { Text(dish.hint).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }

    private func load() async {
        do {
            catalog = try await model.call { try await $0.get("/api/dishes", timeout: 60) }
            error = nil
        } catch { self.error = model.message(error) }
    }
}

private struct DishDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let dish: CatalogDish
    @Binding var catalog: DishCatalog?
    @State private var name = ""
    @State private var category = ""
    @State private var confirmDelete = false
    @State private var mergeInto: CatalogDish?
    @State private var busy = false
    @State private var answer: Answer?

    /// The dish as the latest catalogue has it; gone once merged or deleted.
    private var current: CatalogDish { catalog?.dishes.first { $0.id == dish.id } ?? dish }

    var body: some View {
        let units = model.units
        let outcome = current.outcome
        Form {
            if outcome.meals > 0 {
                Section {
                    LabeledContent("Hauptmahlzeiten", value: "\(outcome.meals), davon \(outcome.valid) mit Vergleich")
                    if let delta = outcome.deltaMgdl {
                        LabeledContent("BZ-Änderung im Median", value: "\(units.change(Double(delta))) \(units.glucoseUnit)")
                    }
                    if let end = outcome.endMgdl {
                        LabeledContent("Endwert im Median", value: "\(units.glucose(Double(end))) \(units.glucoseUnit)")
                    }
                } footer: { if !current.hint.isEmpty { Text(current.hint) } }
            }
            Section("Mahlzeiten") {
                if current.history.isEmpty {
                    Text("Noch keine Hauptmahlzeit mit diesem Gericht im Zeitraum.").foregroundStyle(.secondary)
                }
                ForEach(current.history) { meal in
                    Button {
                        model.historyDay = meal.day
                        model.tab = .history
                    } label: { mealRow(meal) }.buttonStyle(.plain)
                }
            }
            Section("Bearbeiten") {
                LabeledContent("Name") {
                    TextField("Name des Gerichts", text: $name).multilineTextAlignment(.trailing)
                        .onSubmit { act(["action": "rename", "name": .string(name)]) }
                }
                LabeledContent("Kategorie") {
                    TextField("keine", text: $category).multilineTextAlignment(.trailing)
                        .onSubmit { act(["action": "category", "category": .string(category)]) }
                }
                let others = (catalog?.dishes ?? []).filter { $0.id != dish.id }
                if !others.isEmpty {
                    Menu("Zusammenlegen mit …") {
                        ForEach(others) { other in Button(other.name) { mergeInto = other } }
                    }
                }
                Button(current.archived ? "Wieder nutzen" : "Archivieren") {
                    act(["action": "archive", "archived": .bool(!current.archived)])
                }
                Button("Löschen", role: .destructive) { confirmDelete = true }
            }
        }
        .disabled(busy)
        .navigationTitle(current.name)
        .answer($answer)
        .onAppear {
            name = current.name
            category = current.category ?? ""
        }
        .confirmationDialog("„\(current.name)“ löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) { act(["action": "delete"], leave: true) }
        } message: { Text("Die Einträge bleiben, sie verlieren nur den Bezug zum Gericht.") }
        .confirmationDialog(
            "„\(current.name)“ mit „\(mergeInto?.name ?? "")“ zusammenlegen?",
            isPresented: Binding(get: { mergeInto != nil }, set: { if !$0 { mergeInto = nil } }), titleVisibility: .visible,
            presenting: mergeInto
        ) { other in
            Button("Zusammenlegen") { act(["action": "merge", "into_id": .int(other.id)], leave: true) }
        }
    }

    private func mealRow(_ meal: CatalogDish.Meal) -> some View {
        let units = model.units
        let date = Day.date(meal.day).formatted(.dateTime.day().month(.twoDigits))
        let carbs = meal.carbsG.map { "\(units.number($0.value, digits: 0)) g" } ?? "—"
        let insulin = meal.rapidUnits.map { "\(units.number($0.value)) IE" } ?? "—"
        let factor = meal.factor.map { "\(units.factor($0.value)) \(units.factorUnit)" } ?? (meal.excluded ? "ausgeklammert" : "kein Faktor")
        let glucose = meal.g0Mgdl.flatMap { start in meal.gEndMgdl.map { "BZ \(units.glucose(start.value)) → \(units.glucose($0.value))" } }
        return LabeledContent {
            VStack(alignment: .trailing) {
                Text(factor)
                if let ratio = meal.ratioText { Text("\(ratio) zu üblich").font(.footnote).foregroundStyle(.secondary) }
            }
        } label: {
            Text("\(date) \(meal.meal?.name ?? "")")
            Text([carbs, insulin, glucose, meal.place].compactMap { $0 }.joined(separator: " · "))
        }.contentShape(.rect)
    }

    private func act(_ body: [String: JSONValue], leave: Bool = false) {
        var body = body
        body["id"] = .int(dish.id)
        busy = true
        Task {
            do {
                catalog = try await model.call { try await $0.post("/api/dishes", .object(body)) }
                if leave { dismiss() } else {
                    name = current.name
                    category = current.category ?? ""
                    answer = Answer(text: "Gespeichert", failed: false)
                }
            } catch {
                answer = Answer(text: model.message(error), failed: true)
                name = current.name
                category = current.category ?? ""
            }
            busy = false
        }
    }
}
