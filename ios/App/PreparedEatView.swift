import DiaryKit
import SwiftUI

/// A dish cooked ahead: how much is on the plate, as portions or grams. The server scales the pot's estimate to
/// that share, and the entry form takes it over; the dose help calculates as always.
struct PreparedEatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let dish: PreparedDish
    let onTaken: (PreparedTaken) -> Void
    @State private var portions = 1.0
    @State private var grams = ""
    @State private var busy = false
    @State private var confirmDone = false
    @State private var error: String?

    private var byWeight: Bool { dish.weightG != nil && !grams.trimmingCharacters(in: .whitespaces).isEmpty }
    private var carbs: Double? {
        byWeight ? Double(grams.replacing(",", with: ".")).flatMap { dish.carbs(grams: $0) } : dish.carbs(portions: portions)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Portionen") {
                    HStack {
                        ForEach([0.5, 1, 1.5, 2].filter { $0 <= max(dish.leftPortions, 0.5) }, id: \.self) { value in
                            Button(model.units.number(value)) {
                                grams = ""
                                portions = value
                            }
                            .chip(on: !byWeight && portions == value)
                        }
                    }
                }
                if dish.weightG != nil {
                    Section("Oder Gramm auf dem Teller") {
                        TextField("Gramm", text: $grams).keyboardType(.numberPad)
                    }
                }
                if let error { Text(error).foregroundStyle(.orange) }
                Section {
                    Button("Ist leer", role: .destructive) { confirmDone = true }
                }
            }
            .navigationTitle(dish.name)
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(carbs.map { "\(model.units.number($0, digits: 0)) g eintragen" } ?? "Eintragen", action: eat)
                        .disabled(busy || (carbs ?? 0) <= 0)
                }
            }
            .confirmationDialog("„\(dish.name)“ als leer markieren?", isPresented: $confirmDone, titleVisibility: .visible) {
                Button("Ist leer", role: .destructive, action: finish)
            }
        }
        .presentationDetents([.medium])
    }

    private func eat() {
        busy = true
        let body: JSONValue = byWeight ? ["id": .string(dish.id), "grams": .string(grams)] : ["id": .string(dish.id), "portions": .number(portions)]
        Task {
            do {
                let taken: PreparedTaken = try await model.call { try await $0.post("/api/prepared/take", body) }
                onTaken(taken)
            } catch { self.error = model.message(error) }
            busy = false
        }
    }

    private func finish() {
        Task {
            do {
                let list: PreparedList = try await model.call { try await $0.post("/api/prepared/done", ["id": .string(dish.id)]) }
                model.takePrepared(list)
                dismiss()
            } catch { self.error = model.message(error) }
        }
    }
}
