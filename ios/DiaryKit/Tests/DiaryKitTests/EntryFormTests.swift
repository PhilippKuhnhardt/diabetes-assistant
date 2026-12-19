import Foundation
import Testing
@testable import DiaryKit

private func preview(recommended: Double = 4, percent: String = "null", option: Double = 4) throws -> EntryPreview {
    let json = """
        {"day":"2026-12-19","basal_units":"0","dose":{"check":"abc","carbs_g":"50",
        "options":[{"variant":"normal","units":"\(option)","expected_mgdl":"120","savable":true}],
        "slider":{"min_units":"2.5","max_units":"6","recommended_units":"\(recommended)","normal_units":"4",
        "corridor_mgdl":[-60,-30,5,30,60],"expected_mgdl":"120","isf_mgdl_per_unit":"40",
        "first_percent":\(percent),"later_at":null,"later_units":null}}}
        """
    return try JSONDecoder.diary.decode(EntryPreview.self, from: Data(json.utf8))
}
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func form(_ answer: EntryPreview) -> EntryForm {
    var form = EntryForm()
    form.carbs = "50"
    form.receive(answer, for: form.previewBody(day: "2026-12-19", now: now))
    return form
}

@Test func instantsWithAnyFraction() {
    #expect(Instant.parse("2026-12-19T21:57:28.042168+00:00") != nil)
    #expect(Instant.parse("2026-12-19T17:20:00Z") == Instant.parse("2026-12-19T18:20:00+01:00"))
    #expect(Instant.parse("heute") == nil)
}

@Test func theRecommendationFillsTheDoseAndFollowsNewData() throws {
    var form = try form(preview())
    #expect(form.insulin == "4")
    form.receive(try preview(recommended: 4.5), for: form.previewBody(day: "2026-12-19", now: now + 60))
    #expect(form.insulin == "4.5")
}

@Test func aDraggedDoseStaysUntilTheInputChanges() throws {
    var form = try form(preview())
    form.slide(to: 3)
    form.receive(try preview(recommended: 5), for: form.previewBody(day: "2026-12-19", now: now + 60))
    #expect(form.insulin == "3")
    form.carbs = "60"
    form.receive(try preview(recommended: 5), for: form.previewBody(day: "2026-12-19", now: now + 60))
    #expect(form.insulin == "5")
}

@Test func typedUnitsAreNeverOverwritten() throws {
    var form = try form(preview())
    form.type(insulin: "7,5")
    form.carbs = "60"
    form.receive(try preview(recommended: 5), for: form.previewBody(day: "2026-12-19", now: now))
    #expect(form.insulin == "7,5")
    #expect(form.saveBody(day: "2026-12-19", now: now)["insulin"] == "7.5")
    form.dropPreview()
    #expect(form.insulin == "7,5")
}

@Test func aFailedPreviewLeavesNoSuggestedDose() throws {
    var form = try form(preview())
    form.dropPreview()
    #expect(form.insulin.isEmpty)
    #expect(form.dose == nil)
}

@Test func zeroAndBack() throws {
    var form = try form(preview())
    form.toggleZero()
    #expect(form.insulin == "0")
    form.toggleZero()
    #expect(form.insulin == "4")
}

@Test func aSplitGivesTheFirstPartNowAndSendsTheTotal() throws {
    let form = try form(preview(percent: "60"))
    #expect(form.insulin == "2.5")
    #expect(form.saveBody(day: "2026-12-19", now: now)["dose_total_units"] == 4.0)
}

@Test func theLandingMovesWithTheCorrectionFactor() throws {
    let slider = try #require(try preview().dose.slider)
    #expect(slider.landing(4) == [60, 90, 120, 150, 180])
    #expect(slider.landing(5)?[2] == 80)
}

@Test func aTappedOptionSendsItsCheck() throws {
    var form = try form(preview())
    form.choose(try #require(form.dose?.options?.first))
    #expect(form.saveBody(day: "2026-12-19", now: now)["dose_check"] == "abc")
    form.type(insulin: "3")
    #expect(form.saveBody(day: "2026-12-19", now: now)["dose_check"] == .null)
}

@Test func unreadableInputCannotBeSaved() {
    var form = EntryForm()
    #expect(!form.canSave)
    form.carbs = "50"
    #expect(form.canSave)
    form.insulin = "4,,5"
    #expect(!form.canSave)
}

@Test func unsentEntriesSurviveAndAreKeptOnce() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID())/unsent.json")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let store = UnsentStore(file: file)
    let entry = UnsentEntry(path: "/api/entry", payload: ["event_id": "a", "carbs": "50", "dose_check": "x"])
    try store.keep(entry)
    try store.keep(entry)
    #expect(try store.load() == [entry])
    #expect(entry.resend["dose_check"] == .null)
    #expect(entry.resend["carbs"] == "50")
    try store.drop("a")
    #expect(try store.load().isEmpty)
}

