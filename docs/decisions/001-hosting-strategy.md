# 001. Keep Cadence portable across hosts

Keep SwiftUI and HealthKit on the iPhone, the editable React web app, and
Rails with PostgreSQL. The [hosting requirements](../DEPLOYMENT.md) apply
to any host. We deploy Cadence on the existing Mac and use Tailscale
for private access. This keeps hosting costs down while preserving the
full web editor. The server is available when the Mac is awake.

## What matters for this installation

- Train from cached templates even if the Mac stays closed for weeks.
  There is no scheduled check-in to unlock another workout.
- Keep the full web editor for templates, exercises, and historical
  corrections. Use a Mac keyboard for heavier entry or open the same web
  app on iPad while the server is reachable.
- Target **C$0/month in hosting** using existing hardware. Keep the API and
  database off the public internet. An internet-facing login would still
  expose the API.
- Preserve history and progression through a host change. Keep an
  independent, verified backup and protect any phone-only records.

## What works without the Mac

After initial setup and a template download, the phone saves an active
workout and keeps finished or canceled sessions separately until Rails
acknowledges them. A new workout can start using the last downloaded plan.
History shows unsynced completions. The phone holds the only copy of
unsent changes, so a longer gap increases what could be lost with the phone.

On iPhone, you can also create and edit exercises, create, edit and
reorder workouts, and rename downloaded routines offline. Web access,
full history, Health uploads and fresh progression targets wait for Rails.
An internet connection on the phone alone cannot reach a sleeping server. When the Mac is awake,
refresh Workouts to send pending changes and fetch current plans. Changes
to a template leave a workout already in progress intact.

## What the simulator verified

The [iOS workout queue review](https://github.com/jonton11/cadence/pull/57)
includes screenshots from a simulator connected to a local Rails API and
PostgreSQL 17. With the API unreachable, two completed workouts, a cancellation
and a fourth active workout survived a full app restart. After reconnection
and repeated refreshes, the database contained each session once. The active
bench press plan stayed at 65 lb. A new session used the updated 70 lb target.

## Operating the Mac deployment

Use the [production Compose configuration](../../compose.production.yml)
with the web proxy bound to loopback. Tailscale Serve provides private HTTPS
to the browser and iPhone. Keep the app, API and database off the public
internet. The [VM runbook](../../deployment/README.md) includes Linux and
Oracle steps that do not apply to macOS.

For an existing installation, preserve its HTTPS origin, Compose project,
PostgreSQL volume and backup location across releases. A new Compose project
can create an empty volume. The iPhone associates its session and pending
uploads with the original server. Follow the [release and recovery
steps](../DEPLOYMENT.md#release-safely) before changing either one.

## Deployment checks

Use a separate database, separate credentials and a disposable client for
these checks. Leave Health sync off on the test client. Keep sample data
out of the personal journal.

1. Edit a template in the Mac browser and load it on the test iPhone.
2. Make the server unreachable. Finish two workouts, restart the app,
   and begin a third. Check the first two in History, including actuals.
3. Restore connectivity and refresh. Verify both completed sessions
   appeared once, the third is intact, and the next plan reflects Rails
   progression. Repeat the [progression and restore checks](../DEPLOYMENT.md#check-a-new-host).
4. Review on Mac and iPad. Edit another template with the keyboard and
   verify the phone receives the change. Test an independent backup and
   restore before moving any personal records.

## When to revisit hosting

If fresh targets or a second copy of every workout are needed between
sessions while the Mac is closed, evaluate an always-available private host
for the same application. Before moving to a provider such as
[Northflank](https://northflank.com/pricing), verify private device access,
current limits and backup recovery with fictional data. Oracle VM capacity
has been unreliable.

If new targets must work without any network, the next change is local
progression validated against Rails. A browser-only client would lose the
existing HealthKit reader. A read-only viewer would lose keyboard editing.
