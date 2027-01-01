# Self-hosting Cadence on macOS

Docker Desktop runs the [production Compose stack](../compose.production.yml)
on the Mac. Caddy serves the compiled web app and forwards API requests to
Rails. Rails stores shared records in PostgreSQL. You only need Docker
Desktop and the source tree to run these services.

The browser on the Mac can use `http://localhost:8080`. For an iPhone or
another computer, route a stable private HTTPS address to the loopback
port using your own proxy or tunnel. See the [routing requirements](../docs/DEPLOYMENT.md#route-traffic).
Keep network configuration, credentials and scheduling outside the repository.

## Configure a new installation

Start Docker Desktop. From the root of a verified release, use Terminal
with zsh. Choose a private backup directory that Docker Desktop can mount.
The following commands preserve an existing environment file.

```sh
mkdir -p -m 700 "$HOME/.config/cadence" "$HOME/cadence-backups"
if [[ ! -e "$HOME/.config/cadence/production.env" ]]; then
  install -m 600 deployment/production.env.example "$HOME/.config/cadence/production.env"
fi
```

Edit the private copy. Set `FITNESS_BACKUP_DIRECTORY` to the absolute path
of the backup directory. Generate separate random values for
`POSTGRES_PASSWORD` and `SECRET_KEY_BASE`, for example by running
`openssl rand -hex 64` twice. Keep both values stable across releases.

Define this helper in each terminal session. It selects the production
file explicitly. Plain `docker compose up` starts the development stack.

```sh
cadence_compose() {
  docker compose --env-file "$HOME/.config/cadence/production.env" -f compose.production.yml "$@"
}
cadence_compose config --quiet
```

If you already have an installation, use its original project name,
environment file and any additional Compose files for every command.
Check `cadence_compose ps` against the running services before proceeding.
A different project can create an empty database volume.

## First start

Use these steps only for an empty installation. For existing data, follow
[Upgrades](#upgrades). The Rails server prepares the database on startup.

```sh
cadence_compose up -d --build --wait
curl --fail http://127.0.0.1:8080/health
```

Use the configured port if you changed `FITNESS_HTTP_PORT`. Create the
owner once. Repeating this command changes the existing account.

```sh
(
  read -r 'FITNESS_USER_EMAIL?Email: '
  read -rs 'FITNESS_USER_PASSWORD?Password: '
  printf '\n'
  export FITNESS_USER_EMAIL FITNESS_USER_PASSWORD
  cadence_compose run --rm -e FITNESS_USER_EMAIL -e FITNESS_USER_PASSWORD api bin/rails fitness:provision_user
)
```

Sign in on the Mac, reload the browser and check that Workouts opens.
Use the same account and the private HTTPS address on the iPhone.
After a restart, check Docker Desktop, the private route and the health
endpoint. While the Mac sleeps, the phone can train from downloaded plans
and sync after the Mac wakes.

## Upgrades

Build first. Pause writes and verify a fresh backup before starting the
new API, since startup can run migrations. Run each command only after the
previous one succeeds. Keep the same PostgreSQL version for these steps.

```sh
cadence_compose build api web &&
  cadence_compose stop web api &&
  cadence_compose run --rm --no-deps -e BACKUP_KIND=pre-deploy backup &&
  cadence_compose run --rm --no-deps api ./bin/prepare-release &&
  cadence_compose up -d --wait &&
  curl --fail http://127.0.0.1:8080/health
```

These commands assume PostgreSQL is running. If backup or migration fails,
keep writes paused, preserve the dump and follow the [release guidance](../docs/DEPLOYMENT.md#release-safely).
Check sign-in and sync after the upgrade. Never use `down --volumes` on
an installation you want to keep.

## Local backups

Run a verified daily dump from the repository root.

```sh
cadence_compose run --rm -e BACKUP_KIND=daily backup
```

Compose supplies the command. To automate it, configure a scheduler such
as launchd to run the full Compose command with absolute paths and the
correct project settings. A scheduled process needs access to Docker
Desktop and does not inherit the shell helper. Check for a recent successful
dump after sleep or downtime.

The [backup scripts](backup/) restore each dump into a temporary database
before publishing it. Defaults retain 14 daily and 10 pre-deploy dumps
separately. Local dumps help recover accidental changes. Loss of the Mac
can also mean loss of the dumps. For protection against that risk, keep a
separate encrypted copy and periodically test it. Unsent phone changes are
absent from every server backup.

## Recovery

For a rehearsal, choose an unused project name to isolate the database
volume. Set the filename to a dump in the configured backup directory.
The verification service restores into a disposable database.

```sh
dump=fitness-daily-20260101T120000Z.dump
cadence_compose -p cadence-rehearsal up -d --wait postgres &&
  cadence_compose -p cadence-rehearsal run --rm -e BACKUP_FILE="$dump" verify-backup
cadence_compose -p cadence-rehearsal stop postgres
```

For recovery, first prevent the original server from accepting writes.
Use an empty replacement project on a host with the web port available.
Confirm its database volume and backup path. **The restore command drops
and recreates the target database.** Keep the replacement project name
for every subsequent command if you promote it.

```sh
cadence_compose -p cadence-recovery up -d --wait postgres &&
  cadence_compose -p cadence-recovery run --rm -e CONFIRM_RESTORE=yes -e BACKUP_FILE="$dump" restore &&
  cadence_compose -p cadence-recovery up -d --build --wait &&
  curl --fail http://127.0.0.1:8080/health
```

Verify history and pending phone changes before switching clients.
Follow the [migration checklist](../docs/DEPLOYMENT.md#move-an-existing-installation)
to keep one writable installation.
