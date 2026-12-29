# Pictoflex HQ operating system

- `migrations/` creates the separate `hq` schema (applied to Supabase 29 Dec 2026). Undo: `DROP SCHEMA hq CASCADE;`
- `worker.py` runs the 11 background jobs. NOT deployed. Once approved: one Render cron, every 15 minutes, `python -m hq.worker`.
- `python -m hq.worker --test` emails the campaign wording to Ronak only.
- `tests/run.sh` builds a throwaway local database and runs every check. Run it before any change.
- The HQ page calls `SELECT hq.api('action','{...}')` and nothing else.
- Render deploys `main` automatically, so work on a branch.
- Sending needs all of: sending switch on, approved campaign, approved wording, verified company, verified email, not suppressed.

## Acquisition engine (`acquire.py`)

- Render job `pictoflex-acquisition` runs `python -m hq.worker --research` five times a day from this branch. Deploys are manual.
- It runs research (discover, enrich, qualify, daily) and internal jobs (lifecycle, onboarding, meetings, sales_tasks, implementation, weekly, backup, health), whatever else is switched on. It has no Gmail login.
- Email jobs (send, schedule, replies, client_email) have no runner.
- Pause: Sales, Research in HQ (`research_enabled`). Each step also has its own switch.
- New files in `migrations/` are applied once at the start of a run.
- Google Places is used to find websites. Only the place ID is kept.
- Anything Ronak types or checks is locked against automation by the `keep_manual` trigger.

## Client lifecycle (`migrations/008_lifecycle.sql`)

- `hq.stage_of()` works out the stage from the facts; `hq.advance()` records it. Nobody sets a stage by hand.
- The page calls `hq.life(action, d)`. Payments, bookings, drafts and notices each have a unique key, so repeats do nothing.
- Restore: `SELECT hq.restore_copy('2026-12-29','hq.prospects');` makes a copy beside the live table. It never overwrites.
- Revenue Recovery System demo and rules engine: `rrs/`. Run `node rrs/test.js`.
