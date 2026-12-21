import { PGlite } from '@electric-sql/pglite';
import assert from 'node:assert/strict';
import { randomBytes, randomUUID } from 'node:crypto';
import test from 'node:test';
import { bootstrapCreationDatabase } from './helpers/creation-database.mjs';

const migration = '20261221220000_notifications.sql';
const zone = 'America/Chicago';
const minute = 60_000, hour = 60 * minute, day = 24 * hour;
const denied = error => error.code === '42501';
const invalid = error => error.code === '22023';
/** A Chicago wall-clock time in March 2027. Daylight saving starts on the 14th. */
const chicago = (date, time) => new Date(`2027-03-${String(date).padStart(2, '0')}T${time}:00-0${date >= 14 ? 5 : 6}:00`);

async function setUp(t) {
  const db = new PGlite();
  t.after(() => db.close());
  const rows = async (sql, params = []) => (await db.query(sql, params)).rows;
  const scalar = async (sql, params = []) => (await rows(sql, params))[0].result;
  const sessions = new Map();
  let now = chicago(1, '12:00');

  const as = async (id, action, role = id ? 'authenticated' : 'anon') => {
    await db.query("SELECT set_config('request.jwt.claim.sub',$1,false)", [id ?? '']);
    await db.query("SELECT set_config('request.jwt.claims',$1,false)",
      [JSON.stringify({ role, sub: id, session_id: sessions.get(id) })]);
    await db.exec(`SET ROLE ${role}`);
    try { return await action(); } finally { await db.exec('RESET ROLE'); }
  };
  const h = {
    db, rows, scalar, as, sessions,
    get now() { return now; },
    async at(moment) {
      now = new Date(moment);
      await db.query("SELECT set_config('test.now',$1,false)", [now.toISOString()]);
    },
    wait: milliseconds => h.at(now.getTime() + milliseconds),
    /** Replaces the one clock the notification functions read. */
    async start(moment = now) {
      await db.exec(`CREATE OR REPLACE FUNCTION private.notification_now() RETURNS TIMESTAMPTZ
        LANGUAGE sql STABLE SET search_path = '' AS $$ SELECT current_setting('test.now')::timestamptz $$;
        UPDATE private.notification_settings SET enabled = true;`);
      await h.at(moment);
    },
    async user(name, { device = true, timeZone = zone } = {}) {
      const id = randomUUID(), session = randomUUID();
      await db.query('INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES($1,$2,$3)',
        [id, `${id}@test.invalid`, JSON.stringify({ full_name: name })]);
      await db.query('INSERT INTO auth.sessions(id,user_id) VALUES($1,$2)', [session, id]);
      sessions.set(id, session);
      if (device) await h.register(id, { timeZone });
      return id;
    },
    async register(id, { token = randomBytes(32).toString('hex'), timeZone = zone, environment = 'production' } = {}) {
      await as(id, () => db.query('SELECT public.register_push_device($1,$2,$3)', [token, environment, timeZone]));
      return token;
    },
    async poll(owner, { title = 'Team dinner', closesAt = null, capacity = 50 } = {}) {
      const id = await scalar(`INSERT INTO public.polls(creator_id,title,status,max_participants,timezone,closes_at)
        VALUES($1,$2,'active',$3,$4,$5) RETURNING id AS result`, [owner, title, capacity, zone, closesAt]);
      const options = (await rows(`INSERT INTO public.poll_time_options(poll_id,start_time,end_time) VALUES
        ($1,'2027-06-01T12:00Z','2027-06-01T13:00Z'),($1,'2027-06-02T12:00Z','2027-06-02T13:00Z'),
        ($1,'2027-06-03T12:00Z','2027-06-03T13:00Z') RETURNING id`, [id])).map(row => row.id);
      return { id, options };
    },
    async join(user, poll) {
      const { participant } = await as(user, () => scalar('SELECT public.join_poll($1) AS result', [poll.id]));
      await db.query('UPDATE public.poll_participants SET created_at=$1 WHERE id=$2', [now.toISOString(), participant.id]);
      return participant.id;
    },
    leave: (user, poll) => as(user, () => scalar('SELECT public.leave_poll($1) AS result', [poll.id])),
    async joinAsGuest(poll, name) {
      const token = randomBytes(32).toString('hex');
      const { participant } = await as(null, () =>
        scalar('SELECT public.join_poll_as_guest($1,$2,NULL,$3) AS result', [poll.id, name, token]));
      return { id: participant.id, token };
    },
    /** Saves one status for every option. */
    answer: (user, poll, status = 'available', { guest, comment = null } = {}) => as(user, () => scalar(
      'SELECT public.save_availability($1,$2,$3,$4,NULL,$5,$6) AS result', [poll.id, randomUUID(),
        JSON.stringify(poll.options.map(id => ({ time_option_id: id, status }))), comment, guest?.id ?? null, guest?.token ?? null])),
    pick: (owner, poll, index) => as(owner, () =>
      scalar('SELECT public.finalize_poll($1,$2) AS result', [poll.id, poll.options[index]])),
    admin: (action, data = {}) => as(null, () =>
      scalar('SELECT public.notification_admin($1,$2) AS result', [action, JSON.stringify(data)]), 'service_role'),
    claim: (limit = 100) => h.admin('claim', { limit }),
    complete: (job, report = {}) => h.admin('complete',
      { id: job.id, lease_id: job.lease_id, delivered: job.devices.map(device => device.id), invalid: [], ...report }),
    /** Sends everything due now. */
    async send() {
      const jobs = await h.claim();
      for (const job of jobs) assert.equal(await h.complete(job), 'sent');
      return jobs.map(job => ({ ...job, sentAt: now }));
    },
    /** Runs the schedule until `end`, and returns what was sent. */
    async runUntil(end, step = 5 * minute) {
      const sent = [];
      while (now < new Date(end)) {
        await h.wait(Math.min(step, new Date(end) - now));
        sent.push(...await h.send());
      }
      return sent;
    },
  };
  return h;
}
const kinds = jobs => jobs.map(job => job.kind);
const ready = async t => { const h = await setUp(t); await bootstrapCreationDatabase(h.db); await h.start(); return h; };

