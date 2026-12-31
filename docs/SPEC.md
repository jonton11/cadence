# Cadence — Product specification

This specification is the source of truth for a single-user fitness journal.

Spreadsheet import is out of scope. Moving an existing
installation must preserve its database and any unsynced phone records.

---

## 1. Product Goal

Build a personal fitness system with two clients sharing one backend:

- **iPhone app (SwiftUI):** optimized for fast, low-friction workout execution at the gym.
- **Web app (React + TypeScript):** optimized for overview, configuration, template/exercise management, historical review/editing, analytics, and health overview.
- **Rails REST API:** canonical shared application/domain layer.
- **PostgreSQL:** canonical shared datastore.
- **Local iPhone persistence:** local-first workout execution with asynchronous sync to Rails.

The app is for one person initially. Avoid multi-tenant, social, subscription, coaching-marketplace, or public-user abstractions unless a current requirement needs them.

### Training and review

After setup and a template download, the iPhone must support repeated
workouts with no scheduled check-in. The server may be unreachable for
weeks. Start from Workouts, log sets, finish or cancel, and start the next
session. Keep pending completions visible across app restarts.

Use the full web editor on a Mac for reviewing history, correcting sets
and entering templates or exercises with a keyboard and mouse. An iPad
can use the same web app while the server is reachable. The iPhone remains
the training device and the source of Apple Health readings.

The core UX principle is:

> If the app already knows a value, prefill it. During a workout, the user should primarily record what changed.

---

## 2. High-Level Architecture

```text
SwiftUI iPhone app
  ├─ SwiftUI UI
  ├─ local SQLite-backed persistence
  ├─ offline sync queue
  └─ HealthKit
          │
          │ private HTTPS / JSON
          ▼
      Rails API ◄────► PostgreSQL
          ▲
          │ private HTTPS / JSON
React + TypeScript web app
```

### Architectural ownership

**Rails owns shared business rules**, including:

- progression calculation;
- next-session target generation;
- workout completion behavior;
- historical recalculation;
- exercise/template archive behavior;
- substitution relationships;
- validation of domain invariants;
- normalization of shared health data.

**iOS owns device-specific behavior**, including:

- local persistence;
- offline workout execution;
- sync queue/outbox;
- HealthKit access;
- rest-timer presentation;
- iOS navigation/state.

**React owns web presentation/configuration**, not shared fitness business logic.

Do not independently reimplement progression rules in React and Swift.

---

## 3. Technology Choices

### iOS

- SwiftUI
- local SQLite-backed persistence
- prefer Apple-native persistence first; introduce a third-party SQLite library only if a concrete sync requirement justifies it
- HealthKit
- Keychain for the Rails session cookie and its server address
- TestFlight distribution

### Web

- React
- TypeScript
- Vite
- standard browser `fetch` or a small typed API wrapper
- avoid Next.js because Rails owns the backend and server-side domain logic

### Backend

- Rails in API-oriented mode
- PostgreSQL
- resource-oriented REST API
- JSON
- `/api/v1` namespace
- services for application/domain workflows

### Infrastructure

Cadence must run on operator-chosen infrastructure without changes to the
application source. Provide a Rails runtime, persistent PostgreSQL, static web
hosting, private HTTPS access and independently recoverable backups. Keep
provider-specific configuration and tools in the deployment layer.

See the [hosting requirements](DEPLOYMENT.md) for the runtime interface and
the [hosting decision](decisions/001-hosting-strategy.md) for the private
Mac deployment. Docker Compose remains the reference setup for local development,
production verification and manual recovery.

### CI/CD

- GitHub Actions verifies pull requests and `main` but does not receive
  production infrastructure credentials or connect to the production host
- after CI passes, an operator explicitly releases the verified commit from
  `main` using the chosen host's tooling
- keep deployment credentials and installation settings outside the repository
- do not install a persistent GitHub Actions runner on the production host
- failover requires an explicit operator decision

---

## 4. Repository Structure

Use a monorepo.

```text
cadence/
├── api/                 # Rails
├── web/                 # React + TypeScript + Vite
├── ios/                 # SwiftUI project
├── docs/
│   ├── SPEC.md
│   ├── DEPLOYMENT.md
│   ├── decisions/
│   ├── mockups/
│   └── screenshots/
├── deployment/
│   ├── caddy/
│   ├── scripts/
│   ├── backup/
│   └── systemd/
├── docker-compose.yml
├── compose.production.yml
├── .github/
│   └── workflows/
└── README.md
```

Do not create separate repositories for clients/backend in v1.

---

## 5. Product Vocabulary

Use these terms consistently in code, API payloads, database tables, tests, and UI copy.

### Exercise

A reusable exercise definition.

Examples:

- Flat Barbell Bench Press
- Incline Dumbbell Press
- Incline Smith Press
- Cable Lateral Raise
- Jefferson Curl
- Dead Bug

An exercise is not itself a workout prescription.

### Workout Template

Reusable definition of a strength workout, e.g.:

- Upper
- Core and Arms
- Legs (Strength)

A template contains ordered **Workout Template Slots**.

### Workout Template Slot

A position/training intent inside a template.

Example:

```text
Upper Chest Press
default exercise: Incline Dumbbell Press
allowed substitutes:
- Incline Smith Press
- Incline Machine Press
```

The slot contains the workout-specific prescription.

### Exercise Option / Substitute

An exercise allowed to fulfill a template slot.

Each exercise option retains its own progression/history.

### Workout Session

A dated instance of a workout template that the user actually starts.

### Session Exercise

The exercise actually selected/performed for a slot during one workout session.

This may differ from the template's default exercise because of substitution.

### Set Prescription

What the workout intends the user to perform.

Examples:

- warm-up: 4–6 reps at 65% of working load;
- working set: 5–8 reps;
- 3 total working sets.

### Set Result

What the user actually did:

- actual reps;
- actual load;
- completion state.

### Routine

A recurring rehab/mobility/checklist-style group of exercises that does not inherently use progressive overload.

### Activity

A non-set-based activity such as:

- Basketball
- Rest Day
- Recovery
- Other

### Health Metric

Normalized health data originating from HealthKit or future integrations.

---

## 6. Exercise Model

An exercise should support at least:

```text
id
name
primary_muscle_group (optional)
secondary_muscle_groups[]
load_type
notes
external_url
archived_at
created_at
updated_at
lock_version
```

### Notes

Use a single freeform Notes field rather than separate description/setup fields.

Examples:

```text
Incline 45 degrees
Bench setting notch 4
Keep knees straight
Ball between legs
```

Notes may be multi-line and should support longer rehab instructions.

### External link

A generic optional URL.

Typical use:

- YouTube technique video;
- physio reference;
- external tutorial.

Do not model it specifically as a YouTube field.

### Load types

Support explicit load semantics:

```text
lb
kg
machine_stack
plate_count
bodyweight
bodyweight_plus_added
assisted
none
```

The display value for `machine_stack` is an equipment-relative value, not a claim about equivalent physical resistance.

Example:

```text
Cable Lateral Raise
Load type: machine_stack
Load: 12.5
```

That means "12.5 on this machine/setup".

### Progression increment

If automatic load progression is enabled for an exercise option, the user must be able to configure the load increment appropriate to that exercise/equipment.

Examples:

