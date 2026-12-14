# State machines

This file is the map of the status and sync machines in Fitness. It records the states, the invariants, the transitions the code allows, and the transitions that were reachable and are now rejected. Rails is the source of truth for stored history. The iPhone outbox is the source of truth for a workout that has not been acknowledged yet.

A transition listed as rejected returns 422 and writes nothing. A stale `lock_version` on a real change still returns 409.

## Workout session

States: `active`, `completed`, `canceled`. New rows start `active`. `completed_at` and `canceled_at` are both null.

Invariants:

- `completed` has `completed_at` set and `canceled_at` null.
- `canceled` has `canceled_at` set and `completed_at` null.
- `active` has both timestamps null.
- Finish keeps every performed set and marks each still-pending set `not_performed`.
- Finish is the only path that runs progression for that session. Cancel does not.
- A second finish with the same `completed_at`, to the millisecond, is a replay. It returns the stored session and does not bump `lock_version`, rewrite sets, or run progression again.
- Creating a session with a client id that already exists returns the stored session and does not apply a different snapshot.

| From | Event | To | Effect |
| --- | --- | --- | --- |
| — | `WorkoutSessions::Start` or a new snapshot | `active` | Copy the template into exercises and sets. |
| — | Snapshot whose id already exists | unchanged | Return the stored row. |
| `active` | Complete | `completed` | Set `completed_at`, clear `canceled_at`, mark pending sets `not_performed`, set each exercise to `completed` or `skipped`, recalculate progression. |
| `active` | Cancel | `canceled` | Set `canceled_at`, clear `completed_at`. Sets stay as logged. |
| `completed` | Complete with the same `completed_at` | `completed` | No write. |
| `completed` | Complete with a different `completed_at` | `completed` | Rejected. "Completed workout history cannot be changed". |
| `completed` | Cancel | `completed` | Rejected. "Status must be active". |
| `canceled` | Complete | `canceled` | Rejected. "Status must be active". |
| `canceled` | Cancel | `canceled` | Rejected. "Status must be active". |

The database checks that `status` is one of the three names. It does not yet check that the timestamps agree. `WorkoutSessions::Complete` and `WorkoutSessions::Cancel` are the request paths, and they do. A check constraint would also need a read of existing rows before it could be added, so it is not part of this change.

`Complete` reloads set rows on the exercise objects it was given before it decides which sets are still pending. A set log that committed after those exercises were loaded is kept. Pending sets are still marked `not_performed`. The exercise's option object is left in place so progression updates the same option the caller is holding.

Optimistic locking still covers two overlapping writes. Cancel and complete both update the session row. The write that loses the `lock_version` race rolls back with 409. The iPhone treats 409 on a finish or cancel by reloading the session and accepting it only when status and both timestamps match the pending payload.

## Workout session exercise

States: `pending`, `completed`, `skipped`. New rows start `pending`.

Invariants:

- On finish, `completed` means at least one set was performed (`completed` or `attempted_but_target_not_met`). Otherwise the exercise is `skipped`.
- The same rule runs again when a set on an already completed session is corrected.
- Cancel does not change exercise status.
- Substitution is allowed only while the session is `active`, the option belongs to the same slot, the exercise is not archived, and every set is still `pending`.

| From | Event | To |
| --- | --- | --- |
| `pending` | Finish, and a set was performed | `completed` |
| `pending` | Finish, and no set was performed | `skipped` |
| `pending` | Cancel | `pending` |
| `completed` or `skipped` | Set correction on a completed session | `completed` if any set is performed, otherwise `skipped` |
| `pending` | Substitute, while the guards above hold | `pending`, with the new exercise and planned loads |

## Workout session set

States: `pending`, `completed`, `attempted_but_target_not_met`, `not_performed`. New rows start `pending`.

Invariants, also enforced by `workout_session_sets_actuals_match_completion_state`:

- `completed` and `attempted_but_target_not_met` have `actual_reps` and `completed_at`.
- `pending` and `not_performed` have null reps, null load, and null `completed_at`.
- `actual_load_value` may be null on a performed set. Progression then falls back to the planned load.
- Warm-up sets never advance progression. A working set counts as cleared only at `actual_reps >= target_rep_max` and load at least the planned working load.
- The iPhone marks a set `completed` when `actual_reps >= target_rep_min`, and `attempted_but_target_not_met` otherwise. That is a logging rule. It is not the progression rule.

| From | Event | To |
| --- | --- | --- |
| `pending` | Log reps while the session is `active` | `completed` or `attempted_but_target_not_met` |
| `pending` | Skip the exercise, or finish the session | `not_performed` |
| any | Web history correction on a `completed` session | `completed`, `attempted_but_target_not_met`, or `not_performed`, then exercise status and progression are recomputed |
| any | Set update while the session is `canceled` | The set row changes. Exercise status and progression do not. |

The set API still accepts `completion_state: pending` after the session is completed. Neither client sends that. The web editor offers only the three states above. Rejecting `pending` on a completed session would be a new restriction on the correction API, so it is unchanged.

## Routine session

States: `active`, `completed`. The database requires `completed_at` to be null while `active` and present while `completed`.

Invariants:

- Finish requires every item to have `completed_at` set.
- A finished session's `completed_at` does not move.
- Item rows cannot change after the session is finished.
- `RoutineSessions::Start` and `RoutineSessionItems::Update` take a row lock on the session, so a finish and an item toggle cannot interleave.