test('answers saved before the migration are never announced as new', async t => {
  const h = await setUp(t);
  let poll, owner, member;
  await bootstrapCreationDatabase(h.db, async name => {
    if (name !== migration) return;
    owner = await h.user('Olive', { device: false });
    member = await h.user('Sam', { device: false });
    poll = await h.poll(owner);
    await h.db.query("INSERT INTO public.poll_participants(poll_id,user_id) VALUES($1,$2)", [poll.id, member]);
    await h.answer(member, poll);
    await h.db.query(`UPDATE public.polls SET selected_start_time='2027-06-01T12:00Z',selected_end_time='2027-06-01T13:00Z'
      WHERE id=$1`, [poll.id]);
  });
  await h.start();
  await h.register(owner);
  await h.register(member);
  assert.deepEqual(await h.runUntil(h.now.getTime() + 2 * day, hour), []);
  await h.answer(member, poll, 'maybe');
  const [job] = await h.runUntil(h.now.getTime() + 15 * minute);
  assert.deepEqual(job.facts, { lead_name: 'Sam', new_count: 0, updated_count: 1 });
});

test('organizers hear about answers in batches', async t => {
  const h = await ready(t);
  const owner = await h.user('Olive'), sam = await h.user('Sam'), ana = await h.user('Ana');

  await t.test('one push covers everyone who answered in a quiet window', async () => {
    const poll = await h.poll(owner);
    await h.join(sam, poll); await h.join(ana, poll);
    await h.answer(sam, poll);
    await h.wait(5 * minute);
    await h.answer(ana, poll);
    assert.deepEqual(await h.runUntil(h.now.getTime() + 9 * minute, minute), []);
    const sent = await h.runUntil(h.now.getTime() + 2 * hour);
    assert.equal(sent.length, 1);
    assert.equal(sent[0].recipient_id, owner);
    assert.equal(sent[0].poll_title, 'Team dinner');
    assert.deepEqual(sent[0].facts, { lead_name: 'Ana', new_count: 2, updated_count: 0 });
  });

  await t.test('steady activity cannot postpone it past thirty minutes', async () => {
    const poll = await h.poll(owner);
    await h.join(sam, poll);
    const start = h.now.getTime(), sent = [];
    for (let i = 0; i < 8; i += 1) {
      await h.answer(sam, poll, i % 2 ? 'maybe' : 'available');
      sent.push(...await h.runUntil(h.now.getTime() + 5 * minute, minute));
    }
    assert.equal(sent.length, 1);
    assert.equal(sent[0].sentAt - start, 30 * minute);
  });

  await t.test('undoing a change, a comment, or an organizer answering sends nothing', async () => {
    const poll = await h.poll(owner);
    await h.join(sam, poll); await h.join(owner, poll);
    await h.answer(sam, poll);
    await h.runUntil(h.now.getTime() + 15 * minute);
    await h.wait(hour);
    await h.answer(sam, poll, 'maybe');
    await h.wait(minute);
    await h.answer(sam, poll);
    await h.answer(sam, poll, 'available', { comment: 'See you there' });
    await h.answer(owner, poll);
    assert.deepEqual(await h.runUntil(h.now.getTime() + 26 * hour, 30 * minute), []);
  });

  await t.test('an answer that returns to an earlier value after being announced is news again', async () => {
    const poll = await h.poll(owner);
    await h.at(chicago(5, '09:00'));
    await h.join(sam, poll);
    await h.answer(sam, poll);
    assert.equal((await h.runUntil(chicago(5, '12:00'))).length, 1);
    await h.answer(sam, poll, 'maybe');
    assert.equal((await h.runUntil(chicago(6, '09:00'))).length, 1);
    await h.answer(sam, poll);
    assert.equal((await h.runUntil(chicago(7, '09:00'))).length, 1);
  });

  await t.test('removing a time option does not look like people changing their answers', async () => {
    const poll = await h.poll(owner);
    await h.at(chicago(8, '09:00'));
    await h.join(sam, poll);
    await h.answer(sam, poll);
    await h.runUntil(chicago(8, '10:00'));
    await h.as(owner, () => h.db.query('DELETE FROM public.poll_time_options WHERE id=$1', [poll.options[2]]));
    assert.deepEqual(await h.runUntil(chicago(9, '20:00'), 30 * minute), []);
  });

  await t.test('answers given overnight arrive together after nine, in the organizer\'s zone', async () => {
    const tokyo = await h.user('Kei', { timeZone: 'Asia/Tokyo' });
    const poll = await h.poll(owner), far = await h.poll(tokyo);
    await h.at(chicago(10, '22:00'));
    for (const target of [poll, far]) { await h.join(sam, target); await h.answer(sam, target); }
    const sent = await h.runUntil(chicago(11, '00:00'));
    await h.join(ana, poll); await h.answer(ana, poll);
    sent.push(...await h.runUntil(chicago(11, '12:00')));
    const mine = sent.filter(job => job.recipient_id === owner), theirs = sent.filter(job => job.recipient_id === tokyo);
    assert.equal(mine.length, 1);
    assert.equal(mine[0].facts.new_count, 2);
    assert.equal(mine[0].sentAt.getTime(), chicago(11, '09:00').getTime());
    assert.equal(theirs.length, 1);
    assert.equal(theirs[0].sentAt.getTime(), chicago(10, '22:10').getTime());
  });

  await t.test('names and titles are cut to one safe line', async () => {
    const poll = await h.poll(owner, { title: `Free\n‮money ${'x'.repeat(100)}` });
    await h.at(chicago(12, '12:00'));
    const guest = await h.joinAsGuest(poll, `Pay now ${'y'.repeat(80)}`);
    await h.answer(null, poll, 'available', { guest });
    const [job] = await h.runUntil(chicago(12, '12:15'));
    assert.match(job.poll_title, /^Free money x{28}…$/);
    assert.match(job.facts.lead_name, /^Pay now y{31}…$/);
  });
});

