import Foundation
import Testing
@testable import DiaryKit

@Test func theCoreIsLinkedAndItsErrorsAreTold() {
    let core = LocalCore(inputs: Data("{}".utf8))
    #expect { try core.today() } throws: {
        if case .unusable(let message)? = $0 as? LocalCore.Failure { message.hasPrefix("device: ") } else { false }
    }
}

@Test func keptAnswersAreReadAsTheServersWere() throws {
    struct Answer: Codable, Equatable { let dayStart: Date, unitsPerKe: Num, kinds: [String: Num] }
    let answer = Answer(dayStart: Date(timeIntervalSince1970: 1_790_000_000), unitsPerKe: 1.5, kinds: ["light_cardio": 60])
    #expect(try JSONDecoder.diary.decode(Answer.self, from: JSONEncoder.diary.encode(answer)) == answer)
}

/// Against tests/e2e/server.py, see ServerTests.
private let server = ProcessInfo.processInfo.environment["DIARY_TEST_SERVER"].flatMap(URL.init)

extension OnServer {
@Suite(.enabled(if: server != nil), .serialized) struct LocalCoreServerTests {
    let api = API(base: server!)
    private func day() -> String {
        Date.now.formatted(Date.ISO8601FormatStyle(timeZone: TimeZone(identifier: "Europe/Berlin")!).year().month().day())
    }

    @Test func theDeviceShowsWhatTheServerWillAnswer() async throws {
        let core = try await api.device()
        var form = EntryForm()
        form.carbs = "42"
        let body = form.previewBody(day: day(), now: .now)
        let here = try core.preview(body), there: EntryPreview = try await api.post("/api/entry/preview", .object(body))
        #expect(here.dose.options?.map(\.units) == there.dose.options?.map(\.units))
        #expect(here.dose.slider?.recommendedUnits == there.dose.slider?.recommendedUnits)

        form.receive(here, for: body)
        let entry = Pending(path: form.savePath, payload: form.saveBody(day: day(), now: .now))
        let before = try core.today(), kept = try core.save(entry)
        #expect(kept.counted == [form.eventID])
        #expect(!before.day.timeline.contains { $0.eventId == form.eventID })
        #expect(kept.day?.timeline.contains { $0.pending && $0.eventId == form.eventID } == true)

        let saved: EntrySaved = try await api.post(entry.path, .object(entry.payload))
        #expect((saved.kind, saved.insulin) == (kept.saved?.kind, kept.saved?.insulin ?? 0))
        let after = try await api.device().today(pending: [entry])
        #expect(after.day.timeline.filter { $0.eventId == form.eventID }.count == 1)
        #expect(abs((after.onBoard?.insulinUnits.value ?? 0) - (kept.onBoard?.insulinUnits.value ?? 9)) < 0.1)
        let id = try #require(saved.id)
        let without = try await api.device().today(pending: [Pending(path: "/api/treatment/delete", payload: ["id": .string(id)])])
        #expect(!without.day.timeline.contains { $0.eventId == form.eventID })
        try await api.send("/api/treatment/delete", ["id": .string(id), "day": .string(saved.day)])
    }

    @Test func aWrongEntryIsRefusedWithTheServersMessage() async throws {
        let core = try await api.device()
        var form = EntryForm()
        form.carbs = "5000"
        #expect { try core.save(Pending(path: form.savePath, payload: form.saveBody(day: day(), now: .now))) } throws: {
            if case .invalid? = $0 as? LocalCore.Failure { true } else { false }
        }
    }

    @Test func calculatingIsFast() async throws {
        let core = try await api.device()
        let body = EntryForm().previewBody(day: day(), now: .now)
        let time = try ContinuousClock().measure { for _ in 0..<10 { _ = try core.preview(body) } } / 10
        print("inputs \(core.inputs.count / 1024) KB, preview \(time)")
        #expect(time < .milliseconds(200))
    }
}
}
