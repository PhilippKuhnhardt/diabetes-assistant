import AVFoundation
import DiaryKit
import Foundation
import Observation

/// The meal chat's state. It outlives its sheet: a message on its way keeps being asked for, and what was
/// typed, photographed or answered comes back until the meal is saved or the chat is started over.
@MainActor @Observable
final class MealChat: Identifiable {
    private(set) var info: AgentInfo?
    private(set) var session: String?
    private(set) var sentPhotos = 0
    private(set) var estimate: Estimate?
    private(set) var conversation: [ChatRow] = []
    private(set) var job: ChatDraft.Turn?
    private(set) var loading = false
    var text = ""
    private(set) var photos: [Data] = []
    var portion = 1.0
    var certainty = Certainty.known
    var fast = false
    var late = false
    var error: String?

    private static let savedMeal = "meal-chat-"
    private let store: ChatDraftStore
    /// A saved meal whose estimate goes on ("Nachbessern"), by its entry's event id.
    private let event: String?
    /// What the entry already says: the first message when it has no estimate yet.
    private let given: String
    private var savedSession: String?
    private var restored = false
    private var waiting: Task<Void, Never>?

    /// "Vorkochen": the agent estimates the whole pot, which is kept for later meals instead of filling a form.
    let prepare: Bool

    init(event: String? = nil, text: String = "", prepare: Bool = false) {
        (self.event, given, self.prepare) = (event, text, prepare)
        let file = prepare ? "meal-chat-prepare.json" : event.map { "\(Self.savedMeal)\($0).json" } ?? "meal-chat.json"
        store = ChatDraftStore(file: .applicationSupportDirectory.appending(path: file))
    }

    /// Keeps the pot with how many portions it holds and, optionally, its weight (POST /api/prepared).
    func savePrepared(_ model: AppModel, portions: String, weight: String) async -> Bool {
        guard let session, estimate != nil else { return false }
        func number(_ text: String) -> Double? { Double(text.replacing(",", with: ".").trimmingCharacters(in: .whitespaces)) }
        guard let count = number(portions) else {
            error = "Bitte die Portionen im Topf angeben"
            return false
        }
        let body: JSONValue = [
            "session_id": .string(session), "portion": .number(portion), "certainty": .string(certainty.rawValue),
            "fast": .bool(fast), "late": .bool(late), "portions": .number(count), "weight_g": .optional(number(weight)),
        ]
        do {
            let list: PreparedList = try await model.call { try await $0.post("/api/prepared", body) }
            model.takePrepared(list)
            reset()
            return true
        } catch {
            self.error = model.message(error)
            return false
        }
    }

