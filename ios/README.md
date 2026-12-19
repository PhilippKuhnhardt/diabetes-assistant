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

Tests run on the Mac without a simulator. With a server they also decode its real answers:

```bash
uv run python tests/e2e/server.py          # synthetic data, http://127.0.0.1:8765
cd ios/DiaryKit && DIARY_TEST_SERVER=http://127.0.0.1:8765 swift test
```

`DIARY_TEST_LOCKED_SERVER` and `DIARY_TEST_PASSWORD` add the sign-in test against a local server with a test password.

The server address and the app password are typed on the sign-in screen. The password is not stored.

Apple Health (Mehr → Apple Health, read only): workouts that end after the switch is turned on become sport entries of the
kind the user assigned to their type, once each (the workout's id is the event id) and not over a session already in the
diary. The steps of the last 180 days can be written to `Documents/health-export.json` in the app's container for a one-off
evaluation (`xcrun devicectl device copy from`); no calculation uses them.

Not in the app yet (use the web page): the meal chat's "Nur eintragen" and its place in the edit sheet, editing a meal window, a session's own sport effect,
the settings, English texts.
