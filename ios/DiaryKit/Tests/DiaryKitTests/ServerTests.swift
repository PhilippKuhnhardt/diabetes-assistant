import Foundation
import Testing
@testable import DiaryKit

/// Against tests/e2e/server.py (synthetic data); skipped unless DIARY_TEST_SERVER names it.
private let server = ProcessInfo.processInfo.environment["DIARY_TEST_SERVER"].flatMap(URL.init)

/// All tests that write to the one server, one after the other: an entry of one would count in another's forecast.
@Suite(.serialized) enum OnServer {}

extension OnServer {
@Suite(.enabled(if: server != nil), .serialized) struct ServerTests {
    let api = API(base: server!)

    private func day(_ offset: Int = 0) -> String {
        let style = Date.ISO8601FormatStyle(timeZone: TimeZone(identifier: "Europe/Berlin")!).year().month().day()
        return Date.now.addingTimeInterval(Double(offset) * 86400).formatted(style)
    }

    @Test func everyAnswerDecodes() async throws {
        let settings: SettingsView = try await api.get("/api/settings")
        #expect(settings.settings.sportEffectsMgdl["light_cardio"] != nil)
        let _: CurrentGlucose = try await api.get("/api/glucose/current")
        let _: PendingReview = try await api.get("/api/review/pending")
        let week: WeekView = try await api.get("/api/days/week", ["date": day()])
        #expect(week.days.count == 7)
        let summary: Summary = try await api.get("/api/summary", ["days": "7"], timeout: 120)
        #expect(summary.groups["lunch"]?.calculations.isEmpty == false)
        #expect(summary.suggestionDerivation?.tuning.isEmpty == false)
        #expect(summary.sportAnalysis?.kinds.isEmpty == false)
        #expect(summary.trend?.kinds["lunch"] != nil)
        #expect(summary.dayTypeRatio != nil)
        #expect(summary.night.nights?.isEmpty == false)
        let dishes: DishCatalog = try await api.get("/api/dishes")
        #expect(dishes.days > 0)
        let _: PreparedList = try await api.get("/api/prepared")
        for offset in -3...0 {
            let payload: DayPayload = try await api.get("/api/day", ["date": day(offset)])
            #expect(payload.day == day(offset))
        }
    }

    @Test func anEntryIsPreviewedSavedOnceAndDeleted() async throws {
        var form = EntryForm()
        form.carbs = "42"
        let body = form.previewBody(day: day(), now: .now)
        form.receive(try await api.post("/api/entry/preview", .object(body)), for: body)
        #expect(form.dose != nil)
        let save = JSONValue.object(form.saveBody(day: day(), now: .now))
        let saved: EntrySaved = try await api.post("/api/entry", save)
        let again: EntrySaved = try await api.post("/api/entry", save)
        #expect(saved.id == again.id)
        #expect(again.dayView.timeline.filter { $0.eventId == form.eventID }.count == 1)
        let id = try #require(saved.id)
        try await api.send("/api/treatment/delete", ["id": .string(id), "day": .string(saved.day)])
        let after: DayPayload = try await api.get("/api/day", ["date": saved.day])
        #expect(!after.timeline.contains { $0.id == id })
    }

    @Test func aWindowIsCountedSavedAndReset() async throws {
        let payload: DayPayload = try await api.get("/api/day", ["date": day(-1)])
        let meal = try #require(payload.meals.first)
        var draft = WindowDraft(meal: meal, limits: try #require(payload.windowLimits))
        draft.move(.end, to: draft.end.addingTimeInterval(-600))
        let window: [String: JSONValue] = [
            "meal_id": .string(meal.id), "day": .string(payload.day),
            "start": .string(Instant.text(draft.start)), "end": .string(Instant.text(draft.end)),
        ]
        let counted: WindowPreview = try await api.post("/api/analysis/window/preview", .object(window))
        #expect(counted.problem == nil)
        #expect(counted.carbsG.value > 0)
        try await api.send("/api/analysis/window", .object(window))
        let moved: DayPayload = try await api.get("/api/day", ["date": payload.day])
        #expect(moved.meals.first?.window.manual == true)
        try await api.send("/api/analysis/window", ["meal_id": .string(meal.id), "day": .string(payload.day), "reset": true])
    }

    @Test func aSettingChangedThroughTheFormIsStored() async throws {
        struct Raw: Decodable { let settings: [String: JSONValue] }
        let before: Raw = try await api.get("/api/settings")
        var form = SettingsForm(settings: before.settings, fields: [.init("split_delay_minutes", "Split", .number(whole: true))], units: Units())
        #expect(form.sports.contains { $0.key == "light_cardio" })
        let old = form.text["split_delay_minutes"]
        form.text["split_delay_minutes"] = "105"
        try await api.send("/api/settings", .object(try form.changes()))
        let after: Raw = try await api.get("/api/settings")
        #expect(after.settings["split_delay_minutes"] == .int(105))
        try await api.send("/api/settings", ["split_delay_minutes": .int(Int(old ?? "120") ?? 120)])
        for path in ["/api/notifications", "/api/places", "/api/backup", "/api/agent"] {
            let _: JSONValue = try await api.get(path)
        }
    }

    @Test func quickPicksDecode() async throws {
        let _: QuickPicks = try await api.post("/api/dishes/quick", ["position": .null])
    }

    @Test func theServersMessageReachesTheUser() async {
        await #expect { try await api.send("/api/entry/preview", ["day": "gestern"]) } throws: {
            if case APIError.server(let message, _) = $0 { !message.isEmpty } else { false }
        }
    }
}
}

/// Against a local test server started with an APP_PASSWORD.
private let locked = ProcessInfo.processInfo.environment["DIARY_TEST_LOCKED_SERVER"].flatMap(URL.init)

@Test(.enabled(if: locked != nil)) func signingInAndOut() async throws {
    let password = try #require(ProcessInfo.processInfo.environment["DIARY_TEST_PASSWORD"])
    let api = API(base: locked!)
    await #expect(throws: APIError.unauthorized) { let _: SettingsView = try await api.get("/api/settings") }
    #expect(try await api.login(password: "wrong") == .wrong)
    #expect(try await api.login(password: password) == .ok)
    let _: SettingsView = try await api.get("/api/settings")
    try await api.logout()
    await #expect(throws: APIError.unauthorized) { let _: SettingsView = try await api.get("/api/settings") }
}

/// Against a local test server whose model answers are faked.
private let agentServer = ProcessInfo.processInfo.environment["DIARY_TEST_AGENT_SERVER"].flatMap(URL.init)

@Test(.enabled(if: agentServer != nil)) func anEstimateIsMadeAndContinued() async throws {
    let api = API(base: agentServer!)
    let info: AgentInfo = try await api.get("/api/agent")
    #expect(info.available)
    let id = UUID().uuidString.lowercased()
    var job: AgentJob = try await api.post("/api/agent/estimate", ["request_id": .string(id), "text": "Pasta", "photos": []])
    while job.status == "running" {
        try await Task.sleep(for: .milliseconds(200))
        job = try await api.get("/api/agent/job", ["id": id])
    }
    let result = try #require(job.result)
    #expect(result.conversation.map(\.role) == ["user", "assistant"])
    let again: AgentSession = try await api.get("/api/agent/session", ["session_id": result.sessionId])
    #expect(again.session?.estimate?.carbsG == result.estimate.carbsG)
    let lost: AgentJob = try await api.get("/api/agent/job", ["id": UUID().uuidString])
    #expect(lost.status == "unknown")
}
