//! Push reminders: which are due now and what they say. A forgotten basal, insulin still open after a meal
//! (open_insulin) and early warnings of a low or high (glucose_alerts).
//!
//! The adapter (app/services/notifications.py) gathers the dose help's snapshot, the switched-on kinds,
//! the warning pauses and when each repeating kind was last sent; it checks which keys were already
//! sent, sends over Pushover and stores what went out.

use crate::Res;
use crate::context::{english, local_zone, t, tr};
use crate::glucose::{current_status, limits, shown};
use crate::glucose_alerts::{self, Warning};
use crate::model::{Instant, Settings};
use crate::open_insulin;
use crate::services::{self, DoseHelp, Factors, OpenInsulinView, Snapshot};
use crate::wire::iso;
use chrono::Duration;
use rust_decimal::Decimal;
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::collections::HashMap;

/// Minutes before a low or high warning may come again.
pub const WARNING_REPEAT_MINUTES: i64 = 60;

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct Reminder {
    pub key: String,
    pub kind: &'static str,
    pub title: String,
    pub message: String,
}

/// A warning as data (glucose_alerts::warnings' result read back).
#[derive(Clone, Debug, Deserialize)]
pub struct WarningInput {
    pub kind: String,
    #[serde(deserialize_with = "crate::model::amount")]
    pub glucose_mgdl: Decimal,
    pub at: Instant,
    #[serde(deserialize_with = "crate::model::amount")]
    pub mgdl: Decimal,
}

impl From<WarningInput> for Warning {
    fn from(input: WarningInput) -> Warning {
        Warning {
            kind: if input.kind == "low" { "low" } else { "high" },
            glucose_mgdl: input.glucose_mgdl,
            at: input.at,
            mgdl: input.mgdl,
        }
    }
}

pub fn label(kind: &str) -> String {
    t(match kind {
        "basal" => "Basal vergessen",
        "open" => "Insulin offen",
        "low" => "Tief droht",
        _ => "Hoch droht",
    })
}

/// How soon a warning may come again; None for basal (once per key) and open insulin (open_insulin::may_remind).
pub fn repeat_minutes(kind: &str) -> Option<i64> {
    match kind {
        "low" | "high" => Some(WARNING_REPEAT_MINUTES),
        _ => None,
    }
}

/// Insulin units without trailing zeros, with a decimal comma in German.
fn units(value: Decimal) -> String {
    let text = if value.is_zero() {
        "0".to_string()
    } else {
        value.normalize().to_string()
    };
    if english() {
        text
    } else {
        text.replace('.', ",")
    }
}

fn clock(at: Instant, settings: &Settings) -> String {
    local_zone(&settings.timezone)
        .local(&at)
        .format("%H:%M")
        .to_string()
}

fn on(enabled: &HashMap<String, bool>, kind: &str) -> bool {
    enabled.get(kind).copied().unwrap_or(false)
}

/// The basal reminder: from breakfast end while today has no basal.
fn basal_reminder(now: Instant, settings: &Settings) -> Option<Reminder> {
    let zone = local_zone(&settings.timezone);
    if zone.minute_of_day(&now) < settings.breakfast_end_minute {
        return None;
    }
    let usual = settings.basal_default_units;
    // Only the facts: the user knows the app, the title says what is due.
    let message = if usual > Decimal::ZERO {
        tr("Üblich {units} IE", &[("units", units(usual))])
    } else {
        t("Heute noch kein Basal")
    };
    Some(Reminder {
        key: format!("basal:{}", zone.local(&now).date()),
        kind: "basal",
        title: label("basal"),
        message,
    })
}

/// Open insulin due now: the amount in the title, glucose, forecast and meal in the text.
fn open_reminder(snapshot: &Snapshot, open: &OpenInsulinView, help: &DoseHelp) -> Reminder {
    let (now, settings) = (snapshot.now, &snapshot.settings);
    let amount = [("units", units(open.units))];
    let title = if open.state == "early" {
        tr("{units} IE offen, BZ steigt schnell", &amount)
    } else {
        tr("{units} IE offen", &amount)
    };
    let status = current_status(&snapshot.entries, settings, now);
    let mut message = String::new();
    if let Some(glucose) = help
        .suggestion
        .glucose_mgdl
        .filter(|_| help.suggestion.glucose_fresh)
    {
        message += &tr(
            "BZ {glucose}",
            &[("glucose", shown(glucose, settings, false))],
        );
        if let Some(delta) = status.trend.trend_delta_mgdl {
            message += &tr(
                " ({rise} in 15 min)",
                &[("rise", shown(delta, settings, true))],
            );
        }
        if let Some(end) = help.on_board.as_ref().and_then(|card| card.expected_mgdl) {
            message += &tr(", Prognose {end}", &[("end", shown(end, settings, false))]);
        }
        message += ". ";
    }
    message += &tr(
        "Essen um {time}",
        &[("time", clock(open.meal_at, settings))],
    );
    if let Some(planned) = open.planned_units {
        message += &tr(", geplant {units} IE", &[("units", units(planned))]);
    }
    Reminder {
        key: format!("open:{}", iso(&now)),
        kind: "open",
        title,
        message,
    }
}

