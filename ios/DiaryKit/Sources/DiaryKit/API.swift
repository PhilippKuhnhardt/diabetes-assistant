import Foundation

/// A call that failed. The first three got no usable answer: the entry may or may not have reached the server.
public enum APIError: Error, Equatable, Sendable {
    case offline, timeout, badResponse(Int)
    case unauthorized
    case server(message: String, code: String?)

    public var noAnswer: Bool {
        switch self {
        case .offline, .timeout, .badResponse: true
        default: false
        }
    }
}

public enum LoginResult: Sendable { case ok, wrong, wait }

/// The server's JSON API with the browser login: the session cookie lives in the app's cookie store,
/// the password is never kept.
public final class API: Sendable {
    public let base: URL
    private let session: URLSession

    public init(
        base: URL, configuration: URLSessionConfiguration = .default,
        retryDelays: [Duration] = [.milliseconds(500), .milliseconds(1500), .seconds(3)]
    ) {
        self.base = base
        self.retryDelays = retryDelays
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    public func get<T: Decodable>(_ path: String, _ query: [String: String] = [:], timeout: TimeInterval = 30)
        async throws -> T
    {
        try decode(await data(request(path, query, timeout: timeout)))
    }

    public func post<T: Decodable>(_ path: String, _ body: JSONValue, timeout: TimeInterval = 60) async throws -> T {
        var request = request(path, timeout: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try decode(await data(request))
    }

    @discardableResult
    public func send(_ path: String, _ body: JSONValue) async throws -> JSONValue { try await post(path, body) }

    public func bytes(_ path: String, _ query: [String: String]) async throws -> Data {
        try await data(request(path, query, timeout: 30))
    }

    /// What the device calculates with, unchanged for the core.
    public func device() async throws -> LocalCore { LocalCore(inputs: try await data(request("/api/device", timeout: 30))) }

    public func login(password: String) async throws -> LoginResult {
        var request = request("/login", timeout: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = password.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("password=\(safe)".utf8)
        let (_, response) = try await perform(request)
        let location = response.value(forHTTPHeaderField: "Location") ?? ""
        guard response.statusCode == 303 else { throw APIError.badResponse(response.statusCode) }
        if location.contains("error=wait") { return .wait }
        return location.contains("error") ? .wrong : .ok
    }

    public func logout() async throws {
        var request = request("/logout", timeout: 30)
        request.httpMethod = "POST"
        _ = try await perform(request)
    }

    private func request(_ path: String, _ query: [String: String] = [:], timeout: TimeInterval) -> URLRequest {
        var parts = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return URLRequest(url: parts.url!, timeoutInterval: timeout)
    }

    /// Waits before each further try of a request that never got through.
    let retryDelays: [Duration]

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var delays = retryDelays[...]
        while true {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw APIError.badResponse(0) }
                return (data, http)
            } catch let error as URLError {
                if Self.worthRetrying(error.code, method: request.httpMethod), let delay = delays.popFirst() {
                    try await Task.sleep(for: delay)
                    continue
                }
                switch error.code {
                case .cancelled: throw CancellationError()
                case .timedOut: throw APIError.timeout
                default: throw APIError.offline
                }
            }
        }
    }

    /// Opened again after a while, the first requests often fail at once: the network is not up yet, or the
    /// connection kept from before is gone (mark 2026-12-26: "Keine Verbindung zum Server" on every opening).
    /// Such a request is tried again. A lost connection may have delivered a POST already, so only a read
    /// is repeated then; the other errors mean the request never left the phone.
    static func worthRetrying(_ code: URLError.Code, method: String?) -> Bool {
        switch code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed:
            true
        case .networkConnectionLost, .secureConnectionFailed:
            (method ?? "GET") == "GET"
        default: false
        }
    }

    private func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await perform(request)
        if response.statusCode == 401 { throw APIError.unauthorized }
        if (200..<300).contains(response.statusCode) { return data }
        // Not our JSON: a proxy answered, e.g. 502 during a deploy.
        guard let body = try? JSONDecoder().decode(JSONValue.self, from: data), let message = body["error"]?.text
        else { throw APIError.badResponse(response.statusCode) }
        throw APIError.server(message: message, code: body["code"]?.text)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder.diary.decode(T.self, from: data) } catch {
            throw APIError.badResponse(200)
        }
    }
}

/// The login answers with a redirect whose target tells the result.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
