import DiaryKit
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// "Essen einschätzen": photos, voice and words in, the agent's estimate out. "Übernehmen" only fills the
/// entry form; nothing is saved here.
struct MealChatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Bindable var chat: MealChat
    let at: Date?
    let place: Int?
    /// The entry form's surcharge choice, which "Nur eintragen" saves with.
    let surcharge: String
    let onTake: (Estimate, String) -> Void
    /// "Nur eintragen" handed the meal to the server: the entry form closes too.
    /// nil for a saved meal ("Nachbessern"): there is nothing to enter any more.
    var onFired: (() -> Void)?
    @State private var voice = VoiceNote()
    @State private var transcribing = false
    @State private var picking = false
    @State private var camera = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var confirmReset = false
    /// "Vorkochen": how many portions the pot holds and, optionally, what it weighs.
    @State private var portions = "2"
    @State private var weight = ""
    @State private var saving = false
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) { bubbles }.padding()
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { footer.padding().background(.bar) }
            .navigationTitle(chat.prepare ? "Vorkochen" : "Essen")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .principal) { GlucoseBadge() }
                if !chat.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Neu beginnen", systemImage: "arrow.counterclockwise") { confirmReset = true }
                    }
                }
            }
            .confirmationDialog("Fotos, Text und Einschätzung verwerfen?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Verwerfen", role: .destructive) { chat.reset() }
            }
            .alert("Hinweis", isPresented: Binding(get: { chat.error != nil }, set: { if !$0 { chat.error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(chat.error ?? "") }
            .photosPicker(isPresented: $picking, selection: $picked, maxSelectionCount: max(1, chat.photoRoom), matching: .images)
            .onChange(of: picked) { loadPicked() }
            #if os(iOS)
            .fullScreenCover(isPresented: $camera) {
                CameraView { image in
                    if let data = image.jpegData(compressionQuality: 0.95) { add(data) }
                }.ignoresSafeArea()
            }
            #endif
            .task { await chat.open(model) }
            .onChange(of: phase) { if phase != .active { chat.keep() } }
            .onDisappear {
                voice.stop(discard: true)
                chat.keep()
            }
        }
    }

    // MARK: Conversation

    @ViewBuilder private var bubbles: some View {
        if chat.loading { ProgressView().frame(maxWidth: .infinity) }
        if chat.info?.available == false {
            Label("Der Essens-Agent ist nicht eingerichtet. Wähle in den Einstellungen der WebApp Anbieter und Modell.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        } else if chat.conversation.isEmpty && chat.job == nil && !chat.loading {
            Text(chat.prepare
                ? "Vorkochen: den ganzen Topf schätzen lassen, z. B. „500 g Reis roh, 2 Dosen Kidneybohnen“. Später trägst du davon portionsweise ein."
                : "Foto, Sprache oder Text, z. B. „Porridge wie immer, dazu eine Banane“.").foregroundStyle(.secondary)
        }
        let last = chat.conversation.lastIndex { $0.role == "assistant" }
        ForEach(Array(chat.conversation.enumerated()), id: \.offset) { index, row in
            if row.role == "user" {
                userBubble(text: row.text ?? "") {
                    ForEach(row.photos ?? [], id: \.self) { SentPhoto(session: chat.session ?? "", number: $0) }
                }
            } else { answer(row, latest: index == last) }
        }
        if let job = chat.job {
            userBubble(text: job.text) {
                ForEach(Array(job.photos.enumerated()), id: \.offset) { PhotoThumb(data: $0.element) }
            }.opacity(0.6)
            HStack { ProgressView(); Text("Schätzt …").foregroundStyle(.secondary) }
        }
    }

    private func userBubble(text: String, @ViewBuilder photos: () -> some View) -> some View {
        VStack(alignment: .trailing) {
            HStack { photos() }
            if !text.isEmpty {
                Text(text).padding(12).background(Color.accentColor.opacity(0.18), in: .rect(cornerRadius: 16))
            }
        }.frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func answer(_ row: ChatRow, latest: Bool) -> some View {
        let units = model.units
        func grams(_ value: Double?) -> String { units.number(value ?? 0, digits: 0) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(grams(row.carbsG)) g").font(latest ? .title2.bold() : .headline)
                if row.carbsLowG != nil {
                    Text("\(grams(row.carbsLowG))–\(grams(row.carbsHighG)) g").foregroundStyle(.secondary)
                }
            }
            if latest {
                if let reasoning = row.reasoning, !reasoning.isEmpty { Text(reasoning) }
                if let question = row.question, !question.isEmpty { Text(question).bold() }
                if let estimate = chat.estimate { details(estimate) }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
        .opacity(latest ? 1 : 0.6)
    }

    @ViewBuilder private func details(_ estimate: Estimate) -> some View {
        let units = model.units
        if let dish = estimate.dish {
            Text("Gericht: \(dish.name)" + (dish.new ? " (neu)" : "")).font(.subheadline)
            if let hint = dish.hint { Text(hint).font(.footnote).foregroundStyle(.secondary) }
        }
        if let grams = estimate.historyAdjustmentG, grams != 0 {
            Text("Darin \(grams > 0 ? "+" : "−")\(units.number(abs(grams), digits: 0)) g aus dem Verlauf des Gerichts.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if !estimate.items.isEmpty {
            DisclosureGroup("\(estimate.items.count) Posten") {
                ForEach(Array(estimate.items.enumerated()), id: \.offset) { _, item in
                    LabeledContent {
                        Text("\(units.number(item.carbsG, digits: 0)) g")
                    } label: {
                        Text(item.name)
                        if !item.amount.isEmpty { Text(item.amount) }
                    }
                }
            }
        }
        if let lookups = estimate.lookups, !lookups.isEmpty {
            DisclosureGroup("\(lookups.count) nachgeschlagen") {
                ForEach(lookups, id: \.self) { Text($0).font(.footnote).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        // Only web addresses: the list comes from the model's search.
        ForEach((estimate.sources ?? []).filter { $0.url.hasPrefix("https://") }, id: \.self) { source in
            if let url = URL(string: source.url) {
                Link(source.title.flatMap { $0.isEmpty ? nil : $0 } ?? url.host() ?? source.url, destination: url).font(.footnote)
            }
        }
    }

    // MARK: Input

    @ViewBuilder private var footer: some View {
        VStack(spacing: 12) {
            // While typing the keyboard needs the room.
            if let estimate = chat.estimate, !typing, !chat.ready { pick(estimate) }
            if !chat.photos.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(Array(chat.photos.enumerated()), id: \.offset) { index, photo in
                            PhotoThumb(data: photo).overlay(alignment: .topTrailing) {
                                Button("Foto \(index + 1) entfernen", systemImage: "xmark.circle.fill") { chat.removePhoto(at: index) }
                                    .labelStyle(.iconOnly).foregroundStyle(.white, .black.opacity(0.6)).padding(4)
                            }
                        }
                    }
                }
            }
            HStack(alignment: .bottom) {
                Menu {
                    #if os(iOS)
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button("Foto aufnehmen", systemImage: "camera") { camera = true }
                    }
                    #endif
                    Button("Aus Fotos wählen", systemImage: "photo.on.rectangle") { picking = true }
                } label: { Label("Foto hinzufügen", systemImage: "camera.fill").labelStyle(.iconOnly).font(.title2).padding(6) }
                    .disabled(chat.photoRoom == 0)
                TextField(chat.session != nil ? "Ergänzen oder korrigieren" : chat.prepare ? "Was kochst du? Zutaten oder der ganze Topf" : "Was und wie viel?",
                    text: $chat.text, axis: .vertical)
                    .lineLimit(1...5).focused($typing).padding(10)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 18))
                if chat.info?.transcribeAvailable == true {
                    Button(voice.recording ? "Aufnahme beenden" : "Sprechen", systemImage: voice.recording ? "stop.circle.fill" : "mic.fill", action: toggleVoice)
                        .labelStyle(.iconOnly).font(.title2).padding(6)
                        .foregroundStyle(voice.recording ? .red : .accentColor).disabled(transcribing)
                }
            }
            if voice.recording || transcribing {
                Text(voice.recording ? "Aufnahme läuft …" : "Wird transkribiert …").font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Button(action: main) { Text(mainTitle).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || saving || (chat.estimate == nil && !chat.ready))
                // Saves without the form: the server estimates and enters the meal without insulin on its own.
                if onFired != nil, !chat.prepare {
                    Button("Nur eintragen", action: fire)
                        .buttonStyle(.bordered)
                        .disabled(busy || (chat.estimate == nil && !chat.ready))
                }
            }
            .controlSize(.large)
        }
    }

    private func pick(_ estimate: Estimate) -> some View {
        let units = model.units
        let values = Portion(of: estimate, times: chat.portion)
        let range = Portion.range(of: estimate)
        let more = [
            values.fat.map { "\(units.number($0, digits: 0)) g Fett" }, values.protein.map { "\(units.number($0, digits: 0)) g Eiweiß" },
            values.kcal.map { "\(units.number($0, digits: 0)) kcal" },
        ].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(units.number(values.carbs, digits: 0)) g").font(.title.bold()).monospacedDigit()
                Text(chat.portion == 1 ? "Schätzung" : "\(units.number(chat.portion, digits: 2))× der Schätzung").foregroundStyle(.secondary)
                Spacer()
                if chat.portion != 1 { Button("1×") { chat.portion = 1 }.buttonStyle(.bordered).controlSize(.small) }
            }
            Text(more.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            Slider(value: Binding(get: { chat.portion }, set: { chat.portion = Portion.snap($0) }), in: range) {
                Text("Portion")
            } minimumValueLabel: {
                Text("\(units.number(range.lowerBound, digits: 2))×").font(.caption)
            } maximumValueLabel: { Text("\(units.number(range.upperBound, digits: 2))×").font(.caption) }
            Picker("KH-Sicherheit", selection: $chat.certainty) {
                ForEach(Certainty.allCases, id: \.self) { Text($0.name).tag($0) }
            }.pickerStyle(.segmented)
            Toggle("Wirkt schnell", isOn: $chat.fast)
            Toggle("Spätanstieg", isOn: $chat.late)
            if chat.prepare {
                LabeledContent("Portionen im Topf") {
                    TextField("2", text: $portions).decimalInput().multilineTextAlignment(.trailing).frame(maxWidth: 80)
                }
                LabeledContent("Gewicht gesamt") {
                    HStack(spacing: 4) {
                        TextField("optional", text: $weight).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 100)
                        Text("g").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// Words or photos not sent yet go first, so a tap never takes the older estimate over without them.
    private var mainTitle: String {
        if chat.job != nil { return "Schätzt …" }
        guard let estimate = chat.estimate else { return "Einschätzen" }
        if chat.ready { return "Nachtrag senden" }
        let grams = model.units.number(Portion(of: estimate, times: chat.portion).carbs, digits: 0)
        return chat.prepare ? "\(grams) g für später aufheben" : "\(grams) g übernehmen"
    }

    private var busy: Bool {
        chat.job != nil || chat.loading || chat.info?.available != true || voice.recording || transcribing
    }

    private func fire() {
        typing = false
        Task {
            if await chat.fire(model, at: at, place: place, surcharge: surcharge) {
                dismiss()
                onFired?()
            }
        }
    }

    private func main() {
        typing = false
        if chat.prepare, chat.estimate != nil, !chat.ready {
            saving = true
            Task {
                if await chat.savePrepared(model, portions: portions, weight: weight) {
                    model.toast = Notice(text: "Für später aufgehoben")
                    dismiss()
                }
                saving = false
            }
        } else if let estimate = chat.estimate, let session = chat.session, !chat.ready {
            onTake(estimate, session)
            dismiss()
        } else { chat.send(model, at: at, place: place) }
    }

    private func toggleVoice() {
        if voice.recording { return voice.stop() }
        Task {
            do {
                let allowed = try await voice.start { audio in
                    transcribing = true
                    Task {
                        await chat.transcribe(audio, model)
                        transcribing = false
                    }
                }
                if !allowed { chat.error = "Das Mikrofon ist nicht freigegeben. Du kannst es in den iOS-Einstellungen unter „Tagebuch“ erlauben." }
            } catch { chat.error = "Die Aufnahme konnte nicht gestartet werden." }
        }
    }

    private func loadPicked() {
        let items = picked
        guard !items.isEmpty else { return }
        picked = []
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self) { add(data) } else {
                    chat.error = "Foto konnte nicht gelesen werden"
                }
            }
        }
    }

    private func add(_ data: Data) {
        guard let small = PhotoFile.jpeg(data) else {
            chat.error = "Foto konnte nicht gelesen werden"
            return
        }
        chat.add(small)
    }
}

enum PhotoFile {
    /// A JPEG of at most 1568 pixels a side, upright and without the photo's location or other metadata.
    static func jpeg(_ data: Data, side: Int = 1568) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let result = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(target) ? result as Data : nil
    }
    static func image(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 320,
            ] as CFDictionary)
        }
    }
}

struct PhotoThumb: View {
    let data: Data
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } else { Color.secondary.opacity(0.2) }
        }
        .frame(width: 84, height: 84).clipShape(.rect(cornerRadius: 12))
        .task(id: data) { image = PhotoFile.image(data) }
    }
}

struct SentPhoto: View {
    @Environment(AppModel.self) private var model
    let session: String
    let number: Int
    @State private var data: Data?

    var body: some View {
        Group {
            if let data { PhotoThumb(data: data) } else {
                Image(systemName: "photo").frame(width: 84, height: 84).background(.quaternary, in: .rect(cornerRadius: 12))
            }
        }
        .accessibilityLabel("Foto \(number + 1)")
        // Without it the placeholder stays; the estimate does not depend on the picture being shown.
        .task(id: "\(session)#\(number)") {
            data = try? await model.call { try await $0.bytes("/api/agent/photo", ["session": session, "n": String(number)]) }
        }
    }
}

#if os(iOS)
struct CameraView: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let view: CameraView
        init(_ view: CameraView) { self.view = view }
        func imagePickerController(
            _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage { view.onImage(image) }
            view.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { view.dismiss() }
    }
}
#endif
