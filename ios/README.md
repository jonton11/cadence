# Cadence iOS

Use the SwiftUI iPhone app to log workouts, track routine sets and
check your daily Health and nutrition totals, even while the Mac sleeps.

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

## Customize Today

On **Home**, tap the sliders beside the title to open **Edit Today**.
Drag sections to reorder them or turn them off, then tap **Save**.
**Reset to Default** restores the original order and visibility when saved.
Hiding a section keeps its data and settings. **Resume workout** stays
available during an active session.

Tap **Split** to arrange workouts and choose the next one. You can add
the same workout more than once. Completing the next workout advances the
split on this iPhone, even offline. Logging a rest day leaves it in place.

## Daily check-in

Open **Settings → Notifications**, turn on **Daily check-in** and allow
notifications. Pick a local time (8 PM by default). Cadence reminds you once
if you haven't finished a workout or routine or logged rest or movement.
A workout in progress silences today's reminder. Apple Health readings
don't count. Entries saved offline count immediately.

Tap the notification to open Today, or hold it to **Log rest day** or
**Log other movement**. The first saves after unlocking. The second opens
a form. Check **History → Rest & movement** to see pending uploads. Open
Cadence when the Mac is reachable to sync. The phone keeps up to 45 days
of reminders scheduled and refills them when you open the app.

## Home Screen widgets

Add **Workout** to see the next workout or tap through to enter reps for
the next set during a session. **Dailies** opens the active
session or takes you to the routine list. Both use data saved on the
phone. If the widget looks out of date, open Cadence to check progress.

## Offline Health

Tap your weight to switch between kg and lb. An arrow compares today's
weight with yesterday's when both readings are available and differ at
the displayed precision. An older reading includes its date.
You can check Today while the Mac sleeps. If an upload times out, leave
Cadence open or return to it once the Mac wakes. Cadence retries changes
since the last confirmed upload. Meals logged for later today count
immediately. Tomorrow’s meals appear tomorrow.

## Nutrition on Today

After upgrading Rails and applying its migrations, go to **Settings →
Apple Health**. Turn on **Health Sync**, enable **Include nutrition** and
allow read access to dietary energy, protein, carbohydrates and total fat.
Existing Health Sync users can enable nutrition without resetting sync.

Today reads the current day's totals directly from Apple Health even if
the server is asleep. Pull down to refresh after logging food. On the web,
open **Health → Nutrition** after the phone syncs. The first nutrition sync
covers 30 days. Later syncs pick up from each metric's last confirmed page.
Turning off nutrition leaves previously synced data on the server.

## First workout

Connect to the server and choose **Create workout** on Home or Workouts.
Name the workout and select an exercise from the list. If the library
is empty, tap **Create exercise** and enter a name. Muscle groups are
optional. Set the reps and number of sets for each exercise. Use **Select
another exercise** to include more movements. Save and tap **Start** on Home or in Workouts.

In Exercises, tap a muscle group tag to filter by primary or secondary muscle.
Tap it again or choose **All** to clear the filter. You can also add exercises in the web
editor. Reopen the workout builder to load the latest list. Logging rest,
sports and recovery is available under **Log rest or other movement**
on Home.

Exercise creation and edits save on the phone, including exercises created
during a swap. Reopen Cadence or pull to refresh Exercises to retry a pending
upload. If an exercise changed on the Mac, open the marked row and review the
details before saving. Sessions already logged retain their original names.
Update the Mac API before the phone so offline creates can sync.

## Logging sets

Tap the name of a saved workout to preview it or choose **Edit**.
Start the workout to see all sets. **Last time** shows reps × load for the
last completed session with that exercise. A dash means there is no matching
result. W1, W2 and so on are warm-ups. Tap the date for recent sessions.

Tap a reps cell and choose the number you did. Use **Other** for a different
count. To change the weight, tap the load first. Recording reps saves on
the phone and starts rest. Tap a logged set to correct it before finishing,
even while it syncs. Corrections keep the original time and rest timer.

