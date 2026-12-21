//! Which dishes "+" offers as quick picks (dishes.rs `quick_picks`).

use crate::common::*;
use serde_json::{Value, json};

const NOW: &str = "2026-12-21T08:00:00+01:00";
const HOME: i64 = 1;
const OFFICE: i64 = 2;

fn dishes() -> Value {
    json!([
        {"id": 1, "name": "Cappuccino", "archived": false},
        {"id": 2, "name": "Porridge", "archived": false},
        {"id": 3, "name": "Skyr", "archived": false},
        {"id": 4, "name": "Pasta", "archived": false},
        {"id": 5, "name": "Alt", "archived": true},
        {"id": 6, "name": "Brezel", "archived": false},
    ])
}

fn record(dish: i64, at: &str, carbs: i64, place: Option<i64>) -> Value {
    json!({"dish_id": dish, "at": at, "carbs_g": carbs, "place_id": place})
}

fn picks(records: Value, place: Option<i64>) -> Vec<(i64, String, Value)> {
    call(
        "dishes.quick_picks",
        json!({"records": records, "dishes": dishes(), "now": NOW, "place_id": place}),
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

#[test]
fn quick_picks_count_entries_at_this_time_of_day_and_then_the_last_ones() {
    let records = json!([
        record(2, "2026-12-15T07:30:00+01:00", 50, Some(HOME)),
        record(2, "2026-12-16T07:30:00+01:00", 60, Some(HOME)),
        record(2, "2026-12-17T07:30:00+01:00", 55, Some(HOME)),
        record(1, "2026-12-18T09:00:00+01:00", 10, Some(HOME)),
        record(1, "2026-12-19T09:00:00+01:00", 10, Some(HOME)),
        // Evening pasta, often, but not at this time of day.
        record(4, "2026-12-15T19:00:00+01:00", 90, Some(HOME)),
        record(4, "2026-12-16T19:00:00+01:00", 90, Some(HOME)),
        record(4, "2026-12-17T19:00:00+01:00", 90, Some(HOME)),
        // Archived: never offered.
        record(5, "2026-12-18T08:00:00+01:00", 20, Some(HOME)),
        record(5, "2026-12-19T08:00:00+01:00", 20, Some(HOME)),
        record(3, "2026-12-20T12:00:00+01:00", 15, Some(OFFICE)),
        record(6, "2026-12-20T20:00:00+01:00", 40, Some(HOME)),
    ]);
    let home = picks(records.clone(), Some(HOME));
    assert_eq!(
        home,
        vec![
            (2, "frequent".into(), json!(55)),
            (1, "frequent".into(), json!(10)),
            (6, "recent".into(), json!(40)),
            (4, "recent".into(), json!(90)),
        ]
    );
    // Without a place the last ones are wherever they were eaten.
    let anywhere = picks(records, None);
    assert_eq!(anywhere[2], (6, "recent".into(), json!(40)));
    assert_eq!(anywhere[3], (3, "recent".into(), json!(15)));
}

#[test]
fn quick_picks_fill_up_with_frequent_dishes_from_other_places_and_skip_old_entries() {
    let records = json!([
        // More than PICK_DAYS ago.
        record(4, "2026-09-01T08:00:00+02:00", 90, Some(HOME)),
        record(4, "2026-09-02T08:00:00+02:00", 90, Some(HOME)),
        record(1, "2026-12-18T07:50:00+01:00", 10, Some(OFFICE)),
        record(1, "2026-12-19T07:50:00+01:00", 12, Some(OFFICE)),
        record(3, "2026-12-19T08:10:00+01:00", 15, Some(HOME)),
        record(3, "2026-12-20T08:10:00+01:00", 15, Some(HOME)),
        // Once only: not frequent.
        record(2, "2026-12-20T08:00:00+01:00", 50, Some(OFFICE)),
    ]);
    assert_eq!(
        picks(records, Some(HOME)),
        vec![
            (3, "frequent".into(), json!(15)),
            (1, "frequent".into(), json!(11)),
        ]
    );
}
