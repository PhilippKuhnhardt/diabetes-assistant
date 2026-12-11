use crate::common::*;
use serde_json::{Value, json};

#[test]
fn the_meal_slider_spans_three_quarters_to_one_fifth_more() {
    let range = call(
        "correction_scale.dose_range",
        json!({"normal_units": 8, "correction": false}),
    );
    close(&range["min_units"], "6");
    close(&range["max_units"], "9.5");
    close(&range["recommended_units"], "8");
    assert!(range.get("tempo").is_none());
    assert_eq!(range["corridor_mgdl"], json!([-81, -36, 0, 41, 87]));
}

#[test]
fn a_small_dose_still_gets_half_a_unit_of_span() {
    let range = call(
        "correction_scale.dose_range",
        json!({"normal_units": 1, "correction": false}),
    );
    close(&range["min_units"], "0");
    close(&range["max_units"], "1.5");
}

/// User decision 2026-12-11: a correction always recommends the dose help's normal dose (to the target);
/// the meal's rise no longer moves it to a slider end, whatever a caller still sends.
#[test]
fn the_correction_slider_always_recommends_the_normal_dose() {
    let range = call(
        "correction_scale.dose_range",
        json!({"normal_units": 3, "correction": true, "tempo": "slow"}),
    );
    close(&range["recommended_units"], "3");
    // ×0.6 = 1.8 but at least 1 IE less: 2; ×1.4 = 4.2 → 4.
    close(&range["min_units"], "2");
    close(&range["max_units"], "4");
    assert!(range.get("tempo").is_none());
    assert_eq!(range["corridor_mgdl"], json!([-70, -40, 0, 25, 60]));
}

#[test]
fn the_correction_corridor_widens_after_recent_insulin_and_unsure_carbs() {
    let corridor = |situation: Value| {
        call(
            "correction_scale.dose_range",
            json!({"normal_units": 2, "correction": true, "situation": situation}),
        )["corridor_mgdl"]
            .clone()
    };
    assert_eq!(
        corridor(json!({"minutes_since_insulin": 60, "unsure": false})),
        json!([-75, -40, 0, 45, 90])
    );
    assert_eq!(
        corridor(json!({"minutes_since_insulin": 60, "unsure": true})),
        json!([-65, -40, 0, 100, 165])
    );
    assert_eq!(
        corridor(json!({"minutes_since_insulin": 120, "unsure": true})),
        json!([-70, -40, 0, 25, 60])
    );
}

#[test]
fn the_situation_reads_the_last_dose_and_the_meals_certainty() {
    let mut unsure = meal("10:00", 60, "6");
    merge(&mut unsure, json!({"carbs_certainty": "unsure"}));
    let treatments = json!([unsure, correction("11:00", "1"), correction("13:00", "1")]);
    let situation = call(
        "correction_scale.situation",
        json!({"treatments": treatments, "now": at("12:00")}),
    );
    assert_eq!(
        situation,
        json!({"minutes_since_insulin": 60, "unsure": true})
    );
    let late = call(
        "correction_scale.situation",
        json!({"treatments": treatments, "now": at("17:31")}),
    );
    assert_eq!(late["unsure"], false);
    let empty = call(
        "correction_scale.situation",
        json!({"treatments": [], "now": at("12:00")}),
    );
    assert_eq!(
        empty,
        json!({"minutes_since_insulin": null, "unsure": false})
    );
}

/// User decision 2026-12-11: the expected value is the corridor's median, so it always lies inside "meist".
#[test]
fn the_corridor_is_centred_on_the_expected_value() {
    for (correction, situation) in [
        (false, Value::Null),
        (true, Value::Null),
        (true, json!({"minutes_since_insulin": 30, "unsure": false})),
        (true, json!({"minutes_since_insulin": 30, "unsure": true})),
    ] {
        let range = call(
            "correction_scale.dose_range",
            json!({"normal_units": 3, "correction": correction, "situation": situation}),
        );
        let corridor = range["corridor_mgdl"].as_array().unwrap();
        assert_eq!(corridor[2], json!(0));
        assert!(corridor[1].as_i64().unwrap() < 0 && corridor[3].as_i64().unwrap() > 0);
    }
}