| From | Event | To | Effect |
| --- | --- | --- | --- |
| — | Start | `active` | Copy routine items. Replaying the same client id returns the stored session. |
| `active` | Complete, every item done | `completed` | Set `completed_at`. |
| `active` | Complete, an item is open | `active` | Rejected. "Complete every routine item before finishing". |
| `completed` | Complete again | `completed` | Rejected. "Completed routine history cannot be changed". The stored `completed_at` stays. |
| `completed` | Item update | `completed` | Rejected. "Completed routine history cannot be changed". |

The iPhone does not keep a routine-finish outbox. Each tap sends a new `completed_at`. If the first request landed and the response was lost, the retry is a different timestamp and the server rejects it. The phone then reloads the active list. When that session is gone, the finish is treated as done. When the session is still active, the rejection was for an open item and the session stays on screen.

## Routine session item

States are `completed_at` null or set. There is no status column.

| From | Event | To |
| --- | --- | --- |
| open | Toggle complete, session `active` | `completed_at` set |
| done | Toggle open, session `active` | `completed_at` null |
| either | Any update, session `completed` | Rejected |

## iPhone workout outbox

One persisted record per workout id. The phone may hold one in-progress workout and any number of finished or canceled workouts waiting to sync. `syncingSessionIDs` keeps a second sync of the same id from running.

Local session status follows the workout-session table above. Finish and cancel both require the local status to be `active`, and each replaces `pendingSessionUpdate`, so the phone cannot queue finish and cancel for the same workout.

Sync order for one workout:

1. Create the snapshot, if it is still pending.
2. Send set updates, one at a time.
3. Send the finish or cancel only after the set queue and the set sync issues are both empty.

| Local condition | Request | Acknowledgement |
| --- | --- | --- |
| Pending create | `POST` snapshot | Cleared when the returned id matches. A 404 or other non-retryable status needs attention. |
| Pending set | `PATCH` set | Cleared when the returned set matches the payload. On 409, reload. If the server set already matches, acknowledge it. If it is still blank, retry once with the server's `lock_version`. Otherwise it needs attention. |
| Pending finish | `PATCH` `completed` with the original `completed_at` and the `lock_version` from before finish | Cleared when the returned session matches status, `completed_at`, and `canceled_at`. A same-timestamp replay is that match, including when the first response was lost. |
| Pending cancel | `PATCH` `canceled` | Cleared when the reloaded session matches. A 422 is the lost reply of a cancel that already landed, and it takes the same reload-and-match path. |
| Finish or cancel whose reload does not match | — | The local record stays and needs attention. Later workouts still sync. |

History shows a pending local completion instead of the server row with the same id. Cancellations are counted separately and are not mixed into the completed list.

## iPhone routine start

One stored start payload. A retry sends the same session id and item ids. A definitive 4xx other than 408, 425, and 429 drops the payload. Any other failure keeps it so the next attempt can replay.

## Archive flags

Exercises, workout templates, and routines are `active` when `archived_at` is null and `archived` when it is set. Restore writes null. Starting a workout or routine refuses an archived parent. Substitution refuses an archived exercise. Archived rows stay in history. Session snapshots keep the name and load type they copied, so a later rename does not rewrite them.

## Confirmed bugs

Two bugs were reachable and are fixed. Both leave every previously accepted successful request working.

### Workout completion rewrote a terminal session

`WorkoutSessions::Complete` used to apply completion whenever the `lock_version` matched. Two requests could do that:

- `PATCH` a canceled session to `completed`. The server cleared `canceled_at`, marked leftover pending sets `not_performed`, and ran progression for a workout the user had canceled.
- `PATCH` a completed session with a new `completed_at` and the current `lock_version`. The server moved the finish time and ran progression again.

A lost finish response from the phone did not use those paths. The phone retries the original timestamp with the pre-finish `lock_version`. That used to miss the row lock and return 409, and the phone then accepted the reload when the timestamps matched. The replay is now a 200 with no write, and the phone's match still succeeds.

Regression coverage:

- `WorkoutSessions::CompleteTest` replay, different-timestamp, canceled-session, and set-logged-after-load cases.
- `WorkoutSessionsApiTest` replay with a fractional-second timestamp and a stale `lock_version`, different-timestamp rejection, and canceled-session rejection including an unchanged progression value.
- The existing finish, cancel, stale-lock, and progression tests, which still pass. The next session started from the same in-memory template still receives the calculated load.

### A lost routine finish left the session on screen

The server already refused a second routine completion. The phone sends a new timestamp on each tap, so the retry was rejected and the session stayed in the active list until the next full reload. On 422 the phone now reloads the active list. It clears the session only when the server no longer lists it. An incomplete checklist still returns 422 while the session is active, and the session stays.

Regression coverage:

- `testRoutinesCompleteTreatsLostResponseAsFinishedWhenServerSessionIsGone`
- `testRoutinesCompleteKeepsSessionWhenServerRejectsAndItStaysActive`
- `testRoutinesCompleteCheckedSessionAndRemoveItFromActiveList` still requires a successful response to remove the session.
- `RoutineSessionsApiTest` still rejects a second completion that would move `completed_at`.

## Left unchanged on purpose

These are reachable and are not bugs in the clients' behavior.

- Web correction of a completed workout's sets, including recomputing exercise status and progression.
- Logging a set, skipping an exercise, finishing, and canceling, including the offline queue order.
- Replaying a workout or routine create with the same client id.
- A 409 when two requests update the same session or set. The loser does not get to keep a partial write.
- `pending` as a set state on a completed session through the API. The clients do not send it.
- A database check that workout status matches its timestamps. The request path now enforces that. Adding the constraint is a migration and needs an audit of stored rows first.
