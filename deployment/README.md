# Self-hosting on Linux

This example uses an Ubuntu LTS host or VM on AMD64 or ARM64. Docker Compose
runs PostgreSQL, the Rails API and Caddy. Caddy serves the React build and
proxies API requests. Only Caddy publishes a host port, on loopback.
Tailscale Serve provides private HTTPS.

See the [hosting requirements](../docs/DEPLOYMENT.md) for other environments
and the [hosting decision](../docs/decisions/001-hosting-strategy.md) for
availability and backup considerations.

## Host prerequisites

Keep PostgreSQL, Rails, port 8080 and SSH closed to public traffic.
The operator workstation reaches SSH over the private network.

Install Docker Engine with the Compose plugin, Git, curl, Tailscale, and OpenSSH
Server. Create a dedicated `fitness-app` deployment user, give it permission to
run Docker, and enable the system services:

```sh
sudo adduser --disabled-password --gecos "" fitness-app
sudo usermod --append --groups docker fitness-app
sudo systemctl enable --now docker
sudo systemctl enable --now ssh
sudo systemctl enable --now tailscaled
docker compose version
git --version
curl --version
```

Docker access is effectively root access. Do not use the deployment account for
unrelated workloads. Start a new login session after changing its group
membership.

Create the host-owned configuration directories:

```sh
sudo install -d -m 750 -o fitness-app -g fitness-app /etc/fitness-app
sudo install -d -m 750 -o fitness-app -g fitness-app /srv/fitness-app
sudo install -d -m 750 -o fitness-app -g fitness-app /srv/fitness-app/backups
```

Copy `deployment/deployment.env.example` to
`/etc/fitness-app/deployment.env` and `deployment/production.env.example` to
`/etc/fitness-app/production.env`. Populate them on the host and restrict access:

```sh
sudo chown fitness-app:fitness-app /etc/fitness-app/deployment.env /etc/fitness-app/production.env
sudo chmod 600 /etc/fitness-app/deployment.env /etc/fitness-app/production.env
```

Generate `SECRET_KEY_BASE` with `api/bin/rails secret` from a local checkout and
generate a unique PostgreSQL password. Never commit the populated files,
credentials, certificates, API tokens, or database backups.

## Private HTTPS

Log the server into the operator's tailnet, assign a dedicated production tag,
and configure Tailscale Serve once:

```sh
sudo tailscale serve --bg http://127.0.0.1:8080
tailscale serve status
```

The Serve configuration and Tailscale daemon survive host restarts. Production
containers use `restart: unless-stopped`, and Docker starts through systemd.
Tailscale controls private network access and TLS. Caddy routes web and API
traffic. Rails still requires application authentication.

Configure key-only OpenSSH access for the `fitness-app` user. Put only the
operator workstation's public key in `~fitness-app/.ssh/authorized_keys`. Keep
the private key on the operator workstation. Record the server's OpenSSH host
key from a trusted connection and verify its fingerprint before adding it to the
operator workstation's known-hosts file. Do not use `ssh-keyscan` during a
deployment.

Grant only the operator's Tailscale identity access to TCP 22 on the production
device. Do not forward ports 22 or 8080 from another network.

## Operator deployment

GitHub Actions builds and tests the production stack but never connects to the
production host. Deploy from a trusted macOS or Linux workstation after the exact
`main` commit passes CI. The workstation must be connected to the same tailnet
as the production host and have `git`, `ssh`, and `scp` installed.

Configure a dedicated host alias in `~/.ssh/config`. Keep the hostname, private
key, and verified known-hosts entry outside the repository:

```sshconfig
Host fitness-production
  HostName replace-with-private-tailscale-hostname
  User fitness-app
  IdentityFile ~/.ssh/fitness-app-production
  IdentitiesOnly yes
  BatchMode yes
  StrictHostKeyChecking yes
  UserKnownHostsFile ~/.ssh/fitness-app-production-known-hosts
  ServerAliveInterval 15
  ServerAliveCountMax 4
```

Create the operator configuration directory:

```sh
mkdir -p ~/.config/fitness-app
chmod 700 ~/.config/fitness-app
```

Then create `~/.config/fitness-app/operator.env`. The values identify the
deployment target and public source repository; they are not application or
database credentials:

```sh
FITNESS_PRODUCTION_SSH_TARGET=fitness-production
FITNESS_DEPLOY_REPOSITORY_URL=https://github.com/jonton11/cadence.git
```

```sh
chmod 600 ~/.config/fitness-app/operator.env
```

For an existing deployment that tracks upstream, update only the repository
URL in `operator.env`. Keep the existing SSH target, service account, data
directories and Compose project name. If deploying a fork, use its public
HTTPS clone URL instead.

Application and database secrets remain in
`/etc/fitness-app/production.env` on the production host. The SSH private key
remains in the operator's standard SSH configuration. Neither belongs in GitHub
repository settings or tracked files.

After the target commit passes CI, update a local `main` checkout and deploy its
exact commit:

```sh
git switch main
git pull --ff-only
deployment_commit=$(git rev-parse HEAD)
./deployment/scripts/deploy-remote.sh "$deployment_commit"
```

The operator script fetches `origin/main` and refuses to continue unless the
requested commit is both the current checkout and the exact remote `main` tip.
It also refuses locally modified deployment scripts. It then uploads the two
host-side scripts over SSH and starts the deployment. A fork supplies its own
operator configuration and public repository URL; CI requires no production
configuration and never attempts a deployment.

On the host, the deployment script refuses a dirty managed checkout, verifies
that the exact requested commit belongs to the configured repository's
`origin/main`, builds the images, stops web and API traffic, creates a
pre-migration backup, runs Rails migrations and the repeatable routine backfill
with `api/bin/prepare-release`, updates the services, and requires
the database-backed health check to pass. Failures print container state and
logs to the operator's terminal and never record a successful deployed commit.

## Local verification

Use a populated environment file outside the checkout:

```sh
docker compose --env-file /path/to/production.env -f compose.production.yml build
docker compose --env-file /path/to/production.env -f compose.production.yml up -d
curl --fail http://127.0.0.1:8080/health
```

Stop the stack without deleting its database volume:

```sh
docker compose --env-file /path/to/production.env -f compose.production.yml down
```

Do not add `--volumes` when stopping a production or recovery stack.

## Initial account

There is no public sign-up flow. After the first successful deploy, provision
the installation's owner on the host. Read the
password without putting it in shell history:

```sh
cd /srv/fitness-app/source
read -r -p "Email: " FITNESS_USER_EMAIL
read -r -s -p "Password: " FITNESS_USER_PASSWORD
printf '\n'
export FITNESS_USER_EMAIL FITNESS_USER_PASSWORD
docker compose --env-file /etc/fitness-app/production.env -f compose.production.yml run --rm \
  -e FITNESS_USER_EMAIL -e FITNESS_USER_PASSWORD api bin/rails fitness:provision_user
unset FITNESS_USER_EMAIL FITNESS_USER_PASSWORD
```

Use the same email and password on the web and iPhone. Enter the private HTTPS
address on first use. The app manages its session automatically. Keep owner credentials
out of `production.env` and all secrets out of Git and GitHub.

## Backups

`FITNESS_BACKUP_DIRECTORY` points to a host directory outside the checkout and
outside the Docker volume. The maintenance container writes a full PostgreSQL
custom-format dump, restores the archive into a disposable database, and only
then publishes the final `.dump` file.

Create a daily backup:

```sh
/srv/fitness-app/source/deployment/scripts/backup.sh daily
```

Create a pre-deploy backup:

```sh
/srv/fitness-app/source/deployment/scripts/backup.sh pre-deploy
```

Daily and pre-deploy backups have separate retention limits. The defaults keep
14 daily backups and 10 recent deployment backups.

### Independent copies