```text
Dumbbells: +5
Cable stack: +2.5
Smith: +10
```

Do not guess equivalence across equipment.

---

## 7. Exercise Archiving

v1 has **Archive/Restore**, not permanent deletion.

Archiving an exercise:

- preserves all historical workout data;
- preserves historical references;
- removes it from normal "add exercise" choices;
- removes it from normal substitute choices;
- flags active workout templates that still reference it;
- does not silently remove it from templates;
- permits later restoration.

If a template references an archived exercise, show a clear state such as:

```text
Archived exercise — replace or restore
```

Do not implement destructive permanent delete in v1.

---

## 8. Workout Template Model

A Workout Template includes:

```text
id
name
notes (optional)
archived_at
created_at
updated_at
lock_version
```

The active workout list shares one display order across web and iPhone.
Until the first reorder, the server lists workouts alphabetically. New
and restored workouts follow the manually ordered workouts. Archiving a
workout releases its position. Changing this order leaves the workout
suggestion, exercise sequence, progression and history unchanged.

On the web, use **Reorder workouts** on the unfiltered Active list and
move rows up or down. On iPhone, tap **Reorder** and drag the handles.
Cancel discards the draft. Saving requires a connection. The iPhone
keeps the last confirmed list for offline training. Refresh to see an
order saved on another device.

A template has ordered slots.

A slot includes at least:

```text
id
workout_template_id
position
label / training_intent
default_exercise_id
rest_seconds
created_at
updated_at
lock_version
```

Examples of `label / training_intent`:

```text
Upper Chest Press
Side Delt Isolation
Horizontal Pull
```

A slot may also carry muscle/focus tags used for suggestion heuristics.

### Exercise options for a slot

Represent default + substitutes explicitly.

Example:

```text
slot: Upper Chest Press

default:
- Incline Dumbbell Press

allowed:
- Incline Smith Press
- Incline Machine Press
```

Substitutes are user-built organically.

Do not preload a huge exercise library.

---

## 9. Set Prescriptions

A template slot may contain ordered set prescriptions.

Support at least:

```text
set_type:
- warmup
- working

position
rep_min
rep_max
load_strategy
load_value (nullable depending on strategy)
```

Possible load strategies can include:

```text
working_load
percentage_of_working_load
explicit
bodyweight
none
```

Warm-up support is required because the source training structure contains warm-up sets.

Historical sessions must preserve the prescription that existed when the session started, even if the template changes later.

---

## 10. Workout Template CRUD

Users can:

- create template;
- read template;
- edit template;
- archive/restore template;
- add/remove slots;
- reorder slots;
- change default exercise;
- manage substitutes;
- configure set prescriptions;
- configure rest time;
- configure starting/next load and progression increment.

### Template edit semantics

Template edits affect **future sessions**, not completed history.

Do not rewrite completed workout sessions because a template changed.

---

## 11. Starting a Workout

Starting a template creates a Workout Session snapshot.

First-ever session:

- use template defaults;
- use configured starting loads.

Later sessions:

- populate planned targets using the progression state derived by Rails from previous completed performance.

Do not require a pre-created chain of future workout session records.

The next workout should feel pre-populated, but the implementation may generate that snapshot when the user previews/starts the next session.

---

## 12. Active Workout UX

Tap a saved workout to preview its exercises, sets, rest times and last
results. **Edit** changes the reusable template. **Start workout** creates
a session. The list also offers **Start** directly.

During training, show every exercise on one scrollable screen. Start in
template order. Keep unfinished exercises first, with the next set highlighted.
When the last pending set on an exercise is logged or skipped, move that
exercise below the remaining work. Keep template order within each group.
Derive the order again on resume. Leave the saved plan and history order
unchanged. Any row can be logged in any order, even while resting. Keep a
count of logged and skipped sets and allow closing and resuming the workout.

---

## 13. Primary Set Logging Interaction

Show planned and performed values side by side. For example, during
Incline Dumbbell Press with two minutes of rest, the first working set
below used the new 55 lb target.

| Set | Target | Last time | Reps | lb |
| --- | --- | --- | --- | --- |
| W1 | 4–6 | 6 × 25 | 6 | 25 |
| 1 | 5–8 | 8 × 50 | 7 | 55 |
| 2 | 5–8 | 8 × 50 | — | 55 |

- Tap a reps cell, then the number performed to save the set immediately.
  **Other** accepts a different count, including a missed target.
- Prefill the planned load. Use the previous actual load if there is no
  plan. Allow a weight change for an individual set. Bodyweight and
  unweighted exercises need only reps.
- Tap a logged set to correct it while the session is active. Preserve
  its completion time and the other rows. Accept corrections while an
  earlier save is syncing. A late reply must preserve the latest local
  values. Wait for the rep sheet to close before moving a completed exercise.
- Tap a logged set and choose **Clear set** to remove its reps, actual load
  and completion time. Restore its target and planned load, stop its rest
  timer and return the exercise to the unfinished group in workout order.
  Keep other results and their timers. Save locally before dismissing.
- To stop after two of three sets, use **Skip remaining set** in the
  exercise menu. Finishing the workout early also marks blank sets as
  not performed. Neither path counts a cleared set toward progression.
- **Last time** shows actual reps and load from the most recent completed
  workout with that exercise and load type. Match by prescription or
  by position within warm-ups and working sets separately. Leave unmatched
  and skipped rows blank. Never present a planned weight as a past lift.
- Expand the date to compare up to three recent performances. The phone
  caches up to 50 recent completed workouts and includes local completions
  still waiting to sync. This context is available offline. Rails continues
  to calculate progression when connected.

---

## 14. Rest Timer

Saving a new set locally starts the configured rest timer. Show the countdown
and **End rest** below the workout. Keep the set rows available. Corrections
do not restart the timer. When all rows are logged or skipped, show
**Finish workout**. The workout menu also allows finishing early.

Logging and finishing must succeed without a network connection.
Save the local rest deadline with the set. Restore it only for that session
while the set is still logged and time remains. Ending rest clears it.

### Workout Live Activity

When enabled, show one Live Activity per active local workout. The Lock
Screen and expanded Dynamic Island use the same next set as the workout
widget, including swaps and corrections. Show progress and a system rest
countdown. While suspended, the timer can reach zero before iOS redraws the
layout. Keep the next target visible. Once no sets remain, show a prompt
to finish. Tapping returns to the workout for logging or review.

Closing the sheet leaves the activity running. Respect manual dismissal,
reconcile on foreground, and end on local finish, cancellation or sign-out
without waiting for sync. No Health data, push notifications or polling
are needed. Logging works unchanged if Live Activities are unavailable.

---

## 15. Exercise Substitution During a Workout

Show **Swap** directly on any exercise whose sets are all pending. Clearing
the only result restores **Swap**. If the user clears a result, swaps and
logs the replacement offline, sync the original clear before the swap and
then send the replacement results. Never assign the original results to
the replacement.

The picker lists saved alternatives first and other active library
exercises below. Search both groups by name or muscle group. Exclude the
current exercise, archived movements and duplicates.

Choose a replacement to use its own plan and history for this session.
Keep the original exercise as the default for the next workout. A library
choice becomes an allowed alternative on sync. Progression belongs to the
exercise actually performed. Creating a brand new exercise needs a connection.