test('people who have not answered are reminded, and nobody else', async t => {
  const h = await ready(t);
  const owner = await h.user('Olive'), sam = await h.user('Sam'), ana = await h.user('Ana');
  const reminders = async end => (await h.runUntil(end, 15 * minute)).filter(job => job.recipient_id !== owner);

  await t.test('a day after joining, once, unless they answered, left or it closed', async () => {
    await h.at(chicago(2, '14:00'));
    const poll = await h.poll(owner), closed = await h.poll(owner);
    await h.join(owner, poll); await h.join(sam, poll); await h.join(ana, poll);
    const leaver = await h.user('Lee');
    await h.join(leaver, poll); await h.join(sam, closed);
    await h.answer(ana, poll);
    await h.leave(leaver, poll);
    await h.db.query("UPDATE public.polls SET status='closed' WHERE id=$1", [closed.id]);
    const sent = await reminders(chicago(6, '14:00'));
    assert.deepEqual(sent.map(job => [job.kind, job.recipient_id, job.sentAt.getTime()]),
      [['join_reminder', sam, chicago(3, '14:00').getTime()]]);
  });

  await t.test('at ten on the day before the due date, across daylight saving', async () => {
    await h.at(chicago(8, '12:00'));
    // Due by the end of Sunday the 14th, stored as the following midnight.
    const poll = await h.poll(owner, { closesAt: chicago(15, '00:00') });
    await h.join(sam, poll);
    const sent = await reminders(chicago(14, '20:00'));
    assert.deepEqual(kinds(sent), ['join_reminder', 'closing_reminder']);
    assert.equal(sent[1].sentAt.getTime(), chicago(13, '10:00').getTime());
    assert.equal(new Date(sent[1].expires_at).getTime(), chicago(13, '10:00').getTime() + day);
  });

  await t.test('the closing reminder replaces a join reminder due within a day of it', async () => {
    await h.at(chicago(16, '08:00'));
    const poll = await h.poll(owner, { closesAt: chicago(19, '00:00') });
    await h.join(sam, poll);
    assert.deepEqual(kinds(await reminders(chicago(18, '23:00'))), ['closing_reminder']);
  });

  await t.test('someone who joined just before the reminder is left alone', async () => {
    await h.at(chicago(20, '08:00'));
    const poll = await h.poll(owner, { closesAt: chicago(22, '00:00') });
    await h.join(sam, poll);
    assert.deepEqual(await reminders(chicago(21, '23:00')), []);
  });

  await t.test('moving the due date brings one new closing reminder for the new date', async () => {
    await h.at(chicago(22, '12:00'));
    const poll = await h.poll(owner, { closesAt: chicago(25, '00:00') });
    await h.join(sam, poll);
    assert.deepEqual(kinds(await reminders(chicago(23, '20:00'))), ['closing_reminder']);
    await h.as(owner, () => h.db.query('UPDATE public.polls SET closes_at=$1 WHERE id=$2',
      [chicago(29, '00:00').toISOString(), poll.id]));
    const sent = await reminders(chicago(28, '23:00'));
    assert.deepEqual(sent.map(job => [job.kind, job.sentAt.getTime()]),
      [['closing_reminder', chicago(27, '10:00').getTime()]]);
  });
});

