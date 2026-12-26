import Foundation
import Testing
@testable import DiaryKit

/// Answers from a list, one per request: an error code fails the request, nil answers 200 with `{}`.
final class FlakyProtocol: URLProtocol {
    nonisolated(unsafe) static var answers: [URLError.Code?] = []
    nonisolated(unsafe) static var requests = 0
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let answer: URLError.Code? = Self.lock.withLock {
            Self.requests += 1
            return Self.answers.isEmpty ? nil : Self.answers.removeFirst()
        }
        if let code = answer {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct RetryTests {
    private func api(_ answers: [URLError.Code?]) -> API {
        FlakyProtocol.lock.withLock {
            FlakyProtocol.answers = answers
            FlakyProtocol.requests = 0
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FlakyProtocol.self]
        return API(base: URL(string: "https://diary.test")!, configuration: configuration, retryDelays: [.zero, .zero])
    }

    @Test func aReadIsTriedAgainAfterALostConnection() async throws {
        let api = api([.networkConnectionLost, .notConnectedToInternet])
        let _: JSONValue = try await api.get("/api/settings")
        #expect(FlakyProtocol.requests == 3)
    }

    @Test func noConnectionShowsAfterTheLastTry() async {
        let api = api([.notConnectedToInternet, .notConnectedToInternet, .notConnectedToInternet])
        await #expect(throws: APIError.offline) { let _: JSONValue = try await api.get("/api/settings") }
        #expect(FlakyProtocol.requests == 3)
    }

    @Test func aWriteThatMayHaveArrivedIsNotSentAgain() async {
        let api = api([.networkConnectionLost])
        await #expect(throws: APIError.offline) { try await api.send("/api/entry", ["carbs": 40]) }
        #expect(FlakyProtocol.requests == 1)
    }

    @Test func aWriteThatNeverLeftIsSentAgain() async throws {
        let api = api([.cannotConnectToHost])
        try await api.send("/api/entry", ["carbs": 40])
        #expect(FlakyProtocol.requests == 2)
    }
}