/// The push texts of low and high warnings (switched-on kinds only).
pub fn warning_reminders(
    now: Instant,
    settings: &Settings,
    warnings: &[Warning],
    enabled: &HashMap<String, bool>,
) -> Vec<Reminder> {
    let (low, high) = limits(settings);
    warnings
        .iter()
        .filter(|warning| on(enabled, warning.kind))
        .map(|warning| {
            let minutes = ((warning.at - now).num_milliseconds() as f64 / 60_000.0)
                .round_ties_even()
                .max(0.0) as i64;
            let (crossing, extreme) = if warning.kind == "low" {
                (
                    tr("unter {mgdl}", &[("mgdl", shown(low, settings, false))]),
                    t("Tiefstwert"),
                )
            } else {
                (
                    tr("über {mgdl}", &[("mgdl", shown(high, settings, false))]),
                    t("Höchstwert"),
                )
            };
            let message = tr(
                "BZ {glucose}, {crossing} um {time} (in {minutes} min), {extreme} {mgdl}",
                &[
                    ("glucose", shown(warning.glucose_mgdl, settings, false)),
                    ("crossing", crossing),
                    ("time", clock(warning.at, settings)),
                    ("minutes", minutes.to_string()),
                    ("extreme", extreme),
                    ("mgdl", shown(warning.mgdl, settings, false)),
                ],
            );
            Reminder {
                key: format!("{}:{}", warning.kind, iso(&now)),
                kind: warning.kind,
                title: label(warning.kind),
                message,
            }
        })
        .collect()
}

/// Everything the background job's check reads.
#[derive(Clone, Debug, Deserialize)]
pub struct Inputs {
    /// The dose help's snapshot of now (its payload is replaced by an entry without food).
    pub snapshot: Snapshot,
    pub enabled: HashMap<String, bool>,
    /// Whether today already has a basal dose.
    pub basal_today: bool,
    /// Minutes without a warning: low after a carb entry, high after rapid insulin.
    #[serde(default)]
    pub pauses: HashMap<String, i64>,
    /// When each repeating kind was last sent.
    #[serde(default)]
    pub last_sent: HashMap<String, Option<Instant>>,
    /// When open insulin was reminded of in the last hours.
    #[serde(default)]
    pub open_sent: Vec<Instant>,
}

fn dose_help_now(snapshot: &Snapshot) -> Option<DoseHelp> {
    let mut without_food = snapshot.clone();
    without_food.payload = json!({"carbs": "0"});
    services::dose_help(&without_food).ok()
}

/// The reminders due now, in sending order, without those whose kind came too recently.
pub fn due(inputs: &Inputs) -> Res<Vec<Reminder>> {
    let snapshot = &inputs.snapshot;
    let (now, settings, enabled) = (snapshot.now, &snapshot.settings, &inputs.enabled);
    if !enabled.values().any(|on| *on) {
        return Ok(Vec::new());
    }
    let mut reminders = Vec::new();
    if on(enabled, "basal") && !inputs.basal_today {
        reminders.extend(basal_reminder(now, settings));
    }
    if on(enabled, "open")
        && let Some(when) =
            open_insulin::timing(&snapshot.treatments, &snapshot.entries, settings, now)
        && ["early", "due"].contains(&when.state)
        && open_insulin::may_remind(&snapshot.treatments, &when, &inputs.open_sent, now)
        && let Some(help) = dose_help_now(snapshot)
        && let Some(open) = &help.open_insulin
    {
        reminders.push(open_reminder(snapshot, open, &help));
    }
    let wants_warning = on(enabled, "low") || on(enabled, "high");
    if wants_warning {
        // What still acts now ("Wirkt noch"), as for the dose help.
        if let Ok(found) = Factors::new(snapshot).sources() {
            let (low, high) = limits(settings);
            let pause =
                |kind: &str, default: i64| inputs.pauses.get(kind).copied().unwrap_or(default);
            let bounds = glucose_alerts::Limits {
                low_pause_minutes: pause("low", glucose_alerts::LOW_PAUSE_MINUTES),
                high_pause_minutes: pause("high", glucose_alerts::HIGH_PAUSE_MINUTES),
                low_mgdl: low,
                high_mgdl: high,
            };
            let warnings = glucose_alerts::warnings(
                &snapshot.entries,
                &found,
                now,
                &settings.timezone,
                &bounds,
            );
            reminders.extend(warning_reminders(now, settings, &warnings, enabled));
        }
    }
    Ok(reminders
        .into_iter()
        .filter(|reminder| {
            let last = inputs.last_sent.get(reminder.kind).copied().flatten();
            match (repeat_minutes(reminder.kind), last) {
                (Some(minutes), Some(last)) => now - last >= Duration::minutes(minutes),
                _ => true,
            }
        })
        .collect())
}
