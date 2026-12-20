# iPhone app

A native SwiftUI client (iOS 26) of the same server as the web page. It draws what the API sends and
holds no calculation rule: doses, factors, forecasts and chips come from the server.

- `DiaryKit/`: Swift package without UI. The API client, its answers, the entry form's state
  (mirrors `web/ui/entry-state.ts`), display units, and entries the server never confirmed. These are kept on the
  device and only sent when the user taps "Senden".
- `App/`: the SwiftUI screens.
- `project.yml`: the Xcode project's source. `*.xcodeproj` is generated and not tracked.

```bash
brew install xcodegen
cd ios && xcodegen        # again after adding a file
open DiabetesDiary.xcodeproj
```

The screens follow iOS, not the web page: "Eintragen" above the tab bar opens four tiles, the entry form starts with the
number pad, marks are chips, the dose has the web page's corridor and coloured slider plus steps, "Berechnung" unfolds what it rests on, and a saved entry
shows a fading confirmation with undo. What needs a look (nothing saved, an old glucose value, an open second part) is
never folded away or faded. "Verlauf" swipes week by week; an entry is deleted by swiping, after a question.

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

Not in the app yet (use the web page): the meal chat's "Nur eintragen" and its place in the edit sheet, editing a meal window, a session's own sport effect,
the settings, English texts.
