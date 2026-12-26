//! The phone's own calculation (device.rs): pending entries put into the server's inputs. That the result is the
//! server's is tested against the server itself (tests/test_device.py).

use crate::common::*;
use crate::day::{ns, ns_entries};
use diabetes_core::{api, context::Context};
use serde_json::{Value, json};

const NOW: &str = "2026-09-23T12:00:00Z";
const EVENT: &str = "33333333-3333-3333-3333-333333333333";

fn device() -> Value {
    let mut all = call("settings.defaults", json!({}));
    merge(&mut all, settings(json!({})));
    json!({
        "context": {"language": "de"},
        "day": {
            "day": "2026-09-23",
            "connected": true,
            "settings_id": 1,
            "settings": all,
            "raw_entries": ns_entries("2026-09-22T20:00:00Z", 193, |_| 140),
            "raw_treatments": [ns("l1", "2026-09-23T10:00:00Z", "Meal Bolus", json!({"carbs": 60, "insulin": 6}))],
            "sport_session_effects": {},
            "day_types": {},
        },
        "sync": {"connected": true, "sync_error": "keine Antwort"},
        "places": {"places": [{"id": 1, "name": "Büro", "quick": true}, {"id": 2, "name": "Auswärts", "fallback": true}],
                   "spots": [{"id": 1, "place_id": 1, "lat": 49.0, "lon": 8.4}]},
        "dose": {"day_types": {}, "meal_points": []},
    })
}

fn entry(time: &str, changes: Value) -> Value {
    let mut payload = json!({"day": "2026-09-23", "at": at(time), "mode": "meal", "carbs": "", "insulin": "",
                             "event_id": EVENT});
    merge(&mut payload, changes);
    payload
}

fn view(pending: Value) -> Value {
    call(
        "device.view",
        json!({"device": device(), "now": NOW, "pending": pending}),
    )
}

fn save(path: &str, payload: Value) -> Value {
    call(
        "device.save",
        json!({"device": device(), "now": NOW, "path": path, "payload": payload}),
    )
}

#[test]
fn a_pending_entry_counts_at_once() {
    let before = view(json!([]));
    assert_eq!(before["day"]["sync_error"], "keine Antwort");
    let saved = save(
        "/api/entry",
        entry("11:58", json!({"insulin": "3", "notes": "Korrektur"})),
    );
    assert_eq!(saved["saved"]["kind"], "correction");
    assert_eq!(saved["counted"], json!([EVENT]));
    let (old, new) = (&before["on_board"], &saved["on_board"]);
    assert!(num(&new["insulin_units"]) > num(&old["insulin_units"]) + dec("2.9"));
    assert!(num(&new["expected_mgdl"]) < num(&old["expected_mgdl"]));
}

#[test]
fn an_entry_the_inputs_hold_is_not_counted_twice() {
    let pending = json!([
        {"path": "/api/entry", "payload": entry("11:58", json!({"insulin": "3"}))},
        {"path": "/api/entry", "payload": entry("11:58", json!({"insulin": "3"}))},
    ]);
    let once = view(json!([pending[0]]));
    assert_eq!(view(pending)["on_board"], once["on_board"]);
}

#[test]
fn basal_sport_and_finger_values_show_too() {
    let basal = save(
        "/api/basal",
        json!({"at": at("11:00"), "units": "12", "event_id": EVENT, "notes": " Abend "}),
    );
    assert_eq!(basal["day"]["basal"][0]["notes"], "Abend");
    let sport = save(
        "/api/entry",
        entry(
            "11:00",
            json!({"mode": "exercise", "sport_kind": "gym", "duration_minutes": "45", "sport_effect_mgdl": "-33",
                   "sport_minutes": 90}),
        ),
    );
    let row = &sport["day"]["exercises"][0];
    assert_eq!(row["id"], format!("pending:{EVENT}"));
    close(&sport["on_board"]["sports"][0]["mgdl"], "33");
    let finger = save("/api/entry", entry("11:59", json!({"finger_mgdl": 95})));
    assert_eq!(finger["saved"]["kind"], "finger");
    let row = finger["day"]["timeline"]
        .as_array()
        .unwrap()
        .last()
        .unwrap();
    assert_eq!(
        (&row["kind"], num(&row["glucose_mgdl"])),
        (&json!("finger"), dec("95"))
    );
}

