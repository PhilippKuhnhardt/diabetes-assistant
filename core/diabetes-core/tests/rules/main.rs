//! Tests of the calculation rules, one module per core module, through the JSON interface the
//! server calls (`api::call`). They replaced the golden calls recorded from the former Python
//! reference: each test names the rule it pins, with small synthetic inputs.

mod common;

mod calculation;

mod correction_scale;
mod day;
mod device;
mod dishes;
mod dosing;
mod entry;
mod episodes;
mod forecast;
mod fpe;
mod glucose;
mod glucose_alerts;
mod interface;
mod on_board;
mod open_insulin;
mod places;
mod services;
mod split;
mod stats;
mod summary;
