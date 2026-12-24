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

@Test func onlyASuggestionIsMarkedForReplacing() throws {
    var form = try form(preview())
    #expect(form.followsSuggestion)
    form.type(insulin: "1")
    #expect(!form.followsSuggestion)
    form.type(insulin: "")
    #expect(form.followsSuggestion)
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

@Test func theRecommendationTakesTheDoseBack() throws {
    var form = try form(preview())
    form.slide(to: 3)
    form.useRecommendation()
    #expect(form.insulin == "4")
    form.type(insulin: "7")
    form.useRecommendation()
    #expect(form.insulin == "4")
    #expect(form.slider == nil)
    form.receive(try preview(recommended: 5), for: form.previewBody(day: "2026-12-19", now: now + 60))
    #expect(form.insulin == "5")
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
    #expect(estimate.late == nil)
    form.take(estimate, session: "s1", portion: 0.5, certainty: .known, fast: false, late: true)
    let body = form.saveBody(day: "2026-12-19", now: now)
    #expect(body["late"] == .bool(true))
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

private func workout(_ type: Int, _ source: String, _ app: String, from start: Double, minutes: Double) -> HealthWorkout {
    let start = now.addingTimeInterval(start * 60)
    return HealthWorkout(
        id: UUID(), type: type, start: start, end: start.addingTimeInterval(minutes * 60), source: source, app: app,
        device: "Watch", activeSeconds: minutes * 60, energyKcal: nil, averageHeartRate: nil, distanceMeters: nil)
}

private func session(_ kind: String, from start: Double, minutes: Int, notes: String = "") throws -> TimelineItem {
    let json = """
        {"id": "t", "at": "\(Instant.text(now.addingTimeInterval(start * 60)))", "kind": "exercise", "duration_minutes": \(minutes),
         "sport_kind": "\(kind)", "notes": "\(notes)", "fat_protein": false, "fast": false, "description": ""}
        """
    return try JSONDecoder.diary.decode(TimelineItem.self, from: Data(json.utf8))
}

@Test func workoutsMapToTheKindsTheUserChose() {
    let custom = ["own_1": "Ski"]
    func kind(_ type: Int, _ source: String, _ app: String) -> String? {
        WorkoutImport.kind(of: workout(type, source, app, from: 0, minutes: 30), custom: custom)
    }
    #expect(kind(50, "Strong", "com.example.strong") == "gym")
    #expect(kind(50, "Watch", "com.apple.health.1") == nil)
    #expect(kind(37, "Watch", "com.apple.health.1") == "jogging")
    #expect(kind(13, "Watch", "com.apple.health.1") == "light_cardio")
    #expect(kind(61, "Slopes", "com.example.slopes") == "own_1")
    #expect(kind(52, "Watch", "com.apple.health.1") == nil)
    #expect(kind(24, "WorkOutDoors", "com.example.outdoors") == nil)
}

@Test func onlyNewWorkoutsAreDueAndOnlyOnce() {
    let gym = workout(50, "Strong", "s", from: 10, minutes: 45), old = workout(50, "Strong", "s", from: -90, minutes: 45)
    let walk = workout(52, "Watch", "com.apple.health.1", from: 10, minutes: 45)
    var rules = WorkoutImport(since: now)
    #expect(rules.due([gym, old, walk], custom: [:]) == [gym])
    rules.done = [gym.id]
    #expect(rules.due([gym], custom: [:]).isEmpty)
    rules.done = []
    rules.on = false
    #expect(rules.due([gym], custom: [:]).isEmpty)
    let body = EntryForm(workout: gym, kind: "gym").saveBody(day: "2026-12-19", now: now)
    #expect(body["mode"] == "exercise")
    #expect(body["sport_kind"] == "gym")
    #expect(body["at"] == .string(Instant.text(gym.start)))
    #expect(body["event_id"] == .string(gym.id.uuidString.lowercased()))
}

@Test func aSessionTheUserEnteredIsNotEnteredAgain() throws {
    let gym = workout(50, "Strong", "s", from: 0, minutes: 45), bike = workout(13, "Watch", "com.apple.health.1", from: 46, minutes: 25)
    // Typed 20 minutes after the workout ended, as once in the user's diary.
    #expect(WorkoutImport.recorded(gym, kind: "gym", in: [try session("gym", from: 65, minutes: 60)]))
    #expect(!WorkoutImport.recorded(gym, kind: "gym", in: [try session("gym", from: 120, minutes: 60)]))
    // A gym entry typed ten minutes too long leaves the bike after it alone.
    #expect(!WorkoutImport.recorded(bike, kind: "light_cardio", in: [try session("gym", from: 0, minutes: 56)]))
    #expect(WorkoutImport.recorded(bike, kind: "light_cardio", in: [try session("gym", from: 0, minutes: 80)]))
    // Two workouts in a row from Apple Health are two sessions.
    let next = workout(50, "Strong", "s", from: 50, minutes: 30)
    #expect(!WorkoutImport.recorded(next, kind: "gym", in: [try session("gym", from: 0, minutes: 45, notes: "Apple Health")]))
}

@Test func heartRateBecomesOneAveragePerMinute() {
    let readings: [(at: Date, bpm: Double)] = [
        (now.addingTimeInterval(-10), 80), (now.addingTimeInterval(5), 100), (now.addingTimeInterval(50), 111),
        (now.addingTimeInterval(130), 140),
    ]
    #expect(HealthWorkout.perMinute(readings, from: now) == [[0, 106], [2, 140]])
}

@Test func workoutsAreSentInPartsWithTheDeletedOnesLast() throws {
    let workouts = (0..<45).map { workout(50, "Strong", "io.strongapp.strong", from: Double($0) * 120, minutes: 60) }
    let gone = UUID()
    let bodies = WorkoutUpload.bodies(workouts, deleted: [gone])
    #expect(bodies.count == 4)
    guard case .object(let first) = bodies[0], case .array(let sent) = first["workouts"],
        case .object(let one) = sent[0], case .object(let last) = bodies[3]
    else { Issue.record("unexpected shape"); return }
    #expect(sent.count == 20)
    #expect(one["id"] == .string(workouts[0].id.uuidString.lowercased()))
    #expect(one["source"] == "Strong")
    #expect(one["heart_rate"] == .array([]))
    #expect(last["deleted"] == .array([.string(gone.uuidString.lowercased())]))
    #expect(WorkoutUpload.bodies([], deleted: []).isEmpty)
}

@Test func aSplitDividedByHandKeepsItsTotal() throws {
    var form = try form(preview(percent: "60"))
    #expect(form.insulin == "2.5")
    form.divide(later: 3)
    #expect(form.insulin == "1")
    #expect(form.saveBody(day: "2026-12-19", now: now)["dose_total_units"] == .number(4))
    form.slide(to: 5)
    #expect(form.insulin == "2")
    form.useRecommendation()
    #expect(form.insulin == "2.5")
}

@Test func aQuickPickFillsTheDishAndItsCarbs() throws {
    let pick = try JSONDecoder.diary.decode(QuickPick.self, from: Data(#"{"dish_id":7,"name":"Porridge","reason":"frequent","carbs_g":55}"#.utf8))
    var form = EntryForm()
    form.take(pick)
    #expect(form.carbs == "55")
    #expect(form.saveBody(day: "2026-12-19", now: now)["dish_id"] == .int(7))
    form.carbs = ""
    #expect(form.saveBody(day: "2026-12-19", now: now)["dish_id"] == nil)
}

@Test func aSportEffectIsTypedAsADropAndSentAsAChange() {
    var form = EntryForm(kind: .exercise)
    form.duration = "45"
    var body = form.saveBody(day: "2026-12-19", now: now)
    #expect(body["sport_effect_mgdl"] == .null)
    #expect(body["sport_minutes"] == .null)
    form.sportEffect.mode = .own
    #expect(!form.canSave)
    form.sportEffect.drop = "40"
    form.sportEffect.ownMinutes = true
    form.sportEffect.hours = "1,5"
    body = form.saveBody(day: "2026-12-19", now: now)
    #expect(form.canSave)
    #expect(body["sport_effect_mgdl"] == "-40")
    #expect(body["sport_minutes"] == .int(90))
    form.sportEffect.mode = .none
    body = form.saveBody(day: "2026-12-19", now: now)
    #expect(body["sport_effect_mgdl"] == "0")
    #expect(body["sport_minutes"] == .null)
}

@Test func aWindowsHandlesKeepTheServersLimitsAndSnap() throws {
    let at = Date(timeIntervalSince1970: 1_797_000_000)
    func text(_ minutes: Double) -> String { Instant.text(at.addingTimeInterval(minutes * 60)) }
    let meal = try JSONDecoder.diary.decode(DayMeal.self, from: Data("""
        {"id":"m","source_id":"s","at":"\(text(0))","meal":"lunch","notes":"","review":{"open":[],"excludable":true},
         "calculation":{},"excluded":false,"vacation":false,
         "window":{"start":"\(text(0))","end":"\(text(180))","auto_start":"\(text(0))","auto_end":"\(text(180))","manual":false}}
        """.utf8))
    let limits = try JSONDecoder.diary.decode(
        WindowLimits.self, from: Data(#"{"lead_minutes":120,"lag_minutes":120,"min_minutes":30,"max_minutes":600}"#.utf8))
    var draft = WindowDraft(meal: meal, limits: limits)
    #expect(draft.isAutomatic)
    draft.move(.start, to: at.addingTimeInterval(-300 * 60))
    #expect(draft.start == at.addingTimeInterval(-120 * 60))
    draft.move(.end, to: at)
    #expect(draft.end == at.addingTimeInterval(30 * 60))
    draft.move(.end, to: at.addingTimeInterval(178 * 60), targets: [.init(at: at.addingTimeInterval(180 * 60), label: "Standardende")], tolerance: 300)
    #expect(draft.end == at.addingTimeInterval(180 * 60))
    #expect(draft.snapped?.label == "Standardende")
    draft.move(.start, to: at.addingTimeInterval(120 * 60))
    draft.move(.end, to: at.addingTimeInterval(130 * 60))
    #expect(draft.end == at.addingTimeInterval(150 * 60))
    draft.reset()
    #expect(draft.isAutomatic)
}

@Test func aShareOfADishCookedAheadIsRecordedWithTheEntry() throws {
    let taken = try JSONDecoder.diary.decode(PreparedTaken.self, from: Data("""
        {"session": "s2", "estimate": \(pasta), "carbs": 80, "portion": 1, "fat_g": 20, "protein_g": 25,
         "certainty": "unsure", "fat_protein": false, "fast": true, "late": false, "prepared": {"id": "p1", "share": 0.25}}
        """.utf8))
    var form = EntryForm()
    form.take(taken)
    #expect(form.carbs == "80")
    #expect(form.certainty == .unsure)
    let body = form.saveBody(day: "2026-12-19", now: now)
    #expect(body["agent_session"] == "s2")
    #expect(body["prepared_id"] == "p1")
    #expect(body["prepared_share"] == 0.25)
    let dish = try JSONDecoder.diary.decode(PreparedDish.self, from: Data("""
        {"id": "p1", "name": "Chili", "created_at": "2026-12-21T18:00:00Z", "description": "", "carbs_g": 75,
         "portions": 2, "weight_g": 600, "carbs_per_portion_g": 38, "carbs_per_100g": 12.5, "left_portions": 2,
         "left_g": 600, "certainty": "known", "fast": false, "late": true, "photo": null}
        """.utf8))
    #expect(dish.carbsPer100G == 12.5)
    #expect(dish.carbs(portions: 1.5) == 56)
    #expect(dish.carbs(grams: 200) == 25)
}

@Test func theDishCatalogDecodesWithItsMeals() throws {
    let catalog = try JSONDecoder.diary.decode(DishCatalog.self, from: Data("""
        {"days": 120, "categories": ["Mittag"], "dishes": [{"id": 3, "name": "Chili", "category": "Mittag",
         "archived": false, "count": 4, "typical_carbs": 60, "last_at": null, "hint": "4× eingetragen",
         "outcome": {"meals": 2, "valid": 1, "ratio": "1.12", "ratio_low": null, "ratio_high": null,
          "effective_carbs": null, "effective_low": null, "effective_high": null, "delta_mgdl": -12, "end_mgdl": 118},
         "history": [{"day": "2026-12-20", "meal": "lunch", "meal_id": "m1", "at": "2026-12-20T12:00:00Z",
          "dish_id": 3, "carbs_g": "60", "rapid_units": "6.5", "factor": "1.08", "g0_mgdl": "130",
          "g_end_mgdl": "118", "delta_mgdl": "-12", "excluded": false, "blocked_reason": null, "place": "Büro",
          "ratio": "0.95"}]}]}
        """.utf8))
    let dish = try #require(catalog.dishes.first)
    #expect(dish.outcome.deltaMgdl == -12)
    #expect(dish.history.first?.ratioText == "−5 %")
    #expect(dish.history.first?.rapidUnits == 6.5)
}

@Test func theAutomatikAlternativesKeepTheirSettingsChange() throws {
    let trade = try JSONDecoder.diary.decode(Derivation.Tradeoffs.self, from: Data("""
        {"meal_count": 12, "cloud": [{"below": 2, "above": 5, "variants": 3}],
         "current": {"lookback_days": 30, "half_life_days": "7", "percentile": "37.5", "surcharge_mgdl": "0", "below": 2,
          "in_range": 6, "above": 4, "median_abs_deviation": null, "median_glucose": "131", "changes": [], "variants": 1},
         "line": [{"lookback_days": 30, "half_life_days": "7", "percentile": "30", "surcharge_mgdl": "0", "below": 1,
          "in_range": 6, "above": 5, "median_abs_deviation": null, "median_glucose": "140", "changes": ["percentile"],
          "variants": 1, "delta_below": -1, "delta_above": 1, "delta_median_glucose": "9", "apply": {"auto_percentile": "30"}}]}
        """.utf8))
    #expect(trade.current.range.inRange == 6)
    #expect(trade.line.first?.changes == ["percentile"])
    #expect(trade.line.first?.apply == .object(["auto_percentile": "30"]))
}

@Test func aTimePickedByHandKeepsThePosition() {
    // places.rs decides whether the fix fits the entry time; the form must not drop it (mark 2026-12-23).
    var form = EntryForm()
    form.carbs = "9"
    form.position = Fix(lat: 50, lon: 8, accuracy: 20, at: now)
    form.chosenTime = now
    #expect(form.previewBody(day: "2026-12-19", now: now)["position"] != .null)
}
