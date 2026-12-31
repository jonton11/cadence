# Repository Guidance

This repository contains a Rails API, a React/Vite web client, and a SwiftUI iOS
client for a personal fitness tracker.

## General Standards

- Prefer small, behavior-focused changes over broad refactors.
- Use framework conventions and existing app patterns before adding custom
  architecture, extra services, or new libraries.
- Avoid new service boundaries unless the current app boundary is causing a
  concrete operational, ownership, or scaling problem.
- Keep existing API response shapes stable unless the change explicitly updates
  the contract and all clients/tests.
- Preserve user data and historical workout records. Treat destructive updates,
  silent overwrites, and lossy migrations as high-risk.
- Add focused tests for changed behavior, especially API contracts, persistence
  rules, and client-visible edge cases.
- Use existing local patterns before adding new abstractions or dependencies.
- Prefer durable guardrails over prompt-only expectations: encode repeatable
  checks in tests, types, lint rules, database constraints, or CI where possible.
- When review guidance changes, add or update a scenario in
  `docs/AGENT_REVIEW_EVALS.md` so the expected reviewer behavior can be checked
  repeatably.

## Exploring UI options

When a layout choice is open, the owner prefers seeing two or three
distinct, labeled versions together. Use the same screen size and realistic
fictional data. Recommend one, explain the tradeoff in terms of the task,
and show it in the full screen so spacing and hierarchy are easy to judge.
Skip alternatives for routine fixes or a design the owner already chose.

For example, [the nutrition options](docs/mockups/nutrition-options.png)
show how each layout affects scanning. [Option A on Today](docs/screenshots/nutrition-today.png)
keeps the calorie total visible while the macros line up with the row above.

## Verification

- Rails API: `cd api && asdf exec bundle exec rails test`
- Rails style: `cd api && env RUBOCOP_CACHE_ROOT=tmp/rubocop_cache asdf exec bundle exec rubocop`
- Rails security: `cd api && asdf exec bundle exec brakeman --no-pager`
- Rails migrations: when migrations change, run `cd api && env RAILS_ENV=test asdf exec bundle exec rails db:migrate db:rollback db:migrate`
- Web: `cd web && npm run lint && npm run format && npm run test && npm run build`
- iOS: `cd ios && env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project FitnessApp.xcodeproj -scheme FitnessApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build-for-testing`

## Agent workflow

- Check [the product specification](docs/SPEC.md) and the affected workflows
  before implementing changes. Ask about unresolved product decisions that
  materially affect behavior.
- Use the configured Git identity. If it is missing, ask the user to configure
  it before committing. Omit AI attribution and co-author trailers.
- For implementation requests, open a focused pull request, check CI and
  resolve failures caused by the change. Report verification results and
  any untested behavior. Leave merging to the owner.

## Git Hygiene

- Keep commits atomic: each commit should represent one coherent behavior,
  refactor, documentation, or infrastructure change.
- Use lowercase Conventional Commit subjects matching the existing history, such
  as `feat: add workout template domain model`, `refactor: extract nested api
  serializers`, `docs: document local development commands`, or `chore: setup
  foundation ci`.
- Avoid vague repair subjects like `fix this`, `update this`, `changes`, or
  `misc`. Name the behavior or structure that changed.
- Prefer follow-up commits that can be understood independently. Before merge,
  squash or reword cleanup-only commits when they only correct earlier commits in
  the same branch.
- Pull requests that change user-facing UI must include screenshots in the PR
  body or a clearly linked PR comment. Upload screenshots and recordings
  directly to GitHub as PR attachments. Keep review media out of commits.
  Use fictional data and constrain oversized mobile screenshots. If attaching
  files is blocked, keep them locally and report the missing evidence.

## Code Review Rules

### Review posture

- Prioritize correctness, data loss, security, concurrency, migrations, and
  missing tests over style preferences.
- Review migrations on both behavior and Rails fit: prefer reversible,
  framework-native Active Record migration APIs, and flag raw SQL or hand-managed
  schema mechanics when Rails conventions cover the change.
- Findings should be actionable and tied to specific changed lines.
- Do not flag purely cosmetic issues when RuboCop, formatters, or compiler
  checks already cover them.
- Treat failing or unrun relevant tests as residual risk, but distinguish that
  from a code defect.
- When a PR review or follow-up review finds no actionable issues and you are
  comfortable approving or merging, leave a non-inline GitHub review comment
  that states no actionable issues remain and summarizes the reviewed head and
  verification results, including any tests that could not be run.

### API compatibility

- Flag changes that break existing clients without versioning, migration, or
  explicit contract updates.
- Partial update endpoints should preserve omitted attributes unless the API
  explicitly documents replacement semantics.
- Responses should use the repository's existing serializer and error envelope
  patterns.

### Data safety

- Flag migrations or service code that can drop, overwrite, or reinterpret
  fitness history without a clear migration path.
- Important model invariants should generally be backed by database constraints
  when the existing schema already uses constraints for the same class of rule.

### Performance

- Flag likely N+1 queries, unbounded queries, missing pagination, missing indexes
  for new lookup paths, and caching used to hide an inefficient uncached path.
- Ask for measurement when a change claims to improve performance.
