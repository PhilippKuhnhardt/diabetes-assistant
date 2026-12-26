# iPhone app

A native SwiftUI client (iOS 26) of the same server as the web page. Today, the
forecast, the dose help and a save are calculated on the device by the same Rust core as on the server
(`DiaryKit/LocalCore.swift`); Swift holds no calculation rule. Other days and the analysis come from the server.

- `DiaryKit/`: Swift package without UI. The API client, its answers, the entry form's state
  (mirrors `web/ui/entry-state.ts`), display units, and entries the server never confirmed. These are kept on the
  device and only sent again when the user taps "Senden".
- `App/`: the SwiftUI screens.
- `project.yml`: the Xcode project's source. `*.xcodeproj` is generated and not tracked.

```bash
brew install xcodegen
python3 core/build_ios.py # the Rust core; again after a change in core/
cd ios && xcodegen        # again after adding a file
open DiabetesDiary.xcodeproj
```

The screens follow iOS, not the web page: "Eintragen" above the tab bar opens four tiles, the entry form starts with the
number pad, the marks that change the dose are chips (Schnell, Spätanstieg, Fett), what the app fills in by itself (time, place,
"Zählt als" with ending the meal before it, day type, note) is one quiet line of menus below them, and split, basal, "BZ blutig"
and "Eigene IE" sit in the dose card (user request 2026-12-21: too many chips stacked up), the dose has the web page's corridor and coloured slider plus steps, "Berechnung" unfolds what it rests on, and a saved entry
shows a fading confirmation with undo. What needs a look (nothing saved, an old glucose value, an open second part) is
never folded away or faded. "Verlauf" swipes week by week; an entry is deleted by swiping, after a question.

An entry is kept on the device, counted and shown at once, then sent in the background, one after the other. If the
server does not confirm it, an alert says so and it stays under "Nicht gespeichert". The app opens with its last state
(inputs, settings and glucose value, as files protected until the first unlock, deleted on signing out).

A read that fails before reaching the server (no network yet, or the connection kept from before is gone, as after
reopening the app) is tried again after 0.5, 1.5 and 3 s; a write only when it surely never left the phone. Only then,
and only when no newer request got an answer meanwhile, does "Keine Verbindung zum Server" show (mark 2026-12-26: it
showed on every opening).

Opened again after a while, the app first shows the last inputs, recalculated for now. As long as their last
reading is too old for a forecast, "Wirkt noch" says "Wird aktualisiert …", or "Nicht aktualisiert, Stand 15:26"
when the new inputs failed to load; "Kein aktueller CGM-Wert" means current inputs without a recent reading. GET /api/device reads Nightscout first when
the server's copy has no recent reading, so after a gap in the readings the card and the bar below show the same one.

For a meal entered for now the app asks for one position (when in use only) and sends it with the preview and the
save, so the place chip is preselected as on the web page (core places.rs); it is never kept. "Nur eintragen" in the
meal chat hands the turn to the server, which estimates and saves the meal without insulin; the app asks for the
outcome until it is known, also after a restart (`fired.json`), and a failed turn comes back into the chat.

Tests run on the Mac without a simulator. With a server they also decode its real answers:

```bash
uv run python tests/e2e/server.py          # synthetic data, http://127.0.0.1:8765
cd ios/DiaryKit && DIARY_TEST_SERVER=http://127.0.0.1:8765 swift test
```

CI runs both and builds the app for the simulator on every push that touches ios/, core/ or app/ (job `ios`), so a change
written without a Mac is compiled there.

`DIARY_TEST_LOCKED_SERVER` and `DIARY_TEST_PASSWORD` add the sign-in test against a local server with a test password.

The server address and the app password are typed on the sign-in screen. The password is not stored.

