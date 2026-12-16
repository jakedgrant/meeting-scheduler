-- The calendar conflict window, stored per account so every client and device
-- flags the same nearby events. See docs/calendar-coverage.md.
--
-- * profiles.conflict_window_minutes is how far before and after a timed poll
--   option a calendar event still counts as a conflict. 0 keeps the original
--   rule: only an overlapping event conflicts.
-- * The check constraint holds the choices every client offers: 15-minute steps
--   up to 3 hours. Changing them needs a migration and client updates together.
-- * get_my_profile returns it with the rest of the row. The Data API column
--   grants are unchanged, so peers cannot read it; the owner changes it with
--   the existing owner-row update, like display_name and timezone.
-- * A constant default adds the column without rewriting rows, and existing
--   accounts keep today's behavior.
BEGIN;

ALTER TABLE public.profiles
    ADD COLUMN conflict_window_minutes SMALLINT NOT NULL DEFAULT 0
    CONSTRAINT profiles_conflict_window_minutes_check
        CHECK (conflict_window_minutes BETWEEN 0 AND 180 AND conflict_window_minutes % 15 = 0);

COMMIT;
