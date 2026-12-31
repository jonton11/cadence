# Cadence API

The Rails API stores the training journal in PostgreSQL. Both clients use
the same owner account. Rails calculates progression and the next workout
targets when the phone syncs.

## Local development

Follow the [development setup](../README.md#local-development) and
[provision the owner account](../README.md#single-user-authentication).
The [API guide](../README.md#api) includes the test, lint and security
commands for Docker and local Ruby.

To check the API and its database connection while the development stack
is running, use the unauthenticated health endpoint.

```sh
curl --fail http://localhost:3000/api/v1/health
```

Expect `{"status":"ok"}`. If Rails reports pending migrations after a
pull, the running development container may still be using the earlier
schema. Review the pending files and back up your development database.
With PostgreSQL running, recreate just the development API from the
repository root. Both the development container and `bin/setup` run
`db:prepare` followed by `fitness:backfill_routine_workouts`. The second
task links existing routine sessions to workout records without turning
old checkmarks into set results. It is safe to repeat.

```sh
docker compose up -d --build --force-recreate --no-deps api
```

Check the endpoint again once Rails is ready.

See [routes](config/routes.rb) for the versioned endpoints and
[hosting requirements](../docs/DEPLOYMENT.md) for private deployments.
