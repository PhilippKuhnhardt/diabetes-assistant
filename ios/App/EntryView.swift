import DiaryKit
import SwiftUI

struct EntryView: View {
    private enum Field: Hashable { case carbs, insulin, finger, notes, duration, basal }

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
    @State private var showFinger = false
    @State private var showNotes = false
    @State private var showInsulin = false
    @AppStorage("surchargeMode") private var surchargeMode = "static"
    @State private var tick = 0
    @State private var answered: [String: JSONValue]?
    @FocusState private var focus: Field?

    init(kind: EntryKind) { _form = State(initialValue: EntryForm(kind: kind)) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ForEach([saveError, error].compactMap { $0 }, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).card()
                    }
                    switch form.kind {
                    case .meal: mealFields
                    case .exercise: sportFields
                    case .basal: basalFields
                    }
                }
                .padding(.horizontal).padding(.bottom)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .disabled(saving)
            .navigationTitle(form.kind == .meal ? "KH und Insulin" : form.kind == .exercise ? "Sport" : "Basal")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen", systemImage: "xmark") { if touched { confirmClose = true } else { dismiss() } }.disabled(saving)
                }
                ToolbarItem(placement: .principal) { GlucoseBadge() }
                ToolbarItem(placement: .primaryAction) { MarkButton(screen: "Eintragen (\(form.kind.rawValue))") }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: save) {
                    Group { if saving { ProgressView() } else { Text(saveTitle).bold() } }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).controlSize(.large).padding(.horizontal).padding(.bottom, 8)
                .disabled(!form.canSave || saving || (!model.calculatesHere && outdated))
            }
            .keyboardDone()
            .sheet(isPresented: $showChat) {
                MealChatView(
                    chat: model.chat, at: form.chosenTime, place: form.selectedPlace, surcharge: form.surchargeMode
                ) { estimate, session in
                    form.take(
                        estimate, session: session, portion: model.chat.portion, certainty: model.chat.certainty,
                        fast: model.chat.fast, late: model.chat.late)
                } onFired: { dismiss() }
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
            .onChange(of: form.insulin) { markSuggestion() }
            .onAppear(perform: open)
            .task(id: PreviewKey(body: inputs, tick: tick)) { await loadPreview() }
            // Where the phone is picks the place chip as soon as there are carbs; places.rs only uses it for an entry
            // timed within 30 min of now, so picking the time by hand keeps it.
            .task(id: form.kind == .meal && form.carbGrams > 0) {
                guard form.kind == .meal, form.carbGrams > 0, form.position == nil else { return }
                if let fix = await model.locator.current(), !Task.isCancelled { form.position = fix }
            }
            .task {
                // New CGM values arrive every minute, so the suggestion follows on its own.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    tick += 1
                }
            }
        }
    }

    private func open() {
        form.fingerInMmol = model.units.mmol
        form.surchargeMode = surchargeMode
        form.sportKind = model.sportKinds.first ?? "jogging"
        if case .dish(let dish) = model.entryStart, form.kind == .meal { form.take(dish) }
        if case .prepared(let taken) = model.entryStart, form.kind == .meal { form.take(taken) }
        if form.kind == .basal, let units = model.settings?.settings.basalDefaultUnits.value, units > 0 {
            form.basalUnits = model.units.number(units)
        }
        guard form.kind == .meal else { return }
        switch model.entryStart {
        case .chat: showChat = true
        case .carbs: focus = .carbs
        case .dose: break
        // Without usual carbs they still have to be typed.
        case .dish(let dish): if dish.carbsG == nil { focus = .carbs }
        case .prepared: break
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
    /// A dose still being recalculated belongs to the old input.
    private var outdated: Bool { loading && form.slider?.follow != false && form.dose != nil }
    private var touched: Bool {
        form.estimate != nil || form.dish != nil || ![form.carbs, form.finger, form.notes, form.duration].allSatisfy(\.isEmpty) || form.slider != nil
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

    private func bigField(_ text: Binding<String>, _ unit: String, _ field: Field, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            TextField("0", text: text).decimalInput().focused($focus, equals: field)
                .font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit().accessibilityLabel(label)
            Text(unit).font(.title2).foregroundStyle(.secondary)
        }
        .contentShape(.rect).onTapGesture { focus = field }
    }

    /// A recalculated suggestion that arrives while the field has the cursor is marked whole, so the next digit replaces
    /// it: on the web page a 1 typed over a 9 read 91 units (2026-12-23). The task runs once the field shows the value.
    private func markSuggestion() {
        guard focus == .insulin, form.followsSuggestion, !form.insulin.isEmpty else { return }
        Task {
            guard focus == .insulin, form.followsSuggestion else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
        }
    }

    private func amount(_ title: String, _ text: Binding<String>, _ unit: String, _ field: Field) -> some View {
        LabeledContent(title) {
            HStack {
                TextField("0", text: text).decimalInput().multilineTextAlignment(.trailing).focused($focus, equals: field)
                    .font(.title3.bold())
                Text(unit).foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect).onTapGesture { focus = field }
    }

    private func toggleChip(_ title: String, _ symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: on ? "checkmark" : symbol, action: action).chip(on: on)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func menuChip<Value: Hashable>(
        _ title: String, _ shown: String, _ symbol: String, _ value: Binding<Value>, @ViewBuilder options: () -> some View
    ) -> some View {
        Menu { Picker(title, selection: value, content: options) } label: { Label(shown, systemImage: symbol) }
            .chip().accessibilityLabel("\(title): \(shown)")
    }

    // MARK: Time and note

    @ViewBuilder private var timeChip: some View {
        if !ownTime {
            Button("Jetzt", systemImage: "clock") {
                time = .now
                ownTime = true
            }.chip().accessibilityLabel("Zeitpunkt: jetzt")
        }
    }
    @ViewBuilder private var noteChip: some View {
        if !showNotes && form.notes.isEmpty {
            Button("Notiz", systemImage: "square.and.pencil") {
                showNotes = true
                focus = .notes
            }.chip()
        }
    }
    @ViewBuilder private var timeAndNote: some View {
        if ownTime {
            HStack {
                DatePicker("Zeitpunkt", selection: $time, in: ...latest, displayedComponents: .hourAndMinute)
                Button("Jetzt") { ownTime = false }.buttonStyle(.bordered)
            }.card()
        }
        if showNotes || !form.notes.isEmpty {
            TextField("Notiz", text: $form.notes, axis: .vertical).focused($focus, equals: .notes).card()
        }
    }

    // MARK: Meal

    @ViewBuilder private var mealFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                bigField($form.carbs, "g KH", .carbs, label: "Kohlenhydrate in Gramm")
                Button(form.estimate == nil ? "Essen einschätzen" : "Einschätzung nachbessern", systemImage: "camera.fill") { showChat = true }
                    .labelStyle(.iconOnly).font(.title2).buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
            }
            if let estimate = form.estimate {
                HStack {
                    Text((estimate.dish.isEmpty ? "Ohne Gericht" : estimate.dish) + " · \(estimate.range)").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Einschätzung verwerfen", systemImage: "xmark.circle.fill") {
                        form.estimate = nil
                        model.chat.reset()
                    }.labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            if form.estimate == nil, let dish = form.dish {
                HStack {
                    Text(dish.name).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Gericht entfernen", systemImage: "xmark.circle.fill") { form.dish = nil }
                        .labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            if form.carbGrams > 0 {
                Picker("KH-Sicherheit", selection: $form.certainty) {
                    ForEach(Certainty.allCases, id: \.self) { Text($0.name).tag($0) }
                }.pickerStyle(.segmented)
            }
            chips
        }
        .card()
        timeAndNote
        doseCard
    }

    /// What the meal is (dose-relevant marks) as chips, then where it belongs as one quiet line of menus that the
    /// app fills in by itself (user request 2026-12-21: too many chips stacked up; usage in the 30 days before: 202 of
    /// 213 food entries came from the meal chat, no own note, no flip to an own meal).
    private var chips: some View {
        VStack(alignment: .leading, spacing: 10) {
            if form.carbGrams > 0 {
                FlowLayout {
                    toggleChip("Schnell", "hare", on: form.fast) { form.fast.toggle() }
                    toggleChip("Spätanstieg", "chart.line.uptrend.xyaxis", on: form.late) { form.late.toggle() }
                    if form.estimate == nil, form.dose?.surchargeLevels == true {
                        menuChip("Fett/Eiweiß", "Fett: \(form.fatLevel.name)", "drop", $form.fatLevel) {
                            ForEach(FatLevel.allCases, id: \.self) { Text($0.name).tag($0) }
                        }
                    }
                }
            }
            contextLine
        }
    }

    /// Time, place, meal assignment, day type and note: filled in on their own, so they only read as a line.
    private var contextLine: some View {
        FlowLayout(spacing: 16) {
            if !ownTime {
                Button("Jetzt", systemImage: "clock") {
                    time = .now
                    ownTime = true
                }.contextItem().accessibilityLabel("Zeitpunkt: jetzt")
            }
            if form.carbGrams > 0, let place = form.preview?.place, !place.options.isEmpty {
                let shown = place.options.first { $0.id == form.selectedPlace }?.name ?? "Kein Ort"
                Menu {
                    Picker("Ort", selection: Binding(
                        get: { form.selectedPlace },
                        set: { form.place = $0; form.noPlace = $0 == nil })
                    ) {
                        Text("Kein Ort").tag(Int?.none)
                        ForEach(place.options) { Text($0.name).tag(Int?.some($0.id)) }
                    }
                } label: { Label(shown, systemImage: "mappin") }
                    .contextItem().accessibilityLabel("Ort: \(shown)")
            }
            if let assignment = form.preview?.assignment { assignmentMenu(assignment) }
            if let type = form.preview?.dayType {
                let shown = type.value == "work" ? "Arbeitstag" : type.value == "free" ? "Freier Tag" : "Tagesart"
                Menu {
                    Picker("Tagesart", selection: Binding(get: { type.value ?? "" }, set: setDayType)) {
                        Text("Arbeitstag").tag("work")
                        Text("Freier Tag").tag("free")
                    }
                } label: { Label(shown, systemImage: "briefcase") }
                    .contextItem().accessibilityLabel("Tagesart: \(shown)")
            }
            if !showNotes && form.notes.isEmpty {
                Button("Notiz", systemImage: "square.and.pencil") {
                    showNotes = true
                    focus = .notes
                }.contextItem()
            }
        }
    }

    /// "Zählt als" and ending the meal before it in one menu: snack of the meal, end that meal here, or an own meal.
    private func assignmentMenu(_ assignment: Assignment) -> some View {
        let close = assignment.close
        let snack = assignment.meal.map { "Snack zu \($0.name)" } ?? "Snack"
        let own = "Eigenes \(assignment.ownMeal.name)"
        let closed = close.flatMap { $0.active ? "\($0.meal.name) \(Day.clock($0.at)) abgeschlossen" : nil }
        let shown = closed ?? (assignment.snack ? snack : assignment.ownMeal.name)
        return Menu {
            if let close {
                option(close.active ? "Snack zu \(close.meal.name)" : snack, on: assignment.snack && !close.active) {
                    form.entryAs = "snack"
                    form.closeMeal = false
                }
                option("\(close.meal.name) \(Day.clock(close.at)) hier abschließen", on: close.active) {
                    form.entryAs = "snack"
                    form.closeMeal = true
                }
            } else {
                option(snack, on: assignment.snack) {
                    form.entryAs = "snack"
                    form.closeMeal = false
                }
            }
            option(own, on: !assignment.snack) {
                form.entryAs = "meal"
                form.closeMeal = false
            }.disabled(assignment.ownMealTaken)
        } label: { Label(shown, systemImage: closed == nil ? "fork.knife" : "flag.checkered") }
            .contextItem().accessibilityLabel("Zählt als: \(shown)")
    }

    private func option(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if on { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    /// What changes the dose after it is shown: split, basal along, a finger-stick value, own units.
    private var doseChips: some View {
        FlowLayout {
            if let split = form.preview?.split {
                toggleChip("Split", "arrow.triangle.branch", on: split.active) { form.split = !split.active }
            }
            if form.preview != nil && form.basalOffer > 0 {
                toggleChip("Basal \(model.units.number(form.basalOffer)) IE", "plus", on: form.withBasal) { form.withBasal.toggle() }
            }
            if !fingerOpen {
                Button("BZ blutig", systemImage: "drop.fill") {
                    showFinger = true
                    focus = .finger
                }.chip()
            }
            if !insulinOpen {
                Button("Eigene IE", systemImage: "keyboard") {
                    showInsulin = true
                    focus = .insulin
                }.chip()
            }
        }
    }

    private var fingerOpen: Bool {
        showFinger || form.preview?.dose.fingerOffer == true || !form.finger.isEmpty || form.dose == nil
    }
    /// Without a suggestion the units are typed; with one only on request.
    private var insulinOpen: Bool { showInsulin || form.slider?.follow == false || form.dose == nil }

    private var doseCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let merge = form.preview?.merge {
                Label("Ergänzt Eintrag \(Day.clock(merge.at)) (\(model.units.number(merge.carbs.value, digits: 0)) g)", systemImage: "link")
                    .font(.subheadline)
            }
            if fingerOpen { amount("BZ blutig", $form.finger, model.units.glucoseUnit, .finger) }
            if let choice = form.dose?.surchargeChoice?.choice { surcharge(choice) }
            if form.carbGrams > 0, let open = form.dose?.openInsulin, let food = open.foodUnits, let total = open.totalUnits {
                Picker("Offenes Insulin", selection: Binding(get: { open.withRest }, set: { form.secondPart = $0 })) {
                    Text("Nur Essen \(model.units.number(food.value)) IE").tag(false)
                    Text("Mit Rest \(model.units.number(total.value)) IE").tag(true)
                }.pickerStyle(.segmented)
            }
            if let dose = form.dose { DoseHelpView(form: $form, dose: dose) }
            else if let message = form.preview?.dose.message { Text(message).foregroundStyle(.secondary) }
            else if loading { ProgressView().frame(maxWidth: .infinity) }
            if insulinOpen {
                HStack {
                    amount("Eigene IE", Binding(
                        get: { form.insulin.replacing(".", with: ",") }, set: { form.type(insulin: $0.replacing(",", with: ".")) }
                    ), "IE", .insulin)
                    if form.dose != nil {
                        Button("Zurück zum Vorschlag", systemImage: "arrow.uturn.backward") {
                            focus = nil
                            showInsulin = false
                            form.useRecommendation()
                        }.labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                    }
                }
            }
            doseChips
        }
        .card()
        // Numbers of the old input stay readable but do not look current. Only the fade is animated: an animation on
        // the whole card also moved the card's size and contents while it filled, most visibly behind the meal chat.
        // Calculated on this device the answer comes before the fade starts.
        .animation(stale ? .default.delay(0.2) : nil) { $0.opacity(stale ? 0.4 : 1) }
    }

    private func surcharge(_ choice: SurchargeOffer.Choice) -> some View {
        let units = model.units
        return VStack(alignment: .leading, spacing: 6) {
            Text("Zuschlag Fett/Eiweiß").font(.subheadline)
            Picker("Zuschlag für Fett und Eiweiß", selection: Binding(
                get: { choice.mode }, set: { surchargeMode = $0; form.surchargeMode = $0 })
            ) {
                Text("Fest" + (choice.staticMgdl.map { " \(units.glucose($0.value))" } ?? "")).tag("static")
                Text("Berechnet \(units.glucose(choice.fpeMgdl.value))").tag("fpe")
            }.pickerStyle(.segmented)
        }
    }

    // MARK: Sport and basal

    @ViewBuilder private var sportFields: some View {
        FlowLayout {
            ForEach(model.sportKinds, id: \.self) { kind in
                toggleChip(model.sportName(kind), "figure.run", on: form.sportKind == kind) { form.sportKind = kind }
            }
        }.card()
        VStack(alignment: .leading, spacing: 12) {
            bigField($form.duration, "min", .duration, label: "Dauer in Minuten")
            FlowLayout {
                ForEach([30, 45, 60, 90], id: \.self) { minutes in
                    Button("\(minutes)") {
                        form.duration = "\(minutes)"
                        focus = nil
                    }.chip(on: form.duration == "\(minutes)").accessibilityLabel("\(minutes) Minuten")
                }
            }
            FlowLayout {
                timeChip
                noteChip
            }
        }.card()
        SportEffectFields(effect: $form.sportEffect, kind: form.sportKind).card()
        timeAndNote
    }

    @ViewBuilder private var basalFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                bigField($form.basalUnits, "IE", .basal, label: "Basal in IE")
                Stepper("Basal", onIncrement: { stepBasal(0.5) }, onDecrement: { stepBasal(-0.5) }).labelsHidden()
            }
            FlowLayout {
                timeChip
                noteChip
            }
        }.card()
        timeAndNote
    }

    private func stepBasal(_ change: Double) {
        form.basalUnits = model.units.number(max(0, (EntryForm.number(form.basalUnits) ?? 0) + change))
    }

    // MARK: Server

    private func setDayType(_ value: String) {
        Task {
            do {
                try await model.call { try await $0.send("/api/analysis/day-type", ["day": .string(model.todayDay), "day_type": .string(value)]) }
                await model.changed()
                tick += 1
            } catch { self.error = model.message(error) }
        }
    }

    private func loadPreview() async {
        guard form.kind == .meal, !saving else { return }
        loading = true
        do {
            // Only the server needs a pause in the typing.
            if !model.calculatesHere { try await Task.sleep(for: .milliseconds(300)) }
            let asked = inputs
            let body = form.previewBody(day: model.todayDay, now: .now)
            let answer = try await model.preview(body)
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
        // On this device the new dose is there within a blink: a tap in between must not save the old one.
        guard !outdated || answered == inputs else { return }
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
    @State private var showBasis = false

    var body: some View {
        if let slider = dose.slider { chooser(slider) } else { options }
        ForEach(alerts, id: \.self) { Label($0, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.orange) }
        if !basis.isEmpty {
            DisclosureGroup("Berechnung", isExpanded: $showBasis) {
                VStack(alignment: .leading, spacing: 4) { ForEach(basis, id: \.self) { Text($0) } }
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }.font(.subheadline)
        }
    }

    @ViewBuilder private func chooser(_ slider: DoseSlider) -> some View {
        let units = model.units
        let zero = form.slider?.zero == true
        let typed = form.slider?.follow == false
        let chosen = typed ? form.insulinUnits : slider.units(form.slider)
        let split = zero ? nil : slider.firstPart(chosen, later: form.slider?.later)
        // Typed units with a split are the part given now; where the whole lands is then unknown.
        let land = form.insulin.isEmpty || (typed && split != nil) ? nil : slider.landing(chosen)
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(form.insulin.isEmpty ? "–" : units.number(chosen, digits: typed ? 2 : 1)).font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit().contentTransition(.numericText())
                    Text("IE").font(.title2).foregroundStyle(.secondary)
                }
                if typed { Text("eigene Eingabe").font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer()
            if let land {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("in 4 h").font(.caption).foregroundStyle(.secondary)
                    Text("≈ \(units.glucose(land[2]))").font(.title2.bold()).monospacedDigit().foregroundStyle(color(land[2]))
                    Text("meist \(units.glucose(land[1]))–\(units.glucose(land[3]))").font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        if let land { CorridorBar(land: land) }
        if slider.maxUnits.value > slider.minUnits.value {
            HStack(spacing: 12) {
                step("Weniger", "minus", to: chosen - 0.5, off: chosen <= slider.minUnits.value)
                VStack(spacing: 0) {
                    DoseTrack(slider: slider, units: zero ? slider.recommendedUnits.value : slider.units(form.slider, clamp: true)) {
                        form.slide(to: $0)
                    }
                    .opacity(zero ? 0.4 : 1)
                    HStack {
                        end(slider, slider.minUnits.value)
                        Spacer()
                        end(slider, slider.maxUnits.value)
                    }
                }
                step("Mehr", "plus", to: chosen + 0.5, off: chosen >= slider.maxUnits.value)
            }
            .sensoryFeedback(.selection, trigger: chosen)
        }
        if !typed, chosen > 0, let split { SplitBar(first: split, later: chosen - split, at: slider.laterAt) { form.divide(later: $0) } }
        FlowLayout {
            Button("Empfohlen \(units.number(slider.recommendedUnits.value)) IE") { form.useRecommendation() }
                .chip(on: !typed && chosen == slider.recommendedUnits.value)
            if zero || slider.recommendedUnits.value > 0 {
                Button("0 IE") { form.toggleZero() }.chip(on: zero).accessibilityLabel("Kein Insulin")
            }
        }
    }

    /// An end of the slider: its dose and where glucose is expected with it.
    private func end(_ slider: DoseSlider, _ value: Double) -> some View {
        Text("\(model.units.number(value)) IE" + (slider.landing(value).map { " → \(model.units.glucose($0[2]))" } ?? ""))
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
    }

    private func step(_ title: String, _ symbol: String, to units: Double, off: Bool) -> some View {
        Button { form.slide(to: units) } label: { Image(systemName: symbol).font(.headline).frame(width: 26, height: 26) }
            .accessibilityLabel(title)
            .buttonStyle(.bordered).buttonBorderShape(.circle).disabled(off)
    }

    private var options: some View {
        let units = model.units
        return ForEach(dose.options ?? []) { option in
            let on = form.doseChoice == option.variant
            Button { form.choose(option) } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(Self.names[option.variant] ?? option.variant).font(.headline)
                        Text(note(option)).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(units.number(option.units.value, digits: 2)) IE").font(.title2.bold()).monospacedDigit()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accentColor : .secondary)
                }
                .padding(12).background(on ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.1), in: .rect(cornerRadius: 16))
                .contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(!option.savable).sensoryFeedback(.selection, trigger: on)
        }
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
        "geplant \(model.units.number(option.plannedUnits?.value ?? 0)) IE" + (option.dueAt.map { " um \(Day.clock($0))" } ?? "")
    }

    /// What changes how the dose is to be read stays in sight.
    private var alerts: [String] {
        var lines: [String] = []
        if dose.glucoseFresh != true {
            lines.append(dose.glucoseAt.map { "BZ von \(Day.clock($0)) ist veraltet und nicht eingerechnet" } ?? "Kein aktueller BZ eingerechnet")
        }
        if dose.slider != nil, let part = dose.options?.first(where: { $0.variant == "split" }) { lines.append("2. Teil: " + secondPart(part)) }
        if let reason = dose.reason { lines.append(reason) }
        return lines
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
        if let sport = dose.activityChangeMgdl, sport.value != 0 { lines.append("Sport \(units.change(sport.value))" + insulin(dose.activityUnits)) }
        if let drift = dose.basalDrift, abs(drift.mgdl.value) >= 1 {
            lines.append("Basal-Drift in \(units.number(drift.minutes.value / 60, digits: 0)) h \(units.change(drift.mgdl.value))" + insulin(dose.correctionRest == nil ? drift.units : nil))
        }
        if let board = dose.onBoard, board.loweringUntil != nil || board.raisingUntil != nil {
            // The drift has its own line above.
            let lowering = board.loweringMgdl.value - max(-board.driftMgdl.value, 0)
            let raising = board.raisingMgdl.value - max(board.driftMgdl.value, 0)
            if lowering >= 0.5 || raising >= 0.5 {
                let suffix = dose.correctionRest == nil ? " · eingerechnet" : ""
                lines.append("Wirkt noch −\(units.glucose(lowering)) / +\(units.glucose(raising))" + suffix)
            }
        }
        if let rest = dose.correctionRest {
            lines.append("Korrektur mit \(rest.percent) % der Nettowirkung inkl. Drift: \(units.change(rest.appliedMgdl.value))")
        }
        return lines
    }
}

