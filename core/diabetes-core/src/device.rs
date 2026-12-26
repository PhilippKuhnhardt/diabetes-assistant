//! The iPhone app's own calculation: today's diary, "Wirkt noch", the dose help and a save, computed on the
//! phone from the inputs the server gathered (GET /api/device, app/services/device.py) and the entries the
//! phone made since (`pending`).
//!
//! No rule lives here. The day comes from day.rs, the form from entry.rs and a saved entry's record from
//! diary.rs, the same functions the server calls; this module only puts pending entries into the inputs the
//! way the server would find them after writing them to Nightscout. An entry the inputs already hold (by its
//! event id) is not added again, so the phone may keep it pending until fresh inputs arrived.

use crate::context::{self, Context, local_zone, t};
use crate::day::{self, StoredRows};
use crate::diary;
use crate::entry::{self, EntryPlan, SavePlan};
use crate::limits;
use crate::model::{Instant, decimal_of};
use crate::wire::{iso, truthy};
use crate::{CoreError, Res};
use chrono::{DateTime, NaiveDate};
use rust_decimal::Decimal;
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::collections::HashMap;

/// The record id of an entry Nightscout has not numbered yet, before its event id.
const PENDING: &str = "pending:";
/// What every save of the phone sends as its dose check: the server compares the shown doses instead
/// (entry.rs `same_dose`), as it does for a check made from older readings.
const CHECK: &str = "device";

/// What GET /api/device answers.
#[derive(Clone, Debug, Deserialize)]
pub struct Device {
    /// Language, insulin profile and travel switches (context::Context).
    pub context: Value,
    /// Today as day.rs `compute_day` reads it.
    pub day: day::Snapshot,
    /// The meal windows marked "Passt".
    #[serde(default)]
    pub checks: HashMap<String, (String, String)>,
    /// What the last sync with Nightscout said, laid over the day.
    #[serde(default)]
    pub sync: Map<String, Value>,
    /// The calculated days before today that "now" still reads (day.rs `recent`).
    #[serde(default)]
    pub earlier: Vec<StoredRows>,
    /// The places and spots: the place chip follows the position the phone sends.
    #[serde(default)]
    pub places: crate::places::Catalogue,
    /// The rest of the dose help's snapshot (services.rs Snapshot).
    pub dose: Map<String, Value>,
}

/// A request the phone sent or will send: an entry, a basal dose or a deletion.
#[derive(Clone, Debug, Deserialize)]
pub struct Pending {
    pub path: String,
    pub payload: Value,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Inputs {
    pub device: Device,
    pub now: Instant,
    #[serde(default)]
    pub pending: Vec<Pending>,
    /// device.preview: the form. device.save: the request.
    #[serde(default)]
    pub payload: Value,
    #[serde(default)]
    pub path: String,
}

/// `device.view`: today with "Wirkt noch". `device.preview`: what the form shows. `device.save`: checks a save
/// like the server and answers what it stores, with the view that counts it.
pub fn call(name: &str, inputs: Inputs) -> Res<Value> {
    let context = Context::from_value(&inputs.device.context)?;
    context::scope(&context, || {
        let Inputs {
            device,
            now,
            pending,
            payload,
            path,
        } = inputs;
        let mut state = State::new(device, now, pending)?;
        match name {
            "device.view" => state.view(),
            "device.preview" => state.preview(&payload),
            _ => state.save(Pending { path, payload }),
        }
    })
}

struct State {
    device: Device,
    now: Instant,
    /// The calculated day (DayPayload) without the checks.
    current: Value,
    /// The event ids of the pending entries the day holds, also those the server sent already.
    counted: Vec<String>,
}

fn text<'a>(value: &'a Value, key: &str) -> &'a str {
    value.get(key).and_then(Value::as_str).unwrap_or_default()
}

fn instant(value: &Value, key: &str) -> Option<Instant> {
    chrono::DateTime::parse_from_rfc3339(text(value, key))
        .ok()
        .map(|at| at.with_timezone(&chrono::Utc))
}

fn parsed<T: serde::de::DeserializeOwned>(value: Value) -> Res<T> {
    serde_json::from_value(value).map_err(|error| CoreError::Value(format!("device: {error}")))
}

impl State {
    fn new(device: Device, now: Instant, pending: Vec<Pending>) -> Res<State> {
        let mut state = State {
            device,
            now,
            current: Value::Null,
            counted: Vec::new(),
        };
        if state.local_day(&now) != state.device.day.day {
            // Yesterday's inputs: the day's range, its marks and the Automatik's days have moved on.
            return Err(CoreError::Value("device: inputs of another day".into()));
        }
        state.compute()?;
        for item in &pending {
            // One entry that cannot be counted must not take the view away: it is missing in `counted`.
            if state.apply(item).unwrap_or(false) {
                state.counted.push(text(&item.payload, "event_id").into());
            }
        }
        Ok(state)
    }

