//! Which place chip a position preselects (places.rs), moved from the Python reference with its cases.

use crate::common::*;
use serde_json::{Value, json};

const NOW: &str = "2026-10-14T10:30:00Z";

fn spots() -> Value {
    json!([
        {"id": 1, "place_id": 1, "lat": 49.0, "lon": 8.4},
        {"id": 2, "place_id": 2, "lat": 49.01, "lon": 8.41},
        {"id": 3, "place_id": 2, "lat": 48.99, "lon": 8.38},
    ])
}

fn position(lat: f64, lon: f64, accuracy: i64, captured: &str) -> Value {
    json!({"lat": lat, "lon": lon, "accuracy_m": accuracy, "captured_at": captured})
}

fn chip(position: Value, at: &str, spots: Value, fallback: bool) -> Value {
    let mut places = vec![
        json!({"id": 1, "name": "Kantine"}),
        json!({"id": 2, "name": "Restaurant"}),
    ];
    if fallback {
        places.push(json!({"id": 7, "name": "Auswärts", "fallback": true}));
    }
    call(
        "places.chips",
        json!({"catalogue": {"places": places, "spots": spots}, "position": position, "at": at, "now": NOW}),
    )
}

fn found(answer: &Value) -> (String, Value) {
    (
        answer["status"].as_str().unwrap().to_string(),
        answer["place_id"].clone(),
    )
}

#[test]
fn distance_is_metres_on_the_globe() {
    // 0.001° latitude ≈ 111 m.
    let metres = diabetes_core::places::distance_m(49.0, 8.4, 49.001, 8.4);
    assert!((metres - 111.2).abs() < 0.5, "{metres}");
}

#[test]
fn a_position_inside_a_spot_suggests_its_place_and_any_spot_of_a_place_counts() {
    let canteen = chip(position(49.0005, 8.4, 20, NOW), NOW, spots(), false);
    assert_eq!(found(&canteen), ("matched".into(), json!(1)));
    assert_eq!(canteen["options"].as_array().unwrap().len(), 2);
    assert_eq!(
        found(&chip(position(48.9902, 8.38, 20, NOW), NOW, spots(), false)).1,
        json!(2)
    );
    assert_eq!(
        found(&chip(position(49.2, 8.4, 20, NOW), NOW, spots(), false)),
        ("unknown".into(), Value::Null)
    );
}

#[test]
fn overlapping_spots_take_the_nearest() {
    let spots = json!([{"id": 1, "place_id": 1, "lat": 49.0, "lon": 8.4},
                       {"id": 2, "place_id": 2, "lat": 49.0012, "lon": 8.4}]);
    assert_eq!(
        found(&chip(position(49.001, 8.4, 20, NOW), NOW, spots, false)).1,
        json!(2)
    );
}

#[test]
fn a_position_is_used_only_for_an_entry_timed_now_with_a_precise_fresh_fix() {
    let status = |position: Value, at: &str| found(&chip(position, at, spots(), false)).0;
    assert_eq!(
        status(position(49.0, 8.4, 20, NOW), "2026-10-14T08:30:00Z"),
        "offset"
    );
    // A fix taken while typing still counts when the entry is saved minutes later.
    assert_eq!(
        status(position(49.0, 8.4, 20, "2026-10-14T10:18:00Z"), NOW),
        "matched"
    );
    assert_eq!(
        status(position(49.0, 8.4, 20, "2026-10-14T09:45:00Z"), NOW),
        "offset"
    );
    assert_eq!(status(position(49.0, 8.4, 900, NOW), NOW), "inaccurate");
    assert_eq!(status(Value::Null, NOW), "none");
    // Without a capture time only the entry time counts.
    assert_eq!(
        status(json!({"lat": 49.0, "lon": 8.4, "accuracy_m": 20}), NOW),
        "matched"
    );
}

#[test]
fn invalid_positions_are_dropped() {
    for raw in [
        json!({}),
        json!({"lat": "x", "lon": 1}),
        json!({"lat": 95, "lon": 1}),
        json!("49,8"),
        json!({"lat": 49}),
    ] {
        assert_eq!(
            found(&chip(raw.clone(), NOW, spots(), false)).0,
            "none",
            "{raw}"
        );
    }
}

#[test]
fn a_position_in_no_spot_suggests_the_fallback_place() {
    let spots = || json!([{"id": 1, "place_id": 1, "lat": 49.0, "lon": 8.4}]);
    assert_eq!(
        found(&chip(position(49.2, 8.4, 20, NOW), NOW, spots(), true)),
        ("away".into(), json!(7))
    );
    assert_eq!(
        found(&chip(position(49.0, 8.4, 20, NOW), NOW, spots(), true)).1,
        json!(1)
    );
    // Only a precise, fresh position says the user is elsewhere.
    let coarse = chip(position(49.2, 8.4, 900, NOW), NOW, spots(), true);
    assert_eq!(found(&coarse), ("inaccurate".into(), Value::Null));
    assert_eq!(found(&chip(Value::Null, NOW, spots(), true)).1, Value::Null);
}