Saved alternatives and cached library choices work offline. Persist the
choice with the session before closing the picker. When the phone reconnects,
create or recover the session, link any new alternative, and confirm the swap
before uploading its sets. Preserve local reps, timestamps and completion
throughout. If Rails reports a different selection, keep the results on the
phone and flag the conflict.

---

## 16. Add New Substitute During Workout

The user must be able to create a new exercise without abandoning the active workout.

Minimum creation fields:

```text
name
load_type
primary_muscle_group (optional)
secondary_muscle_groups (optional)
notes (optional)
external_url (optional)
progression_increment (if automatic progression is enabled)
```

After save:

1. add it to the exercise library;
2. associate it with the current slot as an allowed substitute;
3. select it for the current workout session.

Do not require a prebuilt exercise catalog.

---

## 17. Workout Completion and Incomplete Workouts

The active workout must have a top-level overflow/action menu.

Include at least:

```text
Finish Workout
Skip Exercise
Add Exercise
Cancel Workout
```

A user may finish at any point.

Distinguish:

```text
completed
attempted_but_target_not_met
not_performed
```

Never encode "not performed" as `0 reps`.

### Finish behavior

When the user chooses Finish Workout:

- preserve every completed/attempted result;
- remaining planned sets/exercises become not performed;
- save the session;
- run progression calculation only from relevant performed working sets;
- carry unchanged targets forward for not-performed work.

---

## 18. Progression Rules

v1 should use a simple double-progression rule.

For a slot/exercise option:

- planned load is prefilled;
- each working set has a target rep range;
- warm-up sets do not determine progression.

### Default "clear" rule

An exercise is considered cleared at the current load when **all required working sets meet or exceed the top of the target rep range**.

Example:

```text
Target: 3 × 5–8 at 65 lb

65 × 8
65 × 8
65 × 8
=> clear
```

Next target:

```text
65 + configured progression increment
```

If not cleared:

```text
65 × 8
65 × 7
65 × 6
=> not clear
=> next session stays at 65
```

If the exercise was not performed:

- no performance judgment;
- carry the current target forward.

### Manual override

The user may explicitly override a calculated future target.

Store the distinction between:

```text
calculated target
manual override
```

Historical recalculation must not silently destroy an explicit manual override.

---

## 19. Progression State

Do not model future workouts primarily as duplicated future rows.

Maintain progression state sufficient to build the next session.

Progression should be scoped so that:

- different exercise variants retain independent progression;
- the same exercise can have different prescriptions in different workout slots/templates.

A reasonable scope is:

```text
workout_template_slot + exercise_option
```

Completed history remains immutable historical records unless explicitly edited.

---

## 20. Historical Editing

The web app supports correcting completed workouts.

Typical use:

```text
Recorded:
65 × 8
65 × 8
65 × 8

Corrected:
65 × 8
65 × 7
65 × 6
```

When historical performance changes:

1. save the corrected historical data;
2. recalculate affected derived progression state from that point forward;
3. preserve explicit manual overrides unless the user intentionally removes/changes them.

Historical edits should be uncommon but supported.

The iPhone remains the primary writer during active workout execution.

---

## 21. Routines / Rehab

Rehab/mobility uses the same Exercise library but a different workflow.

Examples:

- Jefferson Curls
- Dead Bugs
- Hip Openers
- Hip Rotations
- Standing Posterior Pelvic Tilts

A Routine includes:

```text
name
notes (optional)
ordered routine items
archived_at
```

Routine item supports:

```text
exercise_id
position
target mode:
- completion_only
- reps
- duration
- load_optional

sets (optional)
target reps (optional)
target duration (optional)
notes override (optional)
```

### Routine principles

- progressive overload is not assumed;
- emphasize form, mobility, consistency, and completion;
- routine UI can behave like a checklist;
- no routine-specific reminders. Completing a routine counts toward the daily check-in.

Example:

```text
Daily Rehab

○ Hip rotations          3 × 10
○ Pelvic tilts           3 × 10
○ Dead bugs              3 × 8 / side
○ Jefferson curls        2 × 10
```

---

## 22. Activities

On iPhone, saving a rest day completes the selected local calendar day.
Confirm it on Today and under History → Rest & movement. A completed workout
also gets a checkmark on Today. Rest creates no workout, sets or progression
results and never advances the rotation. A workout remains available.

Commit the date, optional notes and stable client ID locally before closing
the form. Reject duplicates already known for that date. Keep all unsent
days across restarts, scoped to this server and owner. Retry in the
foreground and on refresh, using the same activity ID. Reconcile recent
server activities by ID and keep up to 100 confirmed rest days on the
phone, plus up to 100 confirmed movement entries. Basketball, recovery and
other movement follow the same local-first path, including their end times
and muscle groups. Allow multiple movements per date.

### Daily check-in on iPhone

Offer one opt-in reminder in Settings → Notifications, defaulting to 8 PM
local time. Only request alert and sound permission when enabled. Schedule
one local request per date for the next 45 days, refreshed on foreground,
significant clock changes and local journal updates. Offline delivery needs
no server connection. After a longer absence, opening Cadence refills the
schedule. Never send a catch-up ping for a missed time.

Cancel the reminder and clear the delivered notification when the phone
knows about a completed workout, completed routine, rest day or manual
movement for that date. Pending uploads count. Suppress today's ping while
a workout is active. Health readings and canceled workouts do not count.
A change made on the Mac can only count after the iPhone learns about it.

Tap to open Today. Long-press for **Log rest day** (requires unlock, saves
locally without opening the app) or **Log other movement** (opens the
existing form). Keep the original date for a late response. Dismissing
has no side effects. Disable and clear reminders on sign-out.

Support simple non-set-based activities:

```text
Basketball
Rest Day
Recovery
Other
```

An Activity should support at least:

```text
kind
started_at / date
ended_at (optional)
notes (optional)
focus tags / muscle impact tags (optional)
source:
- manual
- healthkit
- oura (future)
```

v1 only requires manual activity creation.

Basketball does not need sets/reps.

---

## 23. Suggested Workout

Avoid enforcing a fixed schedule. An example sequence might be

```text
Upper → Core and Arms → Legs → repeat
```

Real life can interrupt sequence:

```text
Mon: Upper
Tue: Basketball
Wed: Rest
Thu: ?
```

On Thursday, Upper may be a better suggestion because upper body has had several days away while lower body was recently active.

### v1 suggestion model

Keep this deliberately simple.

Inputs:

- template focus/muscle tags;
- last meaningful activity per focus/muscle group;
- completed workouts;
- manual Basketball/Rest/Recovery activities.

The suggestion is informational.

The user can always start any template.

Use **Suggested** for a server recommendation. With no recommendation, offer the first ready template in saved order as **Saved workout**.

### Optional iPhone rotation

Today lets the owner opt into a repeating list of saved workouts. Start the
draft in library order and suggest the step after the last completed workout
if it appears once. The owner chooses which occurrence comes next and can
repeat, reorder or remove entries without editing templates. A rotation is
separate from a mobility routine, library order and load progression.

Show **Up next** and the position in the loop. Only finishing that workout
on this phone advances the position. Save both changes together, even
offline. Upload retries, rest, cancellations and other workouts leave the
position alone. If the next template is unavailable, offer to edit the
rotation. Turning it off restores suggestions.