    var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty }
    var isEmpty: Bool { session == nil && job == nil && !ready }
    var photoRoom: Int {
        max(0, min((info?.limits.photos ?? 10) - photos.count, (info?.limits.sessionPhotos ?? 20) - sentPhotos - photos.count))
    }

    /// On opening: whether the agent is set up, and once per launch what the draft kept.
    func open(_ model: AppModel) async {
        do {
            info = try await model.call { try await $0.get("/api/agent") }
            guard !restored else { return }
            loading = true
            defer { loading = false }
            if event != nil { ChatDraftStore.purge(in: .applicationSupportDirectory, prefix: Self.savedMeal) }
            guard isEmpty, let draft = store.load() else {
                if let event {
                    let answer: AgentSession = try await model.call { try await $0.get("/api/agent/session", ["event_id": event]) }
                    if let earlier = answer.session, earlier.canContinue, let estimate = earlier.estimate {
                        take(session: earlier.sessionId, photos: earlier.photos, estimate, earlier.conversation)
                        savedSession = earlier.sessionId
                    } else if text.isEmpty { text = given }
                }
                restored = true
                return
            }
            if let id = draft.session {
                let answer: AgentSession = try await model.call { try await $0.get("/api/agent/session", ["session_id": id]) }
                if let earlier = answer.session, earlier.canContinue, let estimate = earlier.estimate {
                    take(session: earlier.sessionId, photos: earlier.photos, estimate, earlier.conversation)
                    portion = draft.portion ?? portion
                    certainty = draft.certainty ?? certainty
                    fast = draft.fast ?? fast
                    late = draft.late ?? late
                }
            }
            restored = true
            text = draft.text
            photos = draft.photos
            if let turn = draft.job {
                job = turn
                wait(for: turn, posted: nil, model)
            }
        } catch is CancellationError {
        } catch { self.error = model.message(error) }
    }

    func add(_ photo: Data) {
        guard photoRoom > 0 else {
            error = "Keine weiteren Fotos möglich"
            return
        }
        photos.append(photo)
        keep()
    }

    func removePhoto(at index: Int) {
        photos.remove(at: index)
        keep()
    }

    /// The message shows at once; a failed one comes back into the field.
    func send(_ model: AppModel, at: Date?, place: Int?) {
        guard job == nil, ready else { return }
        let turn = ChatDraft.Turn(text: text.trimmingCharacters(in: .whitespacesAndNewlines), photos: photos)
        job = turn
        text = ""
        photos = []
        keep()
        var body: [String: JSONValue] = [
            "request_id": .string(turn.id), "text": .string(turn.text), "at": .string(Instant.text(at ?? .now)),
            "place_id": .optional(place),
            "photos": .array(turn.photos.map { .string("data:image/jpeg;base64," + $0.base64EncodedString()) }),
        ]
        if let session { body["session_id"] = .string(session) }
        if prepare { body["prepare"] = true }
        let request = JSONValue.object(body)
        waiting = Task {
            var posted: AgentJob?
            do {
                posted = try await model.call { try await $0.post("/api/agent/estimate", request, timeout: 120) }
            } catch let error as APIError where error.noAnswer {
                // It may still have arrived: asking for it tells.
            } catch {
                giveBack(turn, model.message(error))
                return
            }
            await answer(to: turn, posted: posted, model)
        }
    }

    /// "Nur eintragen": the server estimates (or takes the estimate shown) and saves the meal without insulin on its
    /// own, so the chat closes at once (web/ui/agent-chat.tsx `fireAndForget`). true once the server has the turn.
    func fire(_ model: AppModel, at: Date?, place: Int?, surcharge: String) async -> Bool {
        guard job == nil else { return false }
        let saveOnly = !ready
        guard !saveOnly || (estimate != nil && session != nil) else {
            error = "Erst beschreiben oder fotografieren"
            return false
        }
        let turn = ChatDraft.Turn(text: text.trimmingCharacters(in: .whitespacesAndNewlines), photos: photos)
        var options: [String: JSONValue] = ["surcharge_mode": .string(surcharge), "place_id": .optional(place)]
        if saveOnly {
            options.merge(["portion": .number(portion), "certainty": .string(certainty.rawValue), "fast": .bool(fast), "late": .bool(late)]) { $1 }
        }
        var body: [String: JSONValue] = [
            "request_id": .string(turn.id), "text": .string(turn.text), "at": .string(Instant.text(at ?? .now)),
            "place_id": .optional(place), "save_entry": .object(options),
            "photos": .array(turn.photos.map { .string("data:image/jpeg;base64," + $0.base64EncodedString()) }),
        ]
        if let session { body["session_id"] = .string(session) }
        loading = true
        defer { loading = false }
        var state: AgentJob?
        do {
            state = try await model.call { try await $0.post("/api/agent/estimate", .object(body), timeout: 60) }
        } catch let failure as APIError where failure.noAnswer {
            // It may still have arrived: only a turn the server has may close the chat.
            state = try? await model.call { try await $0.get("/api/agent/job", ["id": turn.id]) }
        } catch {
            self.error = model.message(error)
            return false
        }
        switch state?.status {
        case "running", "done":
            model.fired(FiredTurn(turn: turn, session: session))
            reset()
            return true
        case "error":
            error = state?.error ?? Self.lost
        default:
            error = Self.lost
        }
        return false
    }

    /// A turn sent with "Nur eintragen" that failed comes back, unless the chat holds something else by now.
    func restore(_ fired: FiredTurn, _ model: AppModel) async {
        await open(model)
        guard isEmpty else { return }
        text = fired.turn.text
        photos = fired.turn.photos
        if let id = fired.session,
            let answer: AgentSession = try? await model.call({ try await $0.get("/api/agent/session", ["session_id": id]) }),
            let earlier = answer.session, earlier.canContinue, let estimate = earlier.estimate
        {
            take(session: earlier.sessionId, photos: earlier.photos, estimate, earlier.conversation)
        }
        keep()
    }

    private func wait(for turn: ChatDraft.Turn, posted: AgentJob?, _ model: AppModel) {
        waiting?.cancel()
        waiting = Task { await answer(to: turn, posted: posted, model) }
    }

    /// A locked phone loses the open request, but the server works on and keeps the answer, so it is asked for.
    private func answer(to turn: ChatDraft.Turn, posted: AgentJob?, _ model: AppModel) async {
        var state = posted
        let giveUp = Date.now.addingTimeInterval(15 * 60)
        while !Task.isCancelled {
            switch state?.status {
            case "done":
                guard let result = state?.result else { return giveBack(turn, Self.lost) }
                job = nil
                take(session: result.sessionId, photos: result.photos, result.estimate, result.conversation)
                return keep()
            case "error": return giveBack(turn, state?.error ?? Self.lost)
            case "unknown": return giveBack(turn, Self.lost)
            default: break
            }
            if Date.now > giveUp { return giveBack(turn, Self.lost) }
            do {
                try await Task.sleep(for: .seconds(2))
                state = try await model.call { try await $0.get("/api/agent/job", ["id": turn.id]) }
            } catch is CancellationError { return } catch APIError.unauthorized { return } catch { state = nil }
        }
    }

    private static let lost = "Keine Antwort angekommen, bitte erneut senden"

    private func giveBack(_ turn: ChatDraft.Turn, _ message: String) {
        guard !Task.isCancelled else { return }
        job = nil
        if text.isEmpty { text = turn.text }
        photos = turn.photos + photos
        error = message
        keep()
    }

    private func take(session: String, photos: Int, _ estimate: Estimate, _ rows: [ChatRow]) {
        self.session = session
        sentPhotos = photos
        self.estimate = estimate
        conversation = rows
        portion = estimate.portion ?? 1
        certainty = estimate.certainty
        fast = estimate.fast
        late = estimate.late ?? false
    }

    /// Writes the draft. Not before it was read, or an empty chat would overwrite it.
    func keep() {
        guard restored else { return }
        // Only looked at: the server has the estimate, and the entry its text.
        if event != nil, job == nil, photos.isEmpty, session == savedSession, text.isEmpty || text == given { return discard() }
        var draft = ChatDraft()
        draft.session = session
        draft.text = text
        draft.photos = photos
        draft.job = job
        if session != nil {
            (draft.portion, draft.certainty, draft.fast, draft.late) = (portion, certainty, fast, late)
        }
        do { try store.save(draft) } catch { self.error = "Der Entwurf konnte nicht auf dem Gerät gesichert werden." }
    }

    /// The saved meal holds everything now.
    func discard() { try? store.save(ChatDraft()) }

    /// Signed out: the draft on the device stays and is read again at the next opening.
    func stop() {
        waiting?.cancel()
        clear()
        restored = false
    }

    func reset() {
        waiting?.cancel()
        clear()
        restored = true
        keep()
    }

    private func clear() {
        (session, estimate, job, error) = (nil, nil, nil, nil)
        (conversation, photos, text, sentPhotos) = ([], [], "", 0)
        (portion, certainty, fast, late) = (1, .known, false, false)
    }

    func transcribe(_ audio: Data, _ model: AppModel) async {
        do {
            let body: JSONValue = ["audio": .string(audio.base64EncodedString()), "format": "wav"]
            let heard: Transcript = try await model.call { try await $0.post("/api/agent/transcribe", body, timeout: 180) }
            if heard.text.isEmpty { error = "Nichts verstanden" } else {
                text = [text.trimmingCharacters(in: .whitespacesAndNewlines), heard.text].filter { !$0.isEmpty }.joined(separator: " ")
                keep()
            }
        } catch is CancellationError {
        } catch { self.error = model.message(error) }
    }
}

