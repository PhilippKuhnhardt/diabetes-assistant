use crate::common::*;
use serde_json::{Value, json};

fn offer(carbs: i64, fat: bool) -> Value {
    call(
        "split.offer",
        json!({"carbs": carbs, "fat": fat, "settings": settings(json!({}))}),
    )
}

#[test]
fn a_split_is_offered_for_large_or_fat_meals_and_snacks() {
    let large = offer(80, false);
    assert_eq!(large["first_percent"], 60);
    assert_eq!(large["delay_minutes"], 120);
    assert!(!offer(60, true).is_null());
    assert!(offer(79, false).is_null());
    assert!(offer(0, true).is_null());
}

#[test]
fn the_later_part_is_the_carbs_share_without_correction() {
    let later = |carb_units: &str, first_percent: i64| {
        call(
            "split.later_part",
            json!({"carb_units": carb_units, "first_percent": first_percent}),
        )
    };
    // 11 IE for the carbs at 60 %: 6.5 now, 4.5 later, whatever the correction does to the first part.
    close(&later("11", 60), "4.5");
    close(&later("10", 60), "4");
    close(&later("-1", 60), "0");
}

#[test]
fn no_split_offered_when_switched_off() {
    let off = settings(json!({"split_min_grams": 0}));
    assert!(call("split.offer", json!({"carbs": 120, "settings": off})).is_null());
}

#[test]
fn a_split_needs_a_large_enough_dose() {
    let worth = |units: Value| {
        call(
            "split.worth_it",
            json!({"full_units": units, "settings": settings(json!({}))}),
        )
    };
    assert_eq!(worth(json!("6.5")), true);
    assert_eq!(worth(json!("6")), false);
    assert_eq!(worth(Value::Null), true);
}

#[test]
fn parts_round_the_first_to_half_units() {
    let parts = call(
        "split.parts",
        json!({"full_units": "7.3", "first_percent": 60}),
    );
    close(&parts[0], "4.5");
    close(&parts[1], "2.8");
}

#[test]
fn parts_with_a_calculated_surcharge_leave_it_for_later() {
    let parts = call("split.parts", json!({"full_units": 8, "later_units": 3}));
    close(&parts[0], "5");
    close(&parts[1], "3");
    let capped = call("split.parts", json!({"full_units": 2, "later_units": 3}));
    close(&capped[0], "0");
    close(&capped[1], "2");
    let negative = call("split.parts", json!({"full_units": 2, "later_units": -1}));
    close(&negative[1], "0");
}

fn split_meal(time: &str) -> Value {
    let mut item = meal(time, 100, "6");
    merge(
        &mut item,
        json!({"split": {"units": 4, "delay_minutes": 120}}),
    );
    item
}

#[test]
fn the_latest_split_meal_is_open_until_its_second_part() {
    let treatments = json!([split_meal("06:00"), split_meal("12:00")]);
    let plan = call(
        "split.open_plan",
        json!({"treatments": treatments, "now": at("13:00")}),
    );
    assert_eq!(plan["meal_at"], utc("12:00"));
    close(&plan["units"], "4");
    assert_eq!(plan["due_at"], utc("14:00"));
}

#[test]
fn a_split_snack_opens_its_own_plan() {
    let mut burger = snack("13:35", 116, "7");
    merge(
        &mut burger,
        json!({"split": {"units": 5, "delay_minutes": 120}}),
    );
    let treatments = json!([meal("11:40", 30, "4"), burger]);
    let plan = call(
        "split.open_plan",
        json!({"treatments": treatments, "now": at("14:00")}),
    );
    assert_eq!(plan["meal_at"], utc("13:35"));
    close(&plan["units"], "5");
    assert_eq!(plan["due_at"], utc("15:35"));
}

