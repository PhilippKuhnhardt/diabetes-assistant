# Calculations

The UI shows results, inputs and blocking reasons. Formulas, intermediate steps and model assumptions are described here. The implementation is authoritative: the Rust core in `core/diabetes-core/src/` (one module per topic, see core/README.md); `app/services/` gathers the data for it.

German terms in quotes are the labels the German UI shows; KH = carbs, KE = carb unit, IE = insulin unit, KF = correction factor, BZ/BG = blood glucose.

## Data and units

Nightscout supplies CGM readings, carbs, injections and the current profile. The current I:C and correction-factor schedule also applies to older analyses. The schedule entry is chosen by the local time of the event. All arithmetic uses `Decimal`.

- 1 KE = 10 g carbs.
- Insulin factor: IE/KE. Nightscout I:C: g/IE. Hence `IE/KE = 10 / (g/IE)`.
- Correction factor (KF): mg/dL per IE.

## Dose help

With carbs the recommendation uses only the calculated factor `A` in IE/KE (see Automatik factor below). For the entered carbs `KH`, the current CGM value `G`, the target `Z` and the time-dependent KF:

```text
carb part        = KH × A / 10
correction part  = (G - Z) / KF
suggestion       = max(0, carb part + correction part)
dose             = suggestion rounded to the nearest 0.5 IE
expected BG      = G + (carb part - dose) × KF
```

Three values are shown: **Normal** with the local target `Z` (default 100 mg/dL), **Vorsichtig** (cautious) with the cautious target (default 140 mg/dL) and **Nur KH** (carbs only) without a correction part: `max(0, carb part − sport rest / KF)`, expected BG `G normal + (carb part − dose) × KF`; this value needs no current CGM reading. If `A` has fewer than four meals, the breakfast median of the day type (below) or the Nightscout I:C value `R` stands in (`carb part = KH / R`). Without carbs there are only Normal and Vorsichtig as a pure correction. From 15 Nov to 11 Dec a correction 1 to 7.5 h after a main meal also offered the ends **Wenig** (× 0.6) and **Viel** (× 1.4) and recommended the one the meal's first-hour rise leaned to (steep → Wenig, flat → Viel). That was removed on 11 Dec at the user's request: the expected BG still came from the unchanged forecast, so the recommended dose showed e.g. 47 mg/dL expected. A correction now always recommends Normal, to the target; a meal that keeps rising or falls back again has to show in the forecast instead. The "BZ prüfen" (check BG) reminder names Normal and Vorsichtig. The former lower target (option "Tiefer") was removed on 2026-11-26. The dose is rounded to 0.5 IE. The expected BG is calculated from this rounded dose and is a model value at full carb and insulin effect, not a glucose curve over time. A CGM reading may be at most 15 minutes old. Before writing to Nightscout the dose is recalculated with current data; a changed suggestion must be confirmed again. The displayed glucose trend is not used in the calculation.