    fn timezone(&self) -> &str {
        text(&self.device.day.settings, "timezone")
    }

    fn local_day(&self, at: &Instant) -> NaiveDate {
        local_zone(self.timezone()).local(at).date()
    }

    fn compute(&mut self) -> Res<()> {
        let mut current = serde_json::to_value(day::compute_day(&self.device.day)?)
            .map_err(|error| CoreError::Value(error.to_string()))?;
        crate::api::natural(&mut current);
        self.current = current;
        Ok(())
    }

    /// What entry.rs reads for a form or a save, as app/services/entry.py gathers it.
    fn entry_inputs(&self, payload: &Value) -> Res<entry::Inputs> {
        let day = &self.device.day;
        let mut days = self.device.earlier.clone();
        days.push(StoredRows {
            day: day.day,
            entries: self.rows("entries"),
            treatments: self.rows("treatments"),
        });
        let recent = day::recent(&days, self.now, self.timezone());
        let mut snapshot = self.device.dose.clone();
        snapshot.insert("now".into(), json!(self.now));
        snapshot.insert("settings".into(), day.settings.clone());
        snapshot.insert("payload".into(), json!({}));
        snapshot.insert("entries".into(), json!(recent.entries));
        snapshot.insert("treatments".into(), json!(recent.treatments));
        snapshot.insert(
            "basal_drift_rate".into(),
            self.current["basal_drift"]["rate_mgdl_per_hour"].clone(),
        );
        let eats = payload.get("mode").is_none_or(|mode| mode == "meal")
            && entry::carbs(payload).is_some_and(|carbs| carbs > Decimal::ZERO);
        let place = if eats {
            let at = payload
                .get("at")
                .and_then(Value::as_str)
                .and_then(|text| DateTime::parse_from_rfc3339(text).ok())
                .map(|at| at.to_utc());
            let position = payload.get("position").cloned().unwrap_or(Value::Null);
            json!(crate::places::chips(
                &self.device.places,
                &position,
                at,
                self.now
            ))
        } else {
            Value::Null
        };
        // The chosen chip ("none" = no place), else the suggested one.
        let place_id = match payload.get("place_id").filter(|id| eats && !id.is_null()) {
            Some(chosen) => decimal_of(chosen).map_or(Value::Null, |id| json!(entry::whole(id))),
            None => place.get("place_id").cloned().unwrap_or(Value::Null),
        };
        parsed(json!({
            "payload": payload,
            "settings": day.settings,
            "at": payload.get("at"),
            "day": text(payload, "day"),
            "today": day.day,
            "treatments": self.current["treatments"],
            "meals": self.current["meals"],
            "basal_today": !self.rows("basal").is_empty(),
            "day_type": self.current["day_type"],
            "day_type_source": self.current["day_type_source"],
            "place": place,
            "place_id": place_id,
            "snapshot": snapshot,
        }))
    }

    fn rows(&self, key: &str) -> Vec<Value> {
        self.current[key].as_array().cloned().unwrap_or_default()
    }

    fn preview(&self, payload: &Value) -> Res<Value> {
        if text(payload, "day") != self.device.day.day.to_string() {
            return Err(CoreError::Value("device: form of another day".into()));
        }
        let mut result = serde_json::to_value(entry::preview(&self.entry_inputs(payload)?)?)
            .map_err(|error| CoreError::Value(error.to_string()))?;
        if let Some(dose) = result["dose"].as_object_mut()
            && dose.remove("check_material").is_some()
        {
            dose.insert("check".into(), json!(CHECK));
        }
        Ok(result)
    }

    fn view(&self) -> Res<Value> {
        let mut day = self.current.clone();
        let checked = day::with_checks(
            &parsed::<Vec<day::StoredMeal>>(day["meals"].clone())?,
            &self.device.checks,
            self.now,
        );
        if let Some(meals) = day["meals"].as_array_mut() {
            for (meal, review) in meals.iter_mut().zip(checked.meals) {
                meal["review"] = Value::Object(review);
            }
        }
        if let (Some(review), Ok(Value::Object(fields))) = (
            day["review"].as_object_mut(),
            serde_json::to_value(checked.review),
        ) {
            review.extend(fields);
        }
        if let Some(day) = day.as_object_mut() {
            day.extend(self.device.sync.clone());
        }
        let form =
            json!({"day": self.device.day.day, "at": iso(&self.now), "mode": "meal", "carbs": ""});
        Ok(json!({
            "day": day,
            "on_board": entry::preview(&self.entry_inputs(&form)?)?.on_board,
            "counted": self.counted,
        }))
    }

