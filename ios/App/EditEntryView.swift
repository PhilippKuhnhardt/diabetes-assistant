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
    /// The planned second part of a split.
    @State private var later = ""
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
    @State private var sport = SportEffect()
    /// "Nachbessern": the chat that goes on with this meal's estimate, and what was taken over from it.
    @State private var chat: MealChat?
    @State private var openChat: MealChat?
    @State private var session: String?
    @State private var portion: Double?
    @State private var sentPhotos: (session: String, count: Int)?
    /// There with an estimate: its calculated surcharge can stand in for the static one.
    @State private var calculated: CalculatedSurcharge?
    @State private var surchargeMode = "static"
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
    /// More insulin only while its meal runs, or within 3 hours for an entry on its own.
    private var runs: Bool {
        target.day.meals.first { $0.id == item.mealId }.map { $0.window.end > .now } ?? (item.at > .now.addingTimeInterval(-3 * 3600))
    }
    private var valid: Bool {
        switch item.kind {
        case "basal": (EntryForm.number(units) ?? 0) > 0
        case "exercise": (EntryForm.number(duration) ?? 0) >= 1 && sport.valid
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
                if food && target.day.day == model.todayDay && !changed && runs {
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
            .task { await loadEstimate() }
            .sheet(item: $openChat) { chat in
                MealChatView(chat: chat, at: at, place: place, surcharge: surchargeMode) { estimate, session in
                    take(estimate, session, chat)
                }
            }
        }
    }

    @ViewBuilder private var fields: some View {
        Section {
            if food {
                number("Kohlenhydrate", $carbs, "g")
                number("Insulin", $insulin, "IE")
                if eats, let split = item.split {
                    let first = EntryForm.number(insulin) ?? 0, rest = EntryForm.number(later) ?? 0
                    if first + rest > 0 {
                        SplitBar(from: at, first: first, later: rest, at: at.addingTimeInterval(Double(split.delayMinutes) * 60)) {
                            insulin = typed(first + rest - $0)
                            later = typed($0)
                        }
                    }
                }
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
                SportEffectFields(effect: $sport, kind: sportKind)
            }
            DatePicker("Zeit", selection: $at, displayedComponents: .hourAndMinute)
        }
        if item.kind == "exercise", let shares = item.sportShares, let total = item.sportEffectMgdl?.value, total != 0 {
            // As saved: the server spreads a changed effect anew.
            Section("Verteilt auf") {
                ForEach(shares, id: \.mealId) { LabeledContent($0.meal.name, value: model.units.change(-$0.effectMgdl.value)) }
                if let rest = item.sportRestMgdl?.value, rest.rounded() != 0 {
                    LabeledContent("Dazwischen oder danach", value: model.units.change(-rest))
                }
            }
        }
        if eats {
            Section {
                if let sentPhotos, sentPhotos.count > 0 {
                    ScrollView(.horizontal) {
                        HStack { ForEach(0..<sentPhotos.count, id: \.self) { SentPhoto(session: sentPhotos.session, number: $0) } }
                    }.scrollIndicators(.hidden)
                }
                TextField("Was gab es?", text: $text, axis: .vertical)
                Button("Nachbessern", systemImage: "camera.fill") {
                    if chat == nil { chat = MealChat(event: item.eventId, text: text) }
                    openChat = chat
                }
                TextField("Gericht", text: $dish)
                Picker("KH-Sicherheit", selection: $certainty) {
                    if item.carbsCertainty == nil { Text("Nicht gesetzt").tag(Certainty?.none) }
                    ForEach(Certainty.allCases, id: \.self) { Text($0.name).tag(Certainty?.some($0)) }
                }
                Toggle("Wirkt schnell", isOn: $fast)
                Toggle("Spätanstieg", isOn: $late)
                if let calculated {
                    Picker("Zuschlag Fett/Eiweiß", selection: $surchargeMode) {
                        let fixed = item.fatProtein ? calculated.staticMgdl?.fat : calculated.staticMgdl?.plain
                        Text("Fest" + (fixed.map { " \(model.units.glucose($0.value))" } ?? "")).tag("static")
                        Text("Berechnet \(model.units.glucose(calculated.mgdl.value))").tag("fpe")
                    }
                } else if item.fpeLevel != nil {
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

    private func typed(_ value: Double) -> String {
        value > 0 ? EntryForm.plain(value).replacing(".", with: Locale.current.decimalSeparator ?? ",") : ""
    }

    private func fill() {
        func plain(_ value: Num?) -> String { value.map { typed($0.value) } ?? "" }
        at = item.at
        carbs = plain(item.carbs)
        insulin = plain(item.insulin)
        later = plain(item.split?.units)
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
        sport = SportEffect(item, units: model.units)
        surchargeMode = item.surcharge == nil ? "static" : "fpe"
        opened = payload
    }

    /// The photos and the calculated surcharge of the saved estimate. Without an answer both are only missing.
    private func loadEstimate() async {
        guard food, let event = item.eventId,
            let answer: AgentSession = try? await model.call({ try await $0.get("/api/agent/session", ["event_id": event]) }),
            let found = answer.session, session == nil
        else { return }
        let touched = changed
        sentPhotos = (found.sessionId, found.photos)
        calculated = found.fpe
        if !touched { opened = payload }
    }

    /// Fills the fields; "Speichern" stores them with the estimate.
    private func take(_ estimate: Estimate, _ session: String, _ chat: MealChat) {
        let portion = chat.portion
        carbs = typed(Portion(of: estimate, times: portion).carbs)
        (certainty, fast, late) = (chat.certainty, chat.fast, chat.late)
        dish = estimate.dish?.name ?? ""
        text = estimate.description
        (self.session, self.portion) = (session, portion)
        sentPhotos = (session, chat.sentPhotos)
        Task {
            // New fat and protein give another calculated surcharge.
            let asked = ["session_id": session, "portion": EntryForm.plain(portion)]
            guard let answer: AgentSession = try? await model.call({ try await $0.get("/api/agent/session", asked) }),
                self.session == session, self.portion == portion
            else { return }
            calculated = answer.session?.fpe
        }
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
            // null means the kind's setting.
            body["sport_kind"] = .string(sportKind)
            body["duration_minutes"] = value(duration)
            body["sport_effect_change_mgdl"] = .optional(sport.change(mmol: model.units.mmol))
            body["sport_minutes"] = .optional(sport.minutes.map { Int($0) })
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
            // Without an estimate the saved surcharge stays, unless the level was changed.
            body["surcharge_mode"] = calculated == nil ? .null : .string(surchargeMode)
            body["fpe_level"] = calculated != nil || fatLevel == item.fpeLevel ? .null : .optional(fatLevel?.rawValue)
            body["agent_session"] = .optional(session)
            if let portion { body["portion"] = .number(portion) }
            if let split = item.split, EntryForm.number(later) ?? 0 != split.units.value {
                body["split_units"] = value(later)
                body["split_delay_minutes"] = .number(Double(split.delayMinutes))
            }
        }
        return .object(body)
    }

    private func save() {
        busy = true
        Task {
            do {
                let edited: EntryEdited = try await model.call { try await $0.post("/api/entry/edit", payload) }
                model.take(edited.dayView)
                chat?.discard()
                dismiss()
                await model.changed()
            } catch { self.error = model.message(error) }
            busy = false
        }
    }

    private func remove() {
        dismiss()
        Task { await model.delete(target) }
    }
}
