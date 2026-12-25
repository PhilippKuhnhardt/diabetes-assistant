//! The diary entry form: what a new entry would mean (snack or meal, closing a meal, the basal that
//! rides along, the split chip, the dose options and the slider) and what saving it stores.
//!
//! The adapter (app/services/entry.py) reads the day, the settings, the place chips and, for today, the
//! dose help's snapshot; it hashes the dose check, writes to Nightscout and stores the local marks.

use crate::context::{local_zone, t};
use crate::correction_scale;
use crate::dosing::half_units;
use crate::episodes::{self, Root};
use crate::fpe::{self, Estimate};
use crate::model::{DayType, Instant, MealKind, Settings, Treatment, decimal_of};
use crate::services::{self, DoseHelp, OnBoardView, Snapshot};
use crate::split;
use crate::window;
use crate::wire::iso;
use crate::{CoreError, Res};
use chrono::Duration;
use rust_decimal::prelude::ToPrimitive;
use rust_decimal::{Decimal, RoundingStrategy};
use rust_decimal_macros::dec;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub const MODES: [&str; 3] = ["meal", "exercise", "basal"];
/// fast / slow: the ends of a correction without food after a recent meal; they take the cautious option's place there.
pub const DOSE_VARIANTS: [&str; 3] = ["normal", "cautious", "carbs"];
/// An insulin-only entry this close to a food entry still without insulin completes that entry (user decision
/// 2026-12-06): "Nur eintragen" and then "Nachspritzen" save the food and its dose as two entries a few minutes
/// apart, which the day showed as a snack without insulin and a separate correction. The food entry keeps its
/// time, so the dose moves by at most this much; within it the effect curves barely differ.
pub const MERGE_MINUTES: i64 = 15;
/// The planned second part of a split bolus, offered as its own option while it is open.
pub const SPLIT_VARIANT: &str = "split";
/// The fields a shown suggestion depends on; saving a tapped suggestion re-checks them together with the shown
/// option units. Raw totals and expected values are left out: what still acts decays every second, so they
/// never match between showing and saving, while the rounded doses only change for a real reason.
pub const DOSE_CHECK_KEYS: [&str; 12] = [
    "carbs_g",
    "glucose_at",
    "glucose_mgdl",
    "isf_mgdl_per_unit",
    "target_mgdl",
    "cautious_target_mgdl",
    "units_per_ke",
    "factor_source",
    "day_type",
    "activity_change_mgdl",
    "auto_units_per_ke",
    "recent_rapid_doses",
];
use crate::limits::{
    FINGER_MGDL, MAX_CARBS_G as MAX_CARBS, MAX_UNITS, SPORT_EFFECT_MAX_MGDL, SPORT_EFFECT_MINUTES,
};

fn invalid(message: String) -> CoreError {
    CoreError::Value(message)
}

/// The meal of the stored day the form reads: id, start, source entry and window.
#[derive(Clone, Debug, Deserialize)]
pub struct DayMeal {
    pub id: String,
    pub at: Instant,
    #[serde(default, deserialize_with = "crate::model::opt_text")]
    pub source_id: Option<String>,
    #[serde(default)]
    pub window: Value,
}

/// Everything the form's rules read.
#[derive(Clone, Debug, Deserialize)]
pub struct Inputs {
    /// What the form holds (carbs, insulin, finger_mgdl, as, close_meal, split, fat_protein, fat_g, ...).
    pub payload: Value,
    pub settings: Settings,
    #[serde(default)]
    pub at: Option<Instant>,
    /// The entry's day and today, local (YYYY-MM-DD).
    pub day: String,
    pub today: String,
    /// The day's treatments and meals as stored.
    #[serde(default)]
    pub treatments: Vec<Treatment>,
    #[serde(default)]
    pub meals: Vec<DayMeal>,
    /// Whether the day already has a basal dose.
    #[serde(default)]
    pub basal_today: bool,
    #[serde(default, deserialize_with = "crate::kinds::opt_name")]
    pub day_type: Option<DayType>,
    #[serde(default)]
    pub day_type_source: Option<String>,
    /// The place chips (places.chips) for a carb entry, and the place the entry will be saved with.
    #[serde(default)]
    pub place: Value,
    #[serde(default)]
    pub place_id: Value,
    /// The dose help's snapshot of now; only for today.
    #[serde(default)]
    pub snapshot: Option<Snapshot>,
}

fn text_of(value: Option<&Value>) -> Option<String> {
    match value? {
        Value::Null => None,
        Value::String(text) => Some(text.trim().to_string()),
        Value::Number(number) => Some(number.to_string()),
        Value::Bool(flag) => Some(if *flag { "True" } else { "False" }.to_string()),
        other => Some(other.to_string()),
    }
}

/// A typed amount: empty is None, text that is no finite number is Err.
fn amount(value: Option<&Value>) -> Result<Option<Decimal>, ()> {
    match text_of(value) {
        None => Ok(None),
        Some(text) if text.is_empty() => Ok(None),
        Some(text) => decimal_of(&Value::String(text)).map(Some).ok_or(()),
    }
}

/// A place id typed as number or text.
pub(crate) fn whole(value: Decimal) -> i64 {
    value.trunc().to_i64().unwrap_or_default()
}

/// Empty carbohydrates mean a correction without food; invalid input yields None.
pub fn carbs(payload: &Value) -> Option<Decimal> {
    match amount(payload.get("carbs")) {
        Ok(None) => Some(Decimal::ZERO),
        Ok(Some(value)) if Decimal::ZERO <= value && value <= MAX_CARBS => Some(value),
        _ => None,
    }
}