**Dose slider (since 15 Nov):** in the entry form a slider replaces the buttons; Vorsichtig and Nur KH are no longer shown there (the API still calculates them, the former "BZ prüfen" reminder names them). The slider ranges from little to a lot of need around the Normal dose `N` (0.5 IE): correction `N × 0.6`, at least 1 IE less, to `N × 1.4` (quartiles above); meal `N × 0.75`, at least 1 IE less, to `max(N × 1.2, N + 0.5)` (quartiles of needed to given dose over 117 main meals: 0.75 / 1.16). The recommendation is always `N` (since 11 Dec also for a correction after a meal). For the chosen dose `D` the app shows where BG lands about 4 h later: centre `G expected + (N − D) × KF`, around it the spread earlier doses showed around their median (10/25/50/75/90 %, median 0 since 11 Dec; correction by situation: last rapid dose under 2 h ago −75/−40/0/+45/+90, the same with unsure carbs on the latest main meal −65/−40/0/+100/+165, last rapid dose 2 h or longer ago −70/−40/0/+25/+60 (1,072 moments with a correction of at least 1 IE after 124 meals 21 Sep–29 Nov); meal −81/−36/0/+41/+87). Until 11 Dec the corridor also kept the measured median offset (−30/−35 for a correction, −8 for a meal), which put the expected value outside "meist"; that offset changed sign between periods (Sep–Oct −33, vacation −18, December +46), so only the spread is kept. The large number "erwartet in 4 h" (expected in 4 h) is the median (50 %), below it "meist" (mostly) the middle half (25–75 %), the bar for it, the line 8 out of 10 cases; the slider's track is coloured by the centre (below 70 red, below 90 light red, 90–160 green, above yellow). Dragging fills the field "Eigene IE" (own IE), the button below the form saves. An own value in the field stops that; the slider then shows the landing for that value (also outside the ends). With a split the slider picks the total dose: the field gets the first part (`total × share`, 0.5 IE), the second part becomes `total − first part` (`dose_total_units`).

### What still acts

Before the correction, `G` is shifted by what still acts (derivation: analysis note `fiasp-wirkkurve.md` in the project folder):

```text
insulin rest   = Σ IE × still active(t) × KF at injection time          (rapid insulin of the last 6 h)
carb rest      = Σ carbs in g × (1 − t / absorption time) × A / 10 × KF at meal time
surcharge rest = Σ Z × share × still open(t)                              (surcharge method only, per main meal)
sport rest     = Σ sport effect × (1 − minutes since end / effect duration) (per session, full before its end)
drift          = D × minutes left of the next 180 / 60       (setting basal_drift only; D < 0 lowers, D > 0 raises)
net            = carb rest + surcharge rest + drift − insulin rest − sport rest
weight         = 0.75 for corrections without new carbs (including open insulin), 1 with new carbs
start          = G + newly entered activity change
G normal       = start + weight × net
G cautious     = max(start + min(0, weight × net), G normal − 60)
```

For example, with 160 mg/dL, 120 still to rise and 40 still to fall, the diary projects 240. A correction starts from 220 (160 + 0.75 × 80). For a net fall of 80, it starts from 100. The new dose acts at the full KF in both cases. The weight is a forecasting assumption and does not change the stored insulin, the underlying action curves or the sensor value.