Do not use Oura readiness/recovery scoring to drive v1 suggestions.

---

## 24. Health Overview

The app should support a profile/health overview backed by normalized health metrics.

Target metrics may include:

```text
body weight
body fat percentage
steps
active energy
dietary calories
protein
carbohydrates
fat
sleep duration
heart rate
```

On the web, Today is the signed-in landing page. Show the last synced
completed workout, steps, sleep, active energy, latest weight in the last
30 days and today’s nutrition. Link to History, Workouts and Health.
The rotation stays on the phone, including repeated workouts.

The iPhone reads HealthKit and uploads normalized records to Rails.

With Health Sync enabled, Today reads steps and active energy (kcal)
since local midnight and overnight sleep directly from HealthKit.
Count overlapping asleep intervals once between 6 pm yesterday and noon today, capped at the current time. Exclude awake
and in-bed-only intervals. Omit active energy if unavailable. Show missing
steps and sleep as unavailable. Rendering Today and starting a workout
never require a completed server import.

Nutrition is a separate opt-in under **Settings → Apple Health → Include
nutrition** when Health Sync is on. Request read access for dietary energy
(kcal), protein, carbohydrates and total fat (g). Today shows the totals
for the entire local calendar day directly from HealthKit, including offline.
Count food logged for later today and exclude tomorrow. The web uses the
same date boundary. Body measurements stop at the current time. On iPhone
Today, keep the newest of those weights and its date. A muted arrow compares
today's latest reading with the previous local day's latest reading only when
both exist and differ at the precision shown in the selected unit. Keep
calories consumed separate from active energy. Show a dash for a missing
reading and retain a recorded zero. When all four are missing, explain that
food may be unlogged or read access may be off.

Start the nutrition import at local midnight 29 days before its own first
query, independent of an older activity import. Use the same per-kind
checkpoints and correction handling as other Health metrics. Turning off
Include nutrition hides the card and stops nutrition sync. It preserves the
server history and checkpoints. Signing out resets consent and checkpoints.

Import all available body weight and body fat history. For steps, sleep,
active energy and resting heart rate, begin at local midnight 29 days before
the first bounded import. Keep this boundary across restarts and extend
coverage forward, including after a long time offline. This policy also
applies to unfinished older imports. Preserve existing server history.
Replaying recent samples uses their original HealthKit IDs.

Settings shows the current metric, read or upload phase, confirmed changes
and last full sync. Resume interrupted uploads from the last acknowledged
page when Cadence returns to the foreground. When the Mac cannot be reached,
show Waiting for Mac and retry in the foreground after 30 seconds, doubling
the delay up to five minutes. Use HealthKit as the durable source while offline. The owner can pause and resume.
Count new samples, existing samples, actual removals and skipped removal
requests separately. A replay of a sample ID leaves its stored value alone.
HealthKit can represent a correction as a removal and a new sample.

The iPhone posts to `/api/v1/health_metrics/changes` with the metric kind
and the same fixed import start used by the query. Body weight and body fat
can omit the start. Apply deletion IDs only to the signed-in owner's matching
kind and time window. Unmatched requests are harmless on retry. Redact
sample arrays and deletion IDs from Rails request logs. Deploy Rails before
updating iOS. A missing endpoint leaves the current page pending.
The older POST route remains available for older clients that lack a window.

On web, show today's steps and active energy plus last night's sleep.
Selecting one of these cards shows seven local calendar days or nights.
Use the browser time zone. Sum activity by sample start and combine
overlapping sleep intervals using the same window as Today. The web
totals can include multiple devices because uploaded samples lack Apple
Health source priorities. A missing day is different from a recorded zero.
Weight, body fat and resting heart rate continue to show individual readings.

**Health → Nutrition** shows daily intake, seven-day averages and a
30-day chart for the selected nutrient alongside either weight or body fat.
The nutrition endpoint returns 30 local dates, newest first including today.
Sum each distinct sample by start date, even when multiple meals share a
timestamp. Use the latest body measurement per day and return null for
unrecorded values. Average each nutrient over its recorded days in the
last seven calendar days, including today. A failed connection leaves
the currently open dashboard usable with a stale-data notice. Loading it
again requires the server. Keep readings out of persistent browser storage.

Architecture:

```text
Oura / MyFitnessPal / Renpho
          ↓
      Apple Health
          ↓
       HealthKit
          ↓
       iPhone
          ↓
        Rails
          ↓
      PostgreSQL
          ↓
   Web + iPhone views
```

Not every proprietary Oura metric will be available through Apple Health. Direct proprietary Oura integration is out of scope for v1.

### Permissions

Request only HealthKit permissions needed for metrics actually displayed/synced.

The app must work if HealthKit access is denied.

Do not block workout functionality on health permissions.

---

## 25. Out of Scope for v1

Do not implement:

- automatic Oura activity importing/grouping;
- automatic linking/merging fragmented Oura Basketball records;
- advanced readiness/recovery coaching;
- large built-in exercise database;
- permanent destructive exercise deletion;
- built-in reminder/notification scheduling for rehab;
- social features;
- public profiles;
- subscriptions/payments;
- multi-tenant organizations;
- complex AI coaching;
- spreadsheet history import.

The data model should not intentionally make future external activity imports impossible, but do not build those features now.

---

## 26. iPhone Navigation

The tab order is **Home → Workouts → Exercises → History → Settings**.

### Home

- Below the date and any completion message, default to **Health**,
  **Nutrition**, the pinned routine and the workout, in that order.
  **Edit Today** lets the owner drag these sections into any order or
  hide them individually. **Save** remembers the layout on this iPhone,
  even offline. **Cancel** discards changes, including **Reset to Default**.
  Keep the date, completion message, editor and rest or movement shortcut
  available regardless of layout.
- Omit unavailable sections without gaps and restore them in their saved
  positions when available. Hiding a section leaves Health Sync, the pin
  and workout rotation unchanged. Always show **Resume** in the workout
  position while a workout is active, even if the suggestion is hidden.
- When the server confirms there are no workouts, explain how a saved
  workout works and offer **Create workout**. Keep the journal empty until
  the owner adds something.
- Show the next rotation step, suggestion or ready saved workout with its
  name, exercise and set counts, **Start** and **Choose another**. Keep the
  primary action beside the workout name when it fits.
  If setup is incomplete, link to the workout library.
- The pinned routine section shows the routine pinned on this iPhone, if any.
  Offer **Start** or **Resume** with checklist progress. Long-press to unpin.
  Omit this card when nothing is pinned.
- With Health Sync enabled, group steps, last night's sleep and available
  active energy in **Health**. When available, add the latest weight in kg
  by default below the three readings. Show its measurement date only for
  readings from an earlier local day. Tap anywhere
  on the weight row to switch between kg and lb. Remember the unit on this
  iPhone. Convert the original reading locally without changing workout
  loads, HealthKit, or synced data. VoiceOver names the alternate unit.
  That weight is the newest body-mass sample at or before now, even when it
  is older than today. Beside the value, show a small muted `arrow.up.right`
  or `arrow.down.right` when today's latest sample through now is higher or
  lower than the latest sample on the previous local calendar day after both
  are rounded to one decimal place in the selected unit. Yesterday ends at local
  midnight, exclusive, so a midnight sample belongs to the new day. Use the
  phone's calendar so daylight-saving and time-zone changes stay on local
  dates. Samples from the same day do not compare with each other. Show no
  arrow when either day is missing, unreadable, or equal at that precision,
  including when the only weight is older than today. Keep that date and
  value. VoiceOver adds “up from yesterday” or “down from yesterday” only
  with the arrow, and does not speak the symbol. Compare on device from
  HealthKit, with no new permission, upload, or card. Give this card and
  **Nutrition** matching labels, values and spacing. Show calories consumed
  in smaller, muted text at the top right of **Nutrition**. Align carbs,
  fat and protein with the three Health readings, in that order.
  Stack readings when space is tight.
