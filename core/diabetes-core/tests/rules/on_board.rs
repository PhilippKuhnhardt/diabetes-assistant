use crate::common::*;
use serde_json::{Value, json};

fn curve(entries: Value) -> Vec<Vec<f64>> {
    serde_json::from_value(call("on_board.stomach", json!({"entries": entries}))).unwrap()
}

#[test]
fn forty_grams_alone_are_half_absorbed_after_about_an_hour() {
    let curves = curve(json!([[at("12:00"), 40]]));
    let alone = &curves[0];
    // Nothing reaches the stomach in the first quarter hour.
    assert!(alone[15] < 0.02);
    assert!((0.45..0.55).contains(&alone[60]));
    assert!(alone[180] > 0.95);
    assert!(alone.windows(2).all(|pair| pair[0] <= pair[1]));
}

#[test]
fn a_second_meal_slows_the_first() {
    let alone = &curve(json!([[at("12:00"), 40]]))[0];
    let shared = curve(json!([[at("12:00"), 40], [at("12:30"), 80]]));
    assert!(shared[0][90] < alone[90]);
    assert_eq!(shared[1].len(), shared[0].len());
    // An empty entry counts as done.
    assert_eq!(curve(json!([[at("12:00"), 0]]))[0][0], 1.0);
    assert!(curve(json!([])).is_empty());
}

#[test]
fn stomach_grams_are_what_a_new_entry_joins() {
    let treatments = json!([
        meal("11:00", 60, "6"),
        sport("11:30", 30, "gym"),
        carbs_only("12:30", 20)
    ]);
    let left = call(
        "on_board.stomach_grams",
        json!({"treatments": treatments, "now": at("12:00")}),
    );
    between(&left, "15", "40");
    let none = call(
        "on_board.stomach_grams",
        json!({"treatments": [meal("11:00", 60, "6")], "now": at("23:00")}),
    );
    close(&none, "0");
}

#[test]
fn a_carb_row_without_a_curve_digests_alone() {
    let row = json!({"at": at("12:00"), "grams": 40});
    close(
        &call(
            "on_board.carb_left",
            json!({"row": row, "moment": at("11:00")}),
        ),
        "1",
    );
    between(
        &call(
            "on_board.carb_left",
            json!({"row": row, "moment": at("13:00")}),
        ),
        "0.45",
        "0.55",
    );
    between(
        &call(
            "on_board.carb_left",
            json!({"row": row, "moment": at("23:00")}),
        ),
        "0",
        "0.001",
    );
}

#[test]
fn attached_rows_share_one_curve_origin() {
    let rows = call(
        "on_board.attach_stomach",
        json!({"rows": [{"at": at("12:00"), "grams": 40}, {"at": at("12:30"), "grams": 20}]}),
    );
    assert_eq!(rows[1]["origin"], utc("12:00"));
    let row = rows[1].clone();
    between(
        &call(
            "on_board.carb_left",
            json!({"row": row, "moment": at("13:00")}),
        ),
        "0.5",
        "0.95",
    );
    assert_eq!(
        call("on_board.attach_stomach", json!({"rows": []})),
        json!([])
    );
}

#[test]
fn the_surcharge_fades_linearly() {
    close(
        &call("on_board.surcharge_remaining", json!({"minutes": -5})),
        "1",
    );
    close(
        &call("on_board.surcharge_remaining", json!({"minutes": 150})),
        "0.5",
    );
    close(
        &call(
            "on_board.surcharge_remaining",
            json!({"minutes": 90, "duration": 360}),
        ),
        "0.75",
    );
    close(
        &call("on_board.surcharge_remaining", json!({"minutes": 400})),
        "0",
    );
}

#[test]
fn sport_fades_linearly_after_its_end() {
    close(
        &call("on_board.sport_remaining", json!({"minutes_after_end": 0})),
        "1",
    );
    close(
        &call(
            "on_board.sport_remaining",
            json!({"minutes_after_end": 60, "duration": 120}),
        ),
        "0.5",
    );
    close(
        &call(
            "on_board.sport_remaining",
            json!({"minutes_after_end": 500}),
        ),
        "0",
    );
}

fn sport_settings() -> Value {
    settings(json!({"sport_effects_mgdl": {"gym": 120, "race": -60},
                    "sport_durations_minutes": {"gym": 240}}))
}

