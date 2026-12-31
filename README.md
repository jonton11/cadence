# Cadence

Cadence is a single-user training journal. Build workouts on the web or iPhone and plan routines on the web. Log sets on your iPhone even when the server is asleep.

Both clients use the same Rails API. Rails calculates progression and the next session's targets. Once templates are cached, the iPhone can finish several workouts offline and sync them later. Until the next sync and template refresh, the phone uses the last downloaded targets.

## iPhone

| Today | Active workout |
|:---:|:---:|
| <img src="https://github.com/user-attachments/assets/308ff55e-e38e-40c8-a07e-4759f0d497e6" width="220" alt="Today with Health, Nutrition, a pinned morning routine and the next Upper Body workout"> | <img src="docs/screenshots/ios-reps-working.png" width="220" alt="Incline dumbbell press with previous results, two sets logged and a rest timer running"> |

Use **Edit Today** to reorder or hide Health, Nutrition, your pinned routine and the next workout. A workout in progress always offers **Resume**. You can also open a workout or pinned routine from a Home Screen widget.

During a workout, compare each set with **Last time** and tap the reps you did. Cadence saves the set on the phone and starts the rest timer. If equipment is busy, tap **Swap** before logging the first set. See the [iPhone guide](ios/README.md) for corrections and offline sync.

## Web

<img src="docs/screenshots/cadence-web.png" width="820" alt="Cadence web dashboard with the last synced workout, daily Health readings and nutrition totals">

**Today** shows the last synced workout and daily Health and nutrition totals. Build templates with sets, substitutes and progression increments, or create a routine with checklists, reps, timed sets and optional loads. Use **History** to review logged sets and **Health** to explore trends.

These screens use fictional training and health data.

## Apps

- `api/`: Rails API backed by PostgreSQL
- `web/`: React, TypeScript, and Vite web client
- `ios/`: SwiftUI iPhone client

## Self-hosting

Start with the [hosting requirements](docs/DEPLOYMENT.md) to run Cadence on
your own infrastructure. The [VM runbook](deployment/README.md) shows one
private deployment. The [hosting decision](docs/decisions/001-hosting-strategy.md)
explains why we run Rails, PostgreSQL and the web editor on a Mac with
private HTTPS access. The iPhone can log workouts for weeks between syncs.
While the Mac is awake, a browser on Mac or iPad can review history and
edit templates.

## Local Development

Run the containerized development stack:

```sh
docker compose up --build
```

The Rails API serves `http://localhost:3000/api/v1/health`.
Exercise management endpoints are available under `http://localhost:3000/api/v1/exercises`.
Workout template endpoints are available under `http://localhost:3000/api/v1/workout_templates`.

The web app serves `http://localhost:5173`, proxies `/api` requests to Rails, and opens on **Today** after sign-in.

## Exercise Library

Exercises can be created, searched, edited, archived, and restored. Archived exercises are hidden from the default active list, but remain available through archive filters for historical workout records.

The same Rails API backs the React web client and the SwiftUI Exercises tab.

## Workout Templates

Workout templates can be created, edited, archived, and restored. Templates contain ordered slots with a default exercise, rest time, set prescription, starting/next load, and progression increment. Use the web editor to configure substitutes and reorder slots. On iPhone, create, edit and reorder workouts offline. You can start a newly saved workout before it syncs.

## API

### Single-user authentication

Provision the owner account explicitly; the app has no public sign-up route:

```sh
cd api
FITNESS_USER_EMAIL=owner@example.com FITNESS_USER_PASSWORD='replace-me' asdf exec bundle exec rails fitness:provision_user
```

Use that email address and password on both clients. Start with an empty
journal. On iPhone, enter the server's HTTPS address on the first sign-in.
The web navigation and iPhone Settings each have a **Sign out** action.

Both clients sign in at `POST /api/v1/session` with `session.email_address`
and `session.password`. Each login creates its own Rails session. Rails returns
the owner in JSON and an encrypted HTTP-only `fitness_session` cookie. The
browser manages its own cookie. The iPhone keeps its cookie and original server
together in Keychain. Neither client needs a second credential from the owner.

`GET /api/v1/session` identifies the owner. `DELETE /api/v1/session` signs out
only that client. Use JSON for writes and serve the browser and API from one
origin. See [upgrading existing phones](docs/DEPLOYMENT.md#upgrading-existing-phones)
before changing the server or signing out of an older build.

With Docker:

```sh
docker compose run --rm -e RAILS_ENV=test -e DATABASE_URL=postgres://fitness:fitness@postgres:5432/fitness_test api bash -lc "./bin/rails db:prepare && ./bin/rails test"
docker compose run --rm --no-deps api ./bin/rubocop
docker compose run --rm --no-deps api ./bin/brakeman --no-pager
```

Without Docker:

```sh
cd api
asdf exec bundle install
asdf exec bundle exec rails db:prepare fitness:backfill_routine_workouts
asdf exec bundle exec rails test
env RUBOCOP_CACHE_ROOT=tmp/rubocop_cache asdf exec bundle exec rubocop
asdf exec bundle exec brakeman --no-pager
```

## Web

Use Node 24.

With Docker:

```sh
docker compose run --rm --no-deps web npm run lint
docker compose run --rm --no-deps web npm run format
docker compose run --rm --no-deps web npm run test
docker compose run --rm --no-deps web npm run build
```

Without Docker:

```sh
cd web
npm ci
npm run lint
npm run format
npm run test
npm run build
```

## iOS

```sh
cd ios
env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project FitnessApp.xcodeproj -scheme FitnessApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build-for-testing
```
