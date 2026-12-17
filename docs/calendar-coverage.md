# Calendar coverage (F16)

A calendar check shows which poll options clash with the viewer's own calendars. It is information only: it never answers an option for the participant and never saves anything. This contract defines what counts as busy, what each source covers, and what the poll screen shows when a source cannot be checked. Web, iOS and Android follow the same rules.

The owner chose these policies on October 30, 2026:

- Google checks read the **primary calendar only**, and every client says so.
- An **all-day event is busy unless it is marked free**. iOS also skips birthday and subscribed calendars.
- A source that cannot be checked marks options **"Couldn't check"**, shows a banner naming the source, and offers a retry.

## Sources

| Source | Clients | What it reads |
| --- | --- | --- |
| Google Calendar | Web, iOS, Android | The primary calendar, through `check-calendar-conflicts` and Google FreeBusy. No provider token reaches a client. |
| Apple Calendar | iOS | Every EventKit calendar on the device, with full access. |
| Android Calendar | Android | Device calendars, through one `CalendarContract.Instances` query so recurring events are expanded. |

Reading other Google calendars would need the calendar-list scope. That means asking existing users to consent again and going through Google's sensitive-scope verification, so it is left for a separate change.

## What counts as busy

Google decides which of its events are busy. FreeBusy omits events marked free (transparent) and returns busy intervals as instants, so the app cannot tell an all-day event from a timed one there.

On device calendars, an event is **not** busy when it is:

- marked free,
- cancelled, or
- declined by the viewer.

Every other event is busy, including tentative ones and all-day events. On iOS, an all-day event is also skipped when its calendar doesn't support availability or it comes from a birthday or subscribed calendar, which is where birthdays and public holidays live. Timed events from calendars without availability support still count.

## Matching events to options

Options follow the [date/time contract](date-time-contract.md). An all-day option is one calendar date in the poll's zone; a timed option is an interval of instants. Intervals are half-open, so an event that ends exactly when an option starts does not clash.

| Option | Event | Busy when |
| --- | --- | --- |
| Timed | Timed | The intervals overlap. |
| All-day | All-day | The option's date (poll zone) falls within the event's dates. |
| All-day | Timed | The event overlaps the option's stored interval. |
| Timed | All-day | The option overlaps the event's dates, taken from start of day to start of day in the device zone. |

Device all-day events are floating dates. EventKit gives them local-midnight bounds with an end at 23:59:59 on the last date. `CalendarContract` stores them at UTC midnights. Both clients convert them to dates before matching, and widen their query by two days on each side so events in other zones are not missed.

Google results are always instants, so a Google all-day event in another zone can touch the neighbouring date of an all-day option. Device calendars do not have this limitation.

### Conflict window

Each account can widen the match with a **conflict window** of 15 minutes to 3 hours, in 15-minute steps; the default is none. With a window, a timed option conflicts with any busy event that overlaps the option extended by the window on both sides, so a 1-hour window flags a meeting that ends 30 minutes before the option starts. The widened interval stays half-open, so an event that ends exactly one window before the option starts does not clash.

The window applies only to timed options. An all-day option is a calendar date and is never widened, on any source. In the matching table, a timed option's interval is its widened interval; all-day options are unchanged.

The window is stored in `profiles.conflict_window_minutes` (migration [`20261216000000_profile_conflict_window.sql`](../supabase/migrations/20261216000000_profile_conflict_window.sql)), so it follows the account to every client and device. A check constraint holds the five choices; adding one needs a migration and client updates together. `get_my_profile` returns it with the rest of the owner's row, the existing Data API column grants keep it from poll peers, and the owner changes it with the same owner-row update as the display name and timezone. Clients that read a value they don't offer, or a profile without the column, use no window.

| Client | Where it's set | Saved |
| --- | --- | --- |
| Web | Settings, **Conflict window**, with the other profile fields | On **Save Changes**, and only when the field changed, so an untouched field doesn't overwrite a choice made on another device |
| iOS | Settings, Calendar Integration, **Conflict window** | When picked |
| Android | Settings, Calendar Integration, **Conflict window** | When picked |

A running client sees a change made on another device the next time it loads the profile. The poll screen checks again when the window changes; a change that arrives during a check is checked as soon as that check finishes. After a check, the caption names the window when the poll has timed options ("…, including events within 1 hour.").

## Results

Each check returns, per source, either the set of busy option IDs or "could not be checked". The clients combine them:

| Option state | Rule | Shown as |
| --- | --- | --- |
| Busy | Any checked source reports it. | "Busy" badge; on a swipe card, "N conflicts on your calendar" with one row per clash. The response is left unchanged. |
| Couldn't check | Not busy, and at least one enabled source failed. | "Couldn't check" badge; on a swipe card, "Couldn't check your calendar". |
| Free | Not busy, and every enabled source was checked. | No badge; on a swipe card, "You're free · Nothing on your calendars then". |

A swipe card shows a shimmer while the check runs and no calendar section at all when the viewer has no calendar connected. A device event row names the event and "Apple Calendar · 6–7 PM" (iOS) or its calendar and time (Android); a Google row says "Busy" and "Google Calendar · " followed by the busy interval FreeBusy reported, because FreeBusy returns no event details. With a conflict window, that interval can fall outside the option's own time.