Tap a logged rep count and choose **Clear set** to undo the entry. The row
returns to its planned weight and the exercise moves back to the unfinished
list. If you’re done after two sets, use **… → Skip remaining set** on the
exercise. You can also finish the workout early from the workout menu.

**Swap** is available whenever all sets of an exercise are blank, including
warm-ups. If you tapped a rep count by mistake, clear it to get **Swap**
back. Logged or skipped sets keep the exercise locked for swaps.

Choose **… → Edit exercise** on the card to update the exercise library offline.
For a finished card use the workout menu → **Edit finished exercise**. Notes
such as seat and cable settings appear on the card. Changing **Track by**
updates untouched exercises and future workouts. Once a set has been logged
or skipped, the exercise keeps its original unit for this workout. Previous
weights stay in history. Set a new starting weight in the workout plan to
resume progression in the new unit.

Pick a saved alternative or filter your library by muscle group and search. A library choice becomes
a saved alternative on sync. The usual default stays in place next time.
Both lists work from the phone's cache while offline.

## Routines

In **Workouts → Routines**, choose **New** or **… → Edit routine**. Select
saved exercises or create one. Choose completion only, reps, duration or
optional load. Use **…** beside an exercise to move or remove it.

Save and start offline. Edits apply the next time you start. In-progress
sessions keep their exercises, targets and results. History keeps the
original name. If the Mac changed the same routine, compare both versions
in Routines and choose which to keep. Update the Mac API before the iPhone.

Open Cadence once while signed in and connected to download your routines.
In **Workouts → Routines**, open the menu beside a routine and choose
**Add to Today**. Dailies shows one whole routine on this phone. The same
menu lets you replace it or remove it from Today.

Tap the name to preview the exercises or review today's finish. **Start**
opens a new session. **Resume** returns to your sets. Use the workout grid to log reps or seconds.
Tap a weight to raise or lower it, or tap a logged set to edit or clear it.
Last time uses recent results for the same exercise and unit. Timed sets
stay separate from reps. Loads carry forward per set without automatic
increases. Checklist exercises still take one tap. Back saves your place.
Tap **Finish routine** after logging or skipping the remaining sets.
This leaves your split unchanged.

Empty starts from previous days stay in storage. Sessions with progress
remain available across days. You can finish several routines
offline. **History → Routine History** shows pending finishes and the last
25 finishes on this phone. Reopen Cadence or pull down on Routines when the
Mac is reachable to retry uploads. If the server rejects a change, the
phone retains the pending session. Check the routine on the Mac before
retrying if the exercise or its targets changed.

**Completed today** reflects a finish on this phone since local midnight.
**Repeat** starts a separate session and keeps the earlier finish.

## Training while the server is unavailable

Load your workouts once while connected. Start a saved workout on Home
or choose one in Workouts. You can log sets, finish or cancel,
and start the next workout without reconnecting. Only an active session
needs to be finished or canceled first. Offline plans use the last targets
fetched from Rails. The phone keeps results from up to 50 recent completed
workouts for comparison, including workouts still waiting to sync.

Offline, History shows recent saved results and workouts awaiting sync,
including any conflicts. A separate notice flags pending or conflicting cancellations.
Canceled sessions stay out of completed history.
Reconnect and open or refresh Home, Workouts or History to retry. Refresh
Workouts after sync for the next targets and template edits. Full history still requires the server.

Create, edit and reorder workouts on the iPhone while offline. You can
start a newly saved workout immediately. The Mac receives new exercises
before dependent plans, then the phone can upload sessions against those
plans. Open Workouts to review a conflicting change. Choosing the Mac
version discards the indicated local plan edits or order only. Keeping
them on the phone pauses further plan uploads until you resolve it.

The first read imports the previous single workout record with its pending
changes. Older builds cannot read the new per-workout records. Before
switching servers or downgrading, verify all creates, sets, completions and
cancellations reached the original server. Keep the app and its data intact
if a workout is missing or shows a sync issue.

## Build

```sh
env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project FitnessApp.xcodeproj -scheme FitnessApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build-for-testing
```
