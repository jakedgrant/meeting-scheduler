# Leaving a poll

Migration: [`20261128182636_leave_poll.sql`](../supabase/migrations/20261128182636_leave_poll.sql), created with Supabase CLI 2.109.1 using `supabase migration new leave_poll`. It builds on [participant access](participant-access.md), [membership integrity](membership-integrity.md) and [response commands](response-commands.md).

A participant can leave a poll that is still open. Leaving removes their membership, their availability and their comment. Nobody is notified; the participant drops out of the list and the counts.

## Rules

| Rule | Behavior |
| --- | --- |
| Which polls | Only open polls: `active`, with `closes_at` unset or in the future. Closed, finalized, expired, draft and archived polls return `42501` / `Poll is not accepting changes`, and nothing changes. |
| Who | A signed-in member leaves as `auth.uid()` and names the membership the screen shows, so a stale screen cannot remove a newer membership made elsewhere. A guest leaves with its participant ID and capability. A signed-in device may also use a guest capability, as with saves. |
| What is removed | The `poll_participants` row. Foreign keys remove its availability responses (with notes), response version state, stored `save_availability` results and, for a guest, the private credential and contact email. The comment lives on the row. `private.participant_merge_audit` rows that name it as the participant or the survivor are deleted too, so merged duplicates go with it. Its legacy cross-poll responses in `private.response_invariant_quarantine` are also deleted. |
| What is kept | For signed-in members, `private.announced_participants` records that the account once answered this poll, and `private.notification_deliveries` records which notifications it was sent. Neither holds answers. They stop leaving and rejoining from repeating notifications. |
| Owner | The poll owner can leave as a participant. They still own the poll and see it in their list. |
| Capacity | The row no longer counts toward `max_participants`, so leaving frees a place. |
| Rejoining | Allowed while the poll is open. It creates a new, empty membership with a new ID. |
| Retrying | A member who has already left gets `{ "left": false }` in any poll state, so a leave whose reply was lost can be retried. A guest's capability is deleted with its row, so a guest retry gets `Guest access denied`. The web client treats any `Guest access denied` on leave as done, including a rotated or claimed capability, and discards the capability and draft. |
| Direct deletes | Still denied. `poll_participants` has no delete policy; `leave_poll` is the only way to leave. |

## Command

`public.leave_poll(poll_uuid uuid, participant_uuid uuid DEFAULT NULL, guest_token text DEFAULT NULL) -> json` is an invoker wrapper over the `poll_private.leave_poll` definer, with an empty `search_path`, no `PUBLIC` execution, and grants to `anon`, `authenticated` and `service_role`.

Success: `{ "left": true }`, or `{ "left": false }` when a signed-in caller had no membership in the poll. For a signed-in caller, a poll that does not exist also returns `left: false`, so the reply reveals nothing about it. `participant_uuid` is optional for members; when it is sent and the caller has a different membership, the leave is refused.

| SQLSTATE | Message | Meaning |
| --- | --- | --- |
| `42501` | `Authentication required` | No session and no guest capability |
| `42501` | `Poll access denied` | A member sent a `participant_uuid` that is not their current membership, for example from a screen opened before they left and rejoined elsewhere |
| `42501` | `Guest access denied` | Invalid, rotated, claimed or deleted capability, or one for another poll |
| `42501` | `Poll is not accepting changes` | The poll is not open |

**Locking.** Members lock the poll `FOR SHARE`, then their participant row `FOR UPDATE`, and check again after waiting. Guests use `poll_private.lock_guest_participant` (poll, participant, then credential). The order matches saves, claims and rotations. A close or finalize updates the poll row, so it waits for an in-flight leave, and a leave that starts later sees the closed poll. A save waiting on the participant row lock after a leave commits finds no membership and fails with `Poll access denied` (members) or `Guest access denied` (guests). It cannot restore the deleted answers.

## Clients

All three clients show **Leave Poll** in the participants list, only while the viewer is a participant of an open poll, and ask for confirmation first.

| Client | Where | After leaving |
| --- | --- | --- |
| Web | End of the participants section on the poll page | A signed-in non-owner goes to `/polls`. The owner, or a guest, stays on the page, which offers to join again. A guest's capability is removed from memory and browser storage, and the page says "You left this poll. Your availability and comment were removed." For a signed-in non-owner, the poll also leaves the loaded poll list at once. |
| iOS | Participants sheet, with a destructive confirmation dialog | A non-owner's sheet and detail screen close. The poll leaves the list and its cached detail. The owner stays on the poll. |
| Android | End of the participants list on the poll detail screen, with a confirmation dialog | A non-owner returns to the list, and the poll leaves it. The owner stays on the poll. |

Every client throws away the local availability draft and its saved retry when the leave succeeds. On web and iOS this includes a screen that closed before the reply arrived. On Android, leaving the screen cancels an in-flight leave; if it had already committed, the stored retry stays until availability next loads. iOS and Android keep drafts per account and poll, so loading saved availability also drops a draft that belongs to an earlier membership; a rejoined membership always starts clean. Web keys drafts by participant, so a rejoin never sees an old one.

A failed or unconfirmed leave keeps the participant and the draft on screen and shows an error next to the Leave Poll button. The leave may still have committed. Retrying is safe: a repeated leave succeeds, and if the membership on screen was replaced by a newer one elsewhere, the server refuses with `Poll access denied` and keeps the newer membership. Every client then says the membership changed on another device and asks for a reload, rather than offering a retry that cannot succeed. Leaving a closed poll shows "This poll is closed, so you can no longer leave it."

## Verification

```bash
npm run test:database
npm run test:web
npm run check:database-types
```

`tests/leave-poll.test.mjs` replays the full migration history in PGlite and covers:

- complete removal of every dependent row, including merge-audit and quarantine copies, with peers' data left alone
- repeat leaves, every non-open poll state, and owner leaves
- identity mismatches, a stale membership ID after leaving and rejoining, and blocked direct deletes
- guest leaves, wrong-poll and swapped capabilities, and claimed guest rows
- freed capacity and empty rejoins
- save retries after leaving
- grants

`tests/concurrent-commands.test.mjs` adds eight races on real PostgreSQL: leave against close, and leave against save, in both orders, for members and guests. Run it as described in [response commands](response-commands.md#verification).

Client coverage:

- Web: the store and page tests in `tests/web-availability.test.mjs` and `tests/web-participants.test.mjs`.
- iOS: `PollDetailModelTests` and `AvailabilityCommandTransportTests`.
- Android: `PollDetailModelTest` and `PollLeaveTransportTest`.

## Rollout

Apply the migration before shipping the clients. Before the migration lands, a client's leave gets `PGRST202`. Web reports that leaving is temporarily unavailable; the native apps show their generic leave error. No data changes until the command exists.

## Open items

- Account deletion anonymizes rows but leaves their `private.response_invariant_quarantine` copies. That predates this change.