/// Divides a split between now and later; the total stays.
struct SplitBar: View {
    @Environment(AppModel.self) private var model
    /// When a saved entry was injected; the form's first part is now.
    var from: Date?
    let first: Double
    let later: Double
    let at: Date?
    let change: (Double) -> Void

    var body: some View {
        let total = first + later
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                part(from.map { "Um \(Day.clock($0))" } ?? "Jetzt", first)
                Spacer()
                part(at.map { "Um \(Day.clock($0))" } ?? "Später", later)
            }
            Slider(value: Binding(get: { first }, set: { change(total - $0) }), in: 0...total, step: 0.5) { Text("Aufteilung des Splits") }
                .accessibilityValue("jetzt \(model.units.number(first, digits: 2)) IE, später \(model.units.number(later, digits: 2)) IE")
        }
        .sensoryFeedback(.selection, trigger: first)
    }

    private func part(_ title: String, _ units: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text("\(model.units.number(units, digits: 2)) IE").font(.headline).monospacedDigit()
        }.font(.subheadline)
    }
}

/// Where glucose likely ends for the chosen dose, against the target zone: the mark is the expected value, the thick
/// bar holds every second case, the thin line 8 of 10. Colours and marks as on the web page (web/ui/dose.tsx).
struct CorridorBar: View {
    @Environment(AppModel.self) private var model
    let land: [Double]

