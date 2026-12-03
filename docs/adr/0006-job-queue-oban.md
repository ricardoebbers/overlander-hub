# 6. Run background jobs with Oban on the existing PostgreSQL

Date: 2026-12-02

## Status

Accepted (#25). The owner approved Oban as the server's job queue.

## Context

Notifications (#25) must reach people when an alert is raised, even when the provider is down for a while, the app restarts in the middle of a send, or the person asked not to be disturbed until morning. The alert engine raises alerts inside `Overlander.Alerts.Evaluator`, a single process that must not block on HTTP calls.

What a delivery needs:

- to survive a deploy or a crash between "alert raised" and "message sent", so it must be stored in the database in the same step that logs it;
- retries with backoff on network errors and 5xx, and none on a request the provider refused;
- a send at a given time (the end of quiet hours);
- the issue also plans a fallback chain across channels for red alerts, which is a chain of such jobs.

The server already has PostgreSQL (Fly Managed Postgres) and runs one machine.

## Decision

- **Oban** (open-source edition, `{:oban, "~> 2.24"}`) on the existing database and `Overlander.Repo`, one table `oban_jobs` created by a migration pinned to schema version 14.
- One queue, `notifications`, with 5 concurrent jobs. `Overlander.Notifications.Deliver` sends one logged delivery and has 10 attempts with Oban's default backoff (about 20 minutes in all).
- A delivery row and its job are inserted in one transaction (`Ecto.Multi` + `Oban.insert/3`). The delivery log (`notification_deliveries`) is the history people see; Oban's finished jobs are pruned after a minute (`Oban.Pruner`).
- `Oban.Lifeline` puts back a job left `executing` for 5 minutes, which only happens when the machine stopped mid-send (sends time out after 10 s). Oban warns that this may run a job twice; with one machine the cost is at most one repeated message.
- Tests run with `testing: :manual`: jobs are only inserted and the tests run them with `Oban.Testing.perform_job/3`.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| A GenServer with `Process.send_after` | Loses queued and held messages on every deploy or crash; retries and scheduling written by hand |
| A hand-made jobs table polled by a ticker (like `Trips.Autostart`) | Re-implements locking, backoff, scheduling and orphan rescue that Oban already has, tested |
| `Task.Supervisor` per send | No persistence, no retry |

## Consequences

- One more dependency and one more table; Oban's schema upgrades come as migrations when Oban is upgraded.
- Oban's queues run in the web machine. Running a second machine later is safe for Oban (jobs are locked in the database), but Lifeline's 5-minute rescue would then need a second look.
- Jobs are cheap to add for later needs (other channels, a fallback chain, scheduled summaries).
