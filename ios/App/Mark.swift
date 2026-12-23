import DiaryKit
import SwiftUI
import UIKit

/// A moment the user marked (docs/features.md "Marks"): when, where in the app and its screenshot, taken at the tap,
/// before the sheet covers the screen.
struct MarkDraft: Identifiable {
    let id = UUID()
    let at = Date.now
    let screen: String
    let screenshot: UIImage?
}

/// The small flag beside the glucose and in the entry sheet: one tap keeps the moment, the sheet only asks for a note.
struct MarkButton: View {
    let screen: String
    @State private var draft: MarkDraft?

    var body: some View {
        Button { draft = MarkDraft(screen: screen, screenshot: Screenshot.take()) } label: {
            Image(systemName: "flag").foregroundStyle(.secondary)
        }
        .accessibilityLabel("Markieren")
        .sheet(item: $draft) { MarkSheet(draft: $0) }
    }
}

struct MarkSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let draft: MarkDraft
    @State private var note = ""
    @State private var withScreenshot = true
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Was ist passiert? (optional)", text: $note, axis: .vertical)
                        .lineLimit(3...8).focused($typing)
                } footer: {
                    Text("Markiert um \(Day.clock(draft.at)). Mit gehen die Seite, der Blutzucker und „Wirkt noch“. Claude schaut es sich gleich an.")
                }
                if let image = draft.screenshot {
                    Section {
                        Toggle("Screenshot mitsenden", isOn: $withScreenshot)
                        if withScreenshot {
                            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 280)
                                .clipShape(.rect(cornerRadius: 12)).frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .navigationTitle("Markieren")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Senden", systemImage: "paperplane.fill") {
                        model.mark(draft, note: note, screenshot: withScreenshot)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { typing = true }
    }
}

@MainActor
enum Screenshot {
    /// The whole window with every sheet on it, at twice the point size: enough to read, small enough to send.
    static func take() -> UIImage? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.compactMap(\.keyWindow).first else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
    }
}

extension AppModel {
    private var markFile: DeviceFile { DeviceFile(URL.applicationSupportDirectory.appending(path: "marks.json")) }

    /// Where the user is, in words: the tab and the day it shows.
    var screenName: String {
        switch tab {
        case .today: "Heute"
        case .history: "Verlauf" + (historyDay.map { " \($0)" } ?? "")
        case .analysis: "Analyse"
        case .more: "Mehr"
        }
    }

    /// Kept on the device first, then sent; a mark the server did not confirm goes again with the next refresh.
    /// Its id keeps the server from storing it or waking Claude twice.
    func mark(_ draft: MarkDraft, note: String, screenshot: Bool) {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let image = screenshot ? draft.screenshot?.jpegData(compressionQuality: 0.6) : nil
        let body: JSONValue = [
            "id": .string(draft.id.uuidString.lowercased()),
            "at": .string(Instant.text(draft.at)),
            "note": .optional(text.isEmpty ? nil : text),
            "screen": .string(draft.screen),
            "app_version": .string(version),
            "device": .string("\(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)"),
            "shown": [
                "glucose": wire(glucose),
                "on_board": wire(onBoard),
                "inputs_from": .optional(coreFrom.map(Instant.text)),
                "offline": .bool(offline),
                "unsent_entries": .int(unsent.count),
            ],
            "screenshot": .optional(image?.base64EncodedString()),
        ]
        do { try keepMarks(keptMarks() + [body]) } catch {
            notice = Notice(text: "Die Markierung konnte nicht auf dem Gerät gesichert werden.")
            return
        }
        toast = Notice(text: "Markiert")
        sendMarks()
    }

    /// Sends every kept mark, oldest first; the ones without an answer stay for the next try.
    func sendMarks() {
        Task {
            for body in keptMarks() {
                guard let id = body["id"]?.text else { continue }
                do {
                    try await call { try await $0.send("/api/marks", body) }
                    try? keepMarks(keptMarks().filter { $0["id"]?.text != id })
                } catch APIError.server(let message, _) {
                    // Refused for good: kept it would be refused again on every refresh.
                    try? keepMarks(keptMarks().filter { $0["id"]?.text != id })
                    notice = Notice(text: "Die Markierung wurde nicht angenommen: \(message)")
                } catch { return }
            }
        }
    }

    func forgetMarks() { try? markFile.remove() }

    private func keptMarks() -> [JSONValue] {
        (try? markFile.read()).flatMap { try? JSONDecoder().decode([JSONValue].self, from: $0) } ?? []
    }

    private func keepMarks(_ marks: [JSONValue]) throws {
        try marks.isEmpty ? markFile.remove() : markFile.write(JSONEncoder().encode(marks))
    }

    /// What a screen showed, in the server's own field names.
    private func wire(_ value: (some Encodable)?) -> JSONValue {
        guard let value, let data = try? JSONEncoder.diary.encode(value) else { return .null }
        return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
    }
}
