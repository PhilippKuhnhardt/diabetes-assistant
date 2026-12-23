import Foundation
import Testing

@testable import DiaryKit

private let stored: [String: JSONValue] = [
    "dose_target_mgdl": "100", "split_delay_minutes": 120, "auto_percentile": "37.5", "auto_lookback_days": 30,
    "day_types": true, "breakfast_end_minute": 660,
    "sport_effects_mgdl": ["jogging": 40, "gym": 40, "light_cardio": 20, "racing": -40],
    "sport_durations_minutes": ["jogging": 300, "gym": 300, "light_cardio": 300, "racing": 300],
    "sport_custom": [:], "sport_hidden": [],
]
private let fields: [SettingField] = [
    .init("dose_target_mgdl", "Zielwert", .glucose), .init("split_delay_minutes", "Split", .number(whole: true)),
    .init("auto_percentile", "Perzentil", .number(whole: false)), .init("auto_lookback_days", "Zeitraum", .days([8, 15, 30])),
    .init("day_types", "Tage", .toggle), .init("breakfast_end_minute", "Frühstück", .clock),
]
private let german = Units(locale: Locale(identifier: "de_DE"))

@Test func anUntouchedSettingsFormSendsNothing() throws {
    let form = SettingsForm(settings: stored, fields: fields, units: german)
    #expect(!form.changed)
    #expect(try form.changes().isEmpty)
    #expect(form.text["auto_percentile"] == "37,5")
}

@Test func aSettingsFormSendsOnlyWhatChanged() throws {
    var form = SettingsForm(settings: stored, fields: fields, units: german)
    form.text["auto_percentile"] = "40"
    form.text["split_delay_minutes"] = "90"
    form.flags["day_types"] = false
    form.clocks["breakfast_end_minute"] = Date(timeIntervalSince1970: 630 * 60)
    let body = try form.changes()
    #expect(body == ["auto_percentile": "40", "split_delay_minutes": .int(90), "day_types": false, "breakfast_end_minute": .int(630)])
    form.text["dose_target_mgdl"] = "hundert"
    #expect(throws: SettingsFormError.notANumber("Zielwert")) { try form.changes() }
}

@Test func glucoseSettingsAreTypedInMmolAndSentInMgdl() throws {
    var form = SettingsForm(settings: stored, fields: fields, units: Units(glucose: "mmol", locale: Locale(identifier: "de_DE")))
    #expect(form.text["dose_target_mgdl"] == "5,5")
    form.text["dose_target_mgdl"] = "6"
    #expect(try form.changes()["dose_target_mgdl"] == "108")
}

@Test func sportKindsAreSentWhole() throws {
    var form = SettingsForm(settings: stored, fields: [], units: german)
    #expect(form.sports.map(\.key) == ["jogging", "gym", "light_cardio", "racing"])
    form.addSport()
    form.sports[4].name = "Klettern"
    form.sports[1].shown = false
    form.sports[0].drop = "30"
    let body = try form.changes()
    #expect(body["sport_effects_mgdl"]?["jogging"] == "30")
    #expect(body["sport_effects_mgdl"]?["racing"] == .int(-40))
    #expect(body["sport_effects_mgdl"]?["own_1"] == "40")
    #expect(body["sport_custom"] == ["own_1": "Klettern"])
    #expect(body["sport_hidden"] == ["gym"])
    form.dropSport("own_1")
    form.dropSport("jogging")
    #expect(form.sports.count == 4)
}