    var body: some View {
        let low = model.settings?.settings.lowLimitMgdl.value ?? 70, high = model.settings?.settings.highLimitMgdl.value ?? 250
        VStack(spacing: 2) {
            GeometryReader { geometry in
                let x = { (value: Double) in Self.share(value) * geometry.size.width }
                ZStack(alignment: .leading) {
                    Rectangle().fill(.secondary.opacity(0.12))
                    Rectangle().fill(.red.opacity(0.2)).frame(width: x(low))
                    Rectangle().fill(.green.opacity(0.2)).frame(width: x(160) - x(90)).offset(x: x(90))
                    Capsule().fill(.secondary).frame(width: max(2, x(land[4]) - x(land[0])), height: 3).offset(x: x(land[0]))
                    Capsule().fill(.green.mix(with: .primary, by: 0.35)).frame(width: max(2, x(land[3]) - x(land[1])), height: 16)
                        .offset(x: x(land[1]))
                    Capsule().fill(.primary).stroke(.background, lineWidth: 1).frame(width: 5, height: 26).offset(x: x(land[2]) - 2.5)
                }
            }
            .frame(height: 32).clipShape(.rect(cornerRadius: 8))
            GeometryReader { geometry in
                ForEach([low, 90, 160, high], id: \.self) { value in
                    Text(model.units.glucose(value)).font(.caption2).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        .position(x: Self.share(value) * geometry.size.width, y: 7)
                }
            }
            .frame(height: 14)
        }
        .animation(.snappy, value: land)
        .accessibilityHidden(true)
    }

