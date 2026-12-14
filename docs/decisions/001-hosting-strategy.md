# 001. Keep Fitness portable across hosts

Keep SwiftUI and HealthKit on the iPhone, the editable React web app, and
Rails with PostgreSQL. The [hosting requirements](../DEPLOYMENT.md) apply
to any host. Our next trial uses the existing Mac when awake. No production
cutover has been made as part of this decision.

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

With Rails on a sleeping Mac, web access, full history, template editing,
Health uploads, and fresh progression targets wait. An internet connection
on the phone alone cannot reach a sleeping server. When the Mac is awake,
refresh Workouts to send pending changes and fetch current plans. Changes
to a template leave a workout already in progress intact.

## What the simulator verified

The [iOS workout queue review](https://github.com/jonton11/fitness-app/pull/57)
includes screenshots from a simulator connected to a local Rails API and
PostgreSQL 17. With the API unreachable, two completed workouts, a cancellation
and a fourth active workout survived a full app restart. After reconnection
and repeated refreshes, the database contained each session once. The active
bench press plan stayed at 65 lb. A new session used the updated 70 lb target.

## Remaining private Mac trial

The simulator run leaves physical iPhone access, Mac sleep and wake, private
networking, iPad editing and recovery from an independent backup to verify.

Start the owner’s journal empty. Keep all fixtures on a separate test database
with its own credentials and a disposable client.
Leave Health sync off and use fictional records. Keep the production
[Compose example](../../compose.production.yml) bound to loopback. Test
private HTTPS to the web proxy through Tailscale Serve or an equivalent
private network. Check that the web app, API and database have no public
route. The [VM runbook](../../deployment/README.md) has Linux and Oracle
steps that do not apply to macOS.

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
for the same application. A [Northflank trial](https://northflank.com/pricing)
is deferred. First verify private device access, free-tier limits and backup
recovery with fictional data. Oracle VM capacity has been unreliable.

If new targets must work without any network, the next change is local
progression validated against Rails. A browser-only client would lose the
existing HealthKit reader. A read-only viewer would lose keyboard editing.