A failed source covers no options, so when any source fails, every option that isn't busy is marked "Couldn't check". The banner names the failed sources ("Google Calendar (primary calendar) couldn't be checked…") with a **Retry calendar check** action. After a check with no failures, a caption names what was read, for example "Checked Apple Calendar and Google Calendar (primary calendar)."

A source fails when:

- the backend returns an error or non-2xx status (provider errors, per-calendar FreeBusy errors, expired grants and connection changes all count),
- the response has `success` other than `true`, or a `coverage` other than `"primary"`. A client cannot honestly label coverage it does not recognise, so a backend that starts reading more calendars needs a client update first,
- device calendar permission is missing, or the provider query fails.

On web, a failed retry keeps the last known busy options for the same option set instead of clearing them. On every client, results from a superseded account or connection are discarded under the existing [session contract](session-lifecycle.md).

## Conflict details

On iOS and Android, tapping an option's "Busy" badge opens a sheet that names what clashes; on web, the conflict line opens a dialog. Device calendar conflicts list each event's title, time and calendar, matched with the rules above. A Google conflict says the primary calendar is busy and nothing more, because FreeBusy returns no event details. For a timed option checked with a conflict window, the Google text says the calendar is busy "during this time or within 1 hour of it". The iOS sheet reads device events when it opens, so an event deleted since the check shows "no longer on your calendar".

## Backend request and response

A request lists the options and, when the account has one, the window:

```json
{
  "timeOptions": [
    { "id": "option-id", "start_time": "2026-11-02T15:00:00Z", "end_time": "2026-11-02T16:00:00Z" },
    { "id": "day-id", "start_time": "2026-11-03T06:00:00Z", "end_time": "2026-11-04T06:00:00Z", "all_day": true }
  ],
  "conflictWindowMinutes": 60
}
```

`conflictWindowMinutes` must be a multiple of 15 from 0 to 180; a missing field means 0, and any other value is a 400 `invalid_conflict_window`. `all_day` is optional and must be a boolean; an option marked all-day is never widened. The backend asks FreeBusy for the widened span, and the 93-day bound applies to that span. Clients send no `conflictWindowMinutes` when the window is none, so they keep working against a backend that predates the field; a backend that predates it rejects the field as an unexpected key, so a client with a window gets an error ("Couldn't check") rather than a silently narrower check.

A successful response is:

```json
{
  "success": true,
  "coverage": "primary",
  "conflictingIds": ["option-id"],
  "busyByOption": { "option-id": [{ "start": "2026-11-02T15:30:00Z", "end": "2026-11-02T16:30:00Z" }] }
}
```

`busyByOption` lists the busy intervals behind each conflicting option, earliest first, for the swipe cards' Google rows. Clients treat it as optional: against a backend that predates it, a Google row shows "Google Calendar" without a time.

Anything the backend cannot fully check is an error response, never a success with an empty list. `supabase/functions/_shared/calendar/calendar_test.ts` covers provider and per-calendar failures and asserts the `coverage` value.

## Tests

| Platform | Tests |
| --- | --- |
| Database | `tests/profile-conflict-window.test.mjs`: default, owner update and read-back through `get_my_profile`, the allowed choices, and no writes to other accounts |
| Backend | `supabase/functions/_shared/calendar/calendar_test.ts`: widened timed options and FreeBusy span, all-day options not widened, window validation and the 93-day bound, and the HTTP field |
| Web | `tests/web-session-lifecycle.test.mjs` (failure, unrecognised or missing coverage, retry, and the window and `all_day` fields); `tests/web-conflict-window.test.mjs` (the choices match the column check, unknown or missing values mean no window, and the caption phrase); `tests/web-availability.test.mjs` (rendered badges, banner and caption, and the window in the caption and conflict dialog for timed options only) |
| iOS | `apps/mobile/Tests/CalendarCoverageTests.swift`: event filtering, date matching across zones and the Chicago fall-back day, the conflict window, the request body, result combination, and Google failure or unrecognised coverage through the real service transport; `PollDetailModelTests.swift` (the profile's window reaches the check and the conflict events, and a window changed during a check is checked again); `PersistenceProviderTests.swift` (cached and decoded windows) |
| Android | `CalendarCoverageTest.kt` (the same matching and window cases, and profile decoding); `ReviewedIsolationTest.kt` (device and Google failures, and the profile's window on both sources, through the service); `PollDetailModelTest.kt` (the profile's window reaches the check, and a window changed during a check is checked again); `RemainingScreenModelsTest.kt` (saving the window from Settings) |

Real device calendars and live Google accounts are not exercised by these tests.

## Conflict window rollout

1. Apply `20261216000000_profile_conflict_window.sql`. It adds a column with a constant default, which rewrites no rows, and existing accounts get no window.
2. Deploy `check-calendar-conflicts`. A client that sends a window to the previous function gets "Couldn't check" for Google, so deploy the function before any client. Requests without a window, and the `all_day` field, work against either version.
3. Deploy the web build and release the native builds. Builds from before this change ignore the column and keep checking overlaps only.

After step 2, set a window in Settings and confirm that a timed poll's caption ends "including events within …" with no "Couldn't check" banner.

To roll back, redeploy the previous `check-calendar-conflicts` and leave the migration applied. Accounts with a window then see "Couldn't check" for Google until they choose None. Don't drop the column: every client saves the window to `conflict_window_minutes`, and those saves would fail.
