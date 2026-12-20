import Foundation

/// A save the server has not confirmed. It is kept before it is sent, so closing the app loses nothing. Without an
/// answer it stays until it is sent or discarded by hand, never sent again on its own; its event id keeps the
/// server from storing it twice (web/ui/unsent.tsx).
public struct UnsentEntry: Codable, Hashable, Identifiable, Sendable {
    public let path: String
    public let payload: [String: JSONValue]
    public let keptAt: Date
    public var id: String { payload["event_id"]?.text ?? "" }
    public var at: Date? { payload["at"]?.text.flatMap(Instant.parse) }

    public init(path: String, payload: [String: JSONValue], keptAt: Date = .now) {
        self.path = path
        self.payload = payload
        self.keptAt = keptAt
    }

    public var pending: Pending { Pending(path: path, payload: payload) }

    /// The tapped-dose check belonged to the moment of the tap; now the entry records what was injected.
    public var resend: JSONValue {
        .object(payload.merging(["dose_check": .null, "dose_shown": .null]) { $1 })
    }
}

public struct UnsentStore: Sendable {
    private let file: DeviceFile
    public init(file: URL) { self.file = DeviceFile(file) }

    public func load() throws -> [UnsentEntry] {
        try file.read().map { try JSONDecoder().decode([UnsentEntry].self, from: $0) } ?? []
    }
    /// The same event id replaces an older copy.
    public func keep(_ entry: UnsentEntry) throws { try write(load().filter { $0.id != entry.id } + [entry]) }
    public func drop(_ id: String) throws { try write(load().filter { $0.id != id }) }

    private func write(_ entries: [UnsentEntry]) throws { try file.write(JSONEncoder().encode(entries)) }
}