test('organizers are told once when the deadline passes without a day', async t => {
  const h = await ready(t);
  const owner = await h.user('Olive'), sam = await h.user('Sam'), ana = await h.user('Ana');
  await h.at(chicago(2, '23:55'));
  const poll = await h.poll(owner, { closesAt: chicago(3, '00:00') });
  const picked = await h.poll(owner, { closesAt: chicago(3, '00:00') });
  await h.join(sam, poll); await h.join(ana, poll);
  await h.answer(sam, poll);
  await h.pick(owner, picked, 0);
  const sent = await h.runUntil(chicago(6, '12:00'));
  // The answer that was still waiting is covered by this one.
  assert.deepEqual(sent.map(job => [job.kind, job.recipient_id, job.sentAt.getTime()]),
    [['deadline_passed', owner, chicago(3, '09:00').getTime()]]);
  assert.deepEqual(sent[0].facts, { answered_count: 1, participant_count: 2 });
});

test('participants are told the chosen day and any change to it', async t => {
  const h = await ready(t);
  const owner = await h.user('Olive'), sam = await h.user('Sam'), ana = await h.user('Ana');
  const poll = await h.poll(owner);
  await h.join(owner, poll); await h.join(sam, poll); await h.join(ana, poll);
  await h.answer(sam, poll);
  await h.at(chicago(3, '23:00'));

  await h.pick(owner, poll, 0);
  assert.deepEqual(await h.send(), []);
  await h.wait(2 * minute);
  const first = await h.send();
  // Day or night, whether or not they answered, but never to the organizer.
  assert.deepEqual(first.map(job => job.recipient_id).sort(), [sam, ana].sort());
  assert.deepEqual({ ...first[0].facts, start_time: new Date(first[0].facts.start_time).toISOString() },
    { start_time: '2027-06-01T12:00:00.000Z', time_zone: zone, is_all_day: false, changed: false });

  await h.wait(hour);
  await h.pick(owner, poll, 1);
  await h.wait(2 * minute);
  const second = await h.send();
  assert.equal(second.length, 2);
  assert.ok(second.every(job => job.facts.changed));

  // Changed and changed back before anyone heard: nothing to say.
  await h.wait(3 * hour);
  await h.pick(owner, poll, 2);
  await h.wait(minute);
  await h.pick(owner, poll, 1);
  assert.deepEqual(await h.runUntil(h.now.getTime() + 2 * day, 30 * minute), []);

  // Someone who joins after a reopening hears the unchanged day when it closes again.
  const late = await h.user('Lee');
  await h.db.query("UPDATE public.polls SET status='active' WHERE id=$1", [poll.id]);
  await h.join(late, poll);
  await h.db.query("UPDATE public.polls SET status='closed' WHERE id=$1", [poll.id]);
  await h.wait(2 * minute);
  assert.deepEqual((await h.send()).map(job => [job.recipient_id, job.facts.changed]), [[late, false]]);

  // Closing without a day, or choosing one already past, says nothing.
  const plain = await h.poll(owner);
  await h.join(sam, plain);
  await h.as(owner, () => h.db.query("UPDATE public.polls SET status='closed' WHERE id=$1", [plain.id]));
  assert.deepEqual(await h.runUntil(h.now.getTime() + 2 * day, 30 * minute), []);
  await h.at('2027-06-02T00:00Z');
  await h.pick(owner, plain, 0);
  assert.deepEqual(await h.runUntil(h.now.getTime() + hour), []);
});

