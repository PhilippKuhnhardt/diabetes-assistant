//! Which dishes "+" offers as quick picks (dishes.rs `quick_picks`).

use crate::common::*;
use serde_json::{Value, json};

const NOW: &str = "2026-12-22T12:30:00+01:00";
const HOME: i64 = 1;
const OFFICE: i64 = 2;

fn dishes() -> Value {
    json!([
        {"id": 1, "name": "Cappuccino", "archived": false},
        {"id": 2, "name": "Porridge", "archived": false},
        {"id": 3, "name": "Skyr", "archived": false},
        {"id": 4, "name": "Curry", "archived": false},
        {"id": 5, "name": "Alt", "archived": true},
        {"id": 6, "name": "Shake", "archived": false},
        {"id": 7, "name": "Pasta", "archived": false},
    ])
}

fn record(dish: i64, at: &str, carbs: i64, place: Option<i64>, kind: &str) -> Value {
    json!({"dish_id": dish, "at": at, "carbs_g": carbs, "place_id": place, "kind": kind})
}

fn picks(records: Value, place: Option<i64>, status: &str) -> Vec<(i64, String, Value)> {
    picks_at(NOW, records, place, status)
}

/// With the default meal times: breakfast until 11:00, lunch until 17:00.
fn picks_at(
    now: &str,
    records: Value,
    place: Option<i64>,
    status: &str,
) -> Vec<(i64, String, Value)> {
    let settings = json!({"timezone": "Europe/Berlin"});
    call(
        "dishes.quick_picks",
        json!({"records": records, "dishes": dishes(), "now": now, "place_id": place, "place_status": status, "settings": settings}),
    )
    .as_array()
    .unwrap()
    .iter()
    .map(|pick| {
        (
            pick["dish_id"].as_i64().unwrap(),
            pick["reason"].as_str().unwrap().to_string(),
            pick["carbs_g"].clone(),
        )
    })
    .collect()
}

fn days() -> Value {
    json!([
        record(1, "2026-12-19T11:15:00+01:00", 10, Some(HOME), "snack"),
        record(1, "2026-12-20T11:30:00+01:00", 12, Some(HOME), "snack"),
        record(1, "2026-12-21T10:30:00+01:00", 10, Some(HOME), "snack"),
        // Archived: never offered.
        record(5, "2026-12-20T12:00:00+01:00", 20, Some(HOME), "meal"),
        record(5, "2026-12-21T12:00:00+01:00", 20, Some(HOME), "meal"),
        // Pasta often at the office, never at home.
        record(7, "2026-12-18T12:30:00+01:00", 90, Some(OFFICE), "meal"),
        record(7, "2026-12-19T12:30:00+01:00", 90, Some(OFFICE), "meal"),
        record(2, "2026-12-20T07:30:00+01:00", 55, Some(HOME), "meal"),
        // Yesterday's lunch, then a shake (snack) and today's breakfast.
        record(4, "2026-12-21T12:53:00+01:00", 102, Some(HOME), "meal"),
        record(6, "2026-12-21T14:46:00+01:00", 12, Some(HOME), "snack"),
        record(3, "2026-12-22T07:28:00+01:00", 49, Some(HOME), "meal"),
        record(1, "2026-12-22T09:35:00+01:00", 10, Some(HOME), "snack"),
    ])
}

#[test]
fn quick_picks_are_the_frequent_dishes_and_the_last_main_meals_of_this_meal_at_the_place() {
    // User feedback 2026-12-22: yesterday's lunch must not be pushed out by a shake and a cappuccino, and no
    // breakfast at lunch ("Kein Frühstück mittags"): today's skyr and the porridge stay out.
    assert_eq!(
        picks(days(), Some(HOME), "matched"),
        vec![
            (1, "frequent".into(), json!(11)),
            (4, "recent".into(), json!(102))
        ]
    );
    // At breakfast the morning's main meals.
    assert_eq!(
        picks_at("2026-12-22T08:00:00+01:00", days(), Some(HOME), "matched"),
        vec![
            (3, "recent".into(), json!(49)),
            (2, "recent".into(), json!(55))
        ]
    );
    // At the office only what was eaten there.
    assert_eq!(
        picks(days(), Some(OFFICE), "matched"),
        vec![(7, "frequent".into(), json!(90))]
    );
}

#[test]
fn quick_picks_stay_empty_away_from_the_users_own_spots() {
    // "auswärts esse ich nichts doppelt": the fallback place for elsewhere and no position offer nothing.
    assert!(picks(days(), Some(HOME), "away").is_empty());
    assert!(picks(days(), None, "none").is_empty());
}

#[test]
fn quick_picks_skip_old_entries() {
    let records = json!([
        record(2, "2026-09-01T12:00:00+02:00", 50, Some(HOME), "meal"),
        record(2, "2026-09-02T12:00:00+02:00", 50, Some(HOME), "meal"),
        // A main meal older than RECENT_DAYS is no recent pick.
        record(4, "2026-12-01T12:00:00+01:00", 100, Some(HOME), "meal"),
    ]);
    assert!(picks(records, Some(HOME), "matched").is_empty());
}
