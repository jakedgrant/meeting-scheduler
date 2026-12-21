-- Push notifications for organizers and participants. See docs/notifications.md.
--
-- * Nothing is queued when an action happens. private.notification_candidates()
--   derives what is due from current state, and a claim records it. An action
--   repeated many times is therefore still one candidate, and answering,
--   leaving, closing or moving a deadline needs no cancellation.
-- * private.notification_deliveries is both the lease table and the history that
--   spaces out repeats. It is keyed by account and poll, never by membership,
--   so leaving and rejoining does not reset it.
-- * private.notification_policy holds every limit, one row per kind.
-- * Triggers record only when answers or the chosen day last changed. They cover
--   every client, guests and direct Data API writes included.
-- * A device belongs to the auth session that registered it. Signing out deletes
--   the session, so the device stops receiving pushes even if the app never runs
--   again.
-- * Everything starts switched off (notification_settings.enabled), and existing
--   answers and chosen days are never announced.
BEGIN;

-- ---------------------------------------------------------------------------
-- Preferences. Same contract as conflict_window_minutes: the owner reads them
-- through get_my_profile and changes them with the owner-row update.
-- ---------------------------------------------------------------------------
ALTER TABLE public.profiles
    ADD COLUMN notify_responses BOOLEAN NOT NULL DEFAULT true,
    ADD COLUMN notify_reminders BOOLEAN NOT NULL DEFAULT true,
    ADD COLUMN notify_final_day BOOLEAN NOT NULL DEFAULT true;

-- ---------------------------------------------------------------------------
-- Private state.
-- ---------------------------------------------------------------------------
CREATE TYPE private.notification_kind AS ENUM
    ('responses', 'deadline_passed', 'join_reminder', 'closing_reminder', 'final_day');

CREATE TABLE private.notification_settings (
    singleton BOOLEAN PRIMARY KEY DEFAULT true CHECK (singleton),
    enabled BOOLEAN NOT NULL DEFAULT false,
    -- When set, only these accounts receive anything.
    tester_ids UUID[],
    -- Recipient-local hours for kinds that wait for daytime.
    day_start TIME NOT NULL DEFAULT '09:00',
    day_end TIME NOT NULL DEFAULT '21:00',
    closing_reminder_at TIME NOT NULL DEFAULT '10:00',
    -- Someone who joined this recently has just seen the poll.
    closing_reminder_min_membership INTERVAL NOT NULL DEFAULT '3 hours',
    ceiling INTEGER NOT NULL DEFAULT 12 CHECK (ceiling > 0),
    ceiling_window INTERVAL NOT NULL DEFAULT '24 hours',
    max_attempts INTEGER NOT NULL DEFAULT 5 CHECK (max_attempts > 0),
    -- The signed APNs provider token, shared by worker instances because Apple
    -- throttles frequent new ones. It is valid for an hour at most.
    provider_key TEXT,
    provider_token TEXT,
    provider_token_issued_at TIMESTAMPTZ,
    CHECK (day_start < day_end)
);
INSERT INTO private.notification_settings DEFAULT VALUES;

CREATE TABLE private.notification_policy (
    kind private.notification_kind PRIMARY KEY,
    -- How long after the triggering moment it becomes due.
    settle_after INTERVAL NOT NULL,
    -- The longest that continuing changes can postpone it.
    settle_at_most INTERVAL,
    -- How long it stays worth sending.
    valid_for INTERVAL NOT NULL,
    -- The wait after the 1st, 2nd, ... push to one person about one poll. The last
    -- entry repeats. Empty means the kind is sent once.
    repeat_after INTERVAL[] NOT NULL,
    -- A longer wait when there is only news about answers already announced.
    update_repeat_after INTERVAL,
    daytime_only BOOLEAN NOT NULL,
    counts_toward_ceiling BOOLEAN NOT NULL,
    -- Lower goes first.
    priority SMALLINT NOT NULL
);
INSERT INTO private.notification_policy
    (kind, settle_after, settle_at_most, valid_for, repeat_after, update_repeat_after,
     daytime_only, counts_toward_ceiling, priority)
VALUES
    ('final_day',        '2 minutes',  NULL,         '2 days',   '{30 minutes,2 hours,12 hours}', NULL,      false, false, 1),
    ('closing_reminder', '0',          NULL,         '11 hours', '{2 days,7 days}',               NULL,      true,  true,  2),
    ('deadline_passed',  '0',          NULL,         '2 days',   '{1 day}',                       NULL,      true,  true,  3),
    ('join_reminder',    '24 hours',   NULL,         '1 day',    '{}',                            NULL,      true,  true,  4),
    ('responses',        '10 minutes', '30 minutes', '2 days',   '{1 hour}',                      '6 hours', true,  true,  5);

CREATE TABLE private.push_devices (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    platform TEXT NOT NULL CHECK (platform = 'ios'),
    environment TEXT NOT NULL CHECK (environment IN ('production', 'sandbox')),
    token TEXT NOT NULL CHECK (token ~ '^[0-9a-f]{64,200}$'),
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    session_id UUID NOT NULL,
    time_zone TEXT NOT NULL,
    registered_at TIMESTAMPTZ NOT NULL,
    UNIQUE (platform, environment, token)
);
CREATE INDEX push_devices_user ON private.push_devices (user_id);

