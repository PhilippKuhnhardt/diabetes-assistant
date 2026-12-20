//! open_insulin.rs: when insulin still missing is due and when it is reminded of (notifications.rs).

use crate::common::*;
use serde_json::{Value, json};

fn split_meal(time: &str) -> Value {
    let mut item = meal(time, 100, "6");
    merge(
        &mut item,
        json!({"split": {"units": 4, "delay_minutes": 120}}),
    );
    item
}

/// An instant as the core writes it.
fn utc(time: &str) -> Value {
    json!(at(time).replace("+00:00", "Z"))
}

fn timing(treatments: Value, entries: Vec<Value>, now: &str) -> Value {
    call(
        "open_insulin.timing",
        json!({"treatments": treatments, "entries": entries,
               "settings": {"timezone": "Europe/Berlin"}, "now": at(now)}),
    )
}

#[test]
fn a_split_is_due_at_the_planned_time_and_any_meal_after_90_minutes() {
    let planned = timing(json!([split_meal("12:00")]), vec![], "13:59");
    assert_eq!(
        (&planned["state"], &planned["due_at"]),
        (&json!("later"), &utc("14:00"))
    );
    assert_eq!(
        timing(json!([split_meal("12:00")]), vec![], "14:00")["state"],
        "due"
    );
    let plain = timing(json!([meal("12:00", 60, "5")]), vec![], "13:29");
    assert_eq!(
        (&plain["state"], &plain["due_at"]),
        (&json!("later"), &utc("13:30"))
    );
    assert_eq!(
        timing(json!([meal("12:00", 60, "5")]), vec![], "13:30")["state"],
        "due"
    );
    // A snack alone counts too; next to a main meal that one sets the time.
    assert_eq!(
        timing(json!([snack("12:00", 30, "0")]), vec![], "13:30")["state"],
        "due"
    );
    let snacks = json!([snack("12:00", 60, "0"), snack("13:00", 7, "0")]);
    assert_eq!(timing(snacks, vec![], "13:30")["meal_at"], utc("12:00"));
    let both = json!([meal("12:00", 60, "5"), snack("13:00", 10, "0")]);
    assert_eq!(timing(both, vec![], "13:30")["meal_at"], utc("12:00"));
    assert!(timing(json!([meal("12:00", 60, "5")]), vec![], "19:31").is_null());
    assert!(timing(json!([correction("12:00", "2")]), vec![], "13:30").is_null());
}

#[test]
fn a_dose_asks_again_90_minutes_later_and_locks_nothing() {
    let dosed = json!([split_meal("12:00"), correction("14:05", "2")]);
    let after = timing(dosed, vec![], "14:10");
    assert_eq!(
        (&after["state"], &after["due_at"]),
        (&json!("later"), &utc("15:35"))
    );
    assert!(after["planned_units"].is_null());
    // Insulin before the planned time that only covered other carbs keeps that time ...
    let dessert = json!([split_meal("12:00"), snack("13:00", 20, "2")]);
    assert_eq!(timing(dessert, vec![], "14:00")["state"], "due");
    // ... one that took the rest along moves it.
    let mut along = snack("13:00", 20, "5");
    merge(&mut along, json!({"notes": "[DASP2]"}));
    assert_eq!(
        timing(json!([split_meal("12:00"), along]), vec![], "14:00")["due_at"],
        utc("14:30")
    );
}

#[test]
fn low_or_falling_glucose_waits() {
    let plain = json!([meal("12:00", 60, "5")]);
    assert_eq!(
        timing(plain.clone(), flat("13:00", "13:40", 105), "13:40")["state"],
        "wait"
    );
    assert_eq!(
        timing(
            plain.clone(),
            readings("13:20", &[180, 175, 168, 160, 152]),
            "13:40"
        )["state"],
        "wait"
    );
    assert_eq!(
        timing(plain, flat("13:00", "13:40", 150), "13:40")["state"],
        "due"
    );
}

/// The titles of the open-insulin reminders at `now` for glucose `sgv`, with those sent before.
fn reminders(treatments: Value, sgv: i64, now: &str, sent: &[&str]) -> Vec<Value> {
    let sent: Vec<String> = sent.iter().map(|time| at(time)).collect();
    let due = call(
        "notifications.due",
        json!({"snapshot": {"now": at(now), "payload": {}, "meal_points": [], "treatments": treatments,
                            "entries": flat("11:00", now, sgv), "settings": settings(json!({}))},
               "enabled": {"open": true}, "basal_today": true, "open_sent": sent}),
    );
    due.as_array().unwrap().clone()
}

#[test]
fn open_insulin_is_reminded_of_with_or_without_a_split() {
    // Carbs without insulin: plenty is missing, no split was planned.
    let due = reminders(json!([snack("12:00", 40, "0")]), 200, "13:30", &[]);
    assert_eq!(due.len(), 1);
    assert_eq!(due[0]["kind"], "open");
    assert!(due[0]["title"].as_str().unwrap().ends_with(" IE offen"));
    assert!(due[0]["message"].as_str().unwrap().contains("BZ 200"));
    let split = reminders(json!([split_meal("12:00")]), 200, "14:00", &[]);
    assert!(
        split[0]["message"]
            .as_str()
            .unwrap()
            .ends_with("geplant 4 IE")
    );
    // Enough insulin acts: nothing is open, whatever was planned.
    let covered = json!([split_meal("12:00"), correction("12:30", "12")]);
    assert!(reminders(covered, 130, "14:30", &[]).is_empty());
}

#[test]
fn an_ignored_reminder_comes_once_more_after_30_minutes_then_every_90() {
    let food = || json!([snack("12:00", 60, "0")]);
    let count = |now: &str, sent: &[&str]| reminders(food(), 220, now, sent).len();
    assert_eq!(count("13:55", &["13:30"]), 0);
    assert_eq!(count("14:00", &["13:30"]), 1);
    assert_eq!(count("15:25", &["13:30", "14:00"]), 0);
    assert_eq!(count("15:30", &["13:30", "14:00"]), 1);
}