- Keep downloaded workouts available offline. If the server is unreachable
  and there are no downloaded workouts, explain how to reconnect and retry.
- Keep the workout as the primary action. Group Rest day, Basketball,
  Recovery and Other movement under **Log rest or other movement**.
  Keep recent entries off Home. Review completed workouts in History.

### Home Screen widgets

Cadence adds two Home Screen widgets, small and medium, in one WidgetKit
extension. Each can be added on its own. Health and nutrition stay
off these widgets.

When a local workout or routine change commits, the app writes one small
versioned, device-only Keychain item in a dedicated widget access group.
The app and extension each keep their own private default access group.
Only the snapshot is shared. Unrelated writes, including Health checkpoints,
do not trigger widget work. The snapshot
names the signed-in account, the workout card, and the pinned routine. It
does not include credentials, the server address, or Health samples. The
database and the sync queue stay in the app. Signing out deletes the
snapshot. Switching accounts replaces it instead of leaving the previous
plan on the Home Screen.

The workout card uses the same local choice as Today. An active session
shows the next pending set in training order, including warm-ups. Show
the selected exercise, set number, rep target and load when available,
with overall progress secondary. Use the workout sheet’s load fallback
from matching local history. A swap, skip or cleared set changes the target.
With no pending sets, offer to review and finish. Otherwise, when there
is no active workout, show the next rotation step, the suggestion, or
the first ready saved workout. A repeated
template stays tied to its rotation step. Rest, cancellation, and any other
workout leave the position alone. After a finish on this phone, the card
shows the new next step while that completion is still queued. A queued
completion never hides a newer active session.

The routine card shows the pinned routine and, when a checklist is open,
how many items are complete. Rename, unpin, archive, and completion follow
the journal on the phone. With nothing pinned, the card says so.

A tap never starts, completes, or otherwise changes a session by itself.
**Up next**, **Suggested**, and **Saved workout** open that workout for
review, and **Start** stays on the review screen. Tapping an active
workout opens the reps sheet directly for the current pending set. Resolve
the target again on the phone in case the widget is behind. Never overwrite
an open entry. With no pending sets, open the workout for review and leave
the final confirmation to the user. An in-progress pin opens that checklist. Any other routine
tap opens the routine list. On a cold launch and in the foreground, Cadence
checks the ids against the current local journal. A stale, signed-out, or
unknown link does not open a workout or checklist. Closing that screen
reloads Today from the phone, so a finish or a new session shows without
leaving the app.

The snapshot stays readable until the second local midnight after it was
written. A rest day does not advance the rotation, so the same step remains
through the next day. Cadence asks WidgetKit to reload at the next local
midnight and after a local commit. iOS decides when the Home Screen catches
up. If the snapshot is missing, unreadable, or past that second midnight,
both widgets say to open Cadence.

### Workouts

- Create a workout from Home or Workouts. Load the current exercise
  library when the editor opens, including exercises added on the web.
  Show saved exercises directly for selection. Offer **Create exercise**
  here only when the server confirms the library is empty. If it fails
  to load, show a retry action and preserve the draft.
- Choose sets, reps and an optional starting weight for each selection.
  Use the exercise name as the initial label.
- Keep advanced settings optional. Explain missing fields before saving.
  Preserve existing per-set targets when editing other fields.
- Start, resume or edit saved workouts. Keep routines available for
  mobility and rehab checklists. Load available routines and in-progress
  checklists independently. Keep the last results visible during refresh
  and offer a retry if the server is unreachable. Tap anywhere on a
  checklist row to mark it complete or incomplete.
- Pin one routine from Workouts → Routines. Pinning another replaces it.
  Clear a missing pin after a successful library refresh. Preserve it offline.
- Download the library on sign-in and foreground refresh. After a first
  download, start, resume, check, undo and finish without waiting for Rails.
  Persist the checklist and queued writes together. Allow multiple offline
  finishes, including repeats of the same routine, without advancing the
  workout rotation. Retry in order per session on foreground or refresh.
  Retain conflicts on the phone and never transfer checks to a changed plan.
- Create and edit routines offline from Workouts → Routines. Save the definition
  and pending change together. Upload new exercises before the routine, then
  replay starts using the original session targets and units. Routine edits
  preserve pinned IDs, pending results and past sessions. Compare conflicting
  versions before replacing either one.
- Include pending and up to 25 recent local finishes in Routine History,
  deduplicated by session ID against server results.

### Exercises

- When the library is empty, explain how exercises are reused and show
  **Add exercise**. After the first save, link to Workouts.
- Save by name alone using the default load type. Muscle groups, notes
  and links are optional. The API returns an empty string for an unset
  primary muscle group, including in workout and substitution responses.
  Partial edits keep an omitted group. A blank value clears it.
- Combine exercise name search with visible, single-select muscle group
  tags. Match primary and secondary muscle groups. Include
  exercises without a group under **Unassigned** and reset with **All**.
- Manage additional exercises in Exercises. Larger libraries support
  search by name in the workout editor.

### History

- Review workouts and open routine history. When the server is unreachable,
  identify the view as offline and show recent saved workouts alongside
  pending completions. Keep sync issues visible.

### Settings

- Manage the account, appearance and Apple Health sync.

---

## 27. Web Priorities

Primary web areas:

```text
Dashboard
Workout Templates
Exercise Library
Workout History
Historical Editing
Progression / Analytics
Health Overview
Settings / Integrations
```

The web does not need to reproduce the exact gym-optimized set-entry experience.

The web is optimized for:

- overview;
- bulk/easy editing;
- template design;
- exercise management;
- historical review;
- corrections;
- analytics.

---

## 28. REST API Standards

Follow conventional REST semantics.

### Conventions

- namespace: `/api/v1`
- JSON request/response bodies
- nouns/resources in URLs
- HTTP verbs convey intent
- standard status codes
- predictable validation error structure
- pagination for collection endpoints that can grow
- filter/sort via query parameters where appropriate
- no business logic duplicated in clients
- use UUIDs as public record identifiers
- timestamps serialized as ISO-8601 UTC
- include `lock_version`/version data where conflict detection matters

### Example resources

