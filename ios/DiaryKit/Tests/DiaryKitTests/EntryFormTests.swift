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