/// The glucose drop typed for a sport session (the form shows the signed change, −70 lowers); None when left
/// empty, so the session follows the setting of its kind.
pub fn sport_drop(payload: &Value) -> Res<Option<Decimal>> {
    match amount(payload.get("sport_effect_mgdl")) {
        Ok(None) => Ok(None),
        Ok(Some(change)) if change.abs() <= SPORT_EFFECT_MAX_MGDL => Ok(Some(-change)),
        Ok(Some(_)) => Err(invalid(t(
            "Sporteinfluss muss zwischen −500 und 500 mg/dL liegen",
        ))),
        Err(()) => Err(invalid(t("Ungültiger Sporteinfluss"))),
    }
}

/// The session's own effect duration in minutes (the same field as on the entry card); None follows its kind.
pub fn sport_minutes(payload: &Value) -> Res<Option<i64>> {
    match payload.get("sport_minutes") {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(text)) if text.is_empty() => Ok(None),
        Some(Value::Number(number)) => match number.as_f64() {
            Some(minutes)
                if (*SPORT_EFFECT_MINUTES.start() as f64..=*SPORT_EFFECT_MINUTES.end() as f64)
                    .contains(&minutes) =>
            {
                Ok(Some(minutes.round_ties_even() as i64))
            }
            _ => Err(invalid(t(
                "Die Wirkdauer muss zwischen 0,5 und 24 h liegen.",
            ))),
        },
        _ => Err(invalid(t(
            "Die Wirkdauer muss zwischen 0,5 und 24 h liegen.",
        ))),
    }
}

/// Blood glucose measured by hand in the form; empty means none, out of range is an error.
pub fn finger(payload: &Value) -> Res<Option<Decimal>> {
    match amount(payload.get("finger_mgdl")) {
        Ok(None) => Ok(None),
        Ok(Some(value)) if FINGER_MGDL.contains(&value) => Ok(Some(value)),
        _ => Err(invalid(t(
            "Blutig gemessener BZ muss zwischen 20 und 600 mg/dL liegen",
        ))),
    }
}

struct Form<'a> {
    inputs: &'a Inputs,
    mode: &'a str,
    carbs: Option<Decimal>,
    finger: Option<Decimal>,
}