```text
GET    /api/v1/exercises
POST   /api/v1/exercises
GET    /api/v1/exercises/:id
PATCH  /api/v1/exercises/:id

GET    /api/v1/workout_templates
POST   /api/v1/workout_templates
PATCH  /api/v1/workout_templates/reorder
GET    /api/v1/workout_templates/:id
PATCH  /api/v1/workout_templates/:id

POST   /api/v1/workout_sessions
GET    /api/v1/workout_sessions/:id
PATCH  /api/v1/workout_sessions/:id

POST   /api/v1/workout_session_sets
PATCH  /api/v1/workout_session_sets/:id

GET    /api/v1/routines
POST   /api/v1/routines

GET    /api/v1/activities
POST   /api/v1/activities

GET    /api/v1/health_metrics
POST   /api/v1/health_metrics
POST   /api/v1/health_metrics/changes
GET    /api/v1/health_metrics/daily?kind=steps&time_zone=America%2FVancouver
GET    /api/v1/health_metrics/nutrition?time_zone=America%2FVancouver
```

Archive/restore should preferably be represented as ordinary state changes (e.g. `archived_at`) through PATCH rather than unnecessary RPC-style endpoints.

### Validation error shape

Use one stable shape.

Example:

```json
{
  "errors": [
    {
      "field": "name",
      "code": "blank",
      "message": "Name can't be blank"
    }
  ]
}
```

### Idempotency

Phone sync operations that may be retried must be idempotent.

Use client-generated UUIDs for locally created records so replaying a create does not duplicate data.

---

## 29. Authentication

Each installation has one provisioned owner. Start the personal journal empty.
Keep demo data and automated tests on disposable installations. There is no
public sign-up or separate administrator role.

- Use the same email address and password on web and iPhone. The phone needs
  the server address on first use. Remember the address for the next sign-in.
  Never ask the owner to generate, paste or rotate a device token.
- Web and iPhone use the same Rails session endpoint. Each login gets its
  own revocable session and encrypted HTTP-only cookie. The phone saves its
  cookie with the original server address in Keychain and discards the
  password. Authenticate on private networks too.
- Existing signed-in phones exchange the old credential for a Rails session
  on reconnect. Issue no new bearer tokens. Preserve Health Sync consent
  when the same owner upgrades successfully.
- Provide a visible Sign out action on each client. End only that session.
  On iPhone, remove local access even offline and report when the server
  could not confirm revocation. Turn off Health Sync on sign-out.
- Preserve an existing signed-in installation through an upgrade. An unavailable
  server must not log the owner out or block training from cached templates.
  A rejected session requires sign-in again.
- Keep active sessions, pending changes and cached templates on the phone
  through sign-out. Restore access only to the same journal. Never send a
  saved cookie or legacy credential to a newly entered server.

---

## 30. Local-First iPhone Sync

### Ownership model

During an active workout:

```text
iPhone = authoritative writer for workout execution
```

This includes:

- selected exercise/substitute;
- actual reps;
- actual load;
- completed/skipped state;
- session finish state.

After successful sync:

```text
Rails/Postgres = canonical shared history
```

Web primarily manages:

- exercises;
- templates;
- notes;
- substitutions;
- configuration;
- historical corrections.

### Local save behavior

Saving a set follows these steps.

1. Persist the result and its queued change together on the phone.
2. Show the result immediately after the local save succeeds.
3. Retry sync separately so the network never delays confirmation.

### Sync outbox

Keep one active workout and retain any number of finished or canceled
workouts awaiting sync. Persist a workout's snapshot and outstanding changes
together, keyed by its client-generated UUID. Finishing or canceling locally
releases the active slot immediately after a successful save.

Retry finished workouts oldest first. For each workout, send its creation
before set changes and acknowledge the final status only after set changes
are resolved. Clear only the acknowledged workout. Keep conflicting records
available without blocking a new workout. In History, prefer the pending
local completion over a server copy with the same UUID.

The phone can start from cached templates until the server is reachable.
Targets reflect the last successful template refresh. Rails calculates
progression from synchronized history. A refreshed target applies to the
next new session. A workout already in progress keeps its original plan.

### Pulling server changes

On app launch/foreground and at useful checkpoints:

- push pending local changes;
- pull newer server-managed configuration;
- update templates/exercises without disrupting an active session snapshot.

An active Workout Session must remain stable even if the underlying template changes during the session.

---

## 31. Conflict Handling

Do not use naive "latest timestamp wins" globally.

Use optimistic versioning.

Rails records that can be edited across clients should include `lock_version` (or equivalent).

Example flow:

```text
client read version 4
client PATCHes with version 4

if server is still version 4:
  apply change
  return version 5

if server is already version 5:
  return conflict
```

Use HTTP `409 Conflict` (or equivalent clear conflict response).

### Expected conflict frequency

Low, because ownership is intentionally separated:

- active workout execution: phone-owned;
- template/exercise configuration: usually web/server-owned;
- historical correction: explicit server edit.

### Conflict UX

Never silently destroy one side.

For v1, if an unexpected conflict cannot be automatically resolved safely:

- keep local data;
- mark sync as needing attention;
- show a concise conflict/retry state.

Do not build a complex Google-Docs-style merge editor.

---

## 32. Dates, Timezones, and Units

- store timestamps in UTC;
- serialize ISO-8601;
- maintain user timezone preference (initially America/Vancouver);
- render local date/time in clients;
- never infer `0` to mean skipped/not performed;
- units/load types are explicit;
- do not convert `machine_stack` values into lb/kg.

---

## 33. Database Guidelines

Use PostgreSQL as canonical server data store.

Use:

- UUID primary keys;
- foreign keys;
- `NOT NULL` constraints where appropriate;
- unique indexes for actual invariants;
- Rails validations for user-facing validation;
- database constraints for data integrity;
- optimistic locking where cross-client edits are possible.

Do not use schemaless JSON as a substitute for normal relational modeling when the relationships are known.

JSON/JSONB is appropriate only for genuinely flexible metadata, not core domain entities.

---

## 34. Rails Code Style

Core philosophy:

```text
Slim controllers
Slim models
Fat services
```

### Controllers

Own HTTP concerns:

- params;
- auth;
- status code;
- serialization;
- calling application services.

Do not put progression/recalculation/sync workflows directly in controllers.

### Models

Own:

- persistence;
- associations;
- validations;
- simple model-local invariants/behavior.

Avoid turning ActiveRecord models into giant workflow objects.

Avoid critical cross-domain behavior hidden in callbacks.

### Services

Use explicit, well-named services for meaningful workflows.

Examples:

```text
WorkoutSessions::Start
WorkoutSessions::Complete
WorkoutSessions::SwapExercise
Progression::CalculateNextTarget
Progression::RecalculateFromHistory
Sync::ApplyMutation
HealthMetrics::Ingest
```

Avoid generic `Utils`, `Manager`, or `Helper` dumping grounds.

A service should exist because a coherent workflow exists, not because "service objects are the architecture".

---

## 35. React Code Style

Use feature-oriented organization.

Example:

```text
src/
├── app/
├── api/
├── components/
└── features/
    ├── exercises/
    ├── workoutTemplates/
    ├── workoutHistory/
    ├── routines/
    ├── activities/
    └── health/
```

Requirements:

- TypeScript;
- functional components;
- hooks;
- explicit typed API contracts;
- keep server state separate from local UI state;
- no progression/business logic duplicated from Rails;
- reusable components only after genuine reuse exists;
- avoid premature component factories/abstraction layers;
- ESLint + Prettier in CI.

---

## 36. SwiftUI Code Style

Use feature-oriented organization.

Example:

```text
Features/
├── Home/
├── Workout/
├── Exercises/
├── Routines/
├── History/
└── Health/

Data/
├── API/
├── LocalStore/
└── Sync/

Models/
```