test('repeating an action a hundred times does not repeat the notification', async t => {
  const h = await ready(t);

  await t.test('changing the chosen day', async () => {
    const owner = await h.user('Olive'), sam = await h.user('Sam');
    const poll = await h.poll(owner);
    await h.join(sam, poll);
    await h.at(chicago(2, '12:00'));
    const start = h.now.getTime(), sent = [];
    for (let i = 0; i < 100; i += 1) {
      await h.pick(owner, poll, i % 3);
      sent.push(...await h.runUntil(h.now.getTime() + 5 * minute, minute));
    }
    sent.push(...await h.runUntil(start + 2 * day, 15 * minute));
    // 500 minutes of changes: the first, then 30 minutes and 2 hours later, then 12 hours later.
    const waits = sent.map((job, i) => (job.sentAt - (sent[i - 1]?.sentAt ?? start)) / minute);
    assert.equal(sent.length, 4);
    assert.equal(waits[0], 2);
    assert.ok(waits[1] >= 30 && waits[1] <= 35, `${waits}`);
    assert.ok(waits[2] >= 120 && waits[2] <= 125, `${waits}`);
    assert.ok(waits[3] >= 720 && waits[3] <= 735, `${waits}`);
    // The last one says the day that stood in the end.
    assert.equal(new Date(sent.at(-1).facts.start_time).toISOString(), '2027-06-01T12:00:00.000Z');
  });

  await t.test('editing answers, through the command or directly', async () => {
    const owner = await h.user('Olive'), sam = await h.user('Sam');
    const poll = await h.poll(owner);
    await h.at(chicago(5, '09:00'));
    const participant = await h.join(sam, poll);
    await h.answer(sam, poll);
    const sent = [];
    for (let i = 0; i < 100; i += 1) {
      const status = ['maybe', 'unavailable', 'available'][i % 3];
      if (i % 2) await h.answer(sam, poll, status);
      else await h.as(sam, () => h.db.query(
        'UPDATE public.availability_responses SET status=$1 WHERE participant_id=$2', [status, participant]));
      sent.push(...await h.runUntil(h.now.getTime() + 7 * minute, minute));
    }
    // Under twelve hours of edits: the first answer, then one update six hours later.
    assert.equal(sent.length, 2);
    assert.ok(sent[1].sentAt - sent[0].sentAt >= 6 * hour);
  });

  await t.test('leaving, rejoining and answering again', async () => {
    const owner = await h.user('Olive'), sam = await h.user('Sam');
    const poll = await h.poll(owner);
    await h.at(chicago(8, '09:00'));
    const sent = [];
    for (let i = 0; i < 100; i += 1) {
      await h.join(sam, poll);
      await h.answer(sam, poll);
      sent.push(...await h.runUntil(h.now.getTime() + 11 * minute, minute));
      await h.leave(sam, poll);
      sent.push(...await h.runUntil(h.now.getTime() + minute, minute));
    }
    // Twenty hours: once as new, then only as updates, six hours apart, in daytime.
    assert.equal(sent[0].facts.new_count, 1);
    assert.ok(sent.slice(1).every(job => job.facts.new_count === 0 && job.facts.updated_count === 1));
    assert.ok(sent.length <= 3, `${sent.length}`);
    // Rejoining doesn't bring the reminder back either.
    await h.join(sam, poll);
    const reminders = [];
    for (let i = 0; i < 10; i += 1) {
      reminders.push(...await h.runUntil(h.now.getTime() + 36 * hour, hour));
      await h.leave(sam, poll);
      await h.join(sam, poll);
    }
    assert.equal(reminders.filter(job => job.kind === 'join_reminder' && job.recipient_id === sam).length, 1);
  });

  await t.test('a stream of new guests', async () => {
    const owner = await h.user('Olive'), poll = await h.poll(owner, { capacity: 500 });
    await h.at(chicago(28, '09:00'));
    const sent = [];
    for (let i = 0; i < 100; i += 1) {
      const guest = await h.joinAsGuest(poll, `Guest ${i}`);
      await h.answer(null, poll, 'available', { guest });
      sent.push(...await h.runUntil(h.now.getTime() + 6 * minute, minute));
    }
    // Ten hours, one an hour at most.
    assert.ok(sent.length >= 8 && sent.length <= 10, `${sent.length}`);
    assert.ok(sent.every((job, i) => i === 0 || job.sentAt - sent[i - 1].sentAt >= hour));
  });

  await t.test('moving the deadline every day', async () => {
    const owner = await h.user('Olive'), sam = await h.user('Sam');
    await h.at('2027-04-05T14:00Z');
    const poll = await h.poll(owner, { closesAt: '2027-04-07T05:00Z' });
    await h.join(sam, poll);
    const sent = [];
    for (let i = 0; i < 20; i += 1) {
      sent.push(...await h.runUntil(h.now.getTime() + day, 30 * minute));
      await h.db.query("UPDATE public.polls SET closes_at=closes_at + interval '1 day' WHERE id=$1", [poll.id]);
    }
    const closing = sent.filter(job => job.kind === 'closing_reminder');
    assert.ok(closing[1].sentAt - closing[0].sentAt >= 2 * day);
    assert.ok(closing.slice(2).every((job, i) => job.sentAt - closing[i + 1].sentAt >= 7 * day));
    assert.ok(closing.length <= 4, `${closing.length}`);
  });

  await t.test('closing and reopening', async () => {
    const owner = await h.user('Olive'), sam = await h.user('Sam');
    const poll = await h.poll(owner);
    await h.join(sam, poll);
    await h.pick(owner, poll, 0);
    const sent = [];
    for (let i = 0; i < 100; i += 1) {
      sent.push(...await h.runUntil(h.now.getTime() + 3 * minute, minute));
      await h.db.query("UPDATE public.polls SET status=CASE status WHEN 'closed' THEN 'active' ELSE 'closed' END::public.poll_status WHERE id=$1", [poll.id]);
    }
    assert.deepEqual(kinds(sent), ['final_day']);
  });

  await t.test('activity across many polls, including deleted ones, stays under the daily ceiling', async () => {
    const owner = await h.user('Olive'), sam = await h.user('Sam', { device: false });
    await h.at('2027-05-03T14:00Z');
    const sent = [];
    for (let i = 0; i < 40; i += 1) {
      const poll = await h.poll(owner);
      await h.join(sam, poll);
      await h.answer(sam, poll);
      sent.push(...await h.runUntil(h.now.getTime() + 11 * minute, minute));
      if (i % 2) await h.db.query('DELETE FROM public.polls WHERE id=$1', [poll.id]);
    }
    assert.equal(sent.length, 12);
    // The rest are held rather than lost.
    const next = await h.runUntil('2027-05-04T20:00Z', 15 * minute);
    assert.ok(next.length > 0 && next.length <= 12, `${next.length}`);

    // Several due in the same minute can't jump over it either.
    const busy = await h.user('Bea');
    for (let i = 0; i < 20; i += 1) { const poll = await h.poll(busy); await h.join(sam, poll); await h.answer(sam, poll); }
    await h.wait(11 * minute);
    assert.equal((await h.claim()).filter(job => job.recipient_id === busy).length, 12);
    assert.equal((await h.claim()).filter(job => job.recipient_id === busy).length, 0);
  });
});