    fn save(&mut self, item: Pending) -> Res<Value> {
        let payload = &item.payload;
        let event_id = text(payload, "event_id").to_string();
        let saved = if item.path == "/api/basal" {
            limits::basal_units(&payload["units"])?;
            json!({"id": event_id, "day": self.device.day.day, "nightscout_synced": false})
        } else {
            let plan = entry::save_plan(&self.entry_inputs(payload)?)?;
            let mut saved = json!({
                "day": self.device.day.day, "event_id": event_id, "id": null, "merged": null,
                "split_units": null, "basal": null, "basal_error": null,
            });
            match plan {
                SavePlan::Finger { .. } => {
                    saved["kind"] = json!("finger");
                    saved["insulin"] = json!("0");
                }
                SavePlan::Entry(plan) => {
                    if plan.tapped && !plan.same_dose {
                        return Ok(json!({"changed": t(
                            "Empfehlung neu berechnet. Bitte den neuen Wert prüfen und neu antippen."
                        )}));
                    }
                    saved["kind"] = json!(plan.kind);
                    saved["insulin"] = json!(plan.insulin);
                    saved["split_units"] = json!(plan.split_units);
                    if let Some(merge) = &plan.merge {
                        saved["merged"] =
                            json!({"id": merge.id, "at": merge.at, "carbs": merge.carbs});
                        saved["split_units"] = Value::Null;
                    } else if plan.basal_units > Decimal::ZERO {
                        saved["basal"] = json!({
                            "id": payload["basal_event_id"], "day": self.device.day.day,
                            "nightscout_synced": false,
                        });
                    }
                }
            }
            saved
        };
        if !self.apply(&item)? {
            return Err(CoreError::Value("device: entry of another day".into()));
        }
        self.counted.push(event_id);
        let mut result = self.view()?;
        result["saved"] = saved;
        Ok(result)
    }

    /// Put one request into the inputs. False when it belongs to another day.
    fn apply(&mut self, item: &Pending) -> Res<bool> {
        let payload = &item.payload;
        match item.path.as_str() {
            "/api/treatment/delete" | "/api/basal/delete" => {
                let id = text(payload, "id");
                let day = &mut self.device.day;
                let basal = item.path == "/api/basal/delete";
                if basal {
                    day.basal_doses.retain(|dose| text(dose, "id") != id);
                } else {
                    // An undo names the entry by the event id the client gave it (its [DAE:…] marker), which
                    // also holds for the entry this device added itself; a deletion in the diary by its
                    // Nightscout id.
                    let event = text(payload, "event_id");
                    let marker = format!("[DAE:{event}]");
                    let gone = |row: &Value, key: &str| {
                        (!id.is_empty() && text(row, key) == id)
                            || (!event.is_empty()
                                && (text(row, "identifier") == event
                                    || text(row, "notes").contains(&marker)))
                    };
                    day.raw_treatments.retain(|row| !gone(row, "_id"));
                    // Yesterday's range reaches to 13:00 today, so its rows can hold the entry too.
                    for stored in &mut self.device.earlier {
                        stored.treatments.retain(|row| !gone(row, "id"));
                    }
                }
                self.compute()?;
                return Ok(true);
            }
            _ => {}
        }
        let at = instant(payload, "at").ok_or_else(|| CoreError::Value("device: at".into()))?;
        if self.local_day(&at) != self.device.day.day {
            return Ok(false);
        }
        if item.path == "/api/basal" {
            let units = limits::basal_units(&payload["units"])?;
            self.add_basal(
                text(payload, "event_id"),
                &at,
                units,
                text(payload, "notes"),
            );
        } else {
            match entry::save_plan(&self.entry_inputs(payload)?)? {
                SavePlan::Finger { finger_mgdl, .. } => {
                    self.add_finger(payload, &at, finger_mgdl)?
                }
                SavePlan::Entry(plan) => {
                    self.add_finger(payload, &at, plan.finger_mgdl)?;
                    self.add_entry(payload, &at, &plan)?;
                }
            }
        }
        self.compute()?;
        Ok(true)
    }

    fn add_basal(&mut self, id: &str, at: &Instant, units: Decimal, notes: &str) {
        let doses = &mut self.device.day.basal_doses;
        if doses.iter().all(|dose| text(dose, "id") != id) {
            doses.push(json!({
                "id": id, "at": iso(at), "units": units, "notes": notes.trim(), "nightscout_synced": false,
            }));
            doses.sort_by_key(|dose| instant(dose, "at"));
        }
    }