Views should primarily present state and emit user intent.

Do not place persistence/network/sync workflows directly in SwiftUI View bodies.

Device-specific responsibilities may live in observable feature models/services:

```text
start workout
save set locally
swap exercise
manage rest timer
queue sync
read HealthKit
```

Rails remains the source of shared progression/domain rules.

---

## 37. No-AI-Slop Engineering Standard

Generated code must look intentionally authored.

Avoid:

- comments explaining obvious syntax;
- redundant comments restating method names;
- speculative extensibility;
- unnecessary interfaces/protocols;
- wrappers around one-line library calls without value;
- "manager" classes with unclear responsibility;
- generic helper dumping grounds;
- deeply layered architecture for hypothetical future users;
- excessive defensive checks where invariants are already enforced;
- duplicated validation/business logic across clients;
- enormous files created because generation is easier than design;
- placeholder TODOs when the current requirement can be completed now;
- verbose README prose generated merely to document obvious code.

Prefer:

- boring, explicit names;
- small cohesive units;
- straightforward Rails conventions;
- simple data flow;
- refactoring only when actual repetition/complexity appears;
- code that another engineer can read without reverse-engineering agent intent.

Key rule:

> Implement the simplest design that cleanly satisfies the current spec. Do not introduce abstractions for hypothetical future requirements.

---

## 38. Git and Commit Strategy

The repository history must tell the story of the application being built.

Do **not** create one giant:

```text
Initial commit
```

containing the entire generated system.

Codex may structure commits itself, but it must commit incrementally as coherent work is completed.

### Commit requirements

Every commit must be:

- atomic;
- cohesive;
- understandable in isolation;
- easy to revert;
- in a working state;
- accompanied by relevant tests;
- limited to one meaningful change;
- free of unrelated refactors.

### Authorship

All commits must use the user's configured Git identity.

Never add:

```text
Co-authored-by: Codex
Co-authored-by: ChatGPT
Generated-by: AI
```

or any other AI/pairing attribution/trailer.

Do not alter Git author identity to an AI/tool identity.

If Git author identity is missing, stop before committing and require the user to configure their own Git identity.

### Commit messages

Use lightweight Conventional Commit-style prefixes:

```text
feat:
fix:
refactor:
chore:
docs:
```

Examples:

```text
chore: scaffold rails api
chore: configure postgres and docker compose
chore: scaffold react application
chore: scaffold swiftui application
feat: add exercise domain model
feat: add exercise rest endpoints
feat: add exercise library
feat: add exercise archiving
feat: add workout template slots
feat: generate workout session from template
fix: preserve manual progression override
refactor: extract progression calculator
```

### Tests and commits

Tests are **not separate commits** from the behavior they validate.

Avoid:

```text
feat: add exercise archiving
test: add exercise archiving tests
```

Prefer one commit:

```text
feat: add exercise archiving
```

containing implementation + relevant tests.

### Database migrations

A migration and the application behavior that requires it should normally land in the same atomic commit.

### Branching

Use short-lived feature/fix branches.

Examples:

```text
feat/exercise-library
feat/workout-template-editor
feat/ios-set-logging
fix/progression-carry-forward
```

Use pull requests even for solo development where practical.

Squash-merging the feature PR into `main` is acceptable, but the branch itself should still be built as a coherent sequence while work is in progress.

---

## 39. Testing Strategy

Tests protect behavior; do not chase coverage metrics for their own sake.

### Rails

Prioritize:

- service/domain tests for progression;
- request/API tests;
- model constraint/validation tests where useful;
- historical recalculation;
- archive semantics;
- substitution behavior;
- incomplete workout behavior;
- sync/idempotency/conflict behavior.

### React

Prioritize user-visible workflows:

- template/exercise CRUD;
- archive/restore states;
- historical edit flows;
- validation/errors.

Do not over-test trivial presentational implementation details.

### SwiftUI

Prioritize:

- local save before network;
- active workout state;
- set completion;
- out-of-order exercises;
- substitution;
- sync queue;
- conflict state;
- timer behavior where logic is nontrivial.

### CI rule

Relevant tests, linting, and builds must pass before deployment.

Do not commit knowingly broken builds.

---

## 40. CI/CD and Deployment

### Pipeline

1. Verify pull requests and the merged commit on `main` in CI.
2. An operator selects the verified commit and initiates a release.
3. Build the release and pause writes to the existing database.
4. Take and verify a PostgreSQL backup before any migrations can run.
5. Apply Rails migrations and start the new release.
6. Require a successful database-backed health check before declaring success.

### Production services

Serve the compiled React app and route `/api/*` and `/health` to Rails on
the same private HTTPS origin. Only the backend and authorized maintenance
processes need database access. The operator chooses how to run these
services and terminate TLS.

### Restart behavior

Services and private access must recover after a restart. Keep persistent
data independent of application containers. The [VM runbook](../deployment/README.md)
shows one way to meet these requirements.

### Self-hosting portability

Each installation serves one owner. A clean fork must be able to run the
development stack and configure the reference deployment without editing
tracked files. Other hosts may supply their own deployment files without
changing application code.

- Keep repository and network identities, hostnames, paths and credentials
  in operator-owned configuration.
- Keep production access out of CI. Require explicit operator action from
  a trusted workstation for each release.
- Provision the owner once per installation. Devices sign in with that account.
  Never ship a default account or shared secrets.
- Preserve AMD64 and ARM64 support and the documented Ubuntu VM example.
  Additional hosts can supply equivalent services through their own tooling.

---

## 41. Private Networking

Provide private HTTPS access for the iPhone and browsers away from home
while the host is online.
Keep the API and PostgreSQL off the public internet. An internet-facing
API behind a login still counts as public. Require application authentication
for protected resources even on a private network.

The reference deployment must work without router port forwarding or a
purchased domain. Operators can choose the private network and TLS provider.

---

## 42. Backups and Recovery

PostgreSQL holds shared history. Its backups exclude changes that exist
only on the phone. A longer gap between syncs increases the amount at risk
if the phone is lost. Preserve pending records during any server change.

### Required backups

- automate a verified backup before production migrations;
- schedule full PostgreSQL dumps and retain recent daily and pre-deploy backups;
- copy backups to private, encrypted storage independent of the primary host;
- retain enough history to recover from bad deployments and accidental edits;
- periodically restore an independent copy into an isolated database and verify it.

Because the dataset is tiny, favor simple full logical dumps over complicated incremental systems.

A sensible v1 retention default:

```text
14 daily backups
+ pre-deploy backups for recent deployments
```

Do not commit database backups to Git.

### Restore

Document and script:

```text
backup
restore
verify
```

A restore should be testable without inventing a new process during an incident.

---

## 43. Host availability and manual recovery

Keep **one writable server installation**. In the Mac deployment, the Mac
hosts Rails, PostgreSQL and the web app. While it sleeps, the phone queues
workouts. Web access, Health uploads and updated targets wait until the
server returns. Normal sleep requires no failover or wake-up schedule.

If a separate server is the primary host, the Mac can serve as a recovery
host. If the Mac itself fails, restore on a replacement host.

1. Prevent the former primary from accepting writes, including on restart.
2. Obtain the latest verified backup and check the iPhone for unsynced work.
3. Restore to an isolated database and verify history, templates, progression
   and application health before redirecting clients.