test('people control what they receive', async t => {
  const h = await ready(t);
  const owner = await h.user('Olive'), sam = await h.user('Sam'), outsider = await h.user('Una');
  const setMuted = (user, poll, muted) => h.as(user, () =>
    h.scalar('SELECT public.set_poll_muted($1,$2) AS result', [poll.id, muted]));
  const isMuted = (user, poll) => h.as(user, () => h.scalar('SELECT public.is_poll_muted($1) AS result', [poll.id]));

  await t.test('muting one poll silences only that poll, even after it closes', async () => {
    const poll = await h.poll(owner), other = await h.poll(owner);
    for (const target of [poll, other]) { await h.join(sam, target); await h.pick(owner, target, 0); }
    assert.equal(await setMuted(sam, poll, true), true);
    assert.equal(await setMuted(sam, poll, true), true);
    assert.equal(await isMuted(sam, poll), true);
    assert.equal(await isMuted(owner, poll), false);
    await h.wait(3 * minute);
    assert.deepEqual((await h.send()).map(job => job.poll_id), [other.id]);
    assert.equal(await setMuted(sam, poll, false), false);
    assert.deepEqual((await h.send()).map(job => job.poll_id), [poll.id]);
    await assert.rejects(setMuted(outsider, poll, true), denied);
    await assert.rejects(setMuted(null, poll, true), denied);
    await assert.rejects(setMuted(sam, poll, null), invalid);
  });

  await t.test('each preference stops its own kinds', async () => {
    await h.at(chicago(3, '12:00'));
    const set = (user, column, value) => h.as(user, () =>
      h.db.query(`UPDATE public.profiles SET ${column}=$1 WHERE id=$2`, [value, user]));
    const poll = await h.poll(owner), silent = await h.poll(owner);
    await h.join(sam, poll); await h.join(sam, silent);
    await h.answer(sam, poll);
    await set(owner, 'notify_responses', false);
    await set(sam, 'notify_reminders', false);
    await set(sam, 'notify_final_day', false);
    assert.deepEqual(await h.runUntil(chicago(4, '14:00'), 30 * minute), []);
    await h.pick(owner, poll, 0);
    assert.deepEqual(await h.runUntil(chicago(4, '15:00')), []);
    await set(sam, 'notify_final_day', true);
    assert.deepEqual(kinds(await h.send()), ['final_day']);
    await set(sam, 'notify_reminders', true);
    assert.deepEqual(kinds(await h.send()), ['join_reminder']);
    const [own] = await h.as(owner, () => h.rows('SELECT * FROM public.get_my_profile()'));
    assert.equal(own.notify_responses, false);
    await h.as(sam, () => assert.rejects(h.db.query('SELECT notify_responses FROM public.profiles'), denied));
  });
});

test('devices belong to a live session', async t => {
  const h = await ready(t);
  const owner = await h.user('Olive'), sam = await h.user('Sam', { device: false }), ana = await h.user('Ana', { device: false });
  const announce = async (...people) => {
    const poll = await h.poll(owner);
    for (const person of people) await h.join(person, poll);
    await h.pick(owner, poll, 0);
    await h.wait(3 * minute);
    return h.claim();
  };

  const token = await h.register(sam);
  assert.deepEqual((await announce(sam)).flatMap(job => job.devices.map(device => device.token)), [token]);

  // Someone else signs in on the same phone: it is theirs now.
  await h.register(ana, { token });
  const moved = await announce(sam, ana);
  assert.deepEqual(moved.map(job => job.recipient_id), [ana]);

  // Signing out deletes the session, and with it every push.
  await h.db.query('DELETE FROM auth.sessions WHERE user_id=$1', [ana]);
  assert.deepEqual(await announce(ana), []);
  await assert.rejects(h.register(ana), denied);

  await assert.rejects(h.as(null, () => h.db.query('SELECT public.register_push_device($1,$2,$3)',
    [token, 'production', zone])), denied);
  await assert.rejects(h.register(sam, { token: 'not-a-token' }), invalid);
  await assert.rejects(h.register(sam, { environment: 'staging' }), invalid);
  await assert.rejects(h.register(sam, { timeZone: 'Mars/Olympus' }), invalid);

  let last;
  for (let i = 0; i < 15; i += 1) { await h.wait(1000); last = await h.register(sam); }
  const kept = await h.rows('SELECT token FROM private.push_devices WHERE user_id=$1', [sam]);
  assert.equal(kept.length, 10);
  assert.ok(kept.some(row => row.token === last));
});

