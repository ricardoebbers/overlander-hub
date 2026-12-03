# 22. A critical alert falls back to the person's next channel

Date: 2026-12-03

## Status

Accepted (#88); the open choices were settled for the owner by the coordinator, who was asked to decide them. Changes how notifications are delivered ([ADR 0006](0006-job-queue-oban.md)).

## Context

Until now a person had one notification channel, Pushover or Telegram (#25, #89), and a critical alert went only there, retried for about 20 minutes. #88 asks that a critical alert that cannot be delivered on a person's first channel (the provider refuses it or stays down), or is not answered within a time the owner picks, goes out on that person's next confirmed channel, in an order the person chooses, with each step in the delivery log on `/alerts`.

Alerts reach the owner only (#94): readers never get them, so only the owner's critical alerts ever fall back. Alerts can already be answered on `/alerts` ("I'm fine" quietens one, "Resolved" closes it); neither Pushover (at the priority used) nor Telegram has an acknowledgement of its own today.

## Decision

- **One channel of each kind per person**, Pushover and Telegram, side by side (the unique index moves from the person to the person and kind). Linking Telegram no longer replaces Pushover, nor the other way round.
- **The person orders their confirmed channels**: by default in the order they were confirmed; "Make first" on `/account` puts any channel first, the others keep their order (`notification_channels.position`). A person with one channel has no fallback.
- **Everything goes to the first confirmed channel**: warnings, critical alerts and trip start and end (#144), as one message per person, as before. Only critical alerts fall back.
- **Not delivered**: when the provider refuses a critical alert (a 4xx), the existing 10 attempts (about 20 minutes) give up, or the person removed the channel before it went out, it goes at once to the person's next channel. The first channel's row says "Refused" or "Gave up" (a refusal used to be stored as `failed`; the migration moves those to `refused`, told apart by the error text, since retries only ever log four fixed texts).
- **Not answered**: each critical alert's delivery queues an Oban job (`Notifications.Escalate`) for the person's `escalate_after_min` later, counted from the raise. If by then the alert was not answered ("I'm fine", "Resolved"), is still critical and the delivery was not cancelled (answered, or replaced by a later raise), it goes to the next channel. If the first channel has not delivered it by then (still retrying), the log says it did not deliver rather than that nobody answered. The time is one number on the owner's notification settings, default 10 minutes, 0 to never send an unanswered alert on (a channel that does not deliver still falls back). It is per person because settings already are and only the owner gets alerts, so it is the smallest place where "a time the owner picks" fits; no global setting was added.
- **Next** is the person's first confirmed channel, in their current order, that this raise has not reached yet (a delivery sent on names the raise's first delivery, `escalated_from_id`). So a channel removed or put first meanwhile does not stop the chain, and the chain never goes back to a channel already tried.
- **At most once per raise and channel**: a unique index on deliveries `(escalated_from_id, channel_id)` drops a second fallback of the same raise to the same channel, whichever path it came from (refused and then also unanswered, a job run twice by Oban's Lifeline). The coordinator's first rule was "one alert never escalates twice to the same channel"; it is refined to one raise, because an alert raised again (worse, or still bad 30 minutes on) that the first channel refuses again would otherwise reach nobody. Each raise goes to the first channel and may fall back again.
- **A later raise cancels a queued one of the same alert for the same person, as before; a delivery sent on is left out of that rule both ways**, so a fallback in flight still goes out when the alert is raised again, and does not cancel the first channel's retries.
- **The log** on `/alerts` names each delivery's channel and says its state in words with the shared `<.status>` (Sent, Refused, Gave up, Not sent, Queued); a delivery sent on says why ("Sent on: the channel before did not deliver it" or "Sent on: not answered in time").

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| Queue the next channel's delivery at once, scheduled for later, and let it cancel itself when answered | Leaves a cancelled row in the log for every answered alert, and a cancelled row would block a later genuine fallback under the once-per-channel rule |
| Once per alert and channel, for the alert's whole life | A raise the first channel refuses again would reach no one |
| "Next" as the channel right after the delivery's own | A channel removed, or put first, while the alert waits would end the chain with nobody told |
| Start the "not answered" clock when the first channel delivered | A channel stuck retrying for 20 minutes would hold the alert back; the owner has not answered from the raise on |
| A global setting (application config or a new table) for the wait | No place for it exists; the owner's own settings row is already the owner's choice |
| Pushover emergency priority with its acknowledgement receipt | Needs polling Pushover's receipts API; answering on `/alerts` is what the owner does today |
| Sending every message to every channel | Not asked for, and doubles every message for people with two channels |

## Consequences

- An unanswered critical alert raised again every 30 minutes reaches both channels each time, which is the point of a red alert nobody answers.
- A past delivery whose channel was removed shows no channel name in the log (`channel_id` is nilified).
- A third kind of channel (e-mail, Web Push, SMS) joins the order and the chain with no change here beyond sending through it.