impl<'a> Form<'a> {
    fn new(inputs: &'a Inputs) -> Res<Form<'a>> {
        let mode = inputs
            .payload
            .get("mode")
            .and_then(Value::as_str)
            .unwrap_or("meal");
        let mode = MODES
            .iter()
            .find(|m| **m == mode)
            .copied()
            .ok_or_else(|| invalid(t("Ungültiger Eintragstyp")))?;
        let finger = if mode == "meal" {
            finger(&inputs.payload)?
        } else {
            None
        };
        Ok(Form {
            inputs,
            mode,
            carbs: carbs(&inputs.payload),
            finger,
        })
    }

    fn payload(&self, key: &str) -> Option<&Value> {
        self.inputs.payload.get(key)
    }

    fn flag(&self, key: &str) -> bool {
        self.payload(key) == Some(&Value::Bool(true))
    }

    fn settings(&self) -> &Settings {
        &self.inputs.settings
    }

    fn is_today(&self) -> bool {
        self.inputs.day == self.inputs.today
    }

    fn before_breakfast_end(&self) -> bool {
        self.local_minute()
            .is_some_and(|minute| minute < self.settings().breakfast_end_minute)
    }

    /// The local clock's minute of the day at the entry's time.
    fn local_minute(&self) -> Option<i64> {
        let zone = local_zone(&self.settings().timezone);
        self.inputs.at.map(|at| zone.minute_of_day(&at))
    }
}

/// How a new carb entry is assigned: snack of a preceding main meal (unless flipped to its own meal), and
/// whether it can end that meal instead.
#[derive(Clone, Debug)]
struct Assignment {
    meal: Option<MealKind>,
    at: Option<Instant>,
    own_meal: MealKind,
    snack: bool,
    own_meal_taken: bool,
    close: Option<Close>,
}

#[derive(Clone, Debug)]
struct Close {
    meal: MealKind,
    at: Instant,
    meal_id: String,
    start: Instant,
    end: Instant,
    active: bool,
}

/// What the form shows of the assignment: the meal a snack belongs to and the chip that ends that meal.
#[derive(Clone, Debug, Serialize)]
pub struct AssignmentView {
    pub meal: Option<MealKind>,
    pub at: Option<String>,
    pub own_meal: MealKind,
    pub snack: bool,
    pub own_meal_taken: bool,
    pub close: Option<CloseView>,
}

#[derive(Clone, Debug, Serialize)]
pub struct CloseView {
    pub meal: MealKind,
    pub at: String,
    pub end: String,
    pub active: bool,
}

impl Assignment {
    fn view(&self) -> AssignmentView {
        AssignmentView {
            meal: self.meal,
            at: self.at.map(|at| iso(&at)),
            own_meal: self.own_meal,
            snack: self.snack,
            own_meal_taken: self.own_meal_taken,
            close: self.close.as_ref().map(|c| CloseView {
                meal: c.meal,
                at: iso(&c.at),
                end: iso(&c.end),
                active: c.active,
            }),
        }
    }
}

fn instant(value: Option<&Value>) -> Option<Instant> {
    value
        .and_then(Value::as_str)
        .and_then(|text| chrono::DateTime::parse_from_rfc3339(text).ok())
        .map(|at| at.with_timezone(&chrono::Utc))
}

/// A new carb entry right after a main meal counts as its snack unless flipped to its own meal.
///
/// When the day already has a main meal of the entry's own kind, it can only be a snack (of the preceding
/// meal, or of no meal), so each kind counts once a day. An entry below SMALL_SNACK_GRAMS that would start
/// a main meal is a snack of no meal until flipped, so a bite before sport does not take the day's meal.
fn assignment(form: &Form) -> Option<Assignment> {
    let (at, carbs) = (form.inputs.at?, form.carbs?);
    if form.mode != "meal" || carbs <= Decimal::ZERO {
        return None;
    }
    let settings = form.settings();
    let treatments = &form.inputs.treatments;
    let own_meal = episodes::meal_kind_at(at, settings).1;
    let taken = episodes::taken_meal(at, treatments.iter(), settings);
    let root = episodes::preceding_meal(at, treatments.iter(), settings);
    let as_meal = form.payload("as").and_then(Value::as_str) == Some("meal");
    if root.is_none() && taken.is_none() {
        if carbs >= episodes::SMALL_SNACK_GRAMS {
            return None;
        }
        return Some(Assignment {
            meal: None,
            at: None,
            own_meal,
            snack: !as_meal,
            own_meal_taken: false,
            close: None,
        });
    }
    let result = if taken.is_some() {
        Assignment {
            meal: root.as_ref().map(|r| r.meal),
            at: root.as_ref().map(|r| r.at),
            own_meal,
            snack: true,
            own_meal_taken: true,
            close: None,
        }
    } else {
        let root = root.as_ref().unwrap();
        Assignment {
            meal: Some(root.meal),
            at: Some(root.at),
            own_meal,
            snack: !as_meal,
            own_meal_taken: false,
            close: None,
        }
    };
    Some(closing(form, root.as_ref(), result))
}

/// A snack after a main meal can end that meal instead: the meal's window then ends at the entry, the same
/// manual window "Zeitraum anpassen" sets, so the snack and anything later no longer count in its factor. A
/// meal whose manual window already ended keeps no snacks.
fn closing(form: &Form, root: Option<&Root>, mut result: Assignment) -> Assignment {
    let Some(root) = root.filter(|_| result.snack) else {
        return result;
    };
    let at = form.inputs.at.unwrap();
    let Some(meal) = form
        .inputs
        .meals
        .iter()
        .find(|m| m.source_id.is_some() && m.source_id == root.id)
    else {
        return result;
    };
    let (Some(start), Some(end)) = (
        instant(meal.window.get("start")),
        instant(meal.window.get("end")),
    ) else {
        return result;
    };
    if meal
        .window
        .get("manual")
        .and_then(Value::as_bool)
        .unwrap_or(false)
        && end <= at
    {
        return Assignment {
            meal: None,
            at: None,
            ..result
        };
    }
    if end <= at || window::problem(meal.at, start, at).is_some() {
        return result; // Too soon after the meal to end it here.
    }
    let active = form.flag("close_meal");
    result.close = Some(Close {
        meal: root.meal,
        at: root.at,
        meal_id: meal.id.clone(),
        start,
        end: at,
        active,
    });
    if active {
        result.meal = None;
        result.at = None;
    }
    result
}

/// The local minute from which the entry form offers the usual basal dose: 06:00. User report 2026-12-26
/// (a mark from the iPhone app at 00:08, "Bitte kein Basal vor 6"): a late-evening correction just after
/// midnight belongs to a day without basal yet, so the chip came preselected and the basal of the new
/// day was nearly saved a few hours after the last one. An entry between midnight and 06:00 is still the
/// evening's; the basal belongs to the morning.
const BASAL_OFFER_FROM_MINUTE: i64 = 6 * 60;

/// From 06:00 to breakfast end, while the day has no basal yet, the usual dose rides along.
fn basal_units(form: &Form) -> Decimal {
    let units = form.settings().basal_default_units;
    if form.mode != "meal"
        || units <= Decimal::ZERO
        || form.inputs.basal_today
        || !form.before_breakfast_end()
        || form
            .local_minute()
            .is_none_or(|minute| minute < BASAL_OFFER_FROM_MINUTE)
    {
        return Decimal::ZERO;
    }
    units
}

/// The calculated fat/protein surcharge (fpe.rs) when the form chose it. Snacks carry it like meals.
fn fpe_surcharge(form: &Form) -> Option<Estimate> {
    if form.mode != "meal" || form.carbs.is_none_or(|c| c.is_zero()) {
        return None;
    }
    let found = fpe::estimate(&form.inputs.payload, form.settings());
    found.filter(|f| fpe::chosen(Some(f), &form.inputs.payload))
}

/// The split-bolus chip as the form shows it.
#[derive(Clone, Debug, Serialize)]
pub struct SplitChip {
    pub first_percent: i64,
    pub delay_minutes: i64,
    /// Present (true) when the calculated fat/protein surcharge is the later part.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fpe: Option<bool>,
    pub active: bool,
    pub due_at: String,
    /// With the calculated surcharge: the later part in IE, whatever total is chosen.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub later_units: Option<Decimal>,
}

/// The split-bolus chip: offered and preselected for a large or fat/protein meal or snack; the form can switch it off.
fn split_chip(form: &Form) -> Option<SplitChip> {
    let (carbs, at) = (form.carbs.filter(|c| !c.is_zero())?, form.inputs.at?);
    if form.mode != "meal" {
        return None;
    }
    let calculated = fpe_surcharge(form);
    // With the calculated surcharge every meal or snack may split; the dose drops the split again when the
    // surcharge stays small.
    let offer = split::offer(
        carbs,
        form.settings(),
        form.flag("fat_protein") || form.flag("late") || calculated.is_some(),
    )?;
    Some(SplitChip {
        first_percent: offer.first_percent,
        delay_minutes: offer.delay_minutes,
        fpe: calculated.is_some().then_some(true),
        active: form.payload("split") != Some(&Value::Bool(false)),
        due_at: iso(&(at + Duration::minutes(offer.delay_minutes))),
        later_units: None,
    })
}

fn dose_help(snapshot: &Snapshot, payload: Value) -> Res<DoseHelp> {
    let mut snapshot = snapshot.clone();
    snapshot.payload = payload;
    services::dose_help(&snapshot)
}

/// One dose option of the form: normal, carbs only, the fast/slow ends of a correction or the planned second
/// part of a split.
#[derive(Clone, Debug, Serialize)]
pub struct DoseOption {
    pub variant: &'static str,
    /// IE to inject now (the first part while a split is active).
    pub units: Decimal,
    pub expected_mgdl: Option<Decimal>,
    pub savable: bool,
    /// Split active: the whole dose, the later part and when it is due.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub full_units: Option<Decimal>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub later_units: Option<Decimal>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub later_at: Option<String>,
    /// The open second part of a split (variant "split").
    #[serde(flatten)]
    pub second_part: Option<SecondPart>,
}

#[derive(Clone, Debug, Serialize)]
pub struct SecondPart {
    pub due_at: Instant,
    pub planned_units: Decimal,
}

impl DoseOption {
    fn new(variant: &'static str, units: Decimal, expected_mgdl: Option<Decimal>) -> DoseOption {
        DoseOption {
            variant,
            units,
            expected_mgdl,
            savable: units <= MAX_UNITS,
            full_units: None,
            later_units: None,
            later_at: None,
            second_part: None,
        }
    }
}

/// The dose slider around the normal dose (correction_scale.dose_range): ends, recommendation, where glucose
/// likely ends and, for a split meal, how a total is divided.
#[derive(Clone, Debug, Serialize)]
pub struct Slider {
    #[serde(flatten)]
    pub range: correction_scale::DoseRange,
    pub expected_mgdl: Option<Decimal>,
    pub isf_mgdl_per_unit: Option<Decimal>,
    pub first_percent: Option<i64>,
    pub later_at: Option<String>,
    pub later_units: Option<Decimal>,
}

/// The dose part of the form for today: the dose help with its options resolved for display.
#[derive(Clone, Debug, Serialize)]
pub struct DoseView {
    #[serde(flatten)]
    pub help: DoseHelp,
    pub options: Vec<DoseOption>,
    /// What the adapter hashes into the dose check a tapped suggestion is saved with.
    pub check_material: Value,
    pub finger_offer: bool,
    pub slider: Option<Slider>,
}

/// The form's dose part: the options, or a message why there are none.
#[derive(Clone, Debug, Serialize)]
#[serde(untagged)]
pub enum Dose {
    Shown(Box<DoseView>),
    Message { message: String },
}

impl Dose {
    fn view(&self) -> Option<&DoseView> {
        match self {
            Dose::Shown(view) => Some(view),
            Dose::Message { .. } => None,
        }
    }
}

/// The suggestion for today, with its options already resolved for display; `split` is the chip as the dose
/// leaves it (dropped when the dose is too small to split, re-divided for the calculated surcharge).
fn dose(
    form: &Form,
    assignment: Option<&Assignment>,
    split: Option<SplitChip>,
) -> Res<(Dose, Option<SplitChip>)> {
    let message = |text: String| Dose::Message { message: text };
    let Some(carbs) = form.carbs.filter(|_| form.mode == "meal") else {
        return Ok((message(String::new()), split));
    };
    let Some(snapshot) = form.inputs.snapshot.as_ref().filter(|_| form.is_today()) else {
        let text = if carbs > Decimal::ZERO {
            t("Eine aktuelle Empfehlung gibt es nur für den heutigen Tag.")
        } else {
            String::new()
        };
        return Ok((message(text), split));
    };
    let has_carbs = carbs > Decimal::ZERO;
    let mut request = json!({
        "carbs": carbs.to_string(), "snack": assignment.is_some_and(|a| a.snack),
        "fat_protein": has_carbs && form.flag("fat_protein"),
        "late": has_carbs && form.flag("late"),
        "place_id": if has_carbs { form.inputs.place_id.clone() } else { Value::Null },
        "finger_mgdl": form.finger.map(|f| f.to_string()), "finger_at": form.inputs.at.map(|at| iso(&at)),
    });
    if has_carbs {
        for key in [
            "fat_g",
            "protein_g",
            "surcharge_mode",
            "fpe_level",
            "second_part",
        ] {
            request[key] = form.payload(key).cloned().unwrap_or(Value::Null);
        }
    }
    let mut help = dose_help(snapshot, request)?;
    // With carbs every option uses the calculated factor; until it has enough meals the breakfast day-type
    // median or Nightscout's I:C stands in (DoseHelp::normal, carbs_only).
    let (normal_units, normal_expected) = help.normal();
    let settings = form.settings();
    let mut split = split;
    // The second part covers the carbs, the correction belongs to now (user decision 2026-12-12: at 57 mg/dL
    // the first part is smaller, the second part as usual), so whether a split is worth it, and its later
    // part, follow the carbs-only dose.
    let carb_units = help.carbs_only().0;
    if split.is_some() && !split::worth_it(carb_units, settings) {
        // The carbs' dose is too small to split: all of it now, no chip.
        split = None;
    }
    let first_share = |later: Decimal| {
        let share = match normal_units {
            Some(full) if full > Decimal::ZERO => dec!(100) * (full - later) / full,
            _ => dec!(100),
        };
        share
            .clamp(Decimal::ZERO, dec!(100))
            .round_dp_with_strategy(0, RoundingStrategy::MidpointNearestEven)
            .to_i64()
            .unwrap_or(100)
    };
    if let Some(chip) = split.clone().filter(|chip| chip.fpe.is_some()) {
        // Calculated surcharge: it decides whether a meal below split_min_grams splits; the division is the usual one.
        let chosen = fpe_surcharge(form).is_some();
        let minimum = Decimal::from(settings.split_min_grams);
        if !chosen {
            // The static surcharge was used after all: the usual rule (carbs, fat mark) decides.
            if carbs < minimum && !form.flag("fat_protein") && !form.flag("late") {
                split = None;
            } else {
                split = Some(SplitChip { fpe: None, ..chip });
            }
        } else {
            let later = half_units(help.suggestion.auto_surcharge_units.unwrap_or_default());
            if later < fpe::SPLIT_LATER_MIN_UNITS {
                // Too little surcharge to split for (none at all without an Automatik factor): a large meal
                // splits all the same (user report 2026-12-12: 108 g at 57 mg/dL showed the whole dose now),
                // a small one not at all.
                if carbs < minimum {
                    split = None;
                } else {
                    split = Some(SplitChip { fpe: None, ..chip });
                }
            } else {
                split = Some(SplitChip { fpe: None, ..chip });
            }
        }
    }
    if let Some(chip) = split.clone().filter(|chip| chip.fpe.is_none()) {
        // The split: the later part is the share after split_first_percent of the carbs' dose with all its
        // surcharges (meal, size, fat/protein, late rise), the first part the rest of the chosen total, so a
        // correction (up or down) is all in the first part (split.rs later_part).
        if let Some(base) = carb_units {
            let later = split::later_part(base, chip.first_percent);
            split = Some(SplitChip {
                later_units: Some(later),
                first_percent: first_share(later),
                ..chip
            });
        }
    }
    let active = split.as_ref().filter(|chip| chip.active);
    let mut options: Vec<DoseOption> = Vec::new();
    for variant in DOSE_VARIANTS {
        if variant == "carbs" && !has_carbs {
            continue;
        }
        if variant == "cautious" {
            continue; // The slider replaces the cautious target.
        }
        let (units, expected) = if variant == "normal" {
            (normal_units, normal_expected)
        } else {
            help.carbs_only()
        };
        let Some(units) = units else { continue };
        let mut option = DoseOption::new(variant, units, expected);
        if let Some(chip) = active {
            // The shown units are the first part; the expected value assumes the planned second part too.
            let (first, later) = split::parts(units, chip.first_percent, chip.later_units);
            option.units = first;
            option.full_units = Some(units);
            option.later_units = Some(later);
            option.later_at = Some(chip.due_at.clone());
            option.savable = first <= MAX_UNITS;
        }
        options.push(option);
    }
    if let (Some(chip), Some(open)) = (active, help.open_insulin.as_mut()) {
        // This entry splits too: the choice names what would be injected now.
        for units in [&mut open.food_units, &mut open.total_units]
            .into_iter()
            .flatten()
        {
            *units = split::parts(*units, chip.first_percent, chip.later_units).0;
        }
    }
    let planned = help
        .open_insulin
        .as_ref()
        .filter(|_| carbs.is_zero() && help.suggestion.entry_units.is_none());
    if let Some(open) = planned {
        // Open insulin is the normal option (the correction); without a fresh glucose value the planned second
        // part stands in.
        options.insert(
            0,
            DoseOption {
                second_part: Some(SecondPart {
                    due_at: open.due_at,
                    planned_units: open.units,
                }),
                ..DoseOption::new(SPLIT_VARIANT, open.units, None)
            },
        );
    }
    // Without a fresh CGM value the form offers its field for blood glucose measured by hand.
    let finger_offer =
        !help.suggestion.glucose_fresh || help.suggestion.glucose_source == Some("finger");
    let fields =
        serde_json::to_value(&help).map_err(|error| CoreError::Value(error.to_string()))?;
    let shown: Vec<Value> = options
        .iter()
        .map(|o| {
            json!([
                o.variant,
                o.units.to_string(),
                o.later_units.map(|u| u.to_string())
            ])
        })
        .collect();
    let material = json!([
        DOSE_CHECK_KEYS
            .iter()
            .map(|key| fields.get(*key).cloned().unwrap_or(Value::Null))
            .collect::<Vec<_>>(),
        shown
    ]);
    let slider = slider(
        help.suggestion.isf_mgdl_per_unit,
        &options,
        carbs,
        help.correction_situation.as_ref(),
        split.as_ref(),
    );
    Ok((
        Dose::Shown(Box::new(DoseView {
            help,
            options,
            check_material: material,
            finger_offer,
            slider,
        })),
        split,
    ))
}

fn slider(
    isf: Option<Decimal>,
    options: &[DoseOption],
    carbs: Decimal,
    situation: Option<&correction_scale::Situation>,
    split: Option<&SplitChip>,
) -> Option<Slider> {
    let find = |variant: &str| options.iter().find(|o| o.variant == variant);
    let base = find(SPLIT_VARIANT).or_else(|| find("normal"))?;
    let normal = base.full_units.unwrap_or(base.units);
    let active = split.filter(|chip| chip.active);
    Some(Slider {
        range: correction_scale::dose_range(normal, carbs.is_zero(), situation),
        expected_mgdl: base.expected_mgdl,
        isf_mgdl_per_unit: isf,
        first_percent: active.map(|c| c.first_percent),
        later_at: active.map(|c| c.due_at.clone()),
        // Calculated surcharge: the later part is that surcharge, whatever total is chosen.
        later_units: active.and_then(|c| c.later_units),
    })
}

/// Today's "Wirkt noch" card, whatever the form currently holds.
fn on_board(form: &Form, dose: &Dose) -> Option<OnBoardView> {
    if !form.is_today() {
        return None;
    }
    if let Some(view) = dose.view() {
        return view.help.on_board.clone();
    }
    form.inputs
        .snapshot
        .as_ref()
        .and_then(|snapshot| dose_help(snapshot, json!({"carbs": "0"})).ok())
        .and_then(|result| result.on_board)
}

/// The food entry an insulin-only entry completes instead of being saved on its own (MERGE_MINUTES).
#[derive(Clone, Debug, Serialize)]
pub struct MergeTarget {
    /// The Nightscout id and the app's event id of the food entry.
    pub id: String,
    pub event_id: String,
    pub at: String,
    pub carbs: Decimal,
}

/// The closest diary food entry without insulin within MERGE_MINUTES of an insulin-only entry: a main meal or
/// a snack (carb entries of other tools and hypo carbs stay apart). A note typed with the insulin keeps it
/// on its own, so the note is not lost.
fn merge_target(form: &Form) -> Option<MergeTarget> {
    let at = form.inputs.at?;
    let payload = &form.inputs.payload;
    let insulin = amount(payload.get("insulin")).ok().flatten()?;
    if form.mode != "meal"
        || form.carbs.is_some_and(|c| c > Decimal::ZERO)
        || insulin <= Decimal::ZERO
        || text_of(payload.get("notes")).is_some_and(|note| !note.is_empty())
    {
        return None;
    }
    let target = |item: &Treatment, event_id: String| MergeTarget {
        id: item.id.clone(),
        event_id,
        at: iso(&item.at),
        carbs: item.carbs,
    };
    // The same entry sent again (kept offline) finds the food entry it already completed.
    if let Some(sent) = text_of(payload.get("event_id")).filter(|id| !id.is_empty()) {
        let mark = format!("[DAM:{sent}]");
        if let Some(item) = form
            .inputs
            .treatments
            .iter()
            .find(|i| i.notes.contains(&mark))
        {
            return episodes::event_id(&item.notes).map(|event_id| target(item, event_id));
        }
    }
    let reach = Duration::minutes(MERGE_MINUTES);
    form.inputs
        .treatments
        .iter()
        .filter(|item| {
            item.carbs > Decimal::ZERO
                && item.insulin.is_zero()
                && !item.id.is_empty()
                && (item.event_type == "Meal Bolus"
                    || (item.event_type == "Carb Correction" && item.notes.contains("[DA2:snack]")))
                && (item.at - at).abs() <= reach
        })
        .filter_map(|item| {
            let event_id = episodes::event_id(&item.notes)?;
            Some((item, event_id))
        })
        .min_by_key(|(item, _)| ((item.at - at).abs(), std::cmp::Reverse(item.at)))
        .map(|(item, event_id)| target(item, event_id))
}

#[derive(Clone, Debug, Serialize)]
pub struct DayTypeView {
    pub value: Option<DayType>,
    pub source: Option<String>,
}

/// Everything the entry form shows for the values typed so far.
#[derive(Clone, Debug, Serialize)]
pub struct Preview {
    pub day: String,
    pub assignment: Option<AssignmentView>,
    pub basal_units: Decimal,
    /// Offered with every food entry before breakfast end.
    pub day_type: Option<DayTypeView>,
    pub split: Option<SplitChip>,
    pub place: Value,
    pub on_board: Option<OnBoardView>,
    pub dose: Dose,
    /// The food entry the typed insulin will complete.
    pub merge: Option<MergeTarget>,
}

/// Everything the entry form shows for the values typed so far.
/// (`carbs` alone: the parsed carbs the adapter needs to decide whether to look up the place chips.)
pub fn preview(inputs: &Inputs) -> Res<Preview> {
    let form = Form::new(inputs)?;
    let assignment = assignment(&form);
    // The day type is offered with every food entry before breakfast end, later it is changed in
    // "Verlauf". It used to be offered only while the day had no carb entry yet, but a meal saved through
    // "Nur eintragen" and dosed afterwards, or a coffee before breakfast, then hid it for the whole morning
    // (user feedback 2026-12-11).
    let day_type_visible =
        form.mode == "meal" && inputs.day_type.is_some() && form.before_breakfast_end();
    let split = split_chip(&form);
    let (dose, split) = dose(&form, assignment.as_ref(), split)?;
    let has_carbs = form.carbs.is_some_and(|c| c > Decimal::ZERO);
    Ok(Preview {
        day: inputs.day.clone(),
        assignment: assignment.as_ref().map(Assignment::view),
        basal_units: basal_units(&form),
        day_type: day_type_visible.then(|| DayTypeView {
            value: inputs.day_type,
            source: inputs.day_type_source.clone(),
        }),
        split,
        place: if form.mode == "meal" && has_carbs {
            inputs.place.clone()
        } else {
            Value::Null
        },
        on_board: on_board(&form, &dose),
        dose,
        merge: merge_target(&form),
    })
}

/// The tapped option still offers exactly the dose that was shown and is being saved.
fn same_dose(dose: Option<&DoseView>, payload: &Value, insulin: Decimal) -> bool {
    let Some(shown) = payload.get("dose_shown").filter(|s| s.is_object()) else {
        return false;
    };
    let variant = payload.get("dose_variant").and_then(Value::as_str);
    let option = dose.and_then(|view| view.options.iter().find(|o| Some(o.variant) == variant));
    let Some(option) = option.filter(|o| o.savable) else {
        return false;
    };
    let shown_value = |key: &str| shown.get(key).filter(|v| !v.is_null()).map(decimal_of);
    let same = |a: Option<Decimal>, b: Option<Option<Decimal>>| match (a, b) {
        (None, None) => true,
        (Some(a), Some(b)) => b == Some(a),
        _ => false,
    };
    same(Some(option.units), shown_value("units"))
        && option.units == insulin
        && same(option.later_units, shown_value("later_units"))
}

#[derive(Clone, Debug, Serialize)]
pub struct SurchargeMark {
    pub mgdl: Decimal,
    pub minutes: i64,
}

#[derive(Clone, Debug, Serialize)]
pub struct CloseWindow {
    pub meal_id: String,
    pub start: String,
    pub end: String,
}

/// What saving the entry stores. A blood glucose value alone is only that check.
#[derive(Clone, Debug, Serialize)]
#[serde(untagged)]
pub enum SavePlan {
    Finger {
        carbs: Decimal,
        insulin: Decimal,
        finger_mgdl: Option<Decimal>,
        kind: &'static str,
        day: String,
    },
    Entry(Box<EntryPlan>),
}

#[derive(Clone, Debug, Serialize)]
pub struct EntryPlan {
    pub carbs: Decimal,
    pub insulin: Decimal,
    pub finger_mgdl: Option<Decimal>,
    /// meal, snack, correction or exercise.
    pub kind: &'static str,
    pub at: String,
    pub main_meal: bool,
    pub basal_units: Decimal,
    pub sport_drop: Option<Decimal>,
    pub sport_minutes: Option<i64>,
    pub split_units: Option<Decimal>,
    pub split_delay_minutes: Option<i64>,
    pub fpe_surcharge: Option<SurchargeMark>,
    pub close: Option<CloseWindow>,
    pub tapped: bool,
    pub same_dose: bool,
    pub check_material: Value,
    /// The entry as diary.rs `record` reads it.
    pub diary: Value,
    /// The food entry this insulin completes instead of being saved on its own.
    pub merge: Option<MergeTarget>,
    /// A dose with carbs that takes an open split's second part along (split::SECOND_PART_MARKER).
    pub second_part: bool,
}

/// Whether a dose with carbs at `at` takes the open second part along (as the dose help offered it).
fn takes_second_part(form: &Form, at: Instant) -> bool {
    let Some(snapshot) = form.inputs.snapshot.as_ref().filter(|_| form.is_today()) else {
        return false;
    };
    let choice = form.payload("second_part").and_then(Value::as_bool);
    split::open_plan(&snapshot.treatments, at)
        .is_some_and(|plan| split::with_second_part(&plan, at, choice))
}

/// What saving the entry stores, after the same checks the form shows. The adapter writes it.
pub fn save_plan(inputs: &Inputs) -> Res<SavePlan> {
    let form = Form::new(inputs)?;
    let payload = &inputs.payload;
    let mode = form.mode;
    if mode == "basal" {
        return Err(invalid(t("Basal wird über die Basal-Eingabe gespeichert")));
    }
    let out_of_range = || invalid(t("KH oder Insulin außerhalb des erlaubten Bereichs"));
    let carbs = if mode == "meal" {
        form.carbs.ok_or_else(out_of_range)?
    } else {
        Decimal::ZERO
    };
    let insulin = if mode == "meal" {
        amount(payload.get("insulin"))
            .map_err(|_| out_of_range())?
            .unwrap_or_default()
    } else {
        Decimal::ZERO
    };
    let finger = form.finger;
    if mode == "meal" && carbs <= Decimal::ZERO && insulin <= Decimal::ZERO && finger.is_none() {
        return Err(invalid(t(
            "Bitte Kohlenhydrate, Insulin oder beides eintragen.",
        )));
    }
    let at = inputs.at.ok_or_else(|| invalid(t("Zeit fehlt")))?;
    if finger.is_some() && carbs <= Decimal::ZERO && insulin <= Decimal::ZERO {
        return Ok(SavePlan::Finger {
            carbs,
            insulin,
            finger_mgdl: finger,
            kind: "finger",
            day: local_zone(&inputs.settings.timezone)
                .local(&at)
                .date()
                .to_string(),
        });
    }
    let assignment = assignment(&form);
    let basal = if payload.get("with_basal").is_some_and(crate::wire::truthy) {
        basal_units(&form)
    } else {
        Decimal::ZERO
    };
    let (sport_drop, sport_minutes) = if mode == "exercise" {
        (sport_drop(payload)?, sport_minutes(payload)?)
    } else {
        (None, None)
    };
    // A session's own drop is stored only where it differs from its kind's setting.
    let kind_drop = payload
        .get("sport_kind")
        .and_then(Value::as_str)
        .and_then(|kind| inputs.settings.sport_effects_mgdl.get(kind))
        .and_then(decimal_of)
        .unwrap_or_default();
    let sport_drop = sport_drop.filter(|drop| *drop != kind_drop);
    let split = if carbs > Decimal::ZERO {
        split_chip(&form)
    } else {
        None
    };
    let tapped = payload
        .get("dose_check")
        .is_some_and(|v| !v.is_null() && v != &json!(""));
    let split_active = split.as_ref().is_some_and(|chip| chip.active);
    let (dose, split) = if tapped || split_active {
        dose(&form, assignment.as_ref(), split)?
    } else {
        (
            Dose::Message {
                message: String::new(),
            },
            split,
        )
    };
    let view = dose.view();
    let mut split_units = None;
    if split.as_ref().is_some_and(|chip| chip.active) && form.is_today() {
        // The second part completes the chosen suggestion (normal unless another was tapped).
        let by = |variant: &str| view.and_then(|v| v.options.iter().find(|o| o.variant == variant));
        let option = payload
            .get("dose_variant")
            .and_then(Value::as_str)
            .and_then(by)
            .or_else(|| by("normal"))
            .or_else(|| by("carbs"));
        match payload
            .get("dose_total_units")
            .filter(|v| !v.is_null() && **v != json!(""))
        {
            Some(total) => {
                // A dose chosen on the slider: its total, of which the saved insulin is the first part.
                let total = decimal_of(total)
                    .filter(|t| Decimal::ZERO <= *t && *t <= MAX_UNITS)
                    .ok_or_else(|| invalid(t("Gesamtdosis muss zwischen 0 und 100 IE liegen")))?;
                split_units = Some(total - insulin).filter(|later| *later > Decimal::ZERO);
            }
            None => {
                if let Some(full) = option.and_then(|o| o.full_units) {
                    split_units = Some(full - insulin).filter(|later| *later > Decimal::ZERO);
                }
            }
        }
    }
    let kind = if mode == "exercise" {
        "exercise"
    } else if carbs > Decimal::ZERO {
        if assignment.as_ref().is_some_and(|a| a.snack) {
            "snack"
        } else {
            "meal"
        }
    } else {
        "correction"
    };
    let calculated = if carbs > Decimal::ZERO {
        fpe_surcharge(&form)
    } else {
        None
    };
    let close = assignment
        .as_ref()
        .and_then(|a| a.close.as_ref())
        .filter(|c| carbs > Decimal::ZERO && c.active);
    let main_meal = assignment.as_ref().is_some_and(|a| !a.snack);
    let split_units = split_units.filter(|_| kind == "meal" || kind == "snack");
    let split_delay_minutes = split.as_ref().map(|chip| chip.delay_minutes);
    let surcharge = calculated.map(|c| SurchargeMark {
        mgdl: c.mgdl,
        minutes: c.minutes,
    });
    let second_part =
        carbs > Decimal::ZERO && insulin > Decimal::ZERO && takes_second_part(&form, at);
    let eats = carbs > Decimal::ZERO;
    let mut diary = json!({
        "kind": kind,
        "at": iso(&at),
        "carbs": carbs,
        "insulin": insulin,
        "sport_kind": payload.get("sport_kind"),
        "duration_minutes": payload.get("duration_minutes").filter(|v| crate::wire::truthy(v)).unwrap_or(&json!(0)),
        "notes": payload.get("notes").filter(|v| crate::wire::truthy(v)).unwrap_or(&json!("")),
        "main_meal": main_meal,
        "carbs_certainty": payload.get("carbs_certainty").filter(|_| eats),
        "fat_protein": eats && form.flag("fat_protein"),
        "alcohol": eats && form.flag("alcohol"),
        "fast": eats && form.flag("fast"),
        "late": eats && form.flag("late"),
        "event_id": payload.get("event_id"),
    });
    if let Some(units) = split_units {
        diary["split_units"] = json!(units);
        diary["split_delay_minutes"] = json!(split_delay_minutes);
    }
    if let Some(mark) = &surcharge {
        diary["fpe_surcharge"] = json!(mark);
    }
    if second_part {
        diary["second_part"] = json!(true);
    }
    Ok(SavePlan::Entry(Box::new(EntryPlan {
        carbs,
        insulin,
        finger_mgdl: finger,
        kind,
        at: iso(&at),
        main_meal,
        basal_units: basal,
        sport_drop,
        sport_minutes,
        split_units,
        split_delay_minutes,
        fpe_surcharge: surcharge,
        diary,
        close: close.map(|c| CloseWindow {
            meal_id: c.meal_id.clone(),
            start: iso(&c.start),
            end: iso(&c.end),
        }),
        tapped,
        same_dose: tapped && same_dose(view, payload, insulin),
        check_material: view
            .map(|v| v.check_material.clone())
            .unwrap_or(Value::Null),
        merge: if kind == "correction" {
            merge_target(&form)
        } else {
            None
        },
        second_part,
    })))
}