test('claims are leased, retried and finished once', async t => {
  const h = await ready(t);
  const owner = await h.user('Olive'), sam = await h.user('Sam', { device: false });
  const phone = await h.register(sam), tablet = await h.register(sam, { environment: 'sandbox' });
  const claimNew = async () => {
    const poll = await h.poll(owner);
    await h.join(sam, poll);
    await h.pick(owner, poll, 0);
    await h.wait(3 * minute);
    const jobs = await h.claim();
    assert.equal(jobs.length, 1);
    return jobs[0];
  };
  const device = (job, token) => job.devices.find(item => item.token === token).id;

  await t.test('a lease hides the work, and a crashed worker\'s work comes back', async () => {
    const job = await claimNew();
    assert.deepEqual(job.devices.map(item => item.environment).sort(), ['production', 'sandbox']);
    assert.deepEqual(await h.claim(), []);
    await h.wait(91_000);
    const [again] = await h.claim();
    assert.equal(again.id, job.id);
    assert.equal(await h.complete(job), 'stale');
    assert.equal(await h.complete(again), 'sent');
    assert.equal(await h.complete(again), 'stale');
  });

  await t.test('only devices that failed are retried, and dead ones are removed', async () => {
    const job = await claimNew();
    assert.equal(await h.complete(job, { delivered: [device(job, phone)], code: 'provider_503', retry_after: 60 }), 'retry');
    assert.deepEqual(await h.claim(), []);
    await h.wait(minute);
    const [again] = await h.claim();
    assert.deepEqual(again.devices.map(item => item.token), [tablet]);
    assert.equal(await h.complete(again, { delivered: [], invalid: [device(again, tablet)] }), 'sent');
    assert.deepEqual(await h.rows('SELECT token FROM private.push_devices WHERE user_id=$1', [sam]), [{ token: phone }]);
  });

  await t.test('a day changed while one device is still being retried is spaced and worded as a change', async () => {
    await h.register(sam, { token: tablet, environment: 'sandbox' });
    const job = await claimNew();
    const poll = { id: job.poll_id, options: (await h.rows(
      'SELECT id FROM public.poll_time_options WHERE poll_id=$1 ORDER BY start_time', [job.poll_id])).map(row => row.id) };
    assert.equal(await h.complete(job, { delivered: [device(job, phone)], code: 'provider_503' }), 'retry');
    await h.pick(owner, poll, 1);
    const sent = await h.runUntil(h.now.getTime() + hour, minute);
    assert.equal(sent.length, 1);
    assert.equal(sent[0].facts.changed, true);
    assert.equal(sent[0].devices.length, 2);
    assert.ok(sent[0].sentAt - new Date(job.expires_at).getTime() + day >= 30 * minute);
    await h.db.query('DELETE FROM private.push_devices WHERE token=$1', [tablet]);
  });

  await t.test('a device registered again after the claim survives a late rejection', async () => {
    const job = await claimNew();
    await h.wait(1000);
    await h.register(sam, { token: phone });
    assert.equal(await h.complete(job, { delivered: [], invalid: [device(job, phone)] }), 'no_devices');
    assert.equal((await h.rows('SELECT 1 FROM private.push_devices WHERE user_id=$1', [sam])).length, 1);
    assert.equal((await h.send()).length, 1);
  });

  await t.test('failures stop after five attempts; misconfiguration does not use them up', async () => {
    let job = await claimNew();
    for (let i = 0; i < 8; i += 1) {
      assert.equal(await h.complete(job, { delivered: [], counts: false, code: 'configuration_unavailable' }), 'retry');
      await h.wait(minute);
      [job] = await h.claim();
    }
    const outcomes = [];
    while (job) {
      outcomes.push(await h.complete(job, { delivered: [], code: 'provider_503' }));
      await h.wait(20 * minute);
      [job] = outcomes.at(-1) === 'retry' ? await h.claim() : [];
    }
    assert.deepEqual(outcomes, ['retry', 'retry', 'retry', 'retry', 'failed']);
  });

  await t.test('an answer that changes while its push is being sent is still announced', async () => {
    const ana = await h.user('Ana', { device: false });
    await h.at(chicago(9, '09:00'));
    const poll = await h.poll(owner);
    await h.join(ana, poll);
    await h.answer(ana, poll);
    await h.wait(10 * minute);
    const [job] = await h.claim();
    await h.wait(1000);
    await h.answer(ana, poll, 'maybe');
    assert.equal(await h.complete(job), 'sent');
    const sent = await h.runUntil(chicago(9, '20:00'));
    assert.deepEqual(sent.map(item => item.facts), [{ lead_name: 'Ana', new_count: 0, updated_count: 1 }]);
  });
});