Apple Health (Mehr → Apple Health, read only): finished workouts become sport entries by the fixed mapping in
`DiaryKit/Health.swift` (`WorkoutImport`), once each and not beside a session the user entered; iOS wakes the app for them,
else the next opening catches up. Every workout, mapped or not, also goes to the server (POST /api/health/workouts) with
its energy, average and maximum heart rate and the heart rate per minute: the first time those of the last 180 days, then
what Apple Health added or deleted since (an anchored query; the anchor moves only once the server has everything). The
read API offers them as `/api/v1/workouts` for evaluating the sport model; no calculation uses them.

Like the web page, the edit sheet of a saved meal has "Nachbessern": the meal chat goes on with the estimate the entry was
saved with (its photos and turns, `GET /api/agent/session?event_id=`), or starts with the entry's description when there
is none. "Übernehmen" only fills the sheet's fields; "Speichern" stores them with the session and portion. Its draft is a
file of its own per entry (`meal-chat-<event>.json`), kept only once something was changed and removed after saving or
after a day. With an estimate the sheet offers the fixed or the calculated fat/protein surcharge, as on the page.

"+" lists the quick picks (`POST /api/dishes/quick`) under its four tiles. The position is asked for only when location
is already allowed and for at most 2.5 s, so the sheet never prompts. The last picks are kept in UserDefaults so the
sheet opens at its final height and no tile moves when the new ones arrive. A pick opens "KH & Insulin" with the dish's
carbs and name; saving sends `dish_id` unless an estimate names a dish.

A sport session's own effect and duration (`SportEffect`, `SportEffectFields`) are set in the entry form and the edit
sheet, typed as a drop like on the page; the edit sheet also shows how the saved effect is spread over meals.

In "Verlauf" a tap on a meal's window opens "Zeitraum": both ends are dragged on the curve (snapping to the standard
window and to entries) or moved by minutes, within the day's `window_limits` (`WindowDraft`). The server counts each
candidate (`/api/analysis/window/preview`) and saves it (`/api/analysis/window`, or `reset` for the standard).

Mehr → Einstellungen has the web page's settings as native screens (ios/App/SettingsScreens.swift): vacation, time
zone, places, notifications, meal agent, backup, Nightscout status, the Nightscout profile's correction factor and
I:C (saved to Nightscout) and target range, and the model pages Spritzhilfe, Mahlzeiten and Sport. `SettingsForm`
sends only what was changed (the server lays it over the stored settings, POST /api/settings), so ranges and checks
stay on the server; an unchanged glucose value keeps its stored mg/dL. Language and theme follow the phone.

Cooking ahead ("Vorkochen", docs/features.md "Cooking ahead") sits under "+" like on the page: "Vorkochen" opens the meal
chat in its own mode (draft meal-chat-prepare.json, turns carry `prepare: true`) and keeps the pot with its portions and
optional weight (POST /api/prepared); "Vorgekocht" lists the open pots, and picking one asks for portions or grams
(PreparedEatView), lets the server scale the pot (POST /api/prepared/take) and fills the meal form, which sends
`prepared_id`/`prepared_share` on save. "Ist leer" closes a pot.

Analyse → Gerichte is the dish catalogue (ios/App/DishCatalogView.swift, GET/POST /api/dishes): each dish with its
hint, outcome and main meals, and rename, category, archive, merge and delete; every change answers with the whole
catalogue.

Analyse (ios/App/AnalysisScreens.swift) draws GET /api/summary in four parts like the page's "Werte" and
"Automatik": Mahlzeiten (miss per meal kind, weekly trend, misses by carb certainty and "Schnell", every meal),
Sport (assumed against measured per kind, with "Übernehmen" for a better standard), Basal (drift, nights, basal
changes) and Automatik (how the factor is derived, the alternatives and each control tried alone, the stress
surcharge). "Übernehmen" posts the change the server attached to /api/settings; the banner's "Rückgängig" sends the
values it replaced. The page's full matrix of every combination stays on the page.

Not in the app yet (use the web page): the matrix of all Automatik combinations, English texts.

The flag beside the glucose (and in the entry sheet's toolbar) marks a moment: it takes a screenshot at the tap, asks for an
optional note and sends both with what the app showed to POST /api/marks, which wakes Claude (docs/features.md "Marks").