#[test]
fn a_sessions_effect_and_duration_come_from_its_kind_or_its_own_value() {
    let gym = sport("10:00", 60, "gym");
    let args = |overrides: Value| json!({"item": gym, "settings": sport_settings(), "overrides": overrides});
    close(&call("on_board.sport_effect", args(json!({}))), "120");
    close(
        &call("on_board.sport_effect", args(json!({"sport-10:00": 50}))),
        "50",
    );
    close(&call("on_board.sport_minutes", args(json!({}))), "240");
    close(
        &call("on_board.sport_minutes", args(json!({"sport-10:00": 90}))),
        "90",
    );
    let walk = json!({"item": sport("10:00", 30, "walk"), "settings": sport_settings()});
    close(&call("on_board.sport_effect", walk.clone()), "0");
    close(&call("on_board.sport_minutes", walk), "300");
}

#[test]
fn the_share_of_a_session_between_two_moments() {
    let share = call(
        "on_board.sport_share",
        json!({"item": sport("10:00", 60, "gym"), "start": at("11:00"), "end": at("12:00"),
               "duration": 120}),
    );
    close(&share, "0.5");
}

#[test]
fn the_band_widens_with_what_still_acts() {
    assert_eq!(
        call(
            "on_board.forecast_band",
            json!({"lowering_mgdl": 100, "raising_mgdl": 60})
        ),
        json!(["105", "95"])
    );
    assert_eq!(
        call(
            "on_board.forecast_band",
            json!({"lowering_mgdl": 30, "raising_mgdl": 10})
        ),
        json!(["75", "65"])
    );
    assert_eq!(
        call(
            "on_board.forecast_band",
            json!({"lowering_mgdl": 10, "raising_mgdl": 5})
        ),
        json!(["65", "40"])
    );
    assert_eq!(
        call(
            "on_board.forecast_band",
            json!({"lowering_mgdl": 0, "raising_mgdl": 0})
        ),
        json!(["35", "30"])
    );
    assert_eq!(
        call(
            "on_board.forecast_band",
            json!({"lowering_mgdl": -10, "raising_mgdl": 0})
        ),
        json!(["35", "30"])
    );
}

fn sources(treatments: Value, now: &str, extra: Value) -> Value {
    let mut args = json!({"treatments": treatments, "now": at(now), "settings": sport_settings()});
    merge(&mut args, extra);
    call("on_board.sources", args)
}

#[test]
fn sources_collect_doses_carbs_and_fresh_meals() {
    let treatments = json!([
        meal("11:00", 60, "6"),
        correction("11:30", "1"),
        meal("05:00", 30, "3")
    ]);
    let found = sources(
        treatments,
        "12:00",
        json!({"carb_factors": [[at("11:00"), "1.5"]]}),
    );
    let doses = found["doses"].as_array().unwrap();
    // The 05:00 dose is older than the insulin acts (6 h 10 min).
    assert_eq!(doses.len(), 2);
    close(&doses[0]["mgdl_per_unit"], "40");
    let carbs = found["carbs"].as_array().unwrap();
    // Only entries with a factor count, valued at factor × KF / 10 per gram.
    assert_eq!(carbs.len(), 1);
    close(&carbs[0]["mgdl_per_gram"], "6");
    assert_eq!(found["fresh_meals"], json!([utc("11:00")]));
    assert!(found["surcharges"].as_array().unwrap().is_empty());
}

