import DiaryKit
import SwiftUI

@main
struct DiaryApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.signedIn { MainView() } else { LoginView() }
            }
            .environment(model)
            .task(id: phase) { if phase == .active { await model.follow() } }
            .task(id: phase) {
                if phase == .active, ProcessInfo.processInfo.environment["STRIP"] == nil {
                    await model.health.enter(model)
                    await model.health.upload(model)
                }
            }
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    /// Opened once the tiles are gone: one sheet cannot replace another.
    @State private var picked: (kind: EntryKind, start: EntryStart)?

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Heute", systemImage: "drop.fill", value: AppTab.today) { TodayView() }
            Tab("Verlauf", systemImage: "calendar", value: AppTab.history) { HistoryView() }
                .badge(model.openDays.count)
            Tab("Analyse", systemImage: "chart.xyaxis.line", value: AppTab.analysis) { AnalysisView() }
            Tab("Mehr", systemImage: "ellipsis", value: AppTab.more) { MoreView() }
        }
        .glucoseAccessory()
        .toast($model.toast)
        // A tapped number is marked whole: typing replaces a filled-in dose instead of adding digits to it.
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            guard let field = note.object as? UITextField, field.keyboardType == .decimalPad else { return }
            Task { field.selectAll(nil) }
        }
        .sheet(isPresented: $model.quickAdd, onDismiss: { picked.map { model.enter($0.kind, start: $0.start) }; picked = nil }) {
            QuickAddView { picked = (kind: $0, start: $1) }
        }
        .sheet(item: $model.entryKind, onDismiss: model.entryClosed) { EntryView(kind: $0) }
        // "Vorkochen": the whole pot is estimated and kept for later meals; nothing is entered here.
        .sheet(isPresented: $model.preparing) {
            MealChatView(chat: model.prepareChat, at: nil, place: nil, surcharge: "static") { _, _ in }
        }
        .sheet(item: $model.editing, onDismiss: {
            if model.doseAfterEdit { model.enter(.meal, start: .dose) }
            model.doseAfterEdit = false
        }) { EditEntryView(target: $0) }
        .confirmationDialog(
            "Eintrag wirklich löschen?",
            isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }),
            titleVisibility: .visible, presenting: model.deleting
        ) { target in
            Button("Löschen", role: .destructive) { Task { await model.delete(target) } }
        } message: { target in
            Text("\(Day.clock(target.item.at)) \(target.item.title(in: target.day, model: model)), \(target.item.amounts(model.units))")
        }
        .alert(
            "Hinweis", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })
        ) {
            if let undo = model.notice?.undo { Button("Rückgängig", role: .destructive) { Task { await undo() } } }
            Button("OK", role: .cancel) {}
        } message: { Text(model.notice?.text ?? "") }
    }
}

struct LoginView: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var password = ""
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField("https://…", text: $address).urlInput()
                }
                Section {
                    SecureField("App-Passwort", text: $password).textContentType(.password).onSubmit(signIn)
                } footer: {
                    if let message { Text(message).foregroundStyle(.red) }
                }
                Button(action: signIn) { if busy { ProgressView() } else { Text("Anmelden") } }
                    .disabled(busy || address.isEmpty)
            }
            .navigationTitle("Diabetes-Tagebuch")
            .onAppear { address = model.serverAddress }
        }
    }

    private func signIn() {
        guard !busy else { return }
        busy = true
        Task {
            message = await model.signIn(address: address, password: password)
            password = ""
            busy = false
        }
    }
}