    private static func share(_ value: Double) -> Double { max(0, min(1, (value - 40) / 240)) }
}

/// The dose slider: its track shows where each dose leads, the flag marks the recommendation.
struct DoseTrack: View {
    @Environment(AppModel.self) private var model
    let slider: DoseSlider
    let units: Double
    let change: (Double) -> Void

    /// Half the system thumb: its centre never reaches the track's ends.
    private let inset = 18.5

    var body: some View {
        let low = slider.minUnits.value, high = slider.maxUnits.value
        let recommended = (slider.recommendedUnits.value - low) / (high - low)
        ZStack {
            GeometryReader { geometry in
                // The colours run where the thumb's centre does.
                let edge = inset / max(geometry.size.width, 1)
                Capsule().fill(track(from: edge, to: 1 - edge)).frame(height: 10).frame(maxHeight: .infinity)
                Capsule().fill(.blue).frame(width: 3, height: 24)
                    .position(x: inset + (geometry.size.width - 2 * inset) * max(0, min(1, recommended)), y: geometry.size.height / 2)
            }
            .allowsHitTesting(false)
            ClearSlider(value: units, range: low...high, change: change)
                .accessibilityLabel("Insulin in IE").accessibilityValue("\(model.units.number(units)) IE")
        }
        .frame(height: 40)
    }