@Test func aFingerValueInMmolIsSentInMgdl() {
    var form = EntryForm()
    form.finger = "5,5"
    form.fingerInMmol = true
    #expect(form.previewBody(day: "2026-12-19", now: now)["finger_mgdl"] == 99.0)
}

@Test func unitsFollowTheSettings() {
    let locale = Locale(identifier: "de_DE")
    #expect(Units(glucose: "mmol", carbs: "ke", locale: locale).glucose(90) == "5,0")
    #expect(Units(glucose: "mgdl", carbs: "g", locale: locale).factor(1.25) == "8")
    #expect(Units(glucose: "mgdl", carbs: "be", locale: locale).factor(1) == "1,2")
    #expect(Units(glucose: "mgdl", carbs: "ke", locale: locale).change(-20) == "−20")
}

private let pasta = """
    {"items": [{"name": "Nudeln", "amount": "250 g", "carbs_g": 70, "fat_g": 2, "protein_g": 12}], "carbs_g": 80,
     "carbs_low_g": 30, "carbs_high_g": 130, "history_adjustment_g": 0, "fat_g": 20, "protein_g": 25,
     "certainty": "unsure", "fat_protein": false, "fast": true, "dish": {"id": null, "name": "Pasta", "new": true,
     "category": null, "hint": null}, "description": "Pasta mit Sahne", "reasoning": "", "question": ""}
    """

@Test func aTakenEstimateFillsTheFormScaledByItsPortion() throws {
    let estimate = try JSONDecoder.diary.decode(Estimate.self, from: Data(pasta.utf8))
    #expect(Portion(of: estimate, times: 1).kcal == 600)
    #expect(Portion.range(of: estimate) == 0.35...1.65)
    #expect(Portion.snap(1.02) == 1)
    #expect(Portion.snap(0.81) == 0.8)
    var form = EntryForm()
    form.take(estimate, session: "s1", portion: 0.5, certainty: .known, fast: false)
    let body = form.saveBody(day: "2026-12-19", now: now)
    #expect(form.carbs == "40")
    #expect(body["fat_g"] == 10.0)
    #expect(body["protein_g"] == 13.0)
    #expect(body["fpe_level"] == .null)
    #expect(body["agent_session"] == "s1")
    #expect(body["portion"] == 0.5)
    #expect(body["dish_name"] == "Pasta")
    form.estimate = nil
    #expect(form.saveBody(day: "2026-12-19", now: now)["fat_g"] == .null)
}

@Test func theChatDraftSurvivesForSixHours() throws {
    let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
    let store = ChatDraftStore(file: file)
    var draft = ChatDraft()
    draft.job = .init(text: "Porridge", photos: [Data([1, 2])])
    try store.save(draft)
    #expect(store.load()?.job == draft.job)
    #expect(store.load(now: .now.addingTimeInterval(7 * 3600)) == nil)
    try store.save(ChatDraft())
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func onlyNewWorkoutsOfAnAssignedTypeAreEntered() throws {
    func workout(_ type: Int, _ offset: Double) -> HealthWorkout {
        HealthWorkout(id: UUID(), type: type, start: now.addingTimeInterval(offset), end: now.addingTimeInterval(offset + 2700))
    }
    let gym = workout(50, 3600), walk = workout(52, 3600), old = workout(50, -7200), handled = workout(50, 9000)
    var rules = WorkoutImport()
    rules.kinds = [50: "gym"]
    rules.done = [handled.id]
    #expect(rules.due([gym]).isEmpty)
    rules.since = now
    #expect(rules.due([gym, walk, old, handled]) == [gym])
    let body = try #require(rules.form(for: gym)).saveBody(day: "2026-12-19", now: now)
    #expect(body["mode"] == "exercise")
    #expect(body["sport_kind"] == "gym")
    #expect(body["duration_minutes"] == "45")
    #expect(body["at"] == .string(Instant.text(gym.start)))
    #expect(body["event_id"] == .string(gym.id.uuidString.lowercased()))
}
