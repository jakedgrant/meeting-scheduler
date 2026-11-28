-- Leaving a poll. A participant removes their own membership from an open poll.
--
-- * Leaving deletes the participant row. Foreign keys cascade to its
--   availability responses, response version state, stored save results and,
--   for a guest, the private credential and contact email. The comment lives on
--   the row. Merge-audit rows naming it as participant or survivor, and legacy
--   cross-poll responses quarantined by 20261023000544, are erased here too, so
--   nothing the participant submitted is kept.
-- * Only open polls (active, closes_at unset or in the future) can be left.
--   Leaving changes who answered, so it follows the response-write rule and
--   serializes with close/finalize on the poll row lock.
-- * Members are resolved from auth.uid(); clients also send the membership they
--   are showing, so a stale screen cannot remove a newer membership. Leaving
--   again after a successful leave returns left = false in any poll state, so a
--   leave whose reply was lost can be retried. Guests present participant_uuid
--   and their capability. The capability is deleted with the row, so a guest
--   retry gets Guest access denied and the client discards the capability.
-- * The poll owner can leave their own poll as a participant. They still own
--   the poll.
BEGIN;

CREATE FUNCTION poll_private.leave_poll(p_poll UUID, p_participant UUID, p_guest_token TEXT)
RETURNS JSON
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_participant UUID;
BEGIN
    IF p_guest_token IS NULL THEN
        IF auth.uid() IS NULL THEN
            RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
        END IF;
        SELECT pp.id INTO v_participant FROM public.poll_participants pp
        WHERE pp.poll_id = p_poll AND pp.user_id = auth.uid();
        IF v_participant IS NULL THEN
            RETURN json_build_object('left', false);
        END IF;
        IF p_participant IS NOT NULL AND p_participant <> v_participant THEN
            RAISE EXCEPTION 'Poll access denied' USING ERRCODE = '42501';
        END IF;
        -- Lock order matches saves and claims: poll, then participant.
        PERFORM 1 FROM public.polls p WHERE p.id = p_poll FOR SHARE;
        PERFORM 1 FROM public.poll_participants pp WHERE pp.id = v_participant FOR UPDATE;
        -- A concurrent leave may have committed while this one waited.
        IF NOT poll_private.owns_participant(v_participant) THEN
            RETURN json_build_object('left', false);
        END IF;
    ELSE
        -- Locks poll, participant, then credential, and verifies after every wait.
        v_participant := poll_private.lock_guest_participant(p_participant, p_guest_token);
        IF poll_private.participant_poll(v_participant) IS DISTINCT FROM p_poll THEN
            RAISE EXCEPTION 'Guest access denied' USING ERRCODE = '42501';
        END IF;
    END IF;

    IF NOT poll_private.lock_open_poll(p_poll) THEN
        RAISE EXCEPTION 'Poll is not accepting changes' USING ERRCODE = '42501';
    END IF;

    DELETE FROM private.participant_merge_audit a
    WHERE a.participant_id = v_participant OR a.survivor_id = v_participant;
    DELETE FROM private.response_invariant_quarantine q
    WHERE q.response ->> 'participant_id' = v_participant::text;
    DELETE FROM public.poll_participants pp WHERE pp.id = v_participant;
    RETURN json_build_object('left', true);
END;
$$;
REVOKE ALL ON FUNCTION poll_private.leave_poll(UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION poll_private.leave_poll(UUID, UUID, TEXT) TO anon, authenticated, service_role;

CREATE FUNCTION public.leave_poll(
    poll_uuid UUID, participant_uuid UUID DEFAULT NULL, guest_token TEXT DEFAULT NULL)
RETURNS JSON
LANGUAGE sql VOLATILE SECURITY INVOKER
SET search_path = ''
AS $$ SELECT poll_private.leave_poll(poll_uuid, participant_uuid, guest_token); $$;
REVOKE ALL ON FUNCTION public.leave_poll(UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.leave_poll(UUID, UUID, TEXT) TO anon, authenticated, service_role;

COMMIT;
