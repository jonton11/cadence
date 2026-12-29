# Hosting Cadence

Cadence runs as a Rails API, a PostgreSQL database and a static React build.
The iPhone and browser use the same API. Choose where these run and how
devices reach them without changing the application code.

The [VM runbook](../deployment/README.md) gives a worked example using Docker
Compose, Caddy, Tailscale and Oracle Cloud. The [hosting decision](decisions/001-hosting-strategy.md)
explains the private Mac deployment and how to verify it.

An intermittently available host can run the same stack. While it is asleep,
the iPhone can keep training from cached plans. The browser, Health uploads
and updated progression targets need the server. When the host returns,
refresh Workouts to send pending sessions and fetch the latest plans.
Check the last successful off-host backup after any long period asleep.

## Repository address

The upstream repository is [jonton11/cadence](https://github.com/jonton11/cadence).
For an existing upstream checkout, keep the checkout and update `origin`
using the same protocol you used to clone it. Forks should keep their own
remote.

| Protocol | Run one command |
| --- | --- |
| SSH | `git remote set-url origin git@github.com:jonton11/cadence.git` |
| HTTPS | `git remote set-url origin https://github.com/jonton11/cadence.git` |

Run `git fetch origin main` to check access. Keep the existing Compose project
name and volume names so Docker continues to use the same database.

## Release contents

The Mac updater stages a full `git archive` of the chosen commit.
[`.gitattributes`](../.gitattributes) excludes `docs/` from Git archives,
including release copies kept for rollback. Use a Git checkout for the
spec, runbooks and screenshots. Existing releases stay intact.

The root [`.dockerignore`](../.dockerignore) also excludes `docs/` when
building the web image from a checkout. The API builds from `api/`
and the iPhone updater archives only `ios/`.

## Build and configure

| Component | What the host supplies |
| --- | --- |
| API | Build [the Rails image](../api/Dockerfile) with `api/` as its build context, or use the [pinned Ruby version](../api/.ruby-version) and bundled gems. Run `./bin/rails server` from the API directory. [Puma](../api/config/puma.rb) listens on `PORT`, default `3000`. |
| Database | Persistent PostgreSQL. The [reference stack](../compose.production.yml) and CI use PostgreSQL 17. Configure Rails with `DATABASE_URL` or the individual [database settings](../api/config/database.yml) below. |
| Web | In `web/`, use the [pinned Node version](../web/.nvmrc), run `npm ci` and `npm run build`, then serve `web/dist/`. The [reference web image](../deployment/caddy/Dockerfile) builds from the repository root. |

Set `RAILS_ENV=production` and supply a unique, stable `SECRET_KEY_BASE` at
runtime. Keep secrets outside Git, image layers, browser builds and public CI.
For individual database settings use `POSTGRES_HOST`, `POSTGRES_PORT`,
`POSTGRES_DB`, `POSTGRES_USER` and `POSTGRES_PASSWORD`. Use the connection
security settings required by the database host.

The [Compose environment example](../deployment/production.env.example) uses
individual settings and a database service named `postgres`. The Compose file
does not forward `DATABASE_URL` to Rails. A host running the API image directly
can inject that URL into the API process.

## Route traffic

Give clients one stable, private HTTPS origin. Terminate TLS at a trusted
proxy and restrict direct access to the application processes. Rails
[assumes HTTPS](../api/config/environments/production.rb) and uses secure
browser cookies. A public HTTPS URL with a login is still publicly reachable.
Check whether the host automatically publishes ports declared in Docker
images before starting a service.

| Path | Destination |
| --- | --- |
| `/api/*` | Rails, preserving the path, original host, scheme, cookies and `Authorization` during upgrade |
| `/health` | Rails database check. Expect HTTP 200 with `{"status":"ok"}` when healthy and 503 when the database is unavailable. |
| Other paths | Static web files, falling back to `index.html` for browser navigation |

The [Caddy example](../deployment/caddy/Caddyfile) proxies to `api:3000` on
the Compose network. On another platform, supply equivalent routing using the
actual internal service address. The browser uses relative API paths.
`VITE_API_PROXY_TARGET` only configures the development server.

### Browser on the same Mac

The Compose web port is bound to loopback. Open `http://localhost:8080`
on the host, using the configured port if it differs. Keep using the
private HTTPS address for the iPhone and other devices.

Rails assumes HTTPS behind the private proxy. For local HTTP browser
requests, Caddy checks for `localhost` or `127.0.0.1` and an Origin that
matches that exact host and port. Only then does it translate the scheme
to HTTPS for Rails. Keep other origins intact for the Rails check.
Keep the port bound to loopback and leave secure cookies enabled.

After a release, sign in through the browser, reload, then open Exercises
and Workouts. A successful health check alone cannot verify that the
browser can submit JSON and retain a session.

## Release safely

1. Select the exact commit from `main` that passed CI. An operator initiates
   the release. Build the artifacts before interrupting service.
2. For an existing installation, pause writes and take a verified backup
   before migrations. The [image entrypoint](../api/bin/docker-entrypoint)
   runs `db:prepare` and the routine backfill when starting the default Rails server. A platform that
   starts the new image early could migrate before the backup.
3. With the production environment set, run `bin/rails db:prepare` for a new
   database or `./bin/prepare-release` from the API directory for an existing one.
   The Mac updater and VM deploy script run the release command automatically.
   It migrates the schema, checks for pending migrations, then runs
   `bin/rails fitness:backfill_routine_workouts` in a separate process.
   The task creates only missing links and workout snapshots, one transaction
   per routine session. It never creates results from old checkmarks.
   If interrupted, rerun the release command before resuming writes.
   Once linked sessions exist, keep the schema in place and fix forward.
   Rolling back would require every workout to have a template again.
   Start the services,
   check `/health` through the proxy and verify that an unauthenticated
   `GET /api/v1/workout_sessions` returns 401.
4. For a new installation, [provision the owner](../README.md#single-user-authentication)
   once. Leave the personal journal empty. Use a separate database and simulator
   for sample data. For an upgrade, keep the existing owner and token digests.
5. Roll out Rails before the iOS update. Sign in on both clients with the same
   email and password. The phone also needs the server's HTTPS address.
   Check that the existing phone can reopen offline. On a disposable client,
   check that signing out ends its own session and leaves the browser signed in.

## Upgrading existing phones

Keep the same database, owner ID, HTTPS address and `SECRET_KEY_BASE`.
Keep cross-origin API access disabled. The proxy must preserve the external
host and scheme so Rails can compare browser origins. Send JSON for writes.

Deploy Rails and the web build together, then update iOS in place. The
previous phone build can still use an existing login, but cannot issue a
new bearer token. Install the update before signing out on that build.

The updated phone can reopen offline. Its first successful account refresh
with a legacy login exchanges the credential at `POST /api/v1/session`.
Rails consumes that digest and issues an encrypted session cookie in one
transaction. Old logins remain valid only until exchanged or revoked.
The old `DELETE /api/v1/device_session` is retained for an earlier sign-out.
Check for remaining legacy logins with `bin/rails runner 'puts ApiToken.count'`
before retiring compatibility. Never print credentials.

If the response is lost after exchange, sign back in on the original server.
Verify pending workouts against web History before considering any downgrade.
There is no workout or schema migration. To roll back, restore the previous
Rails and web builds together. The updated iPhone can still use their existing
cookie endpoint. Keep iOS installed and keep the current database. Do not
restore an older database merely to recover a login.

## Keep a recoverable copy

Schedule full PostgreSQL dumps and retain pre-migration backups separately.
Keep an encrypted, access-controlled copy that you can retrieve even if you
lose the hosting account. Rehearse restores periodically, including on the Mac.

The [backup scripts](../deployment/backup/) use `pg_dump` and verify archives
by restoring into a disposable database. If the managed database role cannot
create and drop databases, verify on a separate PostgreSQL instance. The
[restore script](../deployment/backup/restore.sh) **drops and recreates the
target database**. Use an isolated target for rehearsals.

The [VM backup job](../deployment/scripts/backup-job.sh) also invokes an
[Oracle-specific upload](../deployment/scripts/replicate-backups.sh). Other
hosts need their own schedule and a way to store the independent copy.

## Check a new host

Use fictional records in an isolated client and database. Leave the everyday
phone installation untouched. Check private access after a restart and sign
in through the browser. Then try this [progression example](../api/test/services/workout_session_sets/update_test.rb).

1. Create a new template with three working sets of 5–8 reps, starting load
   65, increment 5 and manual next load 90. Refresh the test client's templates.
2. Go offline, log 8 reps at 65 for every set and finish. Start a second
   session from the cached template and cancel it. Relaunch offline and
   check History for the pending completion. Reconnect, refresh Workouts
   and verify exactly one completed session and one canceled session by ID.
   Refresh again and check that the counts stay the same.
3. Fetch the template again. Expect `calculated_next_load_value` of 70
   and `planned_working_load_value` of 90 on the exercise option.
4. Correct one set to 7 reps in web history. Fetch the template again and
   check that the calculated load returns to 65 and the manual and planned
   loads remain 90.

## Move an existing installation

Before moving real data, check the phone for pending workout creation, set
updates, completion or cancellation, sync conflicts and a pending routine
start. Reconcile them with the original server before the final backup.
If that is impossible, preserve the phone state and resolve it against a
restored copy before switching. A database dump cannot include unsent changes.

Freeze writes, restore a final verified dump to a separate destination and
compare IDs, counts and contents across all records. Include archived
templates, slots, options, prescriptions, session snapshots, set results,
routines, activities, health samples and manual and calculated targets.
Compare the next plan from both installations. The web history page shows
only a subset of the database.

Keep **one writable installation**. After switching, verify synchronization
and refresh the phone's templates. Before changing servers, finish and sync
active workouts, resolve pending changes and sign out. Sign in to the restored
owner account on the new host.
Signing out [resets Health sync](../ios/FitnessApp/Features/Health/HealthSyncViewModel.swift).
Re-enable it if previously enabled and verify the readings after replay.

If verification fails before new writes, switch back to the preserved source.
After new writes, freeze the destination and transfer its verified data back
before reopening the original server. See the [Mac recovery example](../deployment/README.md#manual-mac-failover).

## Signing the iPhone widgets

Keep the existing app identifier. For widget builds set
`CADENCE_APP_BUNDLE_IDENTIFIER` to that value. A global
`PRODUCT_BUNDLE_IDENTIFIER` override would give the app and widget the same
identifier. The widget uses the app identifier with a `.widgets` suffix.
Apply the same build number and marketing version to both targets.

Verify both signatures and embedded provisioning profiles before installing.
Check the team, exact identifiers, device eligibility and expiry. Each target's
first Keychain access group must remain its own application identifier. Both
must also have the same dedicated `.widget-data` group with the App ID prefix.
Keep HealthKit and the session cookie private to the app.

For an in-place upgrade, use an updater that checks the embedded extension.
Record both expiries after installation and use the earlier one for renewal.
A signing-only renewal should use the installed revision and replace it only
when the earliest expiry advances without shortening any target's validity.
Do not uninstall the app to troubleshoot signing.
