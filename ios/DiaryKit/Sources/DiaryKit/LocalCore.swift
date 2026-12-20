import DiabetesCore
import Foundation

/// The Rust core on the device (core/diabetes-core/src/device.rs): today, the forecast, the dose help and a save,
/// calculated from the inputs of GET /api/device plus the entries made here since. Swift only passes JSON on.
public struct LocalCore: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        /// The entry itself is wrong; the message is for the user.
        case invalid(String)
        /// Not computable here (inputs of another day, an unreadable answer): the server has to answer.
        case unusable(String)
    }

    /// Today with "Wirkt noch". `counted` names the pending entries it holds, by event id.
    public struct Today: Decodable, Sendable {
        public let day: DayPayload
        public let onBoard: OnBoard?
        public let counted: [String]
    }

    public struct Save: Decodable, Sendable {
        /// Why the tapped dose is no longer the current one; then nothing else is set.
        public let changed: String?
        public let saved: Saved?
        public let day: DayPayload?
        public let onBoard: OnBoard?
        public let counted: [String]?
    }

    /// What a save stores, as the server's answer names it.
    public struct Saved: Decodable, Sendable {
        public let kind: String?
        public let merged: EntrySaved.Merged?
        public let splitUnits: Num?
        public let insulin: Num?
        public let basal: BasalSaved?

        /// nil: a basal dose on its own.
        public init(_ saved: EntrySaved?) {
            (kind, merged, splitUnits) = (saved?.kind, saved?.merged, saved?.splitUnits)
            (insulin, basal) = (saved?.insulin, saved?.basal)
        }
    }

    public let inputs: Data
    private let device: String

    public init(inputs: Data) {
        self.inputs = inputs
        device = String(decoding: inputs, as: UTF8.self)
    }

    public func today(now: Date = .now, pending: [Pending] = []) throws -> Today {
        try call("device.view", now: now, pending: pending)
    }

    public func preview(_ form: [String: JSONValue], now: Date = .now, pending: [Pending] = []) throws -> EntryPreview {
        try call("device.preview", now: now, pending: pending, form: form)
    }

    public func save(_ entry: Pending, now: Date = .now, pending: [Pending] = []) throws -> Save {
        try call("device.save", now: now, pending: pending, path: entry.path, form: entry.payload)
    }

    /// The inputs are large and only the core reads them, so they go in as the server wrote them.
    private func call<T: Decodable>(
        _ name: String, now: Date, pending: [Pending], path: String = "", form: [String: JSONValue] = [:]
    ) throws -> T {
        func json(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
        let args = "{\"device\":\(device),\"now\":\(try json(Instant.text(now))),\"pending\":\(try json(pending)),"
            + "\"path\":\(try json(path)),\"payload\":\(try json(form))}"
        guard let answer = core_call(name, args, nil) else { throw Failure.unusable("no answer") }
        defer { core_free(answer) }
        let data = Data(bytesNoCopy: answer, count: strlen(answer), deallocator: .none)
        let result: Answer<T>
        do { result = try JSONDecoder.diary.decode(Answer<T>.self, from: data) } catch { throw Failure.unusable("\(error)") }
        if let ok = result.ok { return ok }
        let message = result.error ?? "internal error"
        throw message.hasPrefix("device: ") || message == "internal error" ? Failure.unusable(message) : .invalid(message)
    }
}

private struct Answer<T: Decodable>: Decodable {
    let ok: T?
    let error: String?
}

/// A request the server's inputs may not hold yet: an entry, a basal dose or a deletion.
public struct Pending: Codable, Hashable, Sendable {
    public let path: String
    public let payload: [String: JSONValue]

    public init(path: String, payload: [String: JSONValue]) {
        self.path = path
        self.payload = payload
    }
    public var id: String { (payload["event_id"] ?? payload["id"])?.text ?? "" }
}

/// One file of the app's support folder, readable only after the phone was unlocked once.
public struct DeviceFile: Sendable {
    private let file: URL
    public init(_ file: URL) { self.file = file }

    public func read() throws -> Data? {
        FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    }
    public func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        try data.write(to: file, options: options)
    }
    public func remove() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
