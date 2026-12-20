# Cadence Web

**Today** opens after sign-in. Refresh to see the last synced workout,
daily Health readings and nutrition. The phone manages the next rotation
step and uploads changes when it can reach the server.

Use **Exercises**, **Workouts** and **Routines** to build your program.
Use **History** to review or correct sets, **Activities** to record other
movement and **Health** to explore measurements and nutrition trends.

## Local development

The React and TypeScript client uses Vite. Follow the
[development setup](../README.md#local-development) for Rails and PostgreSQL.
To run the web client separately, use the Node version in [`.nvmrc`](.nvmrc)
and run these commands from `web/`.

```sh
npm ci
npm run dev
```

## Checks

```sh
npm run lint
npm run format
npm run test
npm run build
```
