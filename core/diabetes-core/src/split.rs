//! Split bolus for large meals and snacks: a share of the dose now, the rest later.
//!
//! Rapid insulin is mostly done after 2 h while a large meal and its fat/protein still raise glucose for
//! hours, so the full dose up front means too much insulin early and too little late. The plan is stored with
//! the meal entry in Nightscout (`[DASP:<IE>@<minutes>]`). It sets when open insulin is first reminded of
//! (open_insulin.rs) and what the form preselects; the amount always comes from the current forecast. Carbs
//! eaten while it is open choose whether their dose takes the second part along (`with_second_part`, user
//! request 2026-12-06: holding the rise for every later snack left the second part out when a cappuccino in
//! the afternoon was meant to carry it). The form preselects: in the first hour after the meal
//! (`HOLD_RISE_MINUTES`, the hour from which the second part may be due early) the dose covers the new carbs
//! only (a dessert) and the forecast's rise stays with the second part, which is not due yet; later the dose
//! takes the forecast's rise, i.e. the second part, along. Such a dose is saved with `SECOND_PART_MARKER`
//! and closes the plan; a dose for the carbs only leaves it open. Insulin entered without carbs stays such a
//! dose when it completed a food entry (entry.rs MERGE_MINUTES): on 2026-12-19 the 5 IE injected as second part
//! went into a glass of wine eaten at the same time, and the plan stayed open for three hours.
//!
//! When the second part fits best follows the glucose course: 60 to 105 min after the meal, glucose from
//! 170 mg/dL rising by 10 mg/dL per 15 min or more means the carbs act faster or were more, so it is due
//! early; at the planned time, glucose below 110 or falling by more than 5 mg/dL per 15 min means the first
//! part still lowers enough, so it waits (checked again every round) until 60 min past the planned time. Its
//! amount is always the current forecast's correction; the planned IE stay as orientation.
//!
//! Snacks split by the same rules as main meals (user request 2026-12-12: a 116 g burger with fries counted as a
//! snack of lunch and could not be split); the latest split entry's plan is the open one.
//!
//! `worth_it`: a small second part hardly acts and costs an extra injection (user choice 2026-11-06: not
//! under 5 IE, raised to 6.5 IE 2026-11-17, setting `split_min_units`).

use crate::dosing::half_units;
use crate::episodes::merge_re;
use crate::glucose::{Status, current_status};
use crate::model::{Instant, Reading, Settings, Treatment};
use chrono::Duration;
use rust_decimal::Decimal;
use rust_decimal_macros::dec;
use serde::Serialize;

/// A plan stays open this long past its due time, then it is no longer offered.
pub const OPEN_AFTER_DUE_HOURS: i64 = 3;
/// A dose this soon after the meal still belongs to its first part.
pub const FIRST_PART_MINUTES: i64 = 15;
/// Carbs dosed this soon after the meal leave the forecast's rise to the second part by default; later ones
/// take it along.
pub const HOLD_RISE_MINUTES: i64 = 60;
/// Marks a dose with carbs that took the open second part along (in the entry's Nightscout note).
pub const SECOND_PART_MARKER: &str = "[DASP2]";
/// Early second part: from this long after the meal until EARLY_BEFORE_DUE before the planned time
/// ...
pub const EARLY_FROM_MINUTES: i64 = 60;
pub const EARLY_BEFORE_DUE_MINUTES: i64 = 15;
/// ... with glucose at least this high and rising at least this much per 15 minutes.
///
/// User decision 2026-12-21 (was 180 and 15; analysis note `split-erinnerung-2026-12-21.md` in the project
/// files): on 55 split meals since August, the injected second part moved to each rule's time, the old rule left
/// 25.5 % of the 5 h after the meal above 180 and 5.3 % below 70, 160 and 10 left 24.1 % and 6.9 %. A fixed time
/// was worse at equal lows (105 min: 27.3 % and 6.4 %). On 2026-12-21 the old rule missed a lunch that stayed
/// above 180 from 89 min on while rising 6 to 14 mg/dL per 15 min; the new one comes about 60 min after it.
///
/// User decision 2026-12-23: 170 instead of 160, halfway back (analysis note `split-erinnerung-2026-12-23.md`):
/// 160 came 9 times at the peak, so the second part was injected into glucose turning by itself (a lunch that
/// day, 187 rising 35 at 60 min, down to 124 half an hour later). On 58 split meals 170 and 10 leave 24.0 %
/// above 180 and 6.0 % below 70 (160: 23.0 and 7.0; 180 and 15: 24.9 and 5.6), 6 reminders at the peak.
/// Starting at 75 min instead was worse above 180 at equal lows (160 and 10: 25.0 and 6.1).
pub const EARLY_MGDL: Decimal = dec!(170);
pub const EARLY_RISE_MGDL: Decimal = dec!(10);
/// Waiting at the planned time: glucose below this or falling by more than this per 15 minutes ...
pub const WAIT_BELOW_MGDL: Decimal = dec!(110);
pub const WAIT_FALL_MGDL: Decimal = dec!(5);
/// ... for at most this long past the planned time.
pub const WAIT_AT_MOST_MINUTES: i64 = 60;

#[derive(Clone, Debug, Serialize)]
pub struct Offer {
    pub first_percent: i64,
    pub delay_minutes: i64,
}

/// Whether the entry form offers a split: a meal or snack from split_min_grams, or any fat/protein one.
pub fn offer(carbs: Decimal, settings: &Settings, fat: bool) -> Option<Offer> {
    let minimum = settings.split_min_grams;
    if minimum <= 0 || carbs <= Decimal::ZERO || (carbs < Decimal::from(minimum) && !fat) {
        return None;
    }
    Some(Offer {
        first_percent: settings.split_first_percent,
        delay_minutes: settings.split_delay_minutes,
    })
}