4. Enable private HTTPS, switch clients and reconcile pending changes.
5. Before moving back, pause writes and transfer a verified backup so the
   original server includes all changes made during recovery.

See the [recovery checks](DEPLOYMENT.md#move-an-existing-installation) and the
[Compose failover procedure](../deployment/README.md#manual-mac-failover).

---

## 44. Observability

Keep observability local and simple.

Required:

- structured Rails logs;
- deployment logs;
- sync failure logs;
- basic client-visible sync state;
- `/health` endpoint;
- database connectivity included in health verification where appropriate.

Do not add paid monitoring/observability services in v1.

---

## 45. API Compatibility

TestFlight clients may lag behind backend deployments.

Therefore:

- avoid breaking response shapes casually;
- add fields compatibly;
- version intentionally;
- keep `/api/v1` backward compatible within v1;
- remove/rename fields only with an explicit migration plan.

---

## 46. Security / Secrets

Never commit:

- `.env`;
- API tokens;
- passwords;
- signing secrets;
- Apple credentials;
- production database dumps;
- hosting, storage and private network credentials.

Use environment variables / local secret storage appropriate to each runtime.

Private networking still requires application authentication and TLS.

---

## 47. Visual references

See the [README](../README.md) for examples of Today and workout logging.
The [nutrition comparison](mockups/nutrition-options.png) and
[chosen layout](screenshots/nutrition-today.png) illustrate the design
decision to keep calories muted and align the three macros. They predate
the current section and macro order.

Use these examples for hierarchy and spacing. Follow the behavior and
ordering in this specification when older images differ.

---

## 48. Suggested Implementation Order

The implementation should be incremental and usable as early as possible.

### Phase 0 — Repository and infrastructure foundation

Deliver:

- monorepo;
- Rails API scaffold;
- React/Vite scaffold;
- SwiftUI scaffold;
- Docker Compose;
- PostgreSQL;
- basic Rails health endpoint;
- CI lint/test/build;
- no giant bootstrap commit.

Acceptance:

- each app builds;
- Rails connects to Postgres;
- web can call `/api/v1/health` in development;
- CI passes.

### Phase 1 — Exercise library

Deliver:

- exercise schema;
- REST CRUD;
- archive/restore;
- React exercise library;
- basic iOS exercise read/create/edit as needed;
- load types;
- notes/external URL;
- tests.

Acceptance:

- create/edit/archive/restore exercise;
- archived exercises disappear from normal selection;
- data persists through Rails/Postgres.

### Phase 2 — Workout templates

Deliver:

- templates;
- ordered slots;
- exercise options/substitutes;
- prescriptions;
- reorder UI;
- rest time;
- progression increment configuration.

Acceptance:

- build an Upper template manually from fresh exercises;
- add/reorder slots;
- configure default exercise/substitutes;
- save/reload from both clients where relevant.

### Phase 3 — Workout execution

Deliver:

- start session from template;
- snapshot prescriptions;
- local iPhone persistence;
- active workout checklist;
- out-of-order execution;
- reps-first set logging;
- editable load;
- rest timer;
- finish incomplete workout;
- substitution.

Acceptance:

- workout can be completed with server unavailable;
- user can jump between exercises;
- saving a set is immediate;
- incomplete session preserves correct states.

### Phase 4 — Sync

Deliver:

- client UUIDs;
- outbox/retry;
- optimistic locking;
- idempotent mutation replay;
- pull of server configuration;
- conflict handling.

Acceptance:

- multiple workouts logged offline survive relaunch and later sync exactly once;
- a late response for one session preserves the current workout;
- retries do not duplicate sets;
- web template edit reaches phone;
- active session snapshot is not mutated underneath the user.

### Phase 5 — Progression

Deliver:

- progression state;
- clear/not-clear calculation;
- automatic next target;
- manual override;
- recalculation after historical edit.

Acceptance:

```text
3×8 at 65 with target 5–8
=> next target increases by configured increment

8/7/6 at 65
=> next target remains 65

not performed
=> target remains unchanged
```

Historical correction recomputes derived state without erasing explicit overrides.

### Phase 6 — Routines and activities

Deliver:

- rehab routines;
- checklist-style completion;
- manual Basketball / Rest / Recovery / Other;
- history.

Acceptance:

- user can create daily rehab routine;
- routine does not force progression;
- Basketball can be logged without set tracking.

### Phase 7 — Suggested workout

Deliver simple heuristic based on recency/focus tags.

Acceptance:

- suggestion is not a forced schedule;
- recent Basketball can influence lower-body recency;
- user can start any workout regardless of suggestion.

### Phase 8 — HealthKit / Health overview

Deliver:

- explicit HealthKit permissions;
- normalized sync to Rails;
- basic health dashboard.

Acceptance:

- health permissions may be denied without affecting workouts;
- selected metrics can be viewed on web after iPhone sync.

### Phase 9 — Production deployment

Deliver a reproducible reference deployment, a [portable hosting guide](DEPLOYMENT.md)
and a tested backup, restore and manual failover procedure.

Acceptance:

- an operator can release an exact commit from `main` after CI passes;
- a clean fork passes CI without production credentials or deployment access;
- the production images build and run on AMD64 and ARM64;
- a failed health check visibly fails the deployment;
- services and private access recover after a restart;
- clients can reach the installation remotely without any public API or
  database endpoint;
- the iPhone can finish offline, retry sync without duplicates and refresh
  its next targets;
- an independent backup restores successfully on a recovery host;
- another operator can choose a different host without changing app code.

### Post-MVE follow-up — Agent review evals

After the MVE is complete and deployed, revisit agent review evals.

Decide whether the lightweight review canaries should remain as documentation or
graduate into a more structured eval system with reusable fixture patches,
organic prompts, pass/fail criteria, and result records.

---

## 49. Definition of Done for a Feature

A feature is not done merely because UI exists.

A feature is done when applicable:

- schema/migration exists;
- API contract exists;
- Rails behavior exists;
- client behavior exists;
- validations/errors exist;
- tests ship in the same commit(s);
- offline implications are handled;
- archive/history implications are handled;
- relevant mockup intent is met;
- CI passes;
- documentation is updated when behavior would otherwise be unclear.

---

## 50. Codex Working Rules

For an implementation request:

1. Read this spec and inspect the existing code and conventions.
2. Choose the smallest coherent change and plan atomic commits.
3. Implement and test the change, including the user workflow it affects.
4. Commit using the user's Git identity and open a focused pull request.
5. Include verification results and any untested behavior in the PR. For UI
   changes, attach readable screenshots to the GitHub PR. Attach a recording
   when it helps show transitions such as offline use, relaunch and sync.
   Keep review media out of Git.
6. Check CI and resolve failures caused by the change. Give the owner the
   evidence and PR link for review and merge.

Do not:

- rewrite unrelated code;
- create a giant "initial app" commit;
- add speculative architecture;
- add AI attribution to Git history;
- separate tests from the feature/fix they validate;
- silently make product decisions that contradict this spec;
- implement out-of-scope features merely because they are convenient;
- duplicate Rails business logic in both clients.

When a requirement is genuinely ambiguous and materially affects behavior, stop and ask rather than inventing a new product rule.

---

# End of Specification