- still active: exponential Fiasp curve as in Loop (peak 55 min after a 10 min delay, 6 h duration): 100 % up to 15 min, 75 % after 1 h, 36 % after 2 h, 14 % after 3 h, 4 % after 4 h.
- Digestion (stomach, since 21 Nov: carbs are digested, insulin lowers, BG is the sum, without rules for meals, snacks or time windows): every carb entry, whether meal, snack or plain carbs, enters a shared stomach 15 min after the entry. It releases at most 1 g/min, less when little is in it (rate = 1 × S / (S + 40) with S g in the stomach). Alone, 40 g are half digested after about 1 h and 90 % after 2.4 h, 120 g after 1.7 h and 3.6 h. A second meal while the first is still in the stomach digests more slowly. **Pace** (since 23 Dec 2026, user decision): what leaves the stomach of an entry per minute is multiplied by `usual factor / A`, kept between 1/3 and 3, so glucose rises equally fast per gram whatever the factor; the usual factor is the median of today's Automatik suggestions over the meal kinds (breakfast on work and free days apart), and an entry valued with the Nightscout I:C value keeps pace 1. Only the timing changes: total effect, surcharges and the dose for the carbs of a meal stay the same. Example: usual 0.45, breakfast on a free day 0.20: pace 2.25. Reason: with a low factor glucose rose much faster in the first hour than calculated (factor below 0.37: +31 instead of −3 mg/dL), with a high one more slowly; numbers in core on_board.rs, analysis note `split-erinnerung-2026-12-23.md` in the project folder. `A` is the Automatik factor of the meal kind by the entry's time of day, else the Nightscout I:C value.
- Surcharge: every carb entry gets the share its carbs add to what is still in the stomach: `Z × (share(stomach + carbs) − share(stomach))`, share = carbs / 40 g, at most 1. Starter, main course and dessert in one or in three entries thus add up to one meal's surcharge, without grouping by time; once the stomach is empty again, the next entry starts afresh. The dose help gives an entry exactly this share. It acts linearly from the entry over 5 h, with the entry's fat mark (plus fat surcharge) over 6 h, with a calculated fat/protein surcharge over its own duration. **Size surcharge** (since 13 Dec 2026, user decision): with the surcharge method every gram of a meal beyond 80 g adds 1 mg/dL more, on top of the meal surcharge (static, fat or calculated, also with the level "Nichts"): an entry gets `size(stomach + carbs) − size(stomach)` with `size(g) = 1 × max(0, g − 80)`, acting linearly from the entry over 6 h. Reason: the meal surcharge is full from 40 g and stayed flat, and meals from 120 g ended a median 40 mg/dL above the Automatik's dose (smaller meals −17 to +29) and 30 mg/dL above "Wirkt noch" 4–5.5 h later; numbers in core forecast.rs `SIZE_SURCHARGE_FROM_GRAMS`, analysis note `grosse-mahlzeiten-2026-12-13.md` in the project folder. **Late rise** ("Spätanstieg", since 20 Dec 2026, user decision): an entry marked late adds 90 mg/dL that act linearly from 90 min to 5 h after it, once per meal (`late surcharge rest = 90 × (1 − (t − 90) / 210)`, all of it before 90 min, none from 5 h), on top of every other surcharge; the dose help gives it with the size surcharge, a split divides it like the carbs (since 24 Dec, before all of it went into the second part), and the Automatik leaves it out of past factors like the size surcharge (`F − 10 × 90 / Σ[carbs × KF]`). Example: 107 g pasta at KF 35 adds 90 / 35 = 2.6 IE to the dose. Numbers in core forecast.rs `LATE_SURCHARGE_MGDL`, analysis note `nudeln-spaetanstieg-2026-12-20.md`. Backtest over 60 days (3 h forecast, 8–23 h): mean error 50.5 instead of 51.7 mg/dL with the earlier rules (linear absorption 2–3 h, surcharge 2–5 h, breakfast 1–4 h, meal = entries at most 60 min apart).
- Sport (since 22 Oct): every session lowers BG by its sport effect, linearly over its sport type's effect duration from its end (settings `sport_durations_minutes`, default 300 min = 5 h, 30–1440), without confirmation. The sport effect is the sport type's default (settings) or the value the user set for this session when entering it or in "Tag durchgehen" (review the day) (local in SQLite, `sport_session_effects`; 0 = no effect). A session entered for later (up to 6 h ahead) already counts in full. Basis: after the gym, BG 6 h after the start was about 130 mg/dL lower than on days without sport, mostly 1–5 h after the end (10 sessions). That is how sport enters Normal, Vorsichtig, Nur KH, "Wirkt noch", the early warnings and "Wirkungen über den Tag".
- Normal and Nur KH use `G normal`, Vorsichtig uses `G cautious`: the forecast minus its typical deviation (60 mg/dL), but at least such that carb and surcharge rest only cancel the active insulin. Without open carbs that is `G − insulin rest`; after large meals Vorsichtig thus also covers a planned second part (bug of 8 Oct: before, 0.5 instead of 4.5 IE). Below 70 mg/dL the same calculation applies (no special rule any more, request of 23 Oct).
- The "Wirkt noch" (still acting) card in the diary (today) shows insulin rest ("senkt noch", still lowers), carb and surcharge rest ("hebt noch", still raises) with the time from which less than 5 mg/dL are left, and `G − insulin rest + carb rest + surcharge rest` as the expected value with the likely range (8 out of 10 cases): depending on how much still acts in total (insulin + carbs + surcharge), below 15 mg/dL −35 to +30, 15–40 mg/dL −65 to +40, 40–150 mg/dL −75 to +65, from 150 mg/dL −105 to +95 (recalibrated offline on 83 days on 24 Dec, `on_board.FORECAST_BAND`); the lower end stops at 40 mg/dL, the sensor's lowest value. Calculations still use only the expected value. Up to 90 min after a main meal a hint says the forecast is least certain there.
- The factor per main meal (below) counts all IE in the window in full; it uses the curve only for injections before the window.
- "Wirkungen über den Tag" (effects over the day, in "Tag durchgehen") runs the same model every 5 minutes: how many mg/dL per hour are currently raised (carbs, surcharge) and lowered (insulin), and as a comparison line `BG(t − 3 h) − insulin acted since + carbs and surcharge acted since`. Carbs are valued with the day's Automatik factor. Shown are the mean deviation from measured BG and the largest deviation up and down from 40 mg/dL.

