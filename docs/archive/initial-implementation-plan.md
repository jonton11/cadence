# Initial implementation plan

This is the original sequence of work for Cadence. See the [product specification](../SPEC.md) for current behavior and requirements.

## Phase 0 — Repository and infrastructure foundation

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

## Phase 1 — Exercise library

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

## Phase 2 — Workout templates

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

## Phase 3 — Workout execution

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

## Phase 4 — Sync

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

## Phase 5 — Progression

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

## Phase 6 — Routines and activities

Deliver:

- rehab routines;
- checklist-style completion;
- manual Basketball / Rest / Recovery / Other;
- history.

Acceptance:

- user can create daily rehab routine;
- routine does not force progression;
- Basketball can be logged without set tracking.

## Phase 7 — Suggested workout

Deliver simple heuristic based on recency/focus tags.

Acceptance:

- suggestion is not a forced schedule;
- recent Basketball can influence lower-body recency;
- user can start any workout regardless of suggestion.

## Phase 8 — HealthKit / Health overview

Deliver:

- explicit HealthKit permissions;
- normalized sync to Rails;
- basic health dashboard.

Acceptance:

- health permissions may be denied without affecting workouts;
- selected metrics can be viewed on web after iPhone sync.

## Phase 9 — Production deployment

Deliver a reproducible reference deployment, a [portable hosting guide](../DEPLOYMENT.md)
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

## Post-MVE follow-up — Agent review evals

After the MVE is complete and deployed, revisit agent review evals.

Decide whether the lightweight review canaries should remain as documentation or
graduate into a more structured eval system with reusable fixture patches,
organic prompts, pass/fail criteria, and result records.
