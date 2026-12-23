import Charts
import DiaryKit
import SwiftUI

/// "Mehr": the connection, Apple Health, the settings and signing out.
struct MoreView: View {
    @Environment(AppModel.self) private var model
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            List {
                Section("Verbindung") {
                    LabeledContent("Server", value: URL(string: model.serverAddress)?.host() ?? "—")
                    LabeledContent("Nightscout", value: model.settings.map { $0.connected ? "verbunden" : "nicht verbunden" } ?? "—")
                    LabeledContent("Zeitzone", value: model.settings?.travel.current ?? "—")
                }
                if model.health.available {
                    NavigationLink { HealthSettingsView() } label: { Label("Apple Health", systemImage: "heart.fill") }
                }
                NavigationLink { SettingsList() } label: { Label("Einstellungen", systemImage: "gearshape") }
                Button("Abmelden", role: .destructive) { confirm = true }
            }
            .navigationTitle("Mehr")
            .confirmationDialog("Abmelden?", isPresented: $confirm) {
                Button("Abmelden", role: .destructive) { Task { await model.signOut() } }
            }
        }
    }
}
