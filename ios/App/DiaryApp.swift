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
            .task(id: phase) { if phase == .active { await model.health.enter(model) } }
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Heute", systemImage: "drop.fill", value: AppTab.today) { TodayView() }
            Tab("Verlauf", systemImage: "calendar", value: AppTab.history) { HistoryView() }
                .badge(model.pendingDays.count)
            Tab("Analyse", systemImage: "chart.xyaxis.line", value: AppTab.analysis) { AnalysisView() }
            Tab("Mehr", systemImage: "ellipsis", value: AppTab.more) { MoreView() }
        }
        .glucoseAccessory()
        .sheet(item: $model.entryKind, onDismiss: model.entryClosed) { EntryView(kind: $0) }
        .sheet(item: $model.editing, onDismiss: model.entryClosed) { EditEntryView(target: $0) }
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
