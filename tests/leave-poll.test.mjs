import { PGlite } from '@electric-sql/pglite';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { bootstrapCreationDatabase } from './helpers/creation-database.mjs';

const denied = message => error => error.code === '42501' && (!message || error.message === message);

test('participants leave open polls and take their answers with them', async t => {
  const db = new PGlite();
  t.after(() => db.close());
  const owner = randomUUID(), member = randomUUID(), peer = randomUUID(), late = randomUUID(), outsider = randomUUID();
  const scalar = async (sql, params = []) => (await db.query(sql, params)).rows[0].result;
  const as = async (id, action, role = id ? 'authenticated' : 'anon') => {
    await db.query("SELECT set_config('request.jwt.claim.sub',$1,false)", [id ?? '']);
    await db.query("SELECT set_config('request.jwt.claims',$1,false)", [JSON.stringify({ role, sub: id })]);
    await db.exec(`SET ROLE ${role}`);
    try { return await action(); } finally { await db.exec('RESET ROLE'); }
  };
  const leave = (user, poll, participant = null, token = null) => as(user, () =>
    scalar('SELECT public.leave_poll($1,$2,$3) AS result', [poll, participant, token]));
  const join = (user, poll) => as(user, () => scalar('SELECT public.join_poll($1) AS result', [poll]));
  const joinGuest = (poll, token, name = 'Guest') => as(null, () =>
    scalar('SELECT public.join_poll_as_guest($1,$2,NULL,$3) AS result', [poll, name, token]));
  const save = (user, poll, options, comment, extra = {}) => as(user, () => scalar(
    'SELECT public.save_availability($1,$2,$3,$4,NULL,$5,$6) AS result',
    [poll, extra.requestId ?? randomUUID(),
      JSON.stringify(options.map(id => ({ time_option_id: id, status: 'available', note: 'A note' }))),
      comment, extra.participant ?? null, extra.token ?? null]));
  const count = (sql, params) => scalar(`SELECT count(*)::int AS result FROM ${sql}`, params);
  const newPoll = async () => {
    const id = await scalar(`INSERT INTO public.polls(creator_id,title,status,max_participants)
      VALUES($1,'Leaving','active',3) RETURNING id AS result`, [owner]);
    const options = (await db.query(`INSERT INTO public.poll_time_options(poll_id,start_time,end_time) VALUES
      ($1,'2027-12-01T12:00:00Z','2027-12-01T13:00:00Z'),
      ($1,'2027-12-02T12:00:00Z','2027-12-02T13:00:00Z') RETURNING id`, [id])).rows.map(row => row.id);
    return { id, options };
  };
  const answered = async (user, poll, options) => {
    const { participant } = await join(user, poll);
    await save(user, poll, options, 'My comment');
    return participant.id;
  };
  const leftover = async participant => ({
    participants: await count('public.poll_participants WHERE id=$1', [participant]),
    responses: await count('public.availability_responses WHERE participant_id=$1', [participant]),
    state: await count('private.participant_response_state WHERE participant_id=$1', [participant]),
    saves: await count('private.response_save_requests WHERE participant_id=$1', [participant]),
    credentials: await count('private.participant_guest_credentials WHERE participant_id=$1', [participant]),
    audit: await count('private.participant_merge_audit WHERE participant_id=$1 OR survivor_id=$1', [participant]),
    quarantine: await count("private.response_invariant_quarantine WHERE response->>'participant_id'=$1::text", [participant]),
  });
  const nothingLeft = { participants: 0, responses: 0, state: 0, saves: 0, credentials: 0, audit: 0, quarantine: 0 };

  await bootstrapCreationDatabase(db);
  await db.query('INSERT INTO auth.users(id,email) VALUES($1,$2),($3,$4),($5,$6),($7,$8),($9,$10)',
    [owner, 'owner@test.invalid', member, 'member@test.invalid', peer, 'peer@test.invalid',
      late, 'late@test.invalid', outsider, 'outsider@test.invalid']);

  await t.test('a member who leaves loses every trace of their participation, and peers keep theirs', async () => {
    const poll = await newPoll();
    const mine = await answered(member, poll.id, poll.options);
    const theirs = await answered(peer, poll.id, poll.options);
    await db.query(`INSERT INTO private.participant_merge_audit(survivor_id,participant_id,merge_role,participant,responses)
      VALUES($1,$1,'survivor','{}','[]'),($1,$2,'duplicate','{}','[]')`, [mine, randomUUID()]);
    await db.query(`INSERT INTO private.response_invariant_quarantine(reason,response)
      VALUES('cross_poll',jsonb_build_object('participant_id',$1::uuid)),('cross_poll',jsonb_build_object('participant_id',$2::uuid))`,
      [mine, theirs]);
    assert.equal((await leftover(mine)).audit, 2);
    assert.equal((await leftover(mine)).quarantine, 1);

    assert.deepEqual(await leave(member, poll.id), { left: true });
    assert.deepEqual(await leftover(mine), nothingLeft);
    assert.deepEqual(await leftover(theirs), { ...nothingLeft, participants: 1, responses: 2, state: 1, saves: 1, quarantine: 1 });

    const detail = await as(owner, () => scalar('SELECT public.get_poll_detail($1) AS result', [poll.id]));
    assert.deepEqual(detail.participants.map(p => p.id), [theirs]);
    assert.equal(detail.participant_count, 1);
    await assert.rejects(as(member, () => scalar('SELECT public.get_poll_detail($1) AS result', [poll.id])), denied());
    const list = await as(member, () => scalar('SELECT public.list_poll_summaries(NULL,50,NULL) AS result'));
    assert.ok(!list.items.some(item => item.poll.id === poll.id));
  });

  await t.test('leaving again succeeds without effect in any poll state, including after the poll closes', async () => {
    const poll = await newPoll();
    await answered(member, poll.id, poll.options);
    assert.deepEqual(await leave(member, poll.id), { left: true });
    assert.deepEqual(await leave(member, poll.id), { left: false });
    await db.query("UPDATE public.polls SET status='closed' WHERE id=$1", [poll.id]);
    assert.deepEqual(await leave(member, poll.id), { left: false });
    assert.deepEqual(await leave(outsider, poll.id), { left: false });
    assert.deepEqual(await leave(outsider, randomUUID()), { left: false });
  });

  await t.test('closed, finalized, expired, draft, and archived polls cannot be left', async () => {
    const poll = await newPoll();
    const mine = await answered(member, poll.id, poll.options);
    const before = await leftover(mine);
    const states = [
      "status='closed'",
      `status='closed', selected_start_time='2027-12-01T12:00:00Z', selected_end_time='2027-12-01T13:00:00Z'`,
      "status='active', closes_at=now() - interval '1 minute'",
      "status='draft', closes_at=NULL",
      "status='archived'",
    ];
    for (const state of states) {
      await db.query(`UPDATE public.polls SET ${state} WHERE id=$1`, [poll.id]);
      await assert.rejects(leave(member, poll.id), denied('Poll is not accepting changes'), state);
      assert.deepEqual(await leftover(mine), before, state);
    }
    await db.query("UPDATE public.polls SET status='active', closes_at=now() + interval '1 day', selected_start_time=NULL, selected_end_time=NULL WHERE id=$1", [poll.id]);
    assert.deepEqual(await leave(member, poll.id), { left: true });
  });

  await t.test('the owner can leave as a participant and still owns the poll', async () => {
    const poll = await newPoll();
    const own = await answered(owner, poll.id, poll.options);
    assert.deepEqual(await leave(owner, poll.id), { left: true });
    assert.deepEqual(await leftover(own), nothingLeft);
    const detail = await as(owner, () => scalar('SELECT public.get_poll_detail($1) AS result', [poll.id]));
    assert.equal(detail.poll.creator_id, owner);
    assert.equal(detail.participant_count, 0);
    const list = await as(owner, () => scalar("SELECT public.list_poll_summaries('owner',50,NULL) AS result"));
    assert.ok(list.items.some(item => item.poll.id === poll.id));
  });

  await t.test('a member can only leave as themselves, and only the membership they name', async () => {
    const poll = await newPoll();
    const stale = await answered(member, poll.id, poll.options);
    await leave(member, poll.id, stale);
    const mine = await answered(member, poll.id, poll.options);
    const theirs = await answered(peer, poll.id, poll.options);
    await assert.rejects(leave(member, poll.id, theirs), denied('Poll access denied'));
    // A screen still showing the earlier membership cannot remove the newer one.
    await assert.rejects(leave(member, poll.id, stale), denied('Poll access denied'));
    assert.equal((await leftover(mine)).participants, 1);
    assert.deepEqual(await leave(member, poll.id, mine), { left: true });
    assert.equal((await leftover(theirs)).participants, 1);
    await assert.rejects(leave(null, poll.id), denied('Authentication required'));
    // RLS has no delete policy, so a direct delete of one's own row matches nothing.
    await as(peer, () => db.query('DELETE FROM public.poll_participants WHERE id=$1', [theirs]));
    assert.equal((await leftover(theirs)).participants, 1);
  });

  await t.test('a guest leaves with its capability, which then stops working', async () => {
    const poll = await newPoll();
    const other = await newPoll();
    const token = 'b'.repeat(64);
    const guest = (await joinGuest(poll.id, token)).participant.id;
    await save(null, poll.id, poll.options, 'Guest comment', { participant: guest, token });
    const keeper = 'c'.repeat(64);
    const otherGuest = (await joinGuest(poll.id, keeper, 'Other guest')).participant.id;

    await assert.rejects(leave(null, other.id, guest, token), denied('Guest access denied'));
    await assert.rejects(leave(null, poll.id, otherGuest, token), denied('Guest access denied'));
    await assert.rejects(leave(null, poll.id, null, token), denied('Guest access denied'));
    assert.equal((await leftover(guest)).participants, 1);

    assert.deepEqual(await leave(null, poll.id, guest, token), { left: true });
    assert.deepEqual(await leftover(guest), nothingLeft);
    await assert.rejects(leave(null, poll.id, guest, token), denied('Guest access denied'));
    await assert.rejects(as(null, () => scalar('SELECT public.get_poll_detail_as_guest($1,$2) AS result', [guest, token])),
      denied('Guest access denied'));
    assert.equal((await leftover(otherGuest)).participants, 1);
  });

  await t.test('a guest cannot leave a closed poll, and a signed-in device may leave with a guest capability', async () => {
    const poll = await newPoll();
    const token = 'd'.repeat(64);
    const guest = (await joinGuest(poll.id, token)).participant.id;
    await db.query("UPDATE public.polls SET status='closed' WHERE id=$1", [poll.id]);
    await assert.rejects(leave(null, poll.id, guest, token), denied('Poll is not accepting changes'));
    await db.query("UPDATE public.polls SET status='active' WHERE id=$1", [poll.id]);
    assert.deepEqual(await leave(outsider, poll.id, guest, token), { left: true });
    assert.equal((await leftover(guest)).participants, 0);
  });

  await t.test('a claimed guest row leaves as a membership', async () => {
    const poll = await newPoll();
    const token = 'e'.repeat(64);
    const guest = (await joinGuest(poll.id, token)).participant.id;
    await as(late, () => scalar('SELECT public.claim_guest_participant($1,$2) AS result', [guest, token]));
    await assert.rejects(leave(null, poll.id, guest, token), denied('Guest access denied'));
    assert.deepEqual(await leave(late, poll.id), { left: true });
    assert.deepEqual(await leftover(guest), nothingLeft);
  });

  await t.test('leaving frees a seat, and rejoining starts an empty membership', async () => {
    const poll = await newPoll();
    const mine = await answered(member, poll.id, poll.options);
    await join(peer, poll.id);
    await join(owner, poll.id);
    await assert.rejects(join(late, poll.id), error => error.code === 'P0003');
    await leave(member, poll.id);
    assert.equal((await join(late, poll.id)).created, true);
    await leave(late, poll.id);

    const again = await join(member, poll.id);
    assert.equal(again.created, true);
    assert.notEqual(again.participant.id, mine);
    assert.equal(again.participant.comment, null);
    const snapshot = await as(member, () => scalar('SELECT public.get_availability($1) AS result', [poll.id]));
    assert.deepEqual(snapshot.responses, []);
    assert.equal(snapshot.comment, null);
  });

  await t.test('a save retried after leaving cannot restore the answers', async () => {
    const poll = await newPoll();
    await join(member, poll.id);
    const requestId = randomUUID();
    await save(member, poll.id, poll.options, 'Before leaving', { requestId });
    await leave(member, poll.id);
    await assert.rejects(save(member, poll.id, poll.options, 'Before leaving', { requestId }), denied('Poll access denied'));
    assert.equal(await count('public.poll_participants WHERE poll_id=$1 AND user_id=$2', [poll.id, member]), 0);
  });

  await t.test('the command is granted to every API role and runs as its owner', async () => {
    for (const role of ['anon', 'authenticated', 'service_role']) {
      assert.equal(await scalar("SELECT has_function_privilege($1,'public.leave_poll(uuid,uuid,text)','EXECUTE') AS result", [role]), true);
    }
    assert.equal(await scalar("SELECT has_function_privilege('public','public.leave_poll(uuid,uuid,text)','EXECUTE') AS result"), false);
    assert.equal(await scalar(`SELECT p.prosecdef AS result FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='poll_private' AND p.proname='leave_poll'`), true);
  });
});
