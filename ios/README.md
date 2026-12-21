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
number pad, marks are chips, the dose has the web page's corridor and coloured slider plus steps, "Berechnung" unfolds what it rests on, and a saved entry
shows a fading confirmation with undo. What needs a look (nothing saved, an old glucose value, an open second part) is
never folded away or faded. "Verlauf" swipes week by week; an entry is deleted by swiping, after a question.

An entry is kept on the device, counted and shown at once, then sent in the background, one after the other. If the
server does not confirm it, an alert says so and it stays under "Nicht gespeichert". The app opens with its last state
(inputs, settings and glucose value, as files protected until the first unlock, deleted on signing out).

Opened again after a while, the app first shows the last inputs, recalculated for now. As long as their last
reading is too old for a forecast, "Wirkt noch" says "Wird aktualisiert …", or "Nicht aktualisiert, Stand 15:26"
when the new inputs failed to load; "Kein aktueller CGM-Wert" means current inputs without a recent reading.

For a meal entered for now the app asks for one position (when in use only) and sends it with the preview and the
save, so the place chip is preselected as on the web page (core places.rs); it is never kept. "Nur eintragen" in the
meal chat hands the turn to the server, which estimates and saves the meal without insulin; the app asks for the
outcome until it is known, also after a restart (`fired.json`), and a failed turn comes back into the chat.

Tests run on the Mac without a simulator. With a server they also decode its real answers:

```bash
uv run python tests/e2e/server.py          # synthetic data, http://127.0.0.1:8765
cd ios/DiaryKit && DIARY_TEST_SERVER=http://127.0.0.1:8765 swift test
```

`DIARY_TEST_LOCKED_SERVER` and `DIARY_TEST_PASSWORD` add the sign-in test against a local server with a test password.

The server address and the app password are typed on the sign-in screen. The password is not stored.

Apple Health (Mehr → Apple Health, read only): finished workouts become sport entries by the fixed mapping in
`DiaryKit/Health.swift` (`WorkoutImport`), once each and not beside a session the user entered; iOS wakes the app for them,
else the next opening catches up. Every workout, mapped or not, also goes to the server (POST /api/health/workouts) with
its energy, average and maximum heart rate and the heart rate per minute: the first time those of the last 180 days, then
what Apple Health added or deleted since (an anchored query; the anchor moves only once the server has everything). The
read API offers them as `/api/v1/workouts` for evaluating the sport model; no calculation uses them.

Not in the app yet (use the web page): the meal chat in the edit sheet, editing a meal window, a session's own sport effect,
the settings, English texts.