    fn add_finger(&mut self, payload: &Value, at: &Instant, mgdl: Option<Decimal>) -> Res<()> {
        let Some(mgdl) = mgdl else { return Ok(()) };
        let event_id = text(payload, "event_id");
        let record = diary::glucose_check(at, &json!(mgdl), event_id)?;
        // The server gives the check an id of its own, so the same value at the same time is it.
        let known = self.device.day.raw_treatments.iter().any(|row| {
            text(row, "eventType") == "BG Check"
                && instant(row, "created_at").is_some_and(|known| (known - *at).num_seconds() == 0)
                && row.get("glucose").and_then(decimal_of) == Some(mgdl)
        });
        if !known {
            self.add_record(&format!("{event_id}:finger"), record);
        }
        Ok(())
    }

    fn add_record(&mut self, id: &str, mut record: Map<String, Value>) -> String {
        let id = format!("{PENDING}{id}");
        record.insert("_id".into(), json!(id));
        let rows = &mut self.device.day.raw_treatments;
        rows.push(Value::Object(record));
        rows.sort_by_key(|row| instant(row, "created_at"));
        id
    }

    fn add_entry(&mut self, payload: &Value, at: &Instant, plan: &EntryPlan) -> Res<()> {
        let event_id = text(payload, "event_id").to_string();
        let (own, merged) = (format!("[DAE:{event_id}]"), format!("[DAM:{event_id}]"));
        let known = self.device.day.raw_treatments.iter().any(|row| {
            let notes = text(row, "notes");
            text(row, "eventType") != "BG Check"
                && (text(row, "identifier") == event_id
                    || notes.contains(&own)
                    || notes.contains(&merged))
        });
        if !known {
            if let Some(target) = &plan.merge
                && let Some(row) = self
                    .device
                    .day
                    .raw_treatments
                    .iter_mut()
                    .find(|row| text(row, "_id") == target.id)
                && let Some(done) = diary::merge_insulin(&diary::MergeInputs {
                    existing: row.as_object().cloned().unwrap_or_default(),
                    units: plan.insulin,
                    event_id: event_id.clone(),
                    undo: false,
                })?
            {
                *row = Value::Object(done.record);
                return Ok(());
            }
            let built = diary::record(&diary::Inputs {
                payload: plan.diary.clone(),
                settings: self.device.day.settings.clone(),
                at: *at,
                event_id: event_id.clone(),
                existing: None,
                nearby: self.device.day.raw_treatments.clone(),
            })?;
            let id = self.add_record(&event_id, built.record);
            for (key, value) in [
                ("sport_overrides", plan.sport_drop.map(|drop| json!(drop))),
                (
                    "sport_minutes_overrides",
                    plan.sport_minutes.map(|minutes| json!(minutes)),
                ),
            ] {
                let Some(value) = value else { continue };
                self.mark(key, &id, value.clone());
                let day = &mut self.device.day;
                match key {
                    "sport_overrides" => &mut day.sport_session_effects,
                    _ => &mut day.sport_session_minutes,
                }
                .insert(id.clone(), value);
            }
            if plan.carbs > Decimal::ZERO {
                if let Some(place) = payload
                    .get("place_id")
                    .filter(|id| *id != "none")
                    .and_then(decimal_of)
                    .map(entry::whole)
                {
                    self.mark("entry_places", &event_id, json!(place));
                    self.device.day.entry_places.insert(event_id.clone(), place);
                }
                if ["dish_id", "description"]
                    .iter()
                    .any(|key| payload.get(*key).is_some_and(truthy))
                {
                    self.device.day.meal_records.insert(
                        event_id.clone(),
                        day::MealRecord {
                            dish_id: payload.get("dish_id").and_then(Value::as_i64),
                            description: text(payload, "description").into(),
                        },
                    );
                }
            }
        }
        // The basal and the window have their own storage, so they may still be missing when the entry is not.
        if let Some(close) = &plan.close {
            self.device.day.analysis_windows.insert(
                close.meal_id.clone(),
                parsed(json!({"start": close.start, "end": close.end}))?,
            );
        }
        if plan.basal_units > Decimal::ZERO {
            self.add_basal(text(payload, "basal_event_id"), at, plan.basal_units, "");
        }
        Ok(())
    }

    fn mark(&mut self, table: &str, key: &str, value: Value) {
        let table = self.device.dose.entry(table).or_insert_with(|| json!({}));
        if let Some(table) = table.as_object_mut() {
            table.insert(key.into(), value);
        }
    }
}