#[test]
fn a_deletion_takes_the_entry_out() {
    let gone = view(json!([{"path": "/api/treatment/delete", "payload": {"id": "l1"}}]));
    assert_eq!(gone["day"]["meals"], json!([]));
}

/// An undo names the entry by the event id the client gave it: the server's answer may lack the Nightscout id.
#[test]
fn an_undo_takes_the_entry_out_by_its_event_id() {
    let saved = entry("11:00", json!({"insulin": "3"}));
    let event_id = saved["event_id"].clone();
    let alone = view(json!([{"path": "/api/entry", "payload": saved.clone()}]));
    assert_ne!(alone["on_board"], view(json!([]))["on_board"]);
    let both = view(json!([
        {"path": "/api/entry", "payload": saved},
        {"path": "/api/treatment/delete", "payload": {"event_id": event_id, "day": "2026-09-23"}},
    ]));
    assert_eq!(both["on_board"], view(json!([]))["on_board"]);
}

/// Yesterday's range reaches to 13:00 today, so its calculated rows hold a morning entry as well: deleted on the
/// phone, it must not come back from there into "Wirkt noch".
#[test]
fn a_deleted_morning_entry_does_not_act_from_yesterdays_rows() {
    let mut device = device();
    let morning = ns(
        "m1",
        "2026-09-23T10:30:00Z",
        "Correction Bolus",
        json!({"insulin": 3}),
    );
    device["day"]["raw_treatments"] = json!([morning]);
    device["earlier"] = json!([{"day": "2026-09-22", "treatments": [
        {"id": "m1", "at": "2026-09-23T10:30:00Z", "eventType": "Correction Bolus", "insulin": 3, "carbs": 0,
         "notes": "", "role": "correction", "rapid": true},
    ]}]);
    let shown = |pending: Value| {
        call(
            "device.view",
            json!({"device": device, "now": NOW, "pending": pending}),
        )
    };
    assert!(num(&shown(json!([]))["on_board"]["insulin_units"]) > dec("1"));
    let gone = shown(json!([{"path": "/api/treatment/delete", "payload": {"id": "m1"}}]));
    assert_eq!(num(&gone["on_board"]["insulin_units"]), dec("0"));
}

#[test]
fn an_entry_of_another_day_is_left_out_and_not_counted() {
    let mut old = entry("11:00", json!({"insulin": "3"}));
    old["at"] = json!(on("2026-09-22", "11:00"));
    let shown = view(json!([{"path": "/api/entry", "payload": old}]));
    assert_eq!(shown["counted"], json!([]));
    assert_eq!(shown["on_board"], view(json!([]))["on_board"]);
}

#[test]
fn inputs_of_yesterday_are_refused() {
    let args = json!({"device": device(), "now": "2026-09-24T12:00:00Z"});
    assert!(api::call("device.view", &args, &Context::default()).is_err());
    let mut other = entry("11:00", json!({}));
    other["day"] = json!("2026-09-22");
    assert!(
        api::call(
            "device.preview",
            &json!({"device": device(), "now": NOW, "payload": other}),
            &Context::default()
        )
        .is_err()
    );
}

#[test]
fn the_phones_position_picks_the_place_chip() {
    let place = |position: Value| {
        let payload = entry("12:00", json!({"carbs": "40", "position": position}));
        call(
            "device.preview",
            json!({"device": device(), "now": NOW, "payload": payload}),
        )["place"]
            .clone()
    };
    let office = place(json!({"lat": 49.0004, "lon": 8.4, "accuracy_m": 20, "captured_at": NOW}));
    assert_eq!(
        (&office["status"], &office["place_id"]),
        (&json!("matched"), &json!(1))
    );
    assert_eq!(office["options"].as_array().unwrap().len(), 2);
    let away = place(json!({"lat": 49.2, "lon": 8.4, "accuracy_m": 20}));
    assert_eq!(
        (&away["status"], &away["place_id"]),
        (&json!("away"), &json!(2))
    );
    assert_eq!(place(Value::Null)["status"], "none");
}
