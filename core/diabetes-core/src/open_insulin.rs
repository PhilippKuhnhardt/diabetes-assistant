//! Open insulin: what the dose help would correct now without food, and when to remind of it.
//!
//! User request 2026-12-20: a split exists so that the app reminds to inject again, once or twice, and nothing
//! may lock in. Insulin that is missing deserves the reminder whether or not a second part was planned. So no
//! state "second part open/done" decides any more: the amount is computed every time from glucose, what still
//! acts and what was really injected. It replaced the reminders "2. Split-Teil fällig" and "BZ prüfen"
//! (high glucose 90 min to 7.5 h after a main meal, held back while a split was open).
//!
//! The amount is the normal correction to `dose_target_mgdl` in half units; from MIN_UNITS on it counts as
//! open. Without a fresh glucose value only a planned second part that was not injected is known.
//!
//! When: the reminder belongs to the latest main meal or split entry (else the entry with the most carbs) of the last
//! TO_MINUTES. With a split it is due at the planned time, early or waiting as split.rs `timing` says. Without
//! one it is due FROM_MINUTES after the meal and waits while glucose is low or falling (the same bounds).
//! A dose moves it to AFTER_DOSE_MINUTES later, so what is still missing then comes again. A dose for other
//! carbs that left the rest open does not move a planned time still ahead. Not reacted to, it comes once more
//! after AGAIN_MINUTES, then every REPEAT_MINUTES.
//!
//! Replayed over 28 days up to 2026-12-19 with the doses as injected: 4.8 reminders a day (at most 12) against
//! 2.3 of the two old kinds, 3.6 without the second one after AGAIN_MINUTES; none came below 110 mg/dL. From
//! 1.5 IE it would be 4.0 a day, from 2 IE 3.3. Of the 28 first reminders (from 1 IE) followed by neither
//! insulin nor carbs for 2.5 h, 13 were above 160 mg/dL then, 8 below 120 and none below 70.

use crate::dosing::half_units;
use crate::glucose::current_status;
use crate::model::{Instant, Reading, Settings, Treatment};
use crate::split;
use chrono::Duration;
use rust_decimal::Decimal;
use rust_decimal_macros::dec;
use serde::Serialize;

/// Less than this is not worth an injection.
pub const MIN_UNITS: Decimal = dec!(1);
/// Without a split the first reminder comes this long after the meal, as "BZ prüfen" did.
pub const FROM_MINUTES: i64 = 90;
/// A meal this long ago no longer counts.
pub const TO_MINUTES: i64 = 450;
/// After a dose the rest is judged again this much later.
pub const AFTER_DOSE_MINUTES: i64 = 90;
/// The second reminder of the same open insulin, and the pause between the later ones.
pub const AGAIN_MINUTES: i64 = 30;
pub const REPEAT_MINUTES: i64 = 90;

/// When open insulin is due: the meal it belongs to and whether it fits now (early, due, wait or later).
#[derive(Clone, Debug, Serialize)]
pub struct OpenTiming {
    pub meal_at: Instant,
    /// The planned second part while no dose could have been it.
    pub planned_units: Option<Decimal>,
    pub due_at: Instant,
    pub state: &'static str,
    /// Until when a planned second part waits at most.
    pub latest_at: Option<Instant>,
}

/// The latest main meal or split entry of the last TO_MINUTES, else the entry with the most carbs: a small snack
/// after a large one does not put the reminder off.
fn reference(treatments: &[Treatment], now: Instant) -> Option<&Treatment> {
    let eaten = || {
        treatments.iter().filter(|item| {
            item.carbs > Decimal::ZERO
                && item.at <= now
                && now - item.at <= Duration::minutes(TO_MINUTES)
        })
    };
    eaten()
        .filter(|item| item.is_main_meal() || item.split.is_some())
        .max_by_key(|item| item.at)
        .or_else(|| eaten().max_by_key(|item| (item.carbs, item.at)))
}

/// The meal open insulin belongs to and when it is due, None without carbs in the last TO_MINUTES.
pub fn timing(
    treatments: &[Treatment],
    entries: &[Reading],
    settings: &Settings,
    now: Instant,
) -> Option<OpenTiming> {
    let meal = reference(treatments, now)?;
    let plan = meal.split.as_ref().map(|part| split::Plan {
        meal_at: meal.at,
        units: part.units,
        due_at: meal.at + Duration::minutes(part.delay_minutes),
    });
    let dose = treatments
        .iter()
        .filter(|item| {
            meal.at + Duration::minutes(split::FIRST_PART_MINUTES) < item.at
                && item.at <= now
                && item.has_rapid_dose()
                && plan
                    .as_ref()
                    .is_none_or(|plan| item.at >= plan.due_at || split::takes_rest(item))
        })
        .map(|item| item.at)
        .max();
    if let (Some(plan), None) = (&plan, dose) {
        let when = split::timing(plan, entries, settings, now);
        return Some(OpenTiming {
            meal_at: meal.at,
            planned_units: Some(plan.units),
            due_at: plan.due_at,
            state: when.state,
            latest_at: Some(when.latest_at),
        });
    }
    let first = plan.map_or(meal.at + Duration::minutes(FROM_MINUTES), |plan| {
        plan.due_at
    });
    let due_at = dose.map_or(first, |at| {
        first.max(at + Duration::minutes(AFTER_DOSE_MINUTES))
    });
    let state = if now < due_at {
        "later"
    } else if split::low_or_falling(&current_status(entries, settings, now)) {
        "wait"
    } else {
        "due"
    };
    Some(OpenTiming {
        meal_at: meal.at,
        planned_units: None,
        due_at,
        state,
        latest_at: None,
    })
}

/// The open amount: the correction without food, or the planned part without a fresh glucose value.
pub fn units(correction: Option<Decimal>, planned: Option<Decimal>) -> Option<Decimal> {
    correction
        .or(planned)
        .map(half_units)
        .filter(|units| *units >= MIN_UNITS)
}

/// Whether the reminder may be sent now, given when it was sent before: `sent` since the last dose or meal.
pub fn may_remind(
    treatments: &[Treatment],
    timing: &OpenTiming,
    sent: &[Instant],
    now: Instant,
) -> bool {
    let since = treatments
        .iter()
        .filter(|item| item.at <= now && item.has_rapid_dose())
        .map(|item| item.at)
        .max()
        .map_or(timing.meal_at, |at| at.max(timing.meal_at));
    let sent: Vec<Instant> = sent.iter().copied().filter(|at| *at > since).collect();
    let Some(last) = sent.iter().max() else {
        return true;
    };
    let pause = if sent.len() == 1 {
        AGAIN_MINUTES
    } else {
        REPEAT_MINUTES
    };
    now - *last >= Duration::minutes(pause)
}