/// Whether the meal's full dose is large enough to split.
pub fn worth_it(full_units: Option<Decimal>, settings: &Settings) -> bool {
    full_units.is_none_or(|units| units >= settings.split_min_units)
}

/// The later part of a split: the carbs' dose with all its surcharges (no correction) beyond `first_percent`,
/// in half units. The correction belongs to the first part (user decision 2026-12-12).
///
/// User decision 2026-12-24: the surcharges (meal, size, calculated fat/protein, late rise) are divided like the
/// carbs instead of going entirely into the second part. Analysis note `eigene-eingriffe-2026-12-24.md` in the
/// project files: on 65 split meals from 80 g at home (21.09.–23.12.), same total, all own rapid insulin of the
/// 5 h after the meal replaced by the plan (the app's Fiasp curve and KF), the surcharges in the second part put
/// a median 55 % of the dose now and left 55.3 % of those 5 h in range, 1.4 % below 70, 0.4 % below 54 (with the
/// user's own total); dividing them like the rest gave 59.1 / 2.1 / 0.5 %, in December (15 meals) 63.0 / 1.2 /
/// 0.0 % instead of 54.2 / 0.5 / 0.0 % (with the model's total 67.6 / 2.1 / 0.6 instead of 58.3 / 2.0 / 0.7). 70 %
/// now gained more time in range at clearly more lows (December 70.5 / 3.1 / 0.2). The user had moved more into
/// the first part by hand at such meals and fared better (24 of 29 decided cases from 80 g).
pub fn later_part(carb_units: Decimal, first_percent: i64) -> Decimal {
    let carb_units = carb_units.max(Decimal::ZERO);
    carb_units - half_units(carb_units * Decimal::from(first_percent) / dec!(100))
}

/// The injectable first part and the rest; with later_units (calculated surcharge) the rest is that.
pub fn parts(
    full_units: Decimal,
    first_percent: i64,
    later_units: Option<Decimal>,
) -> (Decimal, Decimal) {
    if let Some(later) = later_units {
        let later = later.max(Decimal::ZERO).min(full_units);
        return (full_units - later, later);
    }
    let now = half_units(full_units * Decimal::from(first_percent) / dec!(100));
    (now, full_units - now)
}

#[derive(Clone, Debug, Serialize)]
pub struct Plan {
    pub meal_at: Instant,
    pub units: Decimal,
    pub due_at: Instant,
}

/// The latest planned second part that has not been injected yet.
pub fn open_plan(treatments: &[Treatment], now: Instant) -> Option<Plan> {
    let meal = treatments
        .iter()
        .filter(|item| item.split.is_some() && item.carbs > Decimal::ZERO && item.at <= now)
        .fold(None::<&Treatment>, |best, item| {
            if best.is_none_or(|b| item.at > b.at) {
                Some(item)
            } else {
                best
            }
        })?;
    let split = meal.split.as_ref().unwrap();
    let due = meal.at + Duration::minutes(split.delay_minutes);
    if now > due + Duration::hours(OPEN_AFTER_DUE_HOURS) {
        return None;
    }
    let injected = treatments.iter().any(|item| {
        meal.at + Duration::minutes(FIRST_PART_MINUTES) < item.at
            && item.at <= now
            && item.has_rapid_dose()
            && takes_rest(item)
    });
    if injected {
        return None;
    }
    Some(Plan {
        meal_at: meal.at,
        units: split.units,
        due_at: due,
    })
}

/// Whether a dose covers more than its own carbs: entered without carbs (also when it only completed a food
/// entry), or one that took the rest along.
pub fn takes_rest(item: &Treatment) -> bool {
    item.carbs <= Decimal::ZERO
        || item.notes.contains(SECOND_PART_MARKER)
        || merge_re().is_match(&item.notes)
}

/// Whether a dose with carbs takes the open second part along: the form's choice, else from an hour after
/// the meal.
pub fn with_second_part(plan: &Plan, now: Instant, choice: Option<bool>) -> bool {
    choice.unwrap_or(now >= plan.meal_at + Duration::minutes(HOLD_RISE_MINUTES))
}

#[derive(Clone, Debug, Serialize)]
pub struct Timing {
    pub state: &'static str,
    pub latest_at: Instant,
}

/// Glucose too low or falling for more insulin right now (false without a fresh value).
pub fn low_or_falling(status: &Status) -> bool {
    let value = status.glucose_mgdl.filter(|_| status.fresh);
    let rise = value.and(status.trend.trend_delta_mgdl);
    value.is_some_and(|v| v < WAIT_BELOW_MGDL || rise.is_some_and(|r| r < -WAIT_FALL_MGDL))
}

/// When the second part fits now: early, due, wait (low or falling at the planned time) or later.
pub fn timing(plan: &Plan, entries: &[Reading], settings: &Settings, now: Instant) -> Timing {
    let status = current_status(entries, settings, now);
    let value = status.glucose_mgdl.filter(|_| status.fresh);
    let rise = value.and(status.trend.trend_delta_mgdl);
    let latest = plan.due_at + Duration::minutes(WAIT_AT_MOST_MINUTES);
    if now < plan.due_at {
        let early = plan.meal_at + Duration::minutes(EARLY_FROM_MINUTES) <= now
            && now < plan.due_at - Duration::minutes(EARLY_BEFORE_DUE_MINUTES)
            && value.is_some_and(|v| v >= EARLY_MGDL)
            && rise.is_some_and(|r| r >= EARLY_RISE_MGDL);
        return Timing {
            state: if early { "early" } else { "later" },
            latest_at: latest,
        };
    }
    let waiting = now < latest && low_or_falling(&status);
    Timing {
        state: if waiting { "wait" } else { "due" },
        latest_at: latest,
    }
}