test('operators can switch it off, test it with some accounts, and share a provider token', async t => {
  const h = await ready(t);
  const owner = await h.user('Olive'), sam = await h.user('Sam'), ana = await h.user('Ana');
  const poll = await h.poll(owner);
  await h.join(sam, poll); await h.join(ana, poll);
  await h.pick(owner, poll, 0);
  await h.wait(3 * minute);
  const due = () => h.scalar('SELECT private.notifications_due() AS result');
  await h.db.exec('UPDATE private.notification_settings SET enabled=false');
  assert.equal(await due(), false);
  assert.deepEqual(await h.claim(), []);
  await h.db.query('UPDATE private.notification_settings SET enabled=true, tester_ids=$1', [[sam]]);
  assert.equal(await due(), true);
  assert.deepEqual((await h.send()).map(job => job.recipient_id), [sam]);
  assert.equal(await due(), false);

  assert.equal(await h.admin('provider_token', { key: 'TEAM/KEY' }), null);
  const saved = await h.admin('provider_token', { key: 'TEAM/KEY', token: 'signed', issued_at: '2027-03-01T12:00:00Z' });
  assert.equal(saved.token, 'signed');
  assert.equal((await h.admin('provider_token', { key: 'TEAM/KEY' })).token, 'signed');
  assert.equal(await h.admin('provider_token', { key: 'TEAM/ROTATED' }), null);
  await assert.rejects(h.admin('claim', { limit: 0 }), invalid);
  await assert.rejects(h.admin('nonsense'), /unknown_notification_action/);
});

test('leaving and account deletion leave no answers behind and tell no one', async t => {
  const h = await ready(t);
  const owner = await h.user('Olive'), sam = await h.user('Sam');
  const poll = await h.poll(owner);
  const participant = await h.join(sam, poll);
  await h.answer(sam, poll);
  await h.runUntil(h.now.getTime() + 15 * minute);
  await h.leave(sam, poll);
  assert.deepEqual(await h.rows('SELECT 1 FROM private.response_announcements WHERE participant_id=$1', [participant]), []);
  assert.deepEqual(await h.rows("SELECT 1 FROM private.notification_deliveries WHERE announces <> '[]'"), []);

  await h.join(sam, poll);
  await h.as(sam, () => h.db.query('SELECT public.save_availability($1,$2,$3,$4)', [poll.id, randomUUID(),
    JSON.stringify([{ time_option_id: poll.options[0], status: 'available', note: 'My note' }]), 'My comment']));
  await h.runUntil(h.now.getTime() + 7 * hour);
  await h.db.query('DELETE FROM auth.users WHERE id=$1', [sam]);
  assert.deepEqual(await h.runUntil(h.now.getTime() + 2 * day, 30 * minute), []);
  for (const table of ['push_devices', 'announced_participants', 'poll_mutes']) {
    assert.deepEqual(await h.rows(`SELECT 1 FROM private.${table} WHERE user_id=$1`, [sam]), [], table);
  }

  // History outlives the poll by thirty days, for the ceiling, and no longer.
  await h.db.query('DELETE FROM public.polls WHERE id=$1', [poll.id]);
  const history = () => h.scalar('SELECT count(*)::int AS result FROM private.notification_deliveries');
  assert.ok(await history() > 0);
  await h.wait(31 * day);
  await h.claim();
  assert.equal(await history(), 0);
});

test('every kind has a policy, and API roles reach none of it', async t => {
  const h = await ready(t);
  assert.deepEqual(await h.rows(`SELECT k FROM unnest(enum_range(NULL::private.notification_kind)) k
    WHERE k NOT IN (SELECT kind FROM private.notification_policy)`), []);
  const user = await h.user('Sam');
  const tables = (await h.rows(`SELECT tablename FROM pg_tables WHERE schemaname='private' AND (tablename LIKE 'notification%'
    OR tablename IN ('push_devices','response_announcements','announced_participants','poll_final_choices','poll_mutes'))`));
  assert.equal(tables.length, 8);
  for (const [id, role] of [[user, 'authenticated'], [null, 'anon']]) {
    for (const { tablename } of tables) {
      await assert.rejects(h.as(id, () => h.db.query(`SELECT 1 FROM private.${tablename}`), role), denied, tablename);
    }
    await assert.rejects(h.as(id, () => h.db.query("SELECT public.notification_admin('claim','{\"limit\":1}')"), role), denied);
  }
  const exposed = await h.rows(`SELECT p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='private' AND p.proname ~ 'notif|announc|fingerprint|final_choice|deleted_account|answers_changed'
      AND (has_function_privilege('anon',p.oid,'EXECUTE') OR has_function_privilege('authenticated',p.oid,'EXECUTE'))`);
  assert.deepEqual(exposed, []);
});
