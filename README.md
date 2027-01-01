# Cadence

Cadence is a single-user training journal. Build workouts and routines on the web or iPhone. After the first sync, you can edit plans and log sets on your iPhone while offline.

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

- [API](api/README.md) — Rails and PostgreSQL
- [Web](web/README.md) — React, TypeScript and Vite
- [iPhone](ios/README.md) — SwiftUI and HealthKit

## Self-hosting

Cadence needs PostgreSQL, a Rails server and a host for the compiled web
app. Serve the web app and API together over private HTTPS. The iPhone
can log workouts between syncs. The browser and fresh progression targets
require a connection to the server.

See the [hosting requirements](docs/DEPLOYMENT.md) to deploy on your own
infrastructure. The [hosting decision](docs/decisions/001-hosting-strategy.md)
explains how availability affects training. See [Docker Compose on macOS](deployment/README.md)
for a working example.

## Local Development

By default, Docker publishes PostgreSQL (5432), Rails (3000) and Vite (5173)
on `127.0.0.1` only. To test from another device, use a private tunnel or
a local Compose override for the service you need. Keep PostgreSQL local.

From the repository root, start the stack with Docker Compose.

```sh
docker compose up --build
```

Once the [API health check](http://localhost:3000/api/v1/health) returns
`{"status":"ok"}`, [provision the owner account](#single-user-authentication)
in a second terminal. Open [Cadence](http://localhost:5173) and sign in.
The development server forwards `/api` requests to Rails.

## Offline library

On iPhone, create and edit exercises, workouts and routines offline. Start a
new routine right away. Edits apply to the next session and leave current
results intact. Archive or restore any of the three from the phone. Changes
sync when the server is reachable. See the [iPhone guide](ios/README.md#archive-and-restore)
for details about history and pinned routines.

## Exercise Library

Exercises can be created, searched, edited, archived, and restored. Archived exercises are hidden from the default active list, but remain available through archive filters for historical workout records.

The same Rails API backs the React web client and the SwiftUI Exercises tab.

## Workout Templates

Workout templates can be created, edited, archived, and restored. Templates contain ordered slots with a default exercise, rest time, set prescription, starting/next load, and progression increment. On iPhone, create, edit and reorder workouts offline. You can also move exercises, manage alternatives and adjust individual sets. You can start a newly saved workout before it syncs.

## API

### Single-user authentication

Cadence has one account per installation and no public sign-up. Replace the
example credentials below. Running the command again updates the existing
account, including its password.

For the running Docker development stack, run this from the repository root.

```sh
docker compose exec -e FITNESS_USER_EMAIL=owner@example.com -e FITNESS_USER_PASSWORD='replace-me' api ./bin/rails fitness:provision_user
```

For a local Ruby installation, [prepare the database](#local-ruby) first.
Then run this command from `api/`.

```sh
FITNESS_USER_EMAIL=owner@example.com FITNESS_USER_PASSWORD='replace-me' asdf exec bundle exec rails fitness:provision_user
```

Use the same email address and password on both clients. On iPhone, enter
the server's HTTPS address on the first sign-in.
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

### API checks with Docker

```sh
docker compose run --rm -e RAILS_ENV=test -e DATABASE_URL=postgres://fitness:fitness@postgres:5432/fitness_test api bash -lc "./bin/rails db:prepare && ./bin/rails test"
docker compose run --rm --no-deps api ./bin/rubocop
docker compose run --rm --no-deps api ./bin/brakeman --no-pager
```

### Local Ruby

With PostgreSQL running and the [project Ruby version](api/.ruby-version) installed,
run these commands from the repository root.

```sh
cd api
asdf exec bundle install
asdf exec bundle exec rails db:prepare
asdf exec bundle exec rails test
env RUBOCOP_CACHE_ROOT=tmp/rubocop_cache asdf exec bundle exec rubocop
asdf exec bundle exec brakeman --no-pager
```

## Web development

Use Node 24.

Run the web checks from the repository root with Docker.

```sh
docker compose run --rm --no-deps web npm run lint
docker compose run --rm --no-deps web npm run format
docker compose run --rm --no-deps web npm run test
docker compose run --rm --no-deps web npm run build
```

For a local Node installation, run the same checks from `web/`.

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
