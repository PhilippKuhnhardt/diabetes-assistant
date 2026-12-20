import DiaryKit
import SwiftUI

/// A saved entry. The server decides its kind from the new values and checks them (services/diary.py).
struct EditEntryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: EditTarget
    @State private var at = Date.now
    @State private var carbs = ""
    @State private var insulin = ""
    @State private var units = ""
    @State private var duration = ""
    @State private var certainty: Certainty?
    @State private var fast = false
    @State private var late = false
    @State private var fatLevel: FatLevel?
    @State private var place: Int?
    @State private var dish = ""
    @State private var text = ""
    @State private var notes = ""
    @State private var sportKind = "jogging"
    @State private var busy = false
    @State private var confirmDelete = false
    @State private var confirmClose = false
    @State private var opened: JSONValue?
    private var changed: Bool { item.editable && opened != nil && opened != payload }
    @State private var error: String?
    /// An edited basal dose is stored as a new one; the same id keeps a retry from storing it twice.
    @State private var basalID = UUID().uuidString.lowercased()

    private var item: TimelineItem { target.item }
    private var food: Bool { !["exercise", "basal", "finger"].contains(item.kind) }
    private var eats: Bool { food && (EntryForm.number(carbs) ?? 0) > 0 }
    private var valid: Bool {
        switch item.kind {
        case "basal": (EntryForm.number(units) ?? 0) > 0
        case "exercise": (EntryForm.number(duration) ?? 0) >= 1
        default:
            [carbs, insulin].allSatisfy { $0.isEmpty || EntryForm.number($0) != nil }
                && (EntryForm.number(carbs) ?? 0) + (EntryForm.number(insulin) ?? 0) > 0
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if item.kind == "finger" {
                    LabeledContent("BZ blutig", value: item.amounts(model.units))
                } else {
                    fields
                }
                if let error { Text(error).foregroundStyle(.red) }
                // Changes are saved first, so the dose help counts the carbs as they are on the server.
                if food && target.day.day == model.todayDay && !changed {
                    Section {
                        Button((item.insulin?.value ?? 0) > 0 ? "Nachspritzen" : "Jetzt spritzen", systemImage: "syringe") {
                            model.doseAfterEdit = true
                            dismiss()
                        }
                    }
                }
                Section { Button("Eintrag löschen", role: .destructive) { confirmDelete = true } }
            }
            .disabled(busy)
            .navigationTitle(item.title(in: target.day, model: model))
            .inlineTitle()
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen", systemImage: "xmark") { if changed { confirmClose = true } else { dismiss() } } }
                if item.editable {
                    ToolbarItem(placement: .confirmationAction) { Button("Speichern", action: save).disabled(busy || !valid) }
                }
            }
            .confirmationDialog("Eintrag wirklich löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Löschen", role: .destructive, action: remove)
            }
            .confirmationDialog("Änderungen verwerfen?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("Verwerfen", role: .destructive) { dismiss() }
            }
            .interactiveDismissDisabled(changed || busy)
            .onAppear(perform: fill)
        }
    }

    @ViewBuilder private var fields: some View {
        Section {
            if food {
                number("Kohlenhydrate", $carbs, "g")
                number("Insulin", $insulin, "IE")
                if let factor = target.day.meals.first(where: { $0.sourceId == item.id })?.calculation.factorUnitsPerKe {
                    LabeledContent("Faktor", value: "\(model.units.factor(factor.value)) \(model.units.factorUnit)")
                }
            } else if item.kind == "basal" {
                number("Basal", $units, "IE")
            } else {
                Picker("Sportart", selection: $sportKind) {
                    ForEach(Array(Set(model.sportKinds + [sportKind])).sorted(), id: \.self) { Text(model.sportName($0)).tag($0) }
                }
                number("Dauer", $duration, "min")
                if let effect = item.sportEffectMgdl {
                    LabeledContent("Wirkung", value: "\(model.units.change(-effect.value)) \(model.units.glucoseUnit)")
                }
            }
            DatePicker("Zeit", selection: $at, displayedComponents: .hourAndMinute)
        }
        if eats {
            Section {
                TextField("Was gab es?", text: $text, axis: .vertical)
                TextField("Gericht", text: $dish)
                Picker("KH-Sicherheit", selection: $certainty) {
                    if item.carbsCertainty == nil { Text("Nicht gesetzt").tag(Certainty?.none) }
                    ForEach(Certainty.allCases, id: \.self) { Text($0.name).tag(Certainty?.some($0)) }
                }
                Toggle("Wirkt schnell", isOn: $fast)
                Toggle("Spätanstieg", isOn: $late)
                if item.fpeLevel != nil {
                    Picker("Fett/Eiweiß", selection: $fatLevel) {
                        ForEach(FatLevel.allCases, id: \.self) { Text($0.name).tag(FatLevel?.some($0)) }
                    }
                }
                Picker("Ort", selection: $place) {
                    Text("Kein Ort").tag(Int?.none)
                    ForEach(target.day.placeOptions) { Text($0.name).tag(Int?.some($0.id)) }
                }
            }
        }
        Section { TextField("Notiz", text: $notes, axis: .vertical) }
    }

    private func number(_ title: String, _ value: Binding<String>, _ unit: String) -> some View {
        LabeledContent(title) {
            HStack {
                TextField("0", text: value).decimalInput().multilineTextAlignment(.trailing)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }

    private func fill() {
        func plain(_ value: Num?) -> String { value.flatMap { $0.value > 0 ? EntryForm.plain($0.value).replacing(".", with: Locale.current.decimalSeparator ?? ",") : nil } ?? "" }
        at = item.at
        carbs = plain(item.carbs)
        insulin = plain(item.insulin)
        units = plain(item.basalUnits)
        duration = plain(item.durationMinutes)
        certainty = item.carbsCertainty
        fast = item.fast
        late = item.late ?? false
        fatLevel = item.fpeLevel
        place = item.place?.id
        dish = item.dish?.name ?? ""
        text = item.description
        notes = item.notes
        sportKind = item.sportKind ?? "jogging"
        opened = payload
    }

    private var payload: JSONValue {
        func value(_ text: String) -> JSONValue { .number(EntryForm.number(text) ?? 0) }
        var body: [String: JSONValue] = [
            "id": .string(item.id), "original_day": .string(target.day.day), "original_kind": .string(item.kind),
            "at": .string(Instant.text(at)), "notes": .string(notes),
        ]
        switch item.kind {
        case "basal":
            body["units"] = value(units)
            body["event_id"] = .string(basalID)
        case "exercise":
            // The session's own effect and duration stay; null means the kind's setting.
            let sameKind = sportKind == item.sportKind
            body["sport_kind"] = .string(sportKind)
            body["duration_minutes"] = value(duration)
            body["sport_effect_change_mgdl"] = sameKind && item.sportEffectCustom == true ? .optional(item.sportEffectMgdl.map { -$0.value }) : .null
            body["sport_minutes"] = sameKind && item.sportMinutesCustom == true ? .optional(item.sportMinutes.map { Int($0.value) }) : .null
        default:
            body["carbs"] = value(carbs)
            body["insulin"] = value(insulin)
            body["carbs_certainty"] = .optional(certainty?.rawValue)
            body["fat_protein"] = .bool(item.fatProtein)
            body["fast"] = .bool(fast)
            body["late"] = .bool(late)
            body["place_id"] = .optional(place)
            body["dish_name"] = .string(dish)
            body["description"] = .string(text)
            body["surcharge_mode"] = .null
            body["fpe_level"] = fatLevel == item.fpeLevel ? .null : .optional(fatLevel?.rawValue)
            body["agent_session"] = .null
        }
        return .object(body)
    }

    private func save() { run { let _: EntryEdited = try await $0.post("/api/entry/edit", payload) } }

    private func remove() { run { try await AppModel.delete(target, $0) } }

    private func run(_ action: @escaping @MainActor (API) async throws -> Void) {
        busy = true
        Task {
            do {
                try await model.call { try await action($0) }
                dismiss()
                await model.changed()
            } catch { self.error = model.message(error) }
            busy = false
        }
    }
}