The [daily job](scripts/backup-job.sh) creates and verifies **local** backups.
Losing the host can also lose every local dump. Configure a separate backup
tool to copy completed `*.dump` files from `FITNESS_BACKUP_DIRECTORY` to private,
encrypted storage you can access if the host and its account are lost.
Keep remote retention independent of local deletions. Monitor the age of the
last successful copy and periodically retrieve a dump for a restore rehearsal.

You can schedule that tool separately or use
`sudo systemctl edit fitness-app-backup.service` after installing the units
below. For example, if you provide an executable at the path shown, this
drop-in runs it as `fitness-app` after a successful dump and reports a failed
copy as a service failure.

```ini
[Service]
ExecStartPost=/usr/local/lib/fitness-app/copy-backups
```

**Upgrading an existing timer:** The old launcher called an upload script in
the checkout. Before updating that checkout, preserve any uploader you use
outside it, configure the replacement copy schedule and verify a retrieved
dump. Reinstall the launcher and units from the new release using the steps
below. An old launcher will fail after the local dump if its upload script
is missing. Check the service result and the independent copy separately.

### Daily timer

After the first deployment, install and enable the systemd units:

```sh
sudo bash -c '
  set -euo pipefail
  source /etc/fitness-app/deployment.env
  source_path=${FITNESS_DATA_ROOT:-/srv/fitness-app}/source
  install -d -m 755 /usr/local/lib/fitness-app
  install -m 755 \
    "$source_path/deployment/scripts/backup-job.sh" \
    /usr/local/lib/fitness-app/backup-job.sh
  install -m 644 \
    "$source_path/deployment/systemd/fitness-app-backup.service" \
    "$source_path/deployment/systemd/fitness-app-backup.timer" \
    /etc/systemd/system/
'
sudo systemctl daemon-reload
sudo systemctl enable --now fitness-app-backup.timer
systemctl list-timers fitness-app-backup.timer
```

The fixed launcher reads `/etc/fitness-app/deployment.env`, so a nondefault
`FITNESS_DATA_ROOT` still resolves the managed checkout correctly. After a
deployment that changes the launcher or units, reinstall those host copies.

The persistent timer runs once per day around 03:00 server time, creates and
verifies a local dump. Test the job and inspect its logs:

```sh
sudo systemctl start fitness-app-backup.service
sudo systemctl show fitness-app-backup.service --property=Result --property=ExecMainStatus
sudo journalctl --unit fitness-app-backup.service --since today
```

The oneshot service returns to an inactive state after a successful run. Check
the journal for failures. The next timer run retries the complete sequence.

## Restore rehearsal

On an isolated host, place a retrieved dump in the configured backup directory.
Replace the example filename with the name of that dump. Verification
restores the complete archive into a disposable database without changing the
application database:

```sh
cd /srv/fitness-app/source
docker compose --env-file /etc/fitness-app/production.env -f compose.production.yml run --rm \
  -e BACKUP_FILE=fitness-daily-20261011T120000Z.dump verify-backup
```

## Recovery on a replacement host

Keep only one writable server. Prevent the old host from accepting writes,
including after a restart. Configure the replacement host and start PostgreSQL
with `docker compose --env-file /etc/fitness-app/production.env -f compose.production.yml up -d postgres`.
Complete the restore rehearsal above before continuing.

**The following commands replace the target database.** Check the host and
the selected dump first. Keep a separate backup of any existing target data.

```sh
docker compose --env-file /etc/fitness-app/production.env -f compose.production.yml stop web api
docker compose --env-file /etc/fitness-app/production.env -f compose.production.yml run --rm \
  -e CONFIRM_RESTORE=yes -e BACKUP_FILE=fitness-daily-20261011T120000Z.dump restore
docker compose --env-file /etc/fitness-app/production.env -f compose.production.yml up -d
curl --fail http://127.0.0.1:8080/health
```

Restore validates the archive first, then drops and recreates the application
database before loading it. Keep the application stopped until the command
succeeds and the database-backed health check passes.

Check history and private HTTPS before switching clients. Follow the
[host migration checklist](../docs/DEPLOYMENT.md#move-an-existing-installation)
to reconcile pending changes and handle a return to the original server.
