# Cadence

Cadence is a personal training instrument and journal for one person. The iPhone app is for the workout in front of you: the suggested session, the current exercise, and the set you are logging. The web app is for the program around that workout: templates, routines, exercises, history, and the health readings synced from the phone.

Both clients use the same Rails API. Rails calculates progression and the next session's targets. Once templates are cached, the iPhone can finish several workouts offline and sync them later. Until the next sync and template refresh, the phone uses the last downloaded targets.

## iPhone

| Home | Active workout |
|:---:|:---:|
| <img src="docs/screenshots/ios-after-home-light.png" width="220" alt="Home with Upper A suggested, a start button, and recent basketball and recovery activities"> | <img src="docs/screenshots/ios-after-active-light.png" width="220" alt="Bench press ready for set 3, showing 80 kg × 8–10 reps, with Log Set at the bottom"> |

Home leads with the next workout, or the one already underway. During a session the current exercise stays on screen with the prescribed load and reps for the set you are on. Log Set records what you performed, then the phone times the rest. Logging an activity and opening history stay one tap away.

## Web

| Templates | History | Health |
|:---:|:---:|:---:|
| <img src="docs/screenshots/web-after-workouts-light.png" width="280" alt="Upper A template with bench press and lat pulldown slots, loads, and set prescriptions"> | <img src="docs/screenshots/web-after-history-light.png" width="280" alt="A completed Upper A session with bench press and lat pulldown sets"> | <img src="docs/screenshots/web-after-health-light.png" width="280" alt="Health readings for weight, body fat, steps, energy, sleep, and resting heart rate"> |

The web app is where the program is edited and reviewed. A workout template is the plan for one session: ordered slots, substitutes, prescriptions, and progression increments. A routine is a separate ordered list of exercises with its own targets. History shows the sets that were logged. Health shows the readings already synced from Apple Health.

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

The web app serves `http://localhost:5173`, proxies `/api` requests to Rails, and opens on workout templates.

## Exercise Library

Exercises can be created, searched, edited, archived, and restored. Archived exercises are hidden from the default active list, but remain available through archive filters for historical workout records.

The same Rails API backs the React web client and the SwiftUI Exercises tab.

## Workout Templates

Workout templates can be created, edited, archived, and restored. Templates contain ordered slots with a default exercise, rest time, set prescription, starting/next load, and progression increment. The web client supports substitute configuration and slot reordering; the iOS Workouts tab supports basic online template and slot management.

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
asdf exec bundle exec rails db:prepare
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