#[test]
fn a_dose_without_carbs_after_the_first_quarter_hour_closes_the_plan() {
    let soon = json!([split_meal("12:00"), correction("12:10", "1")]);
    assert!(
        !call(
            "split.open_plan",
            json!({"treatments": soon, "now": at("13:00")})
        )
        .is_null()
    );
    let second = json!([split_meal("12:00"), correction("13:30", "4")]);
    assert!(
        call(
            "split.open_plan",
            json!({"treatments": second, "now": at("14:00")})
        )
        .is_null()
    );
    let dessert = json!([split_meal("12:00"), snack("12:40", 20, "2")]);
    assert!(
        !call(
            "split.open_plan",
            json!({"treatments": dessert, "now": at("13:30")})
        )
        .is_null()
    );
}

#[test]
fn a_dose_with_carbs_that_took_the_second_part_along_closes_the_plan() {
    let mut cappuccino = snack("13:00", 10, "3");
    merge(&mut cappuccino, json!({"notes": "[DASP2]"}));
    let treatments = json!([split_meal("12:00"), cappuccino]);
    assert!(
        call(
            "split.open_plan",
            json!({"treatments": treatments, "now": at("13:30")})
        )
        .is_null()
    );
}

#[test]
fn insulin_entered_without_carbs_closes_the_plan_even_when_it_completed_a_food_entry() {
    let mut wine = snack("13:00", 3, "5");
    merge(
        &mut wine,
        json!({"notes": "[DA2:snack] [DAM:00000000-0000-4000-8000-000000000001]"}),
    );
    let treatments = json!([split_meal("12:00"), wine]);
    assert!(
        call(
            "split.open_plan",
            json!({"treatments": treatments, "now": at("13:30")})
        )
        .is_null()
    );
}

#[test]
fn a_plan_expires_three_hours_after_it_was_due() {
    let treatments = json!([split_meal("08:00")]);
    assert!(
        !call(
            "split.open_plan",
            json!({"treatments": treatments, "now": at("13:00")})
        )
        .is_null()
    );
    assert!(
        call(
            "split.open_plan",
            json!({"treatments": treatments, "now": at("13:01")})
        )
        .is_null()
    );
    assert!(
        call(
            "split.open_plan",
            json!({"treatments": [], "now": at("13:00")})
        )
        .is_null()
    );
}

fn timing(now: &str, values: &[i64], from: &str) -> String {
    let plan = json!({"meal_at": at("12:00"), "units": 4, "due_at": at("14:00")});
    let answer = call(
        "split.timing",
        json!({"plan": plan, "entries": readings(from, values), "settings": settings(json!({})),
               "now": at(now)}),
    );
    assert_eq!(answer["latest_at"], utc("15:00"));
    answer["state"].as_str().unwrap().to_string()
}

#[test]
fn the_second_part_comes_early_when_glucose_is_high_and_rising() {
    assert_eq!(timing("13:15", &[170, 180, 190, 200], "13:00"), "early");
    assert_eq!(timing("13:15", &[160, 163, 167, 170], "13:00"), "early");
    // Rising, but below 170 mg/dL.
    assert_eq!(timing("13:15", &[150, 153, 157, 160], "13:00"), "later");
    assert_eq!(timing("13:15", &[120, 130, 140, 150], "13:00"), "later");
    // High, but rising less than 10 mg/dL per 15 minutes.
    assert_eq!(timing("13:15", &[190, 192, 194, 196], "13:00"), "later");
    // Too soon after the meal.
    assert_eq!(timing("12:45", &[170, 180, 190, 200], "12:30"), "later");
    // Within the quarter hour before it is due.
    assert_eq!(timing("13:50", &[170, 180, 190, 200], "13:35"), "later");
}

#[test]
fn at_the_planned_time_it_waits_while_low_or_falling() {
    assert_eq!(timing("14:15", &[110, 108, 106, 104], "14:00"), "wait");
    assert_eq!(timing("14:15", &[170, 160, 150, 140], "14:00"), "wait");
    assert_eq!(timing("14:15", &[150, 150, 151, 152], "14:00"), "due");
    // Waiting ends an hour after the planned time.
    assert_eq!(timing("15:00", &[110, 108, 106, 100], "14:45"), "due");
    // No fresh value: due.
    assert_eq!(timing("14:30", &[100, 100], "13:00"), "due");
}
