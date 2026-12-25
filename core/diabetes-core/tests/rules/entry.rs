//! The entry form (entry.rs) and the diary records (diary.rs): an insulin-only entry close to a food entry
//! without insulin completes that entry.

use crate::common::{at, call, on, settings};
use serde_json::{Value, json};

const FOOD_ID: &str = "11111111-1111-1111-1111-111111111111";
const DOSE_ID: &str = "22222222-2222-2222-2222-222222222222";

fn snack(time: &str, insulin: i64) -> Value {
    json!({
        "id": "ns-snack",
        "at": at(time),
        "eventType": if insulin > 0 { "Snack Bolus" } else { "Carb Correction" },
        "carbs": 63,
        "insulin": insulin,
        "notes": format!("[DA2:snack] [DAQ:weighed] [DAE:{FOOD_ID}]"),
    })
}

fn plan(time: &str, payload: Value, treatments: Vec<Value>) -> Value {
    call(
        "entry.save_plan",
        json!({
            "payload": payload,
            "settings": call("settings.defaults", json!({})).as_object().map(|defaults| {
                let mut merged = defaults.clone();
                if let Value::Object(own) = settings(json!({})) {
                    merged.extend(own);
                }
                Value::Object(merged)
            }),
            "at": at(time),
            "day": "2026-09-23",
            "today": "2026-09-24",
            "treatments": treatments,
        }),
    )
}

fn insulin(units: &str) -> Value {
    json!({"mode": "meal", "carbs": "", "insulin": units})
}

#[test]
fn insulin_within_merge_minutes_of_a_food_entry_without_insulin_completes_it() {
    let saved = plan("07:05", insulin("4"), vec![snack("06:50", 0)]);
    assert_eq!(saved["kind"], "correction");
    assert_eq!(saved["merge"]["id"], "ns-snack");
    assert_eq!(saved["merge"]["event_id"], FOOD_ID);
    // Before the food entry counts too: the closest one wins.
    let before = plan(
        "06:40",
        insulin("4"),
        vec![snack("06:50", 0), snack("07:20", 0)],
    );
    assert_eq!(before["merge"]["at"], at("06:50"));
}

#[test]
fn insulin_stays_on_its_own_outside_the_merge_rule() {
    let food = vec![snack("06:50", 0)];
    // Later than MERGE_MINUTES.
    assert!(plan("07:06", insulin("4"), food.clone())["merge"].is_null());
    // The food entry already has insulin.
    assert!(plan("06:55", insulin("1"), vec![snack("06:50", 2)])["merge"].is_null());
    // ... unless it holds this very entry already (sent again after being kept offline).
    let mut completed = snack("06:50", 4);
    completed["notes"] = json!(format!("[DA2:snack] [DAE:{FOOD_ID}] [DAM:{DOSE_ID}]"));
    let again = json!({"mode": "meal", "carbs": "", "insulin": "4", "event_id": DOSE_ID});
    assert_eq!(
        plan("06:55", again, vec![completed])["merge"]["id"],
        "ns-snack"
    );
    // Carbs typed with it: a snack of its own.
    let with_carbs = json!({"mode": "meal", "carbs": "10", "insulin": "1"});
    assert!(plan("06:55", with_carbs, food.clone())["merge"].is_null());
    // A note typed with the insulin keeps it apart, so the note is not lost.
    let noted = json!({"mode": "meal", "carbs": "", "insulin": "1", "notes": "Pen getauscht"});
    assert!(plan("06:55", noted, food.clone())["merge"].is_null());
    // Carbs without the snack mark (hypo carbs, other tools) never take insulin.
    let mut hypo = snack("06:50", 0);
    hypo["notes"] = json!(format!("[DAE:{FOOD_ID}]"));
    assert!(plan("06:55", insulin("1"), vec![hypo])["merge"].is_null());
}

fn merge(existing: Value, units: &str, undo: bool) -> Value {
    call(
        "diary.merge_insulin",
        json!({"existing": existing, "units": units, "event_id": DOSE_ID, "undo": undo}),
    )
}

