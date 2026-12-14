# Fitness iOS

SwiftUI iPhone client for the personal fitness app.

The app includes workout templates, local-first workout execution, workout
history, and exercise management.

## Sign in and sign out

Enter the server's HTTPS address and the same email address and password as
the web app. For a local simulator, HTTP is allowed on localhost. The app
uses the same Rails session endpoint as the browser and saves its own
session cookie with the original server in Keychain. It can reopen offline.

Upgrade Rails first. A signed-in phone with an older credential can keep
training offline. When it next reaches Rails during account refresh, the
phone exchanges that credential for its own session automatically. If the
exchange was interrupted and Rails asks you to sign in again, use the same
account on the original server. Keep the app installed to retain local data.

Use **Settings → Account → Sign out** to remove access on this iPhone. Other
devices stay signed in. If the server cannot confirm revocation, the local
sign-in is still cleared and the server credential may remain valid. Health
Sync turns off. Sign in again with the original account to resume queued workouts
and opt back into Health Sync if desired. Signing out keeps local workout data.
To change the server address, finish active workouts and sync pending changes
on the original server first. Do not uninstall the app while changes are pending.

## First workout

Connect to the server and choose **Create workout** on Home or Workouts.
Name the workout and tap **Add exercise**. You can create an exercise
right there or search your library. Choose sets and reps, add a starting
weight if you want one, then save. Tap **Start workout** on Home or
**Start** in Workouts. You can also build your library first in Exercises.

## Training while the server is unavailable

Load your workouts once while connected. Start a saved workout on Home
or choose one in Workouts. You can log sets, finish or cancel,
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
