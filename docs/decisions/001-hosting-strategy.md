# 001. Keep Cadence portable across hosts

Cadence uses a SwiftUI iPhone app for training and HealthKit, a React
editor for the browser, and a shared Rails API backed by PostgreSQL.
Keep host-specific configuration in the deployment layer so a change
of provider leaves the application and journal intact.

## Choosing a host

A computer you already own can keep hosting costs down if you can tolerate
gaps between syncs. A private server that runs continuously is useful if
you need browser access, an off-device copy of each workout or updated
progression targets between sessions.

Both options need private HTTPS and verified backups. Local dumps can
recover earlier records after an accidental change. To recover after losing
the host, keep a copy elsewhere. See the [hosting guide](../DEPLOYMENT.md)
and the [macOS example](../../deployment/README.md).

## What works offline

After setup and a template download, the iPhone can finish or cancel a
workout, restart the app and start another session from the last saved
plan. History shows pending completions. The [offline library](../../README.md#offline-library)
supports creating, editing, archiving and restoring exercises, workouts and
routines. You can also reorder workouts and start newly saved plans.

The phone holds the only copy of unsent changes. Server backups cover
synced data. Browser access, full history, Health uploads and fresh
progression targets require a connection to Rails. When the server is
reachable again, refresh Workouts to send changes and fetch updated plans.
A new plan leaves any workout already in progress intact.

## Verifying a deployment

Use a disposable client and database with fictional records. Leave Health
Sync off on the test client.

1. Edit a template in the browser and load it on the test iPhone.
2. Disconnect the phone. Finish two workouts, restart the app and begin
   a third. Check that History shows both completions and the logged sets.
3. Reconnect and refresh twice. Verify that each completed session appears
   once, the active workout is intact and the next plan reflects progression.
4. Run the [new host checks](../DEPLOYMENT.md#check-a-new-host) and test
   restoring a backup into an isolated database before moving any real records.

When [moving an existing installation](../DEPLOYMENT.md#move-an-existing-installation),
preserve the original HTTPS address where possible. Keep the database,
session secrets and backup location available throughout the move.