-- What the organizer was last told about one participant's answers.
CREATE TABLE private.response_announcements (
    participant_id UUID PRIMARY KEY REFERENCES public.poll_participants(id) ON DELETE CASCADE,
    -- answer_fingerprint() as last announced; NULL before the first time.
    announced JSONB,
    -- The current run of unannounced changes.
    pending_since TIMESTAMPTZ,
    changed_at TIMESTAMPTZ,
    CHECK ((pending_since IS NULL) = (changed_at IS NULL))
);

-- Accounts already announced as answering a poll. Survives leaving, so answering
-- again after rejoining is an update rather than a new response. Holds no answers.
CREATE TABLE private.announced_participants (
    poll_id UUID NOT NULL REFERENCES public.polls(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    PRIMARY KEY (poll_id, user_id)
);
CREATE INDEX announced_participants_user ON private.announced_participants (user_id);

CREATE TABLE private.poll_final_choices (
    poll_id UUID PRIMARY KEY REFERENCES public.polls(id) ON DELETE CASCADE,
    chosen_at TIMESTAMPTZ NOT NULL
);

CREATE TABLE private.poll_mutes (
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    poll_id UUID NOT NULL REFERENCES public.polls(id) ON DELETE CASCADE,
    PRIMARY KEY (user_id, poll_id)
);
CREATE INDEX poll_mutes_poll ON private.poll_mutes (poll_id);

CREATE TABLE private.notification_deliveries (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    kind private.notification_kind NOT NULL REFERENCES private.notification_policy(kind),
    -- Kept without its poll when the poll is deleted, so deleting and recreating
    -- polls cannot reset the recipient's ceiling.
    poll_id UUID REFERENCES public.polls(id) ON DELETE SET NULL,
    recipient_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    -- What it says, for comparison: a due date, a chosen time, a set of answers.
    occurrence TEXT NOT NULL,
    -- For kinds that announce answers: what completing it records as announced.
    announces JSONB NOT NULL DEFAULT '[]',
    lease_id UUID,
    claimed_at TIMESTAMPTZ NOT NULL,
    -- When it can be claimed again: the lease expiry, then the retry time.
    available_at TIMESTAMPTZ NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 1,
    leased_devices UUID[] NOT NULL DEFAULT '{}',
    delivered_devices UUID[] NOT NULL DEFAULT '{}',
    last_error_code TEXT,
    outcome TEXT CHECK (outcome IN ('sent', 'failed')),
    finished_at TIMESTAMPTZ,
    CHECK ((outcome IS NULL) = (finished_at IS NULL))
);
-- One unfinished notification of a kind per person per poll.
CREATE UNIQUE INDEX notification_deliveries_open
    ON private.notification_deliveries (recipient_id, poll_id, kind) WHERE finished_at IS NULL;
CREATE INDEX notification_deliveries_history
    ON private.notification_deliveries (recipient_id, finished_at);
CREATE INDEX notification_deliveries_poll ON private.notification_deliveries (poll_id);

ALTER TABLE private.notification_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.notification_policy ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.push_devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.response_announcements ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.announced_participants ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.poll_final_choices ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.poll_mutes ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.notification_deliveries ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.notification_settings, private.notification_policy, private.push_devices,
    private.response_announcements, private.announced_participants, private.poll_final_choices,
    private.poll_mutes, private.notification_deliveries FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Helpers.
-- ---------------------------------------------------------------------------
-- The only clock these functions read, so tests can replace it.
CREATE FUNCTION private.notification_now()
RETURNS TIMESTAMPTZ
LANGUAGE sql STABLE
SET search_path = ''
AS $$ SELECT now(); $$;

-- One hash per answered option, so answers can be compared without keeping a
-- second copy. Comments are left out: a comment alone is not announced.
CREATE FUNCTION private.answer_fingerprint(p_participant UUID)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT COALESCE(jsonb_object_agg(ar.time_option_id, md5(jsonb_build_array(ar.status, ar.note)::text)), '{}')
    FROM public.availability_responses ar WHERE ar.participant_id = p_participant;
$$;

-- Answers that differ from what the organizer was last told and changed after
-- p_since. The organizer's own answers are never news.
CREATE FUNCTION private.unannounced_answers(p_poll UUID, p_since TIMESTAMPTZ)
RETURNS TABLE (participant_id UUID, user_id UUID, name TEXT, pending_since TIMESTAMPTZ,
    changed_at TIMESTAMPTZ, fingerprint JSONB, is_update BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT pp.id, pp.user_id, COALESCE(pr.display_name, pp.anonymous_name), ra.pending_since,
           ra.changed_at, f.current, ra.announced IS NOT NULL OR ap.user_id IS NOT NULL
    FROM public.poll_participants pp
    JOIN public.polls p ON p.id = pp.poll_id
    JOIN private.response_announcements ra ON ra.participant_id = pp.id
    LEFT JOIN public.profiles pr ON pr.id = pp.user_id
    LEFT JOIN private.announced_participants ap ON ap.poll_id = p.id AND ap.user_id = pp.user_id
    CROSS JOIN LATERAL (SELECT private.answer_fingerprint(pp.id) AS current) f
    WHERE pp.poll_id = p_poll AND pp.user_id IS DISTINCT FROM p.creator_id
      AND ra.changed_at > p_since AND f.current <> '{}'
      -- An option the organizer removed takes its answers along. That is not news.
      AND f.current IS DISTINCT FROM (
          SELECT jsonb_object_agg(a.key, a.value) FROM jsonb_each(ra.announced) a
          WHERE EXISTS (SELECT 1 FROM public.poll_time_options pto WHERE pto.id = a.key::uuid));
$$;

-- Names and titles are written by other people and shown on a lock screen: one
-- line, no control or direction characters, bounded length.
CREATE FUNCTION private.notification_text(p_text TEXT, p_fallback TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
    SELECT CASE WHEN t.clean = '' THEN p_fallback
                WHEN char_length(t.clean) > 40 THEN rtrim(left(t.clean, 39)) || '…'
                ELSE t.clean END
    FROM (SELECT btrim(regexp_replace(COALESCE(p_text, ''),
        '[\s[:cntrl:]\u200B\u200E\u200F\u2028-\u202E\u2060-\u2069\uFEFF]+', ' ', 'g')) AS clean) t;
$$;

-- ---------------------------------------------------------------------------
-- Recording changes.
-- ---------------------------------------------------------------------------
-- participant_response_state already changes once per persisted answer change.
CREATE FUNCTION private.note_answers_changed()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_now TIMESTAMPTZ := private.notification_now();
BEGIN
    INSERT INTO private.response_announcements AS ra (participant_id, pending_since, changed_at)
    VALUES (NEW.participant_id, v_now, v_now)
    ON CONFLICT (participant_id) DO UPDATE SET changed_at = v_now,
        -- A run ends once nothing has changed for the longest wait, so an old
        -- change that was never news doesn't rush the next one.
        pending_since = CASE WHEN ra.changed_at > v_now - (SELECT pol.settle_at_most
            FROM private.notification_policy pol WHERE pol.kind = 'responses') THEN ra.pending_since ELSE v_now END;
    RETURN NULL;
END;
$$;
CREATE TRIGGER response_state_note_change
    AFTER INSERT OR UPDATE ON private.participant_response_state
    FOR EACH ROW EXECUTE FUNCTION private.note_answers_changed();

-- Deleting an account rewrites the notes and comment it leaves behind. Fires
-- after participants_90_bump_version_comment, whose change it settles.
CREATE FUNCTION private.settle_deleted_account_answers()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    UPDATE private.response_announcements ra
    SET announced = private.answer_fingerprint(NEW.id), pending_since = NULL, changed_at = NULL
    WHERE ra.participant_id = NEW.id;
    RETURN NULL;
END;
$$;
CREATE TRIGGER participants_95_settle_deleted_account
    AFTER UPDATE OF user_id ON public.poll_participants
    FOR EACH ROW WHEN (OLD.user_id IS NOT NULL AND NEW.user_id IS NULL)
    EXECUTE FUNCTION private.settle_deleted_account_answers();

-- Closing again with the same day counts too: people who joined in between
-- haven't heard it, and everyone else is skipped by comparison.
CREATE FUNCTION private.note_final_choice()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    INSERT INTO private.poll_final_choices (poll_id, chosen_at) VALUES (NEW.id, private.notification_now())
    ON CONFLICT (poll_id) DO UPDATE SET chosen_at = EXCLUDED.chosen_at;
    RETURN NULL;
END;
$$;
CREATE TRIGGER polls_90_note_final_choice
    AFTER UPDATE OF status, selected_start_time, selected_end_time ON public.polls
    FOR EACH ROW WHEN (NEW.status = 'closed' AND NEW.selected_start_time IS NOT NULL
        AND (OLD.status, OLD.selected_start_time, OLD.selected_end_time)
            IS DISTINCT FROM (NEW.status, NEW.selected_start_time, NEW.selected_end_time))
    EXECUTE FUNCTION private.note_final_choice();

-- ---------------------------------------------------------------------------
-- What is due now.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.notification_candidates()
RETURNS TABLE (kind private.notification_kind, poll_id UUID, recipient_id UUID, occurrence TEXT,
    is_update BOOLEAN, priority SMALLINT)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    WITH clock AS (
        SELECT private.notification_now() AS moment
    ), recipient AS (
        SELECT DISTINCT ON (d.user_id) d.user_id, d.time_zone
        FROM private.push_devices d CROSS JOIN private.notification_settings s
        WHERE s.enabled AND (s.tester_ids IS NULL OR d.user_id = ANY (s.tester_ids))
          AND private.calendar_session_active(d.user_id, d.session_id)
        ORDER BY d.user_id, d.registered_at DESC, d.id
    ), unanswered AS (
        -- Members of open polls who have answered nothing, organizers aside.
        SELECT pp.poll_id, pp.user_id, pp.created_at AS joined_at, p.closes_at, due.due_date,
               (due.due_date - 1 + s.closing_reminder_at) AT TIME ZONE r.time_zone AS remind_at
        FROM public.poll_participants pp
        JOIN recipient r ON r.user_id = pp.user_id
        JOIN public.polls p ON p.id = pp.poll_id
        CROSS JOIN clock CROSS JOIN private.notification_settings s
        -- A deadline is the midnight that ends the due date.
        CROSS JOIN LATERAL (
            SELECT ((p.closes_at - interval '1 second') AT TIME ZONE r.time_zone)::date AS due_date) due
        WHERE p.status = 'active' AND (p.closes_at IS NULL OR p.closes_at > clock.moment)
          AND p.creator_id <> pp.user_id
          AND NOT EXISTS (SELECT 1 FROM public.availability_responses ar WHERE ar.participant_id = pp.id)
    ), found AS (
        SELECT pol.kind, p.id AS poll_id, p.creator_id AS recipient_id, news.occurrence, news.is_update
        FROM private.notification_policy pol CROSS JOIN clock
        JOIN public.polls p ON p.status = 'active' AND (p.closes_at IS NULL OR p.closes_at > clock.moment)
        JOIN recipient r ON r.user_id = p.creator_id
        CROSS JOIN LATERAL (
            SELECT min(u.pending_since) AS first_at, max(u.changed_at) AS last_at, bool_and(u.is_update) AS is_update,
                   md5(string_agg(u.participant_id::text || u.fingerprint::text, ',' ORDER BY u.participant_id)) AS occurrence
            FROM private.unannounced_answers(p.id, clock.moment - pol.valid_for) u
        ) news
        WHERE pol.kind = 'responses'
          AND (news.last_at <= clock.moment - pol.settle_after OR news.first_at <= clock.moment - pol.settle_at_most)

        UNION ALL
        SELECT pol.kind, p.id, p.creator_id,
               ((p.closes_at - interval '1 second') AT TIME ZONE r.time_zone)::date::text, false
        FROM private.notification_policy pol CROSS JOIN clock
        JOIN public.polls p ON p.status = 'active' AND p.selected_start_time IS NULL
            AND p.closes_at <= clock.moment - pol.settle_after
            AND p.closes_at > clock.moment - pol.settle_after - pol.valid_for
        JOIN recipient r ON r.user_id = p.creator_id
        WHERE pol.kind = 'deadline_passed'

        UNION ALL
        SELECT pol.kind, u.poll_id, u.user_id, 'joined', false
        FROM private.notification_policy pol CROSS JOIN clock CROSS JOIN unanswered u
        WHERE pol.kind = 'join_reminder'
          AND u.joined_at <= clock.moment - pol.settle_after
          AND u.joined_at > clock.moment - pol.settle_after - pol.valid_for
          -- The closing reminder says more. Don't send both within a day, or this
          -- one after it when the deadline has moved.
          AND (u.closes_at IS NULL OR u.remind_at > clock.moment + interval '24 hours')
          AND NOT EXISTS (SELECT 1 FROM private.notification_deliveries d
                          WHERE d.recipient_id = u.user_id AND d.poll_id = u.poll_id AND d.kind = 'closing_reminder')

        UNION ALL
        SELECT pol.kind, u.poll_id, u.user_id, u.due_date::text, false
        FROM private.notification_policy pol CROSS JOIN clock CROSS JOIN unanswered u
        CROSS JOIN private.notification_settings s
        WHERE pol.kind = 'closing_reminder'
          AND u.remind_at <= clock.moment - pol.settle_after
          AND u.remind_at > clock.moment - pol.settle_after - pol.valid_for
          AND u.joined_at <= u.remind_at - s.closing_reminder_min_membership

        UNION ALL
        SELECT pol.kind, p.id, pp.user_id, choice.occurrence, told.occurrence IS NOT NULL
        FROM private.notification_policy pol CROSS JOIN clock
        JOIN private.poll_final_choices c ON c.chosen_at <= clock.moment - pol.settle_after
            AND c.chosen_at > clock.moment - pol.settle_after - pol.valid_for
        JOIN public.polls p ON p.id = c.poll_id AND p.status = 'closed' AND p.selected_end_time > clock.moment
        JOIN public.poll_participants pp ON pp.poll_id = p.id AND pp.user_id <> p.creator_id
        JOIN recipient r ON r.user_id = pp.user_id
        CROSS JOIN LATERAL (SELECT extract(epoch FROM p.selected_start_time)::text || '/'
            || extract(epoch FROM p.selected_end_time)::text AS occurrence) choice
        LEFT JOIN LATERAL (
            SELECT d.occurrence FROM private.notification_deliveries d
            WHERE d.recipient_id = pp.user_id AND d.poll_id = p.id AND d.kind = pol.kind AND d.outcome = 'sent'
            ORDER BY d.finished_at DESC LIMIT 1
        ) told ON true
        WHERE pol.kind = 'final_day' AND told.occurrence IS DISTINCT FROM choice.occurrence
    ), allowed AS (
        SELECT f.*, pol.priority, pol.counts_toward_ceiling,
               row_number() OVER (PARTITION BY f.recipient_id, pol.counts_toward_ceiling
                   ORDER BY pol.priority, f.poll_id) AS place
        FROM found f
        CROSS JOIN clock CROSS JOIN private.notification_settings s
        JOIN private.notification_policy pol ON pol.kind = f.kind
        JOIN recipient r ON r.user_id = f.recipient_id
        JOIN public.profiles pr ON pr.id = f.recipient_id
        CROSS JOIN LATERAL (
            SELECT count(*)::int AS times, max(d.finished_at) AS last_at,
                   COALESCE(bool_or(d.outcome = 'sent' AND d.occurrence = f.occurrence), false) AS said
            FROM private.notification_deliveries d
            WHERE d.recipient_id = f.recipient_id AND d.poll_id = f.poll_id AND d.kind = f.kind
              AND d.finished_at IS NOT NULL
        ) past
        WHERE CASE f.kind
                WHEN 'responses' THEN pr.notify_responses
                WHEN 'deadline_passed' THEN pr.notify_responses
                WHEN 'join_reminder' THEN pr.notify_reminders
                WHEN 'closing_reminder' THEN pr.notify_reminders
                WHEN 'final_day' THEN pr.notify_final_day
              END
          AND NOT EXISTS (SELECT 1 FROM private.poll_mutes m
                          WHERE m.user_id = f.recipient_id AND m.poll_id = f.poll_id)
          AND (NOT pol.daytime_only OR (
              (clock.moment AT TIME ZONE r.time_zone)::time >= s.day_start
              AND (clock.moment AT TIME ZONE r.time_zone)::time < s.day_end))
          -- An empty repeat_after yields NULL here, which is never due again.
          AND (past.times = 0 OR past.last_at + GREATEST(
              pol.repeat_after[LEAST(past.times, cardinality(pol.repeat_after))],
              CASE WHEN f.is_update THEN pol.update_repeat_after END) <= clock.moment)
          -- Answers and final days were already compared with what was last said,
          -- and either can return to an earlier value and be news again.
          AND (f.kind IN ('responses', 'final_day') OR NOT past.said)
          AND NOT EXISTS (SELECT 1 FROM private.notification_deliveries o
                          WHERE o.recipient_id = f.recipient_id AND o.poll_id = f.poll_id AND o.kind = f.kind
                            AND o.finished_at IS NULL AND o.available_at > clock.moment)
    )
    SELECT a.kind, a.poll_id, a.recipient_id, a.occurrence, a.is_update, a.priority
    FROM allowed a CROSS JOIN clock CROSS JOIN private.notification_settings s
    WHERE NOT a.counts_toward_ceiling OR a.place + (
        SELECT count(*) FROM private.notification_deliveries d
        JOIN private.notification_policy pol ON pol.kind = d.kind AND pol.counts_toward_ceiling
        WHERE d.recipient_id = a.recipient_id
          AND (d.finished_at > clock.moment - s.ceiling_window
               OR (d.finished_at IS NULL AND d.available_at > clock.moment))
    ) <= s.ceiling;
$$;

-- Lets the schedule skip calling the worker when there is nothing to send.
CREATE FUNCTION private.notifications_due()
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$ SELECT EXISTS (SELECT 1 FROM private.notification_candidates()); $$;

-- ---------------------------------------------------------------------------
-- Claiming and completing.
-- ---------------------------------------------------------------------------
-- The facts a message is written from, read when it is claimed.
CREATE FUNCTION private.notification_facts(
    p_kind private.notification_kind, p_poll UUID, p_is_update BOOLEAN, p_since TIMESTAMPTZ)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT CASE p_kind
        WHEN 'responses' THEN (
            SELECT jsonb_build_object(
                'lead_name', private.notification_text(
                    (array_agg(u.name ORDER BY u.is_update, u.changed_at DESC, u.participant_id))[1], 'Someone'),
                'new_count', count(*) FILTER (WHERE NOT u.is_update),
                'updated_count', count(*) FILTER (WHERE u.is_update))
            FROM private.unannounced_answers(p_poll, p_since) u)
        WHEN 'deadline_passed' THEN (
            SELECT jsonb_build_object(
                'answered_count', count(*) FILTER (WHERE EXISTS (
                    SELECT 1 FROM public.availability_responses ar WHERE ar.participant_id = pp.id)),
                'participant_count', count(*))
            FROM public.poll_participants pp WHERE pp.poll_id = p_poll)
        WHEN 'final_day' THEN (
            SELECT jsonb_build_object('start_time', p.selected_start_time, 'time_zone', p.timezone,
                'changed', p_is_update, 'is_all_day', COALESCE((
                    SELECT bool_or(pto.is_all_day) FROM public.poll_time_options pto WHERE pto.poll_id = p.id
                      AND pto.start_time = p.selected_start_time AND pto.end_time = p.selected_end_time), false))
            FROM public.polls p WHERE p.id = p_poll)
        ELSE '{}'::jsonb
    END;
$$;

CREATE FUNCTION private.finish_notification(p_delivery UUID, p_outcome TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_done private.notification_deliveries;
BEGIN
    SELECT * INTO STRICT v_done FROM private.notification_deliveries d WHERE d.id = p_delivery;
    UPDATE private.notification_deliveries d
    SET outcome = p_outcome, finished_at = private.notification_now(), lease_id = NULL,
        announces = '[]', leased_devices = '{}'
    WHERE d.id = p_delivery;
    IF p_outcome = 'sent' THEN
        UPDATE private.response_announcements ra
        SET announced = a.value -> 'fingerprint',
            -- Only the claimed change is settled. A later one stays pending, even
            -- if its transaction began before the claim.
            pending_since = CASE WHEN ra.changed_at <> (a.value ->> 'changed_at')::timestamptz THEN ra.changed_at END,
            changed_at = CASE WHEN ra.changed_at <> (a.value ->> 'changed_at')::timestamptz THEN ra.changed_at END
        FROM jsonb_array_elements(v_done.announces) a
        WHERE ra.participant_id = (a.value ->> 'participant_id')::uuid;
        INSERT INTO private.announced_participants (poll_id, user_id)
        SELECT v_done.poll_id, pr.id FROM jsonb_array_elements(v_done.announces) a
        JOIN public.profiles pr ON pr.id = (a.value ->> 'user_id')::uuid
        WHERE v_done.poll_id IS NOT NULL
        ON CONFLICT DO NOTHING;
    END IF;
END;
$$;

CREATE FUNCTION private.claim_notifications(p_limit INTEGER)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_settings private.notification_settings;
    v_now TIMESTAMPTZ;
    v_since TIMESTAMPTZ;
    v_due RECORD;
    v_claimed private.notification_deliveries;
    v_result JSONB := '[]';
BEGIN
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'limit must be between 1 and 100' USING ERRCODE = '22023';
    END IF;
    -- One claim at a time: the next one sees these leases before it looks.
    SELECT * INTO STRICT v_settings FROM private.notification_settings FOR UPDATE;
    IF NOT v_settings.enabled THEN RETURN v_result; END IF;
    v_now := private.notification_now();
    SELECT v_now - pol.valid_for INTO STRICT v_since
    FROM private.notification_policy pol WHERE pol.kind = 'responses';

    -- Close work that won't be retried: the worker died on its last attempt, or
    -- the news changed after some devices had shown it. The second one counts as
    -- told, so what replaces it is spaced and worded as a change.
    PERFORM private.finish_notification(d.id, CASE WHEN d.delivered_devices = '{}' THEN 'failed' ELSE 'sent' END)
    FROM private.notification_deliveries d
    WHERE d.finished_at IS NULL AND d.available_at <= v_now
      AND (d.attempts >= v_settings.max_attempts OR (d.delivered_devices <> '{}'
          AND (d.recipient_id, d.poll_id, d.kind, d.occurrence) NOT IN (
              SELECT c.recipient_id, c.poll_id, c.kind, c.occurrence FROM private.notification_candidates() c)));

    -- History is needed while a poll can still notify anyone, and for the ceiling.
    DELETE FROM private.notification_deliveries d
    WHERE COALESCE(d.finished_at, d.available_at) < v_now - interval '30 days'
      AND NOT EXISTS (SELECT 1 FROM public.polls p WHERE p.id = d.poll_id AND p.status = 'active'
          AND (p.closes_at IS NULL OR p.closes_at > v_now - interval '30 days'));

    FOR v_due IN
        SELECT * FROM private.notification_candidates() c
        ORDER BY c.priority, c.poll_id, c.recipient_id LIMIT p_limit
    LOOP
        INSERT INTO private.notification_deliveries AS d
            (kind, poll_id, recipient_id, occurrence, lease_id, claimed_at, available_at, announces, leased_devices)
        VALUES (v_due.kind, v_due.poll_id, v_due.recipient_id, v_due.occurrence,
            gen_random_uuid(), v_now, v_now + interval '90 seconds',
            CASE WHEN v_due.kind IN ('responses', 'deadline_passed') THEN COALESCE((
                SELECT jsonb_agg(jsonb_build_object('participant_id', u.participant_id, 'user_id', u.user_id,
                    'fingerprint', u.fingerprint, 'changed_at', u.changed_at))
                FROM private.unannounced_answers(v_due.poll_id, v_since) u), '[]') ELSE '[]' END,
            ARRAY(SELECT pd.id FROM private.push_devices pd WHERE pd.user_id = v_due.recipient_id
                AND private.calendar_session_active(pd.user_id, pd.session_id) ORDER BY pd.id))
        ON CONFLICT (recipient_id, poll_id, kind) WHERE finished_at IS NULL DO UPDATE SET
            lease_id = EXCLUDED.lease_id, claimed_at = EXCLUDED.claimed_at, available_at = EXCLUDED.available_at,
            announces = EXCLUDED.announces, occurrence = EXCLUDED.occurrence, attempts = d.attempts + 1,
            -- Devices that already showed this news don't show it again.
            leased_devices = ARRAY(
                SELECT x FROM unnest(EXCLUDED.leased_devices) x WHERE x <> ALL (d.delivered_devices))
        RETURNING * INTO v_claimed;

        v_result := v_result || (
            SELECT jsonb_build_object(
                'id', v_claimed.id, 'lease_id', v_claimed.lease_id, 'kind', v_claimed.kind,
                'poll_id', v_claimed.poll_id, 'recipient_id', v_claimed.recipient_id,
                'poll_title', private.notification_text(p.title, 'Your poll'),
                'expires_at', LEAST(v_now + interval '1 day', CASE
                    WHEN v_due.kind IN ('join_reminder', 'closing_reminder') THEN p.closes_at
                    WHEN v_due.kind = 'final_day' THEN p.selected_end_time END),
                'facts', private.notification_facts(v_due.kind, p.id, v_due.is_update, v_since),
                'devices', COALESCE((
                    SELECT jsonb_agg(jsonb_build_object('id', pd.id, 'environment', pd.environment, 'token', pd.token)
                        ORDER BY pd.id)
                    FROM private.push_devices pd WHERE pd.id = ANY (v_claimed.leased_devices)), '[]'))
            FROM public.polls p WHERE p.id = v_claimed.poll_id);
    END LOOP;
    RETURN v_result;
END;
$$;

-- Reports one claimed notification. Leased devices in neither list are retried.
-- p_counts is false when no device was tried, as when the worker is misconfigured.
CREATE FUNCTION private.complete_notification(
    p_delivery UUID, p_lease UUID, p_delivered UUID[], p_invalid UUID[],
    p_code TEXT, p_retry_after INTEGER, p_counts BOOLEAN)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_job private.notification_deliveries;
    v_remaining UUID[];
    v_attempts INTEGER;
BEGIN
    SELECT * INTO v_job FROM private.notification_deliveries d WHERE d.id = p_delivery FOR UPDATE;
    IF NOT FOUND OR p_lease IS NULL OR v_job.lease_id IS DISTINCT FROM p_lease THEN RETURN 'stale'; END IF;

    -- A device registered again after the claim has proved its token works.
    DELETE FROM private.push_devices pd
    WHERE pd.id = ANY (p_invalid) AND pd.id = ANY (v_job.leased_devices) AND pd.registered_at <= v_job.claimed_at;

    v_remaining := ARRAY(SELECT x FROM unnest(v_job.leased_devices) x
                         WHERE x <> ALL (p_delivered) AND x <> ALL (p_invalid));
    v_attempts := v_job.attempts - CASE WHEN p_counts THEN 0 ELSE 1 END;
    UPDATE private.notification_deliveries d
    SET delivered_devices = ARRAY(SELECT DISTINCT x FROM unnest(d.delivered_devices || p_delivered) x),
        last_error_code = left(p_code, 80), attempts = v_attempts, lease_id = NULL,
        available_at = private.notification_now() + make_interval(secs => GREATEST(30, LEAST(3600,
            COALESCE(p_retry_after, 60) * power(2, GREATEST(v_attempts - 1, 0)))))
    WHERE d.id = v_job.id RETURNING * INTO v_job;

    IF v_remaining <> '{}' AND v_attempts < (SELECT s.max_attempts FROM private.notification_settings s) THEN
        RETURN 'retry';
    ELSIF v_job.delivered_devices <> '{}' THEN
        PERFORM private.finish_notification(v_job.id, 'sent');
        RETURN 'sent';
    ELSIF v_remaining <> '{}' THEN
        PERFORM private.finish_notification(v_job.id, 'failed');
        RETURN 'failed';
    END IF;
    -- Every device was gone, so nobody was told anything.
    DELETE FROM private.notification_deliveries d WHERE d.id = v_job.id;
    RETURN 'no_devices';
END;
$$;

CREATE FUNCTION private.notification_provider_token(p_key TEXT, p_token TEXT, p_issued_at TIMESTAMPTZ)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF p_token IS NOT NULL THEN
        UPDATE private.notification_settings
        SET provider_key = p_key, provider_token = p_token, provider_token_issued_at = p_issued_at
        WHERE singleton;
    END IF;
    RETURN (SELECT jsonb_build_object('token', s.provider_token, 'issued_at', s.provider_token_issued_at)
            FROM private.notification_settings s WHERE s.provider_key = p_key);
END;
$$;

-- Narrow service-only repository, like billing_admin.
CREATE FUNCTION public.notification_admin(p_action TEXT, p_data JSONB DEFAULT '{}')
RETURNS JSONB
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
    CASE p_action
    WHEN 'claim' THEN
        RETURN private.claim_notifications((p_data ->> 'limit')::int);
    WHEN 'complete' THEN
        RETURN to_jsonb(private.complete_notification(
            (p_data ->> 'id')::uuid, (p_data ->> 'lease_id')::uuid,
            ARRAY(SELECT jsonb_array_elements_text(p_data -> 'delivered')::uuid),
            ARRAY(SELECT jsonb_array_elements_text(p_data -> 'invalid')::uuid),
            p_data ->> 'code', (p_data ->> 'retry_after')::int, COALESCE((p_data ->> 'counts')::boolean, true)));
    WHEN 'provider_token' THEN
        RETURN private.notification_provider_token(
            p_data ->> 'key', p_data ->> 'token', (p_data ->> 'issued_at')::timestamptz);
    ELSE
        RAISE EXCEPTION 'unknown_notification_action';
    END CASE;
END;
$$;

REVOKE ALL ON FUNCTION private.notification_now(), private.answer_fingerprint(UUID),
    private.unannounced_answers(UUID, TIMESTAMPTZ), private.notification_text(TEXT, TEXT),
    private.note_answers_changed(), private.settle_deleted_account_answers(), private.note_final_choice(),
    private.notification_candidates(), private.notifications_due(),
    private.notification_facts(private.notification_kind, UUID, BOOLEAN, TIMESTAMPTZ),
    private.finish_notification(UUID, TEXT), private.claim_notifications(INTEGER),
    private.complete_notification(UUID, UUID, UUID[], UUID[], TEXT, INTEGER, BOOLEAN),
    private.notification_provider_token(TEXT, TEXT, TIMESTAMPTZ),
    public.notification_admin(TEXT, JSONB) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.claim_notifications(INTEGER),
    private.complete_notification(UUID, UUID, UUID[], UUID[], TEXT, INTEGER, BOOLEAN),
    private.notification_provider_token(TEXT, TEXT, TIMESTAMPTZ),
    public.notification_admin(TEXT, JSONB) TO service_role;

-- ---------------------------------------------------------------------------
-- Client commands.
-- ---------------------------------------------------------------------------
-- The account and session come from the verified token. Registering moves a
-- device to the account now signed in on it.
CREATE FUNCTION poll_private.register_push_device(p_token TEXT, p_environment TEXT, p_time_zone TEXT)
RETURNS VOID
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller UUID := auth.uid();
    v_session UUID := (auth.jwt() ->> 'session_id')::uuid;
BEGIN
    IF v_caller IS NULL OR v_session IS NULL OR NOT private.calendar_session_active(v_caller, v_session) THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
    END IF;
    IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64,200}$'
        OR p_environment IS NULL OR p_environment NOT IN ('production', 'sandbox')
        OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names z WHERE z.name = p_time_zone) THEN
        RAISE EXCEPTION 'Invalid device registration' USING ERRCODE = '22023';
    END IF;
    INSERT INTO private.push_devices AS d (platform, environment, token, user_id, session_id, time_zone, registered_at)
    VALUES ('ios', p_environment, p_token, v_caller, v_session, p_time_zone, private.notification_now())
    ON CONFLICT (platform, environment, token) DO UPDATE SET user_id = EXCLUDED.user_id,
        session_id = EXCLUDED.session_id, time_zone = EXCLUDED.time_zone, registered_at = EXCLUDED.registered_at;
    -- Bounds what one account can store and one notification can fan out to.
    DELETE FROM private.push_devices d WHERE d.user_id = v_caller AND d.id NOT IN (
        SELECT k.id FROM private.push_devices k WHERE k.user_id = v_caller
        ORDER BY k.registered_at DESC, (k.token = p_token) DESC, k.id LIMIT 10);
END;
$$;

CREATE FUNCTION poll_private.set_poll_muted(p_poll UUID, p_muted BOOLEAN)
RETURNS BOOLEAN
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller UUID := auth.uid();
BEGIN
    IF v_caller IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
    END IF;
    IF p_muted IS NULL THEN
        RAISE EXCEPTION 'muted is required' USING ERRCODE = '22023';
    END IF;
    IF NOT p_muted THEN
        DELETE FROM private.poll_mutes m WHERE m.user_id = v_caller AND m.poll_id = p_poll;
        RETURN false;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.polls p WHERE p.id = p_poll AND p.creator_id = v_caller)
        AND NOT poll_private.is_poll_participant(p_poll) THEN
        RAISE EXCEPTION 'Poll access denied' USING ERRCODE = '42501';
    END IF;
    INSERT INTO private.poll_mutes (user_id, poll_id) VALUES (v_caller, p_poll) ON CONFLICT DO NOTHING;
    RETURN true;
END;
$$;

CREATE FUNCTION poll_private.is_poll_muted(p_poll UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (SELECT 1 FROM private.poll_mutes m
                   WHERE m.user_id = (SELECT auth.uid()) AND m.poll_id = p_poll);
$$;

CREATE FUNCTION public.register_push_device(device_token TEXT, environment TEXT, time_zone TEXT)
RETURNS VOID
LANGUAGE sql VOLATILE SECURITY INVOKER
SET search_path = ''
AS $$ SELECT poll_private.register_push_device(device_token, environment, time_zone); $$;

CREATE FUNCTION public.set_poll_muted(poll_uuid UUID, muted BOOLEAN)
RETURNS BOOLEAN
LANGUAGE sql VOLATILE SECURITY INVOKER
SET search_path = ''
AS $$ SELECT poll_private.set_poll_muted(poll_uuid, muted); $$;

CREATE FUNCTION public.is_poll_muted(poll_uuid UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = ''
AS $$ SELECT poll_private.is_poll_muted(poll_uuid); $$;

REVOKE ALL ON FUNCTION poll_private.register_push_device(TEXT, TEXT, TEXT),
    poll_private.set_poll_muted(UUID, BOOLEAN), poll_private.is_poll_muted(UUID),
    public.register_push_device(TEXT, TEXT, TEXT), public.set_poll_muted(UUID, BOOLEAN),
    public.is_poll_muted(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION poll_private.register_push_device(TEXT, TEXT, TEXT),
    poll_private.set_poll_muted(UUID, BOOLEAN), poll_private.is_poll_muted(UUID),
    public.register_push_device(TEXT, TEXT, TEXT), public.set_poll_muted(UUID, BOOLEAN),
    public.is_poll_muted(UUID) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Answers saved before this migration are old news.
-- ---------------------------------------------------------------------------
INSERT INTO private.response_announcements (participant_id, announced)
SELECT a.participant_id, private.answer_fingerprint(a.participant_id)
FROM (SELECT DISTINCT ar.participant_id FROM public.availability_responses ar) a;
INSERT INTO private.announced_participants (poll_id, user_id)
SELECT DISTINCT pp.poll_id, pp.user_id FROM public.poll_participants pp
JOIN private.response_announcements ra ON ra.participant_id = pp.id
WHERE pp.user_id IS NOT NULL;

COMMIT;
