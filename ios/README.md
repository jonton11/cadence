# Fitness iOS

SwiftUI iPhone client for the personal fitness app.

The app includes workout templates, local-first workout execution, workout
history, and exercise management. Enter the private server URL and issued bearer
token on first launch; the token is stored in Keychain and can be changed later
from Settings.

## Training while the server is unavailable

Connect once and load Workouts to cache your templates. Start from Workouts
when Home cannot fetch a suggestion. You can log sets, finish or cancel,
and start the next workout without reconnecting. Only an active session
needs to be finished or canceled first. Offline plans use the last targets
fetched from Rails.

History shows locally completed workouts awaiting sync, including any
conflicts. A separate notice flags pending or conflicting cancellations.
Canceled sessions stay out of completed history.
Reconnect and open or refresh Home, Workouts or History to retry. Refresh
Workouts after sync for the next targets and template edits. Full server
history and plan editing still require the server.

The first read imports the previous single workout record with its pending
changes. Older builds cannot read the new per-workout records. Before
switching servers or downgrading, verify all creates, sets, completions and
cancellations reached the original server. Keep the app and its data intact
if a workout is missing or shows a sync issue.

## Build

```sh
env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project FitnessApp.xcodeproj -scheme FitnessApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build-for-testing
```
