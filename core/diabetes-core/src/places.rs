//! Where a meal was eaten: matching a position to the spots the user defined for their places.
//!
//! A place is a chip (Büro, Zuhause, Kantine); it has any number of spots, each a centre with a fixed radius.
//! One place can be the fallback (Auswärts): it is preselected when a precise position lies in no spot. A
//! position only picks the chip and is never stored. The server (app/services/places.py) and the iPhone app
//! (device.rs) both ask here, so the entry form preselects the same chip on either side.

use crate::context::t;
use crate::model::Instant;
use chrono::{DateTime, Duration};
use serde::{Deserialize, Serialize};
use serde_json::Value;

const EARTH_RADIUS_M: f64 = 6_371_000.0;
/// Every spot holds positions within this distance of its centre (a canteen, a restaurant).
pub const SPOT_RADIUS_M: f64 = 150.0;
/// Coarser fixes (indoor Wi-Fi off, cell only) say too little about which canteen it was.
pub const MAX_ACCURACY_M: f64 = 250.0;
/// A position belongs to an entry only when the entry is timed close to now and the fix was taken close to the
/// entry time; a backdated entry was eaten somewhere else than where it is typed.
pub const MAX_ENTRY_OFFSET_MINUTES: i64 = 30;

/// A position as the browser or the phone sends it.
#[derive(Clone, Debug, PartialEq)]
pub struct Position {
    pub lat: f64,
    pub lon: f64,
    pub accuracy_m: f64,
    pub captured_at: Option<Instant>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Spot {
    #[serde(default)]
    pub id: i64,
    pub place_id: i64,
    pub lat: f64,
    pub lon: f64,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Place {
    pub id: i64,
    pub name: String,
    #[serde(default)]
    pub quick: bool,
    #[serde(default)]
    pub fallback: bool,
}

/// The places and spots the user defined: what the entry form's place row is made of.
#[derive(Clone, Debug, Default, Deserialize)]
pub struct Catalogue {
    #[serde(default)]
    pub places: Vec<Place>,
    #[serde(default)]
    pub spots: Vec<Spot>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct PlaceSuggestion {
    pub status: &'static str,
    pub place_id: Option<i64>,
    pub hint: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct PlaceOption {
    pub id: i64,
    pub name: String,
    pub quick: bool,
}

/// The entry form's place row: every place, the one the position suggests, and why.
#[derive(Clone, Debug, Serialize)]
pub struct PlaceChips {
    pub options: Vec<PlaceOption>,
    #[serde(flatten)]
    pub suggestion: PlaceSuggestion,
}

/// Great-circle distance in metres (haversine).
pub fn distance_m(lat1: f64, lon1: f64, lat2: f64, lon2: f64) -> f64 {
    let (p1, p2) = (lat1.to_radians(), lat2.to_radians());
    let (dp, dl) = (p2 - p1, (lon2 - lon1).to_radians());
    let a = (dp / 2.0).sin().powi(2) + p1.cos() * p2.cos() * (dl / 2.0).sin().powi(2);
    2.0 * EARTH_RADIUS_M * a.sqrt().asin()
}

fn number(value: Option<&Value>) -> Option<f64> {
    match value? {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.trim().parse().ok(),
        _ => None,
    }
}

fn round_to(value: f64, digits: i32) -> f64 {
    let scale = 10f64.powi(digits);
    (value * scale).round() / scale
}

/// A position {lat, lon, accuracy_m[, captured_at]}; None when missing or invalid.
pub fn parse_position(raw: &Value) -> Option<Position> {
    let raw = raw.as_object()?;
    let (lat, lon) = (number(raw.get("lat"))?, number(raw.get("lon"))?);
    let accuracy = match raw.get("accuracy_m") {
        None | Some(Value::Null) => 0.0,
        some => number(some)?,
    };
    if !(lat.is_finite() && lon.is_finite() && accuracy.is_finite()) {
        return None;
    }
    if !((-90.0..=90.0).contains(&lat)
        && (-180.0..=180.0).contains(&lon)
        && (0.0..=100_000.0).contains(&accuracy))
    {
        return None;
    }
    let captured_at = raw
        .get("captured_at")
        .and_then(Value::as_str)
        .and_then(|text| DateTime::parse_from_rfc3339(&text.replace('Z', "+00:00")).ok())
        .map(|at| at.to_utc());
    Some(Position {
        lat: round_to(lat, 6),
        lon: round_to(lon, 6),
        accuracy_m: accuracy.round(),
        captured_at,
    })
}

/// Whether a position may label an entry at `at`: "ok" or the status saying why not.
pub fn usable(position: Option<&Position>, at: Option<Instant>, now: Instant) -> &'static str {
    let (Some(position), Some(at)) = (position, at) else {
        return "none";
    };
    let limit = Duration::minutes(MAX_ENTRY_OFFSET_MINUTES);
    if (at - now).abs() > limit
        || position
            .captured_at
            .is_some_and(|captured| (at - captured).abs() > limit)
    {
        return "offset";
    }
    if position.accuracy_m > MAX_ACCURACY_M {
        return "inaccurate";
    }
    "ok"
}

/// The spot within SPOT_RADIUS_M of the position (the nearest when several do).
pub fn nearest<'a>(position: &Position, spots: &'a [Spot]) -> Option<&'a Spot> {
    spots
        .iter()
        .map(|spot| {
            (
                distance_m(position.lat, position.lon, spot.lat, spot.lon),
                spot,
            )
        })
        .filter(|(distance, _)| *distance <= SPOT_RADIUS_M)
        .min_by(|a, b| a.0.total_cmp(&b.0))
        .map(|(_, spot)| spot)
}

fn hint(status: &str) -> String {
    match status {
        "matched" => "per Standort erkannt".into(),
        "away" => "an keinem Standort".into(),
        "unknown" => t(
            "an keinem Standort, in den Einstellungen einen Ort als Standard für unterwegs festlegen",
        ),
        "inaccurate" => t("Standort zu ungenau"),
        "offset" => t("Zeit weicht ab, Standort nicht verwendet"),
        _ => "ohne Standort".into(),
    }
}

/// What the entry form preselects: the place of the matching spot, the fallback place for a precise position in
/// no spot, or none with the reason.
pub fn suggestion(
    position: Option<&Position>,
    at: Option<Instant>,
    now: Instant,
    spots: &[Spot],
    fallback: Option<i64>,
) -> PlaceSuggestion {
    let found = |status: &'static str, place_id| PlaceSuggestion {
        status,
        place_id,
        hint: hint(status),
    };
    let status = usable(position, at, now);
    let Some(position) = position.filter(|_| status == "ok") else {
        return found(status, None);
    };
    match nearest(position, spots) {
        Some(spot) => found("matched", Some(spot.place_id)),
        None if fallback.is_some() => found("away", fallback),
        None => found("unknown", None),
    }
}

/// The place row for a position (raw, as sent) and an entry time.
pub fn chips(
    catalogue: &Catalogue,
    position: &Value,
    at: Option<Instant>,
    now: Instant,
) -> PlaceChips {
    let fallback = catalogue
        .places
        .iter()
        .find(|place| place.fallback)
        .map(|place| place.id);
    let position = parse_position(position);
    PlaceChips {
        options: catalogue
            .places
            .iter()
            .map(|place| PlaceOption {
                id: place.id,
                name: place.name.clone(),
                quick: place.quick,
            })
            .collect(),
        suggestion: suggestion(position.as_ref(), at, now, &catalogue.spots, fallback),
    }
}