#[test]
fn merging_insulin_makes_a_snack_a_snack_bolus_and_undo_restores_it() {
    let merged = merge(snack("06:50", 0), "4", false);
    assert_eq!(merged["write"], true);
    assert_eq!(merged["record"]["eventType"], "Snack Bolus");
    assert_eq!(merged["record"]["insulin"], 4.0);
    let notes = merged["record"]["notes"].as_str().unwrap().to_string();
    assert!(notes.ends_with(&format!("[DAM:{DOSE_ID}]")));
    // Sent again: nothing to write.
    let again = merge(merged["record"].clone(), "4", false);
    assert_eq!(again["write"], false);
    assert_eq!(again["record"]["insulin"], 4.0);
    // Undo takes it out again.
    let undone = merge(merged["record"].clone(), "4", true);
    assert_eq!(undone["record"]["eventType"], "Carb Correction");
    assert_eq!(undone["record"]["insulin"], 0.0);
    assert_eq!(
        undone["record"]["notes"],
        format!("[DA2:snack] [DAQ:weighed] [DAE:{FOOD_ID}]")
    );
}

#[test]
fn merging_refuses_an_entry_that_has_insulin_by_now() {
    assert!(merge(snack("06:50", 2), "4", false).is_null());
    assert!(merge(snack("06:50", 0), "4", true).is_null());
}

fn preview_day_type(time: &str, treatments: Vec<Value>) -> Value {
    let mut merged_settings = call("settings.defaults", json!({}));
    if let (Value::Object(merged), Value::Object(own)) = (&mut merged_settings, settings(json!({})))
    {
        merged.extend(own);
    }
    call(
        "entry.preview",
        json!({
            "payload": {"mode": "meal", "carbs": "40", "insulin": ""},
            "settings": merged_settings,
            "at": at(time),
            "day": "2026-09-23",
            "today": "2026-09-24",
            "treatments": treatments,
            "day_type": "free",
            "day_type_source": "manual",
        }),
    )["day_type"]
        .clone()
}

#[test]
fn day_type_is_offered_with_every_food_entry_before_breakfast_end() {
    let first = preview_day_type("07:30", vec![]);
    assert_eq!(first["value"], "free");
    assert_eq!(first["source"], "manual");
    // A food entry already saved (e.g. through "Nur eintragen") no longer hides it.
    let later = preview_day_type("07:45", vec![snack("07:30", 0)]);
    assert_eq!(later["value"], "free");
    // After breakfast end it is changed in "Verlauf" only.
    assert!(preview_day_type("15:00", vec![]).is_null());
}

fn preview_basal(instant: String) -> Value {
    let mut merged_settings = call("settings.defaults", json!({}));
    if let (Value::Object(merged), Value::Object(own)) = (
        &mut merged_settings,
        settings(json!({"basal_default_units": "17"})),
    ) {
        merged.extend(own);
    }
    call(
        "entry.preview",
        json!({
            "payload": {"mode": "meal", "carbs": "", "insulin": "3"},
            "settings": merged_settings,
            "at": instant,
            "day": "2026-09-23",
            "today": "2026-09-23",
            "treatments": [],
        }),
    )["basal_units"]
        .clone()
}

#[test]
fn basal_is_offered_only_from_six_until_breakfast_end() {
    // Times are UTC; Berlin is two hours ahead in September.
    // 00:30 local: the evening's correction just after midnight, not the morning's basal.
    assert_eq!(preview_basal(on("2026-09-22", "22:30")), "0");
    assert_eq!(preview_basal(at("03:59")), "0"); // 05:59 local
    assert_eq!(preview_basal(at("04:00")), "17"); // 06:00 local
    assert_eq!(preview_basal(at("08:30")), "17"); // 10:30 local
    assert_eq!(preview_basal(at("09:00")), "0"); // 11:00 local, breakfast end
}
