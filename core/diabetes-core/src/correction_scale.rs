//! The dose slider: one scale for every dose, from little to much need, with the recommendation marked.
//!
//! The recommendation is always the dose help's normal dose, which corrects to `dose_target_mgdl` (user
//! decision 2026-12-11). Until then a correction after a meal moved the recommendation to the slider's lower
//! end after a steep rise and to its upper end after a flat one (personal analysis 21.09.–07.11.: after a flat
//! rise the right correction was in the median 1.45 × the dose help's, after a steep one 0.85 ×), while the
//! expected value still came from the unchanged forecast, so the slider showed e.g. 47 mg/dL expected for the
//! recommended dose. A meal that keeps rising or falls back is the forecast's job, not a second rule on top of
//! the dose.
//!
//! Correction: ×0.6 but at least 1 IE less, ×1.4 (the spread of the right correction over 122 moments:
//! quartiles 0.55 and 1.45 × the dose help's). Meal: ×0.75 but at least 1 IE less, ×1.2 (quartiles of what
//! the meal needed against the dose given: 0.75 / 1.16). The corridor (where glucose ended about 4 h later
//! relative to the expected value, 10/25/50/75/90 %) comes from correction decision points and from 117 main
//! meals.

use crate::dosing::half_units;
use crate::model::{Instant, Treatment};
use rust_decimal::Decimal;
use rust_decimal_macros::dec;
use serde::Serialize;

pub const CORRECTION_LOW_FACTOR: Decimal = dec!(0.6);
pub const CORRECTION_HIGH_FACTOR: Decimal = dec!(1.4);
/// IE
pub const LOW_MIN_GAP: Decimal = dec!(1);
/// a meal counts until 7.5 h after its start, as the former "BZ prüfen" reminder
pub const TO_MINUTES: i64 = 450;

pub const MEAL_LOW_FACTOR: Decimal = dec!(0.75);
pub const MEAL_HIGH_FACTOR: Decimal = dec!(1.2);
pub const SLIDER_MIN_SPAN: Decimal = dec!(0.5);

/// A rapid dose at most this long ago keeps the corridor's upper side wide.
pub const RECENT_INSULIN_MINUTES: i64 = 120;

/// What sets how far a correction may miss: minutes since the last rapid dose and whether the latest main
/// meal (at most TO_MINUTES ago) has unsure carbs.
#[derive(Clone, Debug, Default, Serialize, serde::Deserialize)]
pub struct Situation {
    #[serde(default)]
    pub minutes_since_insulin: Option<i64>,
    #[serde(default)]
    pub unsure: bool,
}

/// The situation of a correction at `now`.
pub fn situation(treatments: &[Treatment], now: Instant) -> Situation {
    let past = || treatments.iter().filter(|item| item.at <= now);
    let last = past()
        .filter(|item| item.has_rapid_dose())
        .map(|item| item.at)
        .max();
    let meal = past()
        .filter(|item| item.is_main_meal())
        .max_by_key(|item| item.at)
        .filter(|item| (now - item.at).num_minutes() <= TO_MINUTES);
    Situation {
        minutes_since_insulin: last.map(|at| (now - at).num_minutes()),
        unsure: meal
            .is_some_and(|item| item.carbs_certainty == Some(crate::kinds::Certainty::Unsure)),
    }
}

/// How far glucose about 4 h later spread around the expected value (10/25/50/75/90 %, mg/dL), centred on it:
/// the median is 0, so the expected value always sits inside "meist" (user decision 2026-12-11: "Erwartet ist
/// höher als meist"; the forecast has to be right, a fixed offset is no answer).
/// Measured (analysen/korrektur-sicherheit-2026-11-29, 1,072 correction decision points after 124 meals,
/// 21.09.-29.11.2026; 117 main meals) the ends lay at -105/-70/-30/+15/+60 (last rapid dose under 2 h ago),
/// -100/-75/-35/+65/+130 (the same with unsure carbs), -105/-75/-35/-10/+25 (2 h and longer) and
/// -89/-44/-8/+33/+79 (meal). Their medians were not a stable property of the model: the same miss was -33 in
/// Sep-Oct, -18 on vacation and +46 in December (analysen/prognose-anstieg-2026-12-11), so only the spread
/// around the median is kept. The upper side still narrows once the last rapid dose is 2 h old, and unsure carbs
/// widen it before that.
pub fn corridor(situation: Option<&Situation>, correction: bool) -> [i64; 5] {
    if !correction {
        return [-81, -36, 0, 41, 87];
    }
    let situation = situation.cloned().unwrap_or_default();
    let recent = situation
        .minutes_since_insulin
        .is_some_and(|minutes| minutes < RECENT_INSULIN_MINUTES);
    match (recent, situation.unsure) {
        (true, true) => [-65, -40, 0, 100, 165],
        (true, false) => [-75, -40, 0, 45, 90],
        (false, _) => [-70, -40, 0, 25, 60],
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct DoseRange {
    pub min_units: Decimal,
    pub max_units: Decimal,
    pub recommended_units: Decimal,
    pub normal_units: Decimal,
    pub corridor_mgdl: Vec<i64>,
}

/// Slider ends around the dose help's normal dose (0.5 IE steps), which is the recommendation.
pub fn dose_range(normal: Decimal, correction: bool, situation: Option<&Situation>) -> DoseRange {
    let (low_factor, high_factor) = if correction {
        (CORRECTION_LOW_FACTOR, CORRECTION_HIGH_FACTOR)
    } else {
        (MEAL_LOW_FACTOR, MEAL_HIGH_FACTOR)
    };
    let low = half_units(
        (normal * low_factor)
            .min(normal - LOW_MIN_GAP)
            .max(Decimal::ZERO),
    );
    let high = half_units(normal * high_factor).max(normal + SLIDER_MIN_SPAN);
    DoseRange {
        min_units: low,
        max_units: high,
        recommended_units: normal,
        normal_units: normal,
        corridor_mgdl: corridor(situation, correction).to_vec(),
    }
}
