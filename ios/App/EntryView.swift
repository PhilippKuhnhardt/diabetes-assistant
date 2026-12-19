import DiaryKit
import SwiftUI

struct EntryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var form: EntryForm
    @State private var ownTime = false
    @State private var time = Date.now
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?
    /// Kept apart: the next preview replaces `error`, not the reason a save failed.
    @State private var saveError: String?
    @State private var confirmClose = false
    @State private var showChat = false
    @AppStorage("surchargeMode") private var surchargeMode = "static"
    @State private var tick = 0
    @State private var answered: [String: JSONValue]?

    init(kind: EntryKind) { _form = State(initialValue: EntryForm(kind: kind)) }

    var body: some View {
        NavigationStack {
            Form {
                switch form.kind {
                case .meal: mealFields
                case .exercise: sportFields
                case .basal: amount("Basal", $form.basalUnits, "IE")
                }
                Section {
                    Toggle("Andere Uhrzeit", isOn: $ownTime)
                    if ownTime { DatePicker("Zeitpunkt", selection: $time, in: ...latest, displayedComponents: .hourAndMinute) }
                    TextField("Notiz", text: $form.notes, axis: .vertical)
                }
                ForEach([saveError, error].compactMap { $0 }, id: \.self) {
                    Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            }
            .disabled(saving)
            .navigationTitle(form.kind == .meal ? "KH und Insulin" : form.kind == .exercise ? "Sport" : "Basal")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { if touched { confirmClose = true } else { dismiss() } }.disabled(saving)
                }
                ToolbarItem(placement: .principal) { GlucoseBadge() }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: save) {
                    Group { if saving { ProgressView() } else { Text(saveTitle) } }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).padding().background(.bar)
                // A dose still being recalculated belongs to the old input.
                .disabled(!form.canSave || saving || (loading && form.slider?.follow != false && form.dose != nil))
            }
            .keyboardDone()
            .sheet(isPresented: $showChat) {
                MealChatView(chat: model.chat, at: form.chosenTime, place: form.selectedPlace) { estimate, session in
                    form.take(
                        estimate, session: session, portion: model.chat.portion, certainty: model.chat.certainty,
                        fast: model.chat.fast)
                }
            }
            .confirmationDialog("Angefangenen Eintrag verwerfen?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("Verwerfen", role: .destructive) {
                    if form.estimate != nil { model.chat.reset() }
                    dismiss()
                }
            }
            .interactiveDismissDisabled(touched || saving)
            .onChange(of: ownTime) { syncTime() }
            .onChange(of: time) { syncTime() }
            .onAppear {
                form.fingerInMmol = model.units.mmol
                form.surchargeMode = surchargeMode
                if form.kind == .meal && model.entryWithChat { showChat = true }
                form.sportKind = model.sportKinds.first ?? "jogging"
                if form.kind == .basal, let units = model.settings?.settings.basalDefaultUnits.value, units > 0 {
                    form.basalUnits = model.units.number(units)
                }
            }
            .task(id: PreviewKey(body: inputs, tick: tick)) { await loadPreview() }
            .task {
                // New CGM values arrive every minute, so the suggestion follows on its own.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    tick += 1
                }
            }
        }
    }

    private struct PreviewKey: Equatable {
        let body: [String: JSONValue]
        let tick: Int
    }
    /// What was typed, without the clock and the server's own place suggestion.
    private var inputs: [String: JSONValue] {
        var body = form.previewBody(day: model.todayDay, now: .distantPast)
        if form.place == nil && !form.noPlace { body["place_id"] = .null }
        return body
    }
    private var stale: Bool { loading && answered != inputs }
    private var touched: Bool {
        form.estimate != nil || ![form.carbs, form.finger, form.notes, form.duration].allSatisfy(\.isEmpty) || form.slider != nil
    }
    private var latest: Date { form.kind == .exercise ? Date.now.addingTimeInterval(6 * 3600) : .now }
    private func syncTime() { form.chosenTime = ownTime ? time : nil }

    private var saveTitle: String {
        guard form.kind == .meal else { return form.kind == .basal ? "Basal speichern" : "Sport speichern" }
        var parts = [
            form.carbGrams > 0 ? "\(model.units.number(form.carbGrams, digits: 0)) g" : "",
            form.insulinUnits > 0 ? "\(model.units.number(form.insulinUnits, digits: 2)) IE" : "",
        ].filter { !$0.isEmpty }
        if form.basalOffer > 0 && form.withBasal && !parts.isEmpty { parts.append("Basal \(model.units.number(form.basalOffer)) IE") }
        return parts.isEmpty ? "Speichern" : parts.joined(separator: " + ") + " speichern"
    }

    private func amount(_ title: String, _ text: Binding<String>, _ unit: String) -> some View {
        LabeledContent(title) {
            HStack {
                TextField("0", text: text).decimalInput().multilineTextAlignment(.trailing)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Meal

    @ViewBuilder private var mealFields: some View {
        Section {
            Button(form.estimate == nil ? "Essen einschätzen" : "Nachbessern", systemImage: "camera") { showChat = true }
            if let estimate = form.estimate {
                LabeledContent(estimate.dish.isEmpty ? "Ohne Gericht" : estimate.dish, value: "geschätzt \(estimate.range)")
                Button("Einschätzung verwerfen", role: .destructive) {
                    form.estimate = nil
                    model.chat.reset()
                }
            }
            amount("Kohlenhydrate", $form.carbs, "g")
            if form.carbGrams > 0 {
                Picker("KH-Sicherheit", selection: $form.certainty) {
                    ForEach(Certainty.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                Toggle("Wirkt schnell", isOn: $form.fast)
                if form.estimate == nil, form.dose?.surchargeLevels == true {
                    Picker("Fett/Eiweiß", selection: $form.fatLevel) {
                        ForEach(FatLevel.allCases, id: \.self) { Text($0.name).tag($0) }
                    }.pickerStyle(.segmented)
                }
                if let place = form.preview?.place, !place.options.isEmpty {
                    Picker("Ort", selection: Binding(
                        get: { form.selectedPlace },
                        set: { form.place = $0; form.noPlace = $0 == nil })
                    ) {
                        Text("Kein Ort").tag(Int?.none)
                        ForEach(place.options) { Text($0.name).tag(Int?.some($0.id)) }
                    }
                }
            }
        }
        Section {
            if form.preview?.dose.fingerOffer == true || !form.finger.isEmpty || form.dose == nil {
                amount("BZ blutig", $form.finger, model.units.glucoseUnit)
            }
            if let choice = form.dose?.surchargeChoice?.choice { surcharge(choice) }
            if let dose = form.dose { DoseHelpView(form: $form, dose: dose) }
            else if let message = form.preview?.dose.message { Text(message).foregroundStyle(.secondary) }
            else if loading { HStack { ProgressView(); Text("Empfehlung wird berechnet …") } }
            amount("Insulin", Binding(get: { form.insulin }, set: { form.type(insulin: $0) }), "IE")
        } header: { Text("Dosis") }
        // Numbers of the old input stay readable but do not look current.
        .opacity(stale ? 0.4 : 1)
        chips
    }

    private func surcharge(_ choice: SurchargeOffer.Choice) -> some View {
        let units = model.units
        return VStack(alignment: .leading) {
            Text("Zuschlag Fett/Eiweiß")
            Text("\(units.number(choice.fatG?.value ?? 0, digits: 0)) g Fett, \(units.number(choice.proteinG?.value ?? 0, digits: 0)) g Eiweiß = \(units.number(choice.fpe.value)) FPE · wirkt bis \(units.number(choice.fpeMinutes / 60)) h")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("Zuschlag für Fett und Eiweiß", selection: Binding(
                get: { choice.mode }, set: { surchargeMode = $0; form.surchargeMode = $0 })
            ) {
                Text("Fest" + (choice.staticMgdl.map { " \(units.glucose($0.value))" } ?? "") + (choice.staticFat ? " (fettreich)" : "")).tag("static")
                Text("Berechnet \(units.glucose(choice.fpeMgdl.value))").tag("fpe")
            }.pickerStyle(.segmented)
            if choice.mode == "fpe" {
                Text("Split: KH jetzt, Zuschlag später").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var chips: some View {
        if let preview = form.preview, form.kind == .meal {
            let units = model.units
            Section {
                if let merge = preview.merge {
                    Label("Ergänzt Eintrag \(Day.clock(merge.at)) (\(units.number(merge.carbs.value, digits: 0)) g)", systemImage: "link")
                }
                if let assignment = preview.assignment {
                    Picker("Zählt als", selection: Binding(
                        get: { assignment.snack ? "snack" : "meal" }, set: { form.entryAs = $0 })
                    ) {
                        Text(assignment.meal.map { "Snack zu \($0.name)" } ?? "Snack ohne Mahlzeit").tag("snack")
                        Text("Eigenes \(assignment.ownMeal.name)").tag("meal")
                    }.disabled(assignment.ownMealTaken)
                    if let close = assignment.close {
                        Toggle("\(close.meal.name) \(Day.clock(close.at)) hier abschließen", isOn: Binding(
                            get: { close.active }, set: { form.closeMeal = $0 }))
                    }
                }
                if let split = preview.split {
                    Toggle(
                        "Split \(units.number(split.firstPercent.value, digits: 0))/\(units.number(100 - split.firstPercent.value, digits: 0)), 2. Teil \(Day.clock(split.dueAt))",
                        isOn: Binding(get: { split.active }, set: { form.split = $0 }))
                }
                if form.carbGrams > 0, let plan = form.dose?.splitPlan {
                    Toggle("Offenen 2. Teil jetzt mitspritzen (geplant \(units.number(plan.units.value)) IE)", isOn: Binding(
                        get: { plan.withPart }, set: { form.secondPart = $0 }))
                }
                if form.basalOffer > 0 {
                    Toggle("Basal \(units.number(form.basalOffer)) IE dazu", isOn: $form.withBasal)
                }
                if let type = preview.dayType {
                    Picker("Tagesart", selection: Binding(get: { type.value ?? "" }, set: setDayType)) {
                        Text("Arbeitstag").tag("work")
                        Text("Freier Tag").tag("free")
                    }
                }
            }
        }
    }

    @ViewBuilder private var sportFields: some View {
        Section {
            Picker("Sportart", selection: $form.sportKind) {
                ForEach(model.sportKinds, id: \.self) { Text(model.sportName($0)).tag($0) }
            }
            amount("Dauer", $form.duration, "min")
        } footer: { Text("Wirkung und Wirkdauer folgen deinen Einstellungen für diese Sportart.") }
    }

    // MARK: Server

    private func setDayType(_ value: String) {
        Task {
            do {
                try await model.call { try await $0.send("/api/analysis/day-type", ["day": .string(model.todayDay), "day_type": .string(value)]) }
                tick += 1
            } catch { self.error = model.message(error) }
        }
    }

    private func loadPreview() async {
        guard form.kind == .meal, !saving else { return }
        loading = true
        do {
            try await Task.sleep(for: .milliseconds(300))
            let asked = inputs
            let body = form.previewBody(day: model.todayDay, now: .now)
            let answer: EntryPreview = try await model.call { try await $0.post("/api/entry/preview", .object(body)) }
            try Task.checkCancellation()
            form.receive(answer, for: body)
            answered = asked
            error = nil
        } catch is CancellationError {
            return  // The next input already asks again.
        } catch {
            form.dropPreview()
            self.error = model.message(error)
        }
        loading = false
    }

    private func save() {
        saving = true
        saveError = nil
        Task {
            do {
                try await model.save(form, day: model.todayDay)
                if form.estimate != nil { model.chat.reset() }
                dismiss()
            } catch let failure as APIError {
                saveError = model.message(failure)
                if case .server(_, "dose_changed") = failure { form.doseExpired() }
            } catch { saveError = model.message(error) }
            saving = false
            tick += 1
        }
    }
}

/// The server's dose help: the slider around the recommendation or the options, and what it rests on.
struct DoseHelpView: View {
    @Environment(AppModel.self) private var model
    @Binding var form: EntryForm
    let dose: Dose

    var body: some View {
        let units = model.units
        if let slider = dose.slider {
            let chosen = slider.units(form.slider)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(units.number(chosen)) IE").font(.largeTitle.bold()).monospacedDigit()
                    Spacer()
                    if let land = slider.landing(chosen) {
                        VStack(alignment: .trailing) {
                            Text("erwartet in 4 h").font(.caption).foregroundStyle(.secondary)
                            Text("\(units.glucose(land[2])) \(units.glucoseUnit)").font(.headline).foregroundStyle(color(land[2]))
                            Text("meist \(units.glucose(land[1]))–\(units.glucose(land[3]))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let first = slider.firstPart(chosen), form.slider?.zero != true {
                    Text("jetzt \(units.number(first)) + \(units.number(chosen - first)) IE" + (slider.laterAt.map { " um \(Day.clock($0))" } ?? ""))
                }
                if slider.maxUnits.value > slider.minUnits.value {
                    Slider(
                        value: Binding(get: { slider.units(form.slider, clamp: true) }, set: { form.slide(to: $0) }),
                        in: slider.minUnits.value...slider.maxUnits.value, step: 0.5
                    ) { Text("Insulin in IE") } minimumValueLabel: {
                        Text(units.number(slider.minUnits.value))
                    } maximumValueLabel: { Text(units.number(slider.maxUnits.value)) }
                }
                HStack {
                    Text("empfohlen \(units.number(slider.recommendedUnits.value)) IE").font(.footnote)
                    Spacer()
                    Button(form.slider?.zero == true ? "Zur Empfehlung" : "Kein Insulin") { form.toggleZero() }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
        } else {
            ForEach(dose.options ?? []) { option in
                Button { form.choose(option) } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(Self.names[option.variant] ?? option.variant)
                            Text(note(option)).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(units.number(option.units.value, digits: 2)) IE").font(.headline)
                        Image(systemName: form.doseChoice == option.variant ? "checkmark.circle.fill" : "circle")
                    }.contentShape(.rect)
                }.buttonStyle(.plain).disabled(!option.savable)
            }
        }
        ForEach(basis, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
    }

    private static let names = ["normal": "Normal", "cautious": "Vorsichtig", "carbs": "Nur KH", "split": "2. Teil"]

    private func color(_ mgdl: Double) -> Color { mgdl < 90 ? .red : mgdl > 160 ? .orange : .green }

    private func note(_ option: DoseOption) -> String {
        let units = model.units
        var parts = [option.expectedMgdl.map { "→ \(units.glucose($0.value)) \(units.glucoseUnit)" } ?? "ohne Korrektur"]
        if let later = option.laterUnits, let at = option.laterAt { parts.append("+ \(units.number(later.value)) IE um \(Day.clock(at))") }
        if option.variant == "split" { parts.append(secondPart(option)) }
        return parts.joined(separator: " · ")
    }

    private func secondPart(_ option: DoseOption) -> String {
        (option.fromForecast == true && option.units.value <= 0 ? "laut Prognose nicht nötig, " : "")
            + "geplant \(model.units.number(option.plannedUnits?.value ?? 0)) IE"
            + (option.dueAt.map { " um \(Day.clock($0))" } ?? "") + SplitText.state(option.state, option.latestAt)
    }

    /// What the suggestion rests on, as the web page lists it.
    private var basis: [String] {
        let units = model.units
        let withCarbs = (dose.carbsG?.value ?? 0) > 0
        func insulin(_ value: Num?) -> String {
            value.map { " · \($0.value > 0 ? "+" : "")\(units.number($0.value, digits: 2)) IE" } ?? ""
        }
        var lines: [String] = []
        if let at = dose.glucoseAt, let value = dose.glucoseMgdl {
            lines.append("Startwert\(dose.glucoseSource == "finger" ? " blutig" : "") \(units.glucose(value.value)) um \(Day.clock(at))"
                + (dose.glucoseFresh == true ? "" : " (veraltet, nicht eingerechnet)"))
        }
        if withCarbs, let factor = dose.autoUnitsPerKe {
            lines.append("Faktor \(units.factor(factor.value)) \(units.factorUnit) · Automatik aus \(dose.autoFactorCount ?? 0) Mahlzeiten")
        } else if withCarbs, let factor = dose.unitsPerKe {
            let source = dose.factorSource == "breakfast_day_type"
                ? "Median deiner \(dose.breakfastFactorCount ?? 0) Frühstücke der letzten \(dose.breakfastFactorDays ?? 0) Tage" : "aus Nightscout"
            lines.append("Faktor \(units.factor(factor.value)) \(units.factorUnit) · \(source), bis die Automatik \(dose.autoFactorMinMeals ?? 0) Mahlzeiten hat")
        }
        if dose.slider != nil, let part = dose.options?.first(where: { $0.variant == "split" }) { lines.append("2. Teil: " + secondPart(part)) }
        if withCarbs, let plan = dose.splitPlan {
            lines.append(plan.withPart
                ? "Mit 2. Teil: Die Korrektur aus der Prognose deckt ihn ab."
                : "Nur für diese KH. Der 2. Teil bleibt offen (geplant \(units.number(plan.units.value)) IE um \(Day.clock(plan.dueAt))).")
        }
        if let sport = dose.activityChangeMgdl, sport.value != 0 { lines.append("Sport \(units.change(sport.value))" + insulin(dose.activityUnits)) }
        if let drift = dose.basalDrift, abs(drift.mgdl.value) >= 1 {
            lines.append("Basal-Drift in \(units.number(drift.minutes.value / 60, digits: 0)) h \(units.change(drift.mgdl.value))" + insulin(drift.units))
        }
        if let board = dose.onBoard, board.loweringUntil != nil || board.raisingUntil != nil {
            // The drift has its own line above.
            let lowering = board.loweringMgdl.value - max(-board.driftMgdl.value, 0)
            let raising = board.raisingMgdl.value - max(board.driftMgdl.value, 0)
            if lowering >= 0.5 || raising >= 0.5 {
                lines.append("Wirkt noch −\(units.glucose(lowering)) / +\(units.glucose(raising)) · eingerechnet")
            }
        }
        if let reason = dose.reason { lines.append(reason) }
        return lines
    }
}