    private func track(from start: Double, to end: Double) -> AnyShapeStyle {
        guard slider.landing(slider.minUnits.value) != nil else { return AnyShapeStyle(.secondary.opacity(0.25)) }
        let limit = model.settings?.settings.lowLimitMgdl.value ?? 70
        let stops = (0...20).map { step in
            let share = Double(step) / 20
            let dose = slider.minUnits.value + (slider.maxUnits.value - slider.minUnits.value) * share
            return Gradient.Stop(color: Self.color(slider.landing(dose)?[2] ?? 0, low: limit), location: share)
        }
        return AnyShapeStyle(LinearGradient(stops: stops, startPoint: UnitPoint(x: start, y: 0.5), endPoint: UnitPoint(x: end, y: 0.5)))
    }

    private static func color(_ mgdl: Double, low: Double) -> Color {
        mgdl < low ? .red : mgdl < 90 ? .red.opacity(0.5) : mgdl <= 160 ? .green.opacity(0.6) : mgdl <= 200 ? .yellow.opacity(0.7) : .orange
    }
}

/// The system slider without its own track. The thumb follows the finger, the dose moves in half units, and the thumb
/// settles on it when let go: snapping it on the way would swallow small movements.
private struct ClearSlider: UIViewRepresentable {
    let value: Double
    let range: ClosedRange<Double>
    let change: (Double) -> Void