### Calculated fat/protein surcharge (transition, since 19 Nov 2026)

If the meal agent estimated fat and protein, the entry form of a main meal (only with the method "Perzentil + Mahlzeitzuschlag") offers two surcharges: **Fest** (fixed: the meal surcharge, with "Fettreich" plus the fat surcharge, as before) and **Berechnet** (calculated). The user picks; the choice is stored in the browser; the insulin options follow below as usual.

```text
FPE        = (9 × fat in g + 4 × protein in g) / 100
surcharge  = fpe_surcharge_mgdl × FPE (default 20 mg/dL per FPE, setting "Zuschlag je FPE"), at most 200 mg/dL
acts       = evenly from meal start until 2 h + 20 min × FPE, at most 5 h 20 min
split      = as every split: split_first_percent of the carbs' dose with all surcharges now, plus the correction
             (since 24 Dec; before: carbs and correction now, the surcharge as the second part)
```

- With "Berechnet", split is offered below `split_min_grams` too, as soon as the surcharge part is at least 2 IE; `split_min_units` still applies.
- On the meal card (diary → tap a meal) the surcharge can be switched afterwards too ("Zuschlag Fett/Eiweiß": Fest or Berechnet), as soon as the meal has an agent estimate with fat and protein. Saving sets or removes the mark; forecast and factor recalculate afterwards.
- The meal gets `[DAZ:<mg/dL>@<min>]` in its Nightscout note. "Wirkt noch", forecast, warnings, the second split part and the adjustment of earlier factors in the Automatik use this surcharge instead of the fixed one for this meal. Combinations (one meal fixed, the next calculated) therefore just work.
- The analysis tuning tables (surcharge off/20/40/…) calculate calculated meals with their stored value.
- Duration recalibrated on 13 Dec 2026 (60 meals, 48 corrections since 19 Nov; before: 3 h + 30 min × FPE, at most 8 h, from 5 meals): the amount fitted, the surcharge arrived earlier than modelled, so corrections after fatty meals ended about 22 mg/dL too low. Numbers in core fpe.rs. Meals saved before keep their stored duration.

### Split bolus

From `split_min_grams` carbs (default 80 g, 0 = off), "Split" is preselected for a main meal or a snack, and for one marked fat/protein-rich regardless of the carb amount (since 14 Nov); since 12 Dec snacks follow the same rules (a 116 g burger as a snack of lunch could not be split), and the latest split entry's plan is the open one. If the carbs-only dose (no correction) is smaller than `split_min_units` (default 6.5 IE in 0.5 steps, 0 = always), there is no split and everything is suggested at once; this also applies with a fat mark. Each option then shows the first part and the rest:

```text
C       = carbs-only dose (carbs and surcharge, no correction)
S       = size surcharge of a large meal in IE (rounded to 0.5 IE; 0 up to 80 g)
later   = S + (C − S) − rounded to 0.5 IE ((C − S) × split_first_percent / 100), at meal + split_delay_minutes   (default 60 %, 120 min)
now     = recommendation − later   (at least 0; the whole correction, up or down, is in this part)
```

Since 12 Dec (user decision after 108 g at 57 mg/dL): a low BG makes the first part smaller and leaves the second part as usual, a high BG adds its correction to the first part instead of delaying 40 % of it. Before, both parts were shares of the recommendation. The chip shows the resulting shares (now / recommendation), the slider changes the first part only.

- The option's expected value applies to the full recommendation, i.e. both parts.
- When an entry for today is saved, `later = chosen recommendation − IE actually entered` is stored as the mark `[DASP:<IE>@<min>]` in the meal's Nightscout note.
- Since 20 Dec there is no open or closed second part: **open insulin** is the normal correction without food (`(G normal − Z) / KF`, rounded to 0.5 IE), shown from 1 IE after carbs of the last 7.5 h, with or without a split. The "Wirkt noch" card names it with the time of the next reminder; the planned amount stays next to it for orientation. The plan itself only sets when the first reminder comes and what the form preselects in the first hour; for that it counts as open until a rapid insulin dose without carbs is entered more than 15 min after the meal, or until 3 h after the planned time.
- Food with carbs while the second part is open (e.g. a dessert, request of 23 Nov) gets only the dose for its own carbs: the correction from the forecast then counts only downwards (`min(G normal, Z)` instead of `G normal`, likewise for the cautious value with its target). The rise still to come (carb rest and surcharge of the main meal) remains covered by the second part; injected with the dessert, that insulin would already act before the late rise arrives. The expected value therefore assumes the second part. Such a dose with carbs does not close the plan; the second part is later calculated as always from the forecast, which then includes the dessert and its dose. Since 6 Dec (a cappuccino in the afternoon should carry the second part) the form chooses: "2. Teil später" is the rule above, "2. Teil jetzt mit" doses with the full forecast `G normal`, so the correction carries the second part along, and the saved dose (note marker `[DASP2]`) closes the plan like a dose without carbs. Insulin entered without carbs closes it too when it completed a food entry within 15 min (note marker `[DAM:…]`). Since 20 Dec the choice is "Nur Essen" or "Mit offenem Rest", offered whenever at least 1 IE is open, also without a split; the calculation of both doses is unchanged. Preselected is "später" in the first hour after the meal (split.rs `HOLD_RISE_MINUTES` = 60, the hour from which the second part may also be due early) and "jetzt mit" from then on.
- Amount and timing of the reminder follow the course of BG. The amount is the correction from the current forecast (like Normal); the planned amount is shown next to it for orientation only; without a fresh CGM reading the planned amount applies.

```text
early   60 min after the meal until 15 min before the planned time:
        BG ≥ 170 and rising ≥ 10 mg/dL in 15 min       → now (carbs act faster or were more;
                                                           180 and 15 until 21 Dec, 160 until 23 Dec)
due     from the planned time
wait    from the planned time, BG < 110 or falling more than 5 mg/dL in 15 min
        → wait at most 60 min longer, then due (the first part still lowers enough)
```

Before the end of the breakfast window, `R` depends on the day type (work day or free day) while work/free days are switched on in settings (`day_types`, off for a new installation since 2026-11-26; off, all breakfasts count together and breakfast is one Automatik factor like lunch and dinner). If the last 28 days before today hold at least three calculated, non-excluded breakfasts of the same day type, `carb part = KH × F / 10` with `F` = median of these breakfast factors in IE/KE; otherwise the Nightscout value remains. By default Monday to Friday are work days and Saturday and Sunday free. If vacation is active in settings, every day from switching it on counts as free; switching it off ends the vacation on the previous day. A manual choice for a day always takes precedence. The day type is stored only locally, not in Nightscout.