/// A voice note as 16 kHz mono WAV, which every transcription model reads. Ends by itself after two minutes.
@MainActor @Observable
final class VoiceNote {
    private(set) var recording = false
    private var recorder: AVAudioRecorder?
    private var limit: Task<Void, Never>?
    private var finished: ((Data) -> Void)?
    private let file = URL.temporaryDirectory.appending(path: "voice-note.wav")

    /// False when the microphone is not allowed.
    func start(_ finished: @escaping (Data) -> Void) async throws -> Bool {
        guard await AVAudioApplication.requestRecordPermission() else { return false }
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.record)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        let recorder = try AVAudioRecorder(url: file, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
        guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
        self.recorder = recorder
        self.finished = finished
        recording = true
        limit = Task {
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            stop()
        }
        return true
    }

    func stop(discard: Bool = false) {
        guard recording else { return }
        limit?.cancel()
        recorder?.stop()
        recorder = nil
        recording = false
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        let audio = try? Data(contentsOf: file)
        try? FileManager.default.removeItem(at: file)
        if !discard, let audio { finished?(audio) }
        finished = nil
    }
}

/// A turn sent with "Nur eintragen", kept until its outcome is known.
struct FiredTurn: Codable, Sendable {
    let turn: ChatDraft.Turn
    let session: String?
}