    func makeUIView(context: Context) -> Control {
        let view = Control()
        view.minimumTrackTintColor = .clear
        view.maximumTrackTintColor = .clear
        view.addTarget(view, action: #selector(Control.moved), for: .valueChanged)
        view.addTarget(view, action: #selector(Control.settle), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return view
    }

    func updateUIView(_ view: Control, context: Context) {
        view.change = change
        let moved = view.minimumValue != Float(range.lowerBound) || view.maximumValue != Float(range.upperBound)
        view.minimumValue = Float(range.lowerBound)
        view.maximumValue = Float(range.upperBound)
        // Only a dose set elsewhere moves the thumb; `isTracking` is no sign that a finger is on it.
        guard moved || view.units != value else { return }
        view.units = value
        view.value = Float(value)
    }

    final class Control: UISlider {
        var change: (Double) -> Void = { _ in }
        var units = 0.0

        @objc func moved() {
            let low = Double(minimumValue)
            set(low + ((Double(value) - low) * 2).rounded() / 2)
        }
        @objc func settle() { setValue(Float(units), animated: true) }
        override func accessibilityIncrement() { set(units + 0.5); settle() }
        override func accessibilityDecrement() { set(units - 0.5); settle() }

        private func set(_ dose: Double) {
            let dose = max(Double(minimumValue), min(Double(maximumValue), dose))
            guard dose != units else { return }
            units = dose
            change(dose)
        }
    }
}