### Ski vacation

On a day of a ski vacation (and the day after it) with ski factor `s` (core services.rs `ski_scale`: 1.6 on the first day, 1.5 after, 1.5 on the day after; settings): carb part `= KH × F × s / 10` for every factor `F` (Automatik, breakfast median, Nightscout I:C), `KF' = KF / s` for the correction, the surcharges' IE and the expected glucose, and every dose given on such a day lowers by `units × KF / s` in "Wirkt noch". Carbs still raise by `KH × F × KF / 10`, so the dose for a meal lands where it would at home, only with `s` times the insulin. The Automatik reads only the days at home during the vacation. Example: 60 g, Automatik 0.7 IE/KE, KF 35, glucose on target, day 2: `60 × 0.7 × 1.5 / 10 = 6.3 IE` instead of 4.2; 3 IE still acting lower by `3 × 35 / 1.5 = 70 mg/dL` instead of 105.

## Automatik factor (suggestion factor)

The calculated factor `A` comes from the calculated, non-excluded factors of the same meal (breakfast only of the same day type) in the last `Z` days before today, from four meals:

```text
A = weighted percentile p of the factors, weight = 0.5 ^ (age in days / half-life)
```

Adjustable are the period `Z` (8, 15 or 30 days, default 30; 8 days so that on Sunday the previous week's Saturday still counts), the half-life (default 7 days; shorter = new values count more) and the percentile `p` (default 37.5 %). Each factor sits in the middle of its cumulative weight, so that with equal weights exactly the linear interpolation at `(n − 1) × p` results. A percentile depends on the order, not the magnitude: a single extreme factor shifts it by at most its share of the weight.

Method "Perzentil + Mahlzeitzuschlag" (percentile + meal surcharge, `auto_method = surcharge`, selectable in settings): every main meal raises BG by a fixed surcharge `Z` regardless of its carbs (fat and protein; `auto_surcharge_mgdl`, default 40 mg/dL, adjustable 5–150), proportionally `Z × carbs / 40 g` below 40 g carbs. Before the percentile, every earlier factor is adjusted by this share and the size surcharge of its carbs: `F' = F − 10 × (Z × share + size(carbs)) / Σ[carbs in g × KF]`, `size(g) = max(0, g − 80)` mg/dL (since 13 Dec 2026). The dose is then `A' × KE + (Z × share + size added) / KF` (plus correction and sport). Replayed over 195 meals (15 Sep–13 Dec 2026), meals from 120 g moved from a median of 40 mg/dL short to 7 over, the mean miss of all meals from 68.3 to 64.5 mg/dL, with the same 15 % ending more than 60 mg/dL low. The surcharge comes once per meal, i.e. the carb entries at most 60 min apart: an entry gets the share its carbs add to this meal's surcharge (so nothing more after 40 g). Derivation and backtest: analysis note `formel-grundbedarf.md` in the project folder.

Backtest matrix: for every meal of the last 90 days (independent of the analysis period) the app calculates, with the data before it, which factor each combination of period (8, 15, 30 days), half-life (1, 2, 3, 5, 7, 14 days) and percentile (25 %, configured, 50 %, configured + meal surcharge) would have suggested, and where BG would have landed at the endpoint: `BG' = G(endpoint) − (suggestion − factor) × Σ[carbs in g × KF] / 10`, all other doses unchanged. All cells evaluate the same meals (only those for which every combination has enough history). Counted are below 80, 80–160 and above 160 mg/dL; that is deliberately narrower than the Nightscout target range (80–180), since an end below 160 is expected after three hours. Also the mean and median of this BG at the endpoint and the factor's typical deviation. Period, weighting and percentile are model assumptions to try out, not dosing advice.

Analysis → Automatik: the same simulation, clearer. **Tuning rows** change one control each with the other values as configured: percentile (25, 30, 35, 40, 45, 50 %), surcharge (off, 20, 40, 60, 80 mg/dL; off = plain percentile), half-life (1, 2, 3, 5, 7, 14 days), period (8, 15, 30 days), each plus the configured value. Each row evaluates the meals all its options can calculate, so only the period row needs the 8-day history. Verdict per row: "besser" (better) if the best option (most in range, then fewest below 80) beats the configured one by more than max(2 meals, 5 %); else "verschiebt tief ↔ hoch" (shifts low ↔ high) if the count below 80 or above 160 spreads by more than that threshold; else "kein Unterschied" (no difference). **Current and alternatives** calculates all combinations of these options on the same meals and shows the trade-off line: combinations no other beats on "below 80" and "above 160" at once (on equal numbers the one with the fewest changed controls), with the difference to the setting. **How the Automatik calculates** shows per meal kind the current factor and the dose without correction for the typical meal (median of the carbs and of Σ[carbs × KF] / carbs of the meals used): `KE × factor + Z × share / KF`. Every option can be applied directly as a setting (new settings version from now on).

## Factor per main meal

A meal starts at `t₀`. Whoever injects first and eats shortly after has an injection-to-meal gap (since 15 Nov, reported case: 10 IE at 06:43 and breakfast at 07:05 without insulin gave no factor without a manual fix): if a rapid-acting injection without carbs lies at most 30 minutes before the meal, the meal entry itself carries no rapid insulin, no carbs lie in between and no window of an earlier main meal already counts this injection (then it is that meal's correction), the window starts at the earliest such injection; it then counts in full and ΔG is measured from it. The default endpoint, the 120-minute rule and the snack assignment stay relative to `t₀`. The default endpoint is `t₀ + window_minutes` (default 180 minutes). Every rapid-acting injection inside the current window and before the next main meal can extend the endpoint to `injection + window_minutes`. If the next main meal is more than 120 minutes after `t₀` but before the endpoint, the last suitable CGM reading within 15 minutes before it is used as the endpoint. If the next main meal cannot be separated, the factor is blocked.

CGM values at `t₀` and the endpoint are linearly interpolated when needed. The two surrounding readings may be at most 15 minutes apart. Without suitable readings there is no factor.

All carb events and all **full** rapid-acting IE in the half-open window `[t₀, endpoint)` count. That includes snacks, split boluses and later corrections; basal insulin does not count. Rapid-acting injections before `t₀` count with the share of their effect that, by the "Wirkt noch" action curve, falls between `t₀` and the endpoint (since 14 Nov): the dose help subtracts this insulin as "Wirkt noch" from the dose, so it must also be in the factor, otherwise such meals' factor is measured too small and the insulin subtracted twice (22 % of meals, 36 mg/dL on average; analysis note `dosisrechnung-pruefung-2026-11-14.md`). Since factors rise on average as a result, the percentile was moved from 40 to 35 % at the same time. Each event uses the KF valid at its time:

```text
ΔG = CGM(endpoint) - CGM(t₀)
C  = Σ(carbsᵢ in g × KFᵢ)
I  = Σ(rapid IEⱼ × KFⱼ) + Σ(earlier IEₖ × KFₖ × share of effect in the window)
S  = sport lowering in mg/dL in the window (negative for a BG rise, e.g. adrenaline when racing), else 0
D  = basal drift in mg/dL per hour (only with the setting basal_drift, else 0), h = window hours

insulin factor in IE/KE = 10 × (ΔG − D × h + S + I) / C
```

### Manual window

In the diary the window of each meal can be adjusted graphically to clean up diary data. Start and endpoint then replace the automatic rule; a later load recalculates the factor with this window. The start may be up to two hours before `t₀` (e.g. for an injection-to-meal gap) or up to two hours after it (e.g. when the meal was actually eaten later than entered). The meal entry itself, i.e. its carbs and a bolus recorded in it, always counts in full, even if the start lies after it; other carbs before the start do not count, earlier injections only with their share of effect in the window. The endpoint lies at least 30 minutes after `t₀` and after the start; the window is at most ten hours long. The half-open window `[start, endpoint)` with full IE and all carbs still applies; ΔG is taken between the CGM values at start and endpoint. Another main meal inside the manual window still blocks. The window is stored only in SQLite, not in Nightscout, and can be reset to the default.

Sport counts automatically (since 22 Oct): `S` is the share of each session that, by the same curve as above (linear over the effect duration from the end), acts between the window's start and endpoint, times its sport effect. Example: gym until 18:00 with −70, dinner 19:00–22:00 → 3 of 5 h → S = 42. On the meal an own value can be set or "Kein Einfluss" (no effect) chosen; "Automatisch" returns to the curve. An unknown insulin type in the window or a non-positive numerator blocks the factor. A positive carb denominator is required.

The model assumes that all carbs and all rapid-acting IE recorded in the window act fully by the endpoint, also for late events. It assumes one shared insulin factor for all carbs in the window and no additional background trend, or, with `basal_drift` on, the basal drift of the last nights acting evenly over the whole window. The sport lowering is applied additively to `ΔG`; a rise (racing) is subtracted. These are calculation assumptions, not statements about the actual course of action or dosing advice.

## Analysis

The columns "Erwartet" (expected) and "Delta" use the current Nightscout I:C schedule:

```text
expected glucose change =
    Σ(carbsᵢ / I:Cᵢ × KFᵢ) - Σ(IEⱼ × KFⱼ) - S
delta = measured glucose change - expected glucose change
```

Manually excluded meals stay in the list but do not enter the metrics. Mean and median use calculable, non-excluded factors. From five such values the middle 50 % are shown as quartiles with linear interpolation at the positions `(n - 1) × 0.25` and `(n - 1) × 0.75`. From six values the median of the last three is compared with that of the three before.

The mark "Stark abweichend" (strongly deviating) appears from three calculable values of the same meal kind. Breakfast is split into work and free days. For value `x`, median `m` and median absolute deviation `MAD`: `|x - m| > max(3 × MAD, 0.5 × m)`. Already excluded values also enter this comparison. The mark excludes nothing by itself.

For the night overview the window starts three hours after the last recorded rapid-acting injection between dinner and the following breakfast. It ends at breakfast. `change = CGM(end) - CGM(start)`; the minimum is the minimum of the readings in the window including interpolated edge values. The three hours are only the model's evaluation boundary.

### Basal drift

```text
quiet stretch  = from 180 min after any rapid dose, carb entry or sport effect until the next one,
                 ≥ 120 min of CGM, no gap > 30 min, clipped to 18:00 (evening before) – 11:00 (morning)
night rate     = Σ(CGM(end) − CGM(start)) / Σ hours        over the night's stretches
D (day)        = median of the night rates ending on the day, day − 1, day − 2, clamped to ±15 mg/dL per h
adjustment     = before: median of the 3 nights ending on the change day
                 after:  median of the nights ending day + 2 … day + 4 (all 3 needed)
                 passt if |after| ≤ 3; too little if after has the sign that led to the change; else too much
```

The backtest adds `D × window hours − D × 3 h` to the simulated endpoint, the part of the window's drift the dose at the meal did not see.

## Breakfast stress surcharge (info only)

Work stress lowers insulin sensitivity, so free days are the baseline: `work = free × (1 + stress surcharge)`. For breakfast over the last 30 days the analysis compares factors on free days with those on work days. The overall value is median work ÷ median free − 1. "Je freiem Tag" (per free day) divides the median breakfast of the 2 work days before and the 2 after (at most 7 days away, at least 2 values; for the latest weekend the days after are still missing) by the free day's factor, minus 1. If these single values lie close together, the surcharge is stable and could later serve as a general stress surcharge. The tile changes no suggestion.