#[test]
fn a_duplicate_record_counts_once() {
    let treatments = json!([correction("11:30", "1"), correction("11:30", "1")]);
    assert_eq!(
        sources(treatments, "12:00", json!({}))["doses"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    let unnamed = json!([{"at": at("11:30"), "eventType": "Bolus", "insulin": 1},
                         {"at": at("11:30"), "eventType": "Bolus", "insulin": 1}]);
    assert_eq!(
        sources(unnamed, "12:00", json!({}))["doses"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
}

#[test]
fn the_place_factor_scales_carbs_and_surcharge() {
    let treatments = json!([meal("11:00", 60, "6")]);
    let found = sources(
        treatments,
        "12:00",
        json!({"carb_factors": [[at("11:00"), 1]], "scales": ["1.5"], "surcharge_mgdl": 80}),
    );
    close(&found["carbs"][0]["mgdl_per_gram"], "6");
    let plain = sources(
        json!([meal("11:00", 60, "6")]),
        "12:00",
        json!({"surcharge_mgdl": 80}),
    );
    let (scaled, unscaled) = (
        num(&found["surcharges"][0]["mgdl"]),
        num(&plain["surcharges"][0]["mgdl"]),
    );
    assert_eq!(scaled, unscaled * dec("1.5"));
}

#[test]
fn each_entry_carries_the_surcharge_its_carbs_add() {
    let mut fat = meal("11:00", 30, "3");
    merge(&mut fat, json!({"fat_protein": true}));
    let found = sources(
        json!([fat, carbs_only("11:30", 20)]),
        "12:00",
        json!({"surcharge_mgdl": 80, "fat_surcharge_mgdl": 120}),
    );
    let rows = found["surcharges"].as_array().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0]["fat"], true);
    close(&rows[0]["minutes"], "360");
    close(&rows[1]["minutes"], "300");
    assert!(num(&rows[0]["mgdl"]) > num(&rows[1]["mgdl"]));
    // A calculated fat/protein surcharge replaces the static one.
    let mut own = meal("11:00", 60, "6");
    merge(&mut own, json!({"surcharge": {"mgdl": 60, "minutes": 270}}));
    let found = sources(json!([own]), "12:00", json!({"surcharge_mgdl": 80}));
    close(&found["surcharges"][0]["minutes"], "270");
    // Past its time a surcharge is gone.
    let old = sources(
        json!([meal("05:00", 60, "6")]),
        "12:00",
        json!({"surcharge_mgdl": 80}),
    );
    assert!(old["surcharges"].as_array().unwrap().is_empty());
}

#[test]
fn a_large_meal_carries_a_longer_size_surcharge() {
    let found = sources(
        json!([meal("11:00", 120, "12")]),
        "12:00",
        json!({"surcharge_mgdl": 80}),
    );
    let rows = found["surcharges"].as_array().unwrap();
    assert_eq!(rows.len(), 2);
    close(&rows[0]["mgdl"], "80");
    close(&rows[0]["minutes"], "300");
    // (120 − 80) g × 1 mg/dL over 6 h.
    close(&rows[1]["mgdl"], "40");
    close(&rows[1]["minutes"], "360");
    let small = sources(
        json!([meal("11:00", 80, "8")]),
        "12:00",
        json!({"surcharge_mgdl": 80}),
    );
    assert_eq!(small["surcharges"].as_array().unwrap().len(), 1);
    // Still acting after the meal surcharge has ended.
    let late = sources(
        json!([meal("06:30", 120, "12")]),
        "12:00",
        json!({"surcharge_mgdl": 80}),
    );
    let rows = late["surcharges"].as_array().unwrap();
    assert_eq!(rows.len(), 1);
    close(&rows[0]["minutes"], "360");
}

#[test]
fn a_meal_marked_late_rises_from_ninety_minutes_to_five_hours() {
    let mut pasta = meal("11:00", 60, "6");
    merge(&mut pasta, json!({"late": true}));
    // A second late entry soon after (the second plate) belongs to the same meal.
    let mut second = carbs_only("11:40", 20);
    merge(&mut second, json!({"late": true}));
    let found = sources(
        json!([pasta, second]),
        "11:50",
        json!({"surcharge_mgdl": 80}),
    );
    let rows: Vec<&Value> = found["surcharges"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|row| !row["delay"].is_null())
        .collect();
    assert_eq!(rows.len(), 1);
    close(&rows[0]["mgdl"], "90");
    close(&rows[0]["delay"], "90");
    close(&rows[0]["minutes"], "210");
    let late_only = json!({"surcharges": [rows[0]]});
    let effect = |time: &str| {
        call(
            "on_board.effects_at",
            json!({"found": late_only, "moment": at(time)}),
        )["surcharge_mgdl"]
            .clone()
    };
    // All of it still to come up to 90 min after the meal, half at 3 h 15 min, none from 5 h.
    close(&effect("12:30"), "90");
    close(&effect("14:15"), "45");
    close(&effect("16:00"), "0");
    // Without the surcharge method there is none.
    let plain = sources(json!([pasta]), "11:50", json!({}));
    assert!(plain["surcharges"].as_array().unwrap().is_empty());
}

#[test]
fn sessions_count_ahead_and_until_their_effect_ends() {
    let treatments = json!([
        sport("10:00", 60, "gym"),
        sport("16:00", 60, "race"),
        sport("19:00", 60, "gym"),
        sport("02:00", 60, "gym"),
        sport("11:00", 30, "walk")
    ]);
    let found = sources(treatments, "12:00", json!({}));
    let kinds: Vec<&str> = found["sports"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| row["kind"].as_str().unwrap())
        .collect();
    // 19:00 starts more than 6 h ahead, 02:00 ended more than 4 h ago, a walk has no effect.
    assert_eq!(kinds, ["gym", "race"]);
    let with_override = sources(
        json!([sport("10:00", 60, "gym")]),
        "12:00",
        json!({"sport_overrides": {"sport-10:00": 30},
                                       "sport_minutes_overrides": {"sport-10:00": 90}}),
    );
    close(&with_override["sports"][0]["mgdl"], "30");
    close(&with_override["sports"][0]["minutes"], "90");
}

#[test]
fn a_whole_day_keeps_everything() {
    let treatments = json!([
        meal("01:00", 60, "6"),
        sport("02:00", 60, "gym"),
        sport("20:00", 60, "gym")
    ]);
    let found = sources(
        treatments,
        "23:00",
        json!({"keep_all": true, "carb_factors": [[at("01:00"), 1]],
                                                   "surcharge_mgdl": 80, "drift_rate": 5}),
    );
    assert_eq!(found["doses"].as_array().unwrap().len(), 1);
    assert_eq!(found["carbs"].as_array().unwrap().len(), 1);
    assert_eq!(found["surcharges"].as_array().unwrap().len(), 1);
    assert_eq!(found["sports"].as_array().unwrap().len(), 2);
    assert!(found["drift"].is_null());
}

#[test]
fn the_basal_drift_acts_from_now() {
    let found = sources(json!([]), "12:00", json!({"drift_rate": "-6"}));
    assert_eq!(found["drift"]["from"], utc("12:00"));
    close(&found["drift"]["rate"], "-6");
    assert!(sources(json!([]), "12:00", json!({"drift_rate": 0}))["drift"].is_null());
}

#[test]
fn sources_need_a_correction_factor() {
    let args = json!({"treatments": [correction("11:30", "1")], "now": at("12:00"),
                      "settings": {"timezone": "UTC"}});
    assert!(fails("on_board.sources", args).contains("Profil"));
}

fn found() -> Value {
    json!({
        "doses": [{"at": at("11:00"), "units": 2, "mgdl_per_unit": 40}],
        "carbs": [{"at": at("11:00"), "grams": 40, "mgdl_per_gram": 4}],
        "surcharges": [{"at": at("11:00"), "mgdl": 60, "minutes": 300}],
        "sports": [{"id": "s", "at": at("09:00"), "end": at("10:00"), "kind": "gym", "mgdl": 100, "minutes": 300}],
        "fresh_meals": [at("11:00")],
    })
}

#[test]
fn effects_add_up_lowering_and_raising_parts() {
    let effects = call(
        "on_board.effects_at",
        json!({"found": found(), "moment": at("11:00")}),
    );
    close(&effects["insulin_units"], "2");
    // 2 IE × 40 + sport 100 × (1 − 60/300).
    close(&effects["lowering_mgdl"], "160");
    close(&effects["carbs_mgdl"], "160");
    close(&effects["surcharge_mgdl"], "60");
    close(&effects["raising_mgdl"], "220");
    // Entries after the cutoff do not count; sport does.
    let before = call(
        "on_board.effects_at",
        json!({"found": found(), "moment": at("11:00"), "cutoff": at("10:30")}),
    );
    close(&before["lowering_mgdl"], "80");
    close(&before["raising_mgdl"], "0");
}

#[test]
fn negative_sport_and_drift_switch_sides() {
    let found = json!({
        "sports": [{"at": at("09:00"), "end": at("10:00"), "kind": "race", "mgdl": -50, "minutes": 100}],
        "drift": {"from": at("10:00"), "rate": -6, "minutes": 120},
    });
    let effects = call(
        "on_board.effects_at",
        json!({"found": found, "moment": at("10:00")}),
    );
    close(&effects["sport_mgdl"], "-50");
    close(&effects["raising_mgdl"], "50");
    close(&effects["drift_mgdl"], "-12");
    close(&effects["lowering_mgdl"], "12");
    let rising = json!({"drift": {"from": at("10:00"), "rate": 6, "minutes": 120}});
    let effects = call(
        "on_board.effects_at",
        json!({"found": rising, "moment": at("11:00")}),
    );
    close(&effects["raising_mgdl"], "6");
    let over = call(
        "on_board.effects_at",
        json!({"found": rising, "moment": at("13:00")}),
    );
    close(&over["drift_mgdl"], "0");
}

#[test]
fn the_summary_says_when_each_side_ends() {
    let summary = call(
        "on_board.summary",
        json!({"found": found(), "now": at("12:00")}),
    );
    assert_eq!(summary["fresh_meal_at"], utc("11:00"));
    let lowering = summary["lowering_until"].as_str().unwrap().to_string();
    let raising = summary["raising_until"].as_str().unwrap().to_string();
    assert!(lowering.as_str() > utc("12:00").as_str());
    assert_eq!(summary["settled_at"], json!(lowering.max(raising)));
    assert!(num(&summary["doses"][0]["remaining_units"]) < dec("2"));
    assert!(num(&summary["carbs"][0]["remaining_grams"]) < dec("40"));
    assert_eq!(summary["sports"][0]["kind"], "gym");
    let empty = call("on_board.summary", json!({"found": {}, "now": at("12:00")}));
    assert!(empty["lowering_until"].is_null());
    assert!(empty["settled_at"].is_null());
}

#[test]
fn an_effect_beyond_the_horizon_ends_at_the_horizon() {
    let long = json!({"sports": [{"at": at("11:00"), "end": at("12:00"), "kind": "gym", "mgdl": 100, "minutes": 1000}]});
    let summary = call(
        "on_board.summary",
        json!({"found": long, "now": at("12:00")}),
    );
    assert_eq!(summary["lowering_until"], utc("20:00"));
}

#[test]
fn the_timeline_steps_every_five_minutes() {
    let rows = call(
        "on_board.timeline",
        json!({"found": found(), "entries": flat("08:00", "13:00", 120), "start": at("12:00"),
               "end": at("12:30"), "horizon_seconds": 3600}),
    );
    let rows = rows.as_array().unwrap();
    assert_eq!(rows.len(), 7);
    close(&rows[0]["glucose_mgdl"], "120");
    assert!(!rows[0]["model_mgdl"].is_null());
    assert!(num(&rows[0]["lowering_per_hour"]) > dec("0"));
    assert!(num(&rows[0]["insulin_units"]) < dec("2"));
}

/// Carbs of 60 g eaten at 11:00 still to act at `now`, valued at `factor` with a usual factor of 0.6.
fn carbs_left(factor: &str, usual: Value, now: &str) -> rust_decimal::Decimal {
    let found = sources(
        json!([meal("11:00", 60, "6")]),
        "11:05",
        json!({"carb_factors": [[at("11:00"), factor]], "usual_factor": usual}),
    );
    num(&call(
        "on_board.effects_at",
        json!({"found": found, "moment": at(now)}),
    )["carbs_mgdl"])
}

#[test]
fn the_rise_per_gram_does_not_follow_the_factor() {
    let risen = |factor: &str, usual: Value| {
        carbs_left(factor, usual.clone(), "11:00") - carbs_left(factor, usual, "11:30")
    };
    let usual = risen("0.6", json!("0.6"));
    // The usual factor keeps the plain pace; without one every entry does.
    assert_eq!(usual, risen("0.6", Value::Null));
    // Half the factor: twice the pace. Before, glucose rose half as fast.
    let low = risen("0.3", json!("0.6")) / usual;
    assert!(dec("0.85") < low && low < dec("1.1"), "{low}");
    let plain = risen("0.3", Value::Null) / usual;
    assert!(dec("0.49") < plain && plain < dec("0.51"), "{plain}");
    let high = risen("0.9", json!("0.6")) / usual;
    assert!(dec("0.95") < high && high < dec("1.15"), "{high}");
}

#[test]
fn the_pace_changes_neither_the_total_nor_the_surcharge() {
    for usual in [Value::Null, json!("0.6"), json!("5")] {
        // 60 g × 0.3 IE/KE × 40 mg/dL per IE / 10
        assert_eq!(carbs_left("0.3", usual.clone(), "11:00"), dec("72"));
        assert!(carbs_left("0.3", usual, "21:00") < dec("0.1"));
    }
    let rows = |usual: Value| {
        sources(
            json!([meal("11:00", 30, "3"), carbs_only("12:00", 30)]),
            "12:05",
            json!({"carb_factors": [[at("11:00"), "0.2"], [at("12:00"), "0.2"]],
                   "surcharge_mgdl": 80, "usual_factor": usual}),
        )["surcharges"]
            .clone()
    };
    assert_eq!(rows(Value::Null), rows(json!("0.6")));
}

#[test]
fn the_pace_stays_within_its_limits() {
    let left = |usual: &str| carbs_left("0.3", json!(usual), "11:40");
    assert_eq!(left("0.9"), left("5"));
    assert_eq!(left("0.1"), left("0.01"));
    assert!(left("0.9") < left("0.1"));
}
