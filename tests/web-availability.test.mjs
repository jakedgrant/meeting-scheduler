import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import { participantRow, pollRow, timeOptionRow } from './helpers/web-rows.mjs';

const requireWeb = createRequire(new URL('../apps/web/package.json', import.meta.url));
const { build } = requireWeb('esbuild');
const { compile } = requireWeb('svelte/compiler');
const root = resolve(fileURLToPath(new URL('..', import.meta.url)));
const lib = join(root, 'apps/web/src/lib');
const pollId = '11111111-1111-4111-8111-111111111111';
const otherPollId = '11111111-1111-4111-8111-111111111112';
const participantId = '22222222-2222-4222-8222-222222222222';
const memberId = '33333333-3333-4333-8333-333333333333';
const optionId = '44444444-4444-4444-8444-444444444444';
const secondOption = '44444444-4444-4444-8444-444444444445';
const poll = pollRow({ id: pollId, title: 'Planning', creator_id: memberId, share_code: 'TEST' });
const option = timeOptionRow({ id: optionId, poll_id: pollId });
const snapshot = (overrides = {}) => ({ participant_id: participantId, poll_id: pollId, version: 1, comment: 'Saved comment', responses: [], ...overrides });
const response = (status = 'available', overrides = {}) => ({ id: 'response', time_option_id: optionId, status, note: 'Keep my note', updated_at: '2026-10-23T00:00:00Z', ...overrides });
const storage = () => {
  const values = new Map();
  return { getItem: key => values.get(key) ?? null, setItem: (key, value) => values.set(key, value), removeItem: key => values.delete(key), values };
};
const failingStorage = { getItem() { throw Error('SecurityError'); }, setItem() { throw Error('QuotaExceeded'); }, removeItem() { throw Error('SecurityError'); } };
let fixtureSequence = 0;

// Bundle the actual store, editor, and poll page. Only the remote client and
// unrelated platform integrations are replaced; Svelte's stores/rendering are real.
async function fixture(t, { member = false, disk = storage() } = {}) {
  const directory = await mkdtemp(join(tmpdir(), 'web-availability-'));
  const key = `__webAvailability${++fixtureSequence}`;
  const state = { calls: [], version: snapshot(), participant: participantRow({ id: participantId, poll_id: pollId, user_id: member ? memberId : null, anonymous_name: 'Guest', comment: 'Saved comment' }) };
  globalThis[key] = state;
  const previousStorage = Object.getOwnPropertyDescriptor(globalThis, 'localStorage');
  Object.defineProperty(globalThis, 'localStorage', { value: disk, writable: true, configurable: true });
  state.supabase = {
    rpc(name, args) {
      const response = (async () => {
      state.calls.push({ name, args: structuredClone(args) });
      if (state.handler) {
        const result = await state.handler(name, args);
        if (result !== undefined) return result;
      }
      if (name === 'join_poll_as_guest') return { data: { participant: state.participant, guest_token: args.guest_token, created: true }, error: null };
      if (name === 'join_poll') return { data: { participant: state.participant, created: false }, error: null };
      if (name === 'get_poll_detail_as_guest') return { data: { participant_id: participantId, poll, time_options: [option], participants: [state.participant], time_option_count: 1, participant_count: 1 }, error: null };
      if (name === 'list_poll_responses_as_guest') return { data: { items: [], has_more: false, next_cursor: null, total_count: 0 }, error: null };
      if (name === 'get_availability') return { data: state.version, error: null };
      if (name === 'get_poll_detail') return { data: { poll, time_options: [option], participants: [state.participant], time_option_count: 1, participant_count: 1 }, error: null };
      if (name === 'list_poll_responses') return { data: { items: [], has_more: false, next_cursor: null, total_count: 0 }, error: null };
      throw Error(`Unexpected RPC ${name}`);
      })();
      return Object.assign(response, { abortSignal() { return this; } });
    },
    from(table) {
      const data = table === 'polls' ? poll : table === 'poll_time_options' ? [option] : table === 'poll_participants' ? [state.participant] : [];
      return { abortSignal() { return this; }, select() { return this; }, eq() { return this; }, in() { return this; }, order() { return this; }, single: async () => ({ data, error: null }), then(resolve) { return Promise.resolve({ data, error: null }).then(resolve); } };
    },
    channel() { return { on() { return this; }, subscribe() { return this; } }; }, removeChannel() {}
  };
  const output = join(directory, 'bundle.mjs');
  await build({
    stdin: { contents: `export * from '${lib}/stores/polls.ts'; export {createAvailabilityEditor} from '${lib}/availability-editor.ts'; export {createPollPageSession} from '${lib}/poll-page-session.ts'; export {user} from '${lib}/stores/auth.ts'; export {get} from 'svelte/store'; export {render} from 'svelte/server'; export {default as Page} from '${root}/apps/web/src/routes/polls/[id]/+page.svelte'; export {default as ResponsesPage} from '${root}/apps/web/src/routes/polls/[id]/times/[timeOptionId]/+page.svelte'; export {default as ResultsPage} from '${root}/apps/web/src/routes/polls/[id]/results/+page.svelte'; export {default as TimeOptionRow} from '${lib}/components/TimeOptionRow.svelte';`, resolveDir: join(root, 'apps/web') },
    outfile: output, bundle: true, platform: 'node', format: 'esm', tsconfigRaw: {},
    plugins: [{ name: 'offline-fixture', setup(b) {
      b.onResolve({ filter: /^\$lib\// }, args => {
        const relative = args.path.slice(5);
        if (['supabase', 'stores/auth', 'stores/calendar', 'availability-editor'].includes(relative)) return { path: relative, namespace: 'fixture' };
        return { path: join(lib, relative.endsWith('.svelte') ? relative : `${relative}.ts`) };
      });
      b.onResolve({ filter: /\/stores\/auth\.ts$|^\.\/auth$/ }, () => ({ path: 'stores/auth', namespace: 'fixture' }));
      b.onResolve({ filter: /^\$app\// }, args => ({ path: args.path, namespace: 'fixture' }));
      b.onLoad({ filter: /.*/, namespace: 'fixture' }, args => {
        const reference = `globalThis.${key}`;
        const prefix = `import {writable} from 'svelte/store';`;
        const contents = {
          'supabase': `export const supabase=${reference}.supabase; export const supabaseRest={url:'https://example.supabase.co',key:'test-public-key'};`,
          'stores/auth': `${prefix} export const user=writable(null),profile=writable(null),session=writable(null); ${reference}.profile=profile;`,
          'stores/calendar': `${prefix} export const calendarEnabled=writable(false),calendarConflicts=writable(new Set()),calendarBusy=writable(new Map()),calendarUnchecked=writable(new Set()),calendarCoverage=writable(null),calendarLoading=writable(false),calendarStatusError=writable(null); ${reference}.calendar={calendarEnabled,calendarConflicts,calendarBusy,calendarUnchecked,calendarCoverage,calendarStatusError}; export async function checkCalendarConflicts(){}`,
          'availability-editor': `import {createAvailabilityEditor as real} from '${lib}/availability-editor.ts'; export const createAvailabilityEditor=commands=>${reference}.editor ?? real(commands);`,
          '$app/stores': `${prefix} export const page=writable({params:{id:'${pollId}',timeOptionId:'${optionId}'}});`,
          '$app/navigation': 'export function goto(){} export function beforeNavigate(){}'
        }[args.path];
        return { contents, loader: 'js', resolveDir: join(root, 'apps/web') };
      });
      b.onLoad({ filter: /\.svelte$/ }, async args => ({ contents: compile(await readFile(args.path, 'utf8'), { filename: args.path, generate: 'server' }).js.code, loader: 'js', resolveDir: dirname(args.path) }));
    } }]
  });
  const actual = await import(pathToFileURL(output));
  if (member) actual.user.set({ id: memberId });
  t.after(async () => { actual.cleanupPollRealtime(); if (previousStorage) Object.defineProperty(globalThis, 'localStorage', previousStorage); else delete globalThis.localStorage; delete globalThis[key]; await rm(directory, { recursive: true, force: true }); });
  const primePage = editor => {
    state.editor = editor;
    actual.currentPoll.set(poll);
    actual.currentPollTimeOptions.set([option]);
    actual.currentPollParticipants.set([state.participant]);
    actual.currentGuest.set(member ? null : { participantId, token: 'ab'.repeat(32) });
  };
  return { actual, state, disk, primePage };
}

test('guest join -> immediate reload and navigation retain per-poll capability with unavailable storage', async t => {
  const { actual, state } = await fixture(t, { disk: failingStorage });
  await actual.joinPoll(pollId, 'Guest');
  const capability = actual.get(actual.currentGuest);
  assert.match(capability.token, /^[a-f0-9]{64}$/);
  await actual.loadPoll(pollId);
  assert.deepEqual(actual.get(actual.currentGuest), capability);
  assert.equal(actual.get(actual.currentAvailability).participant_id, participantId);
  actual.cleanupPollRealtime();
  await actual.loadPoll(pollId);
  assert.deepEqual(actual.get(actual.currentGuest), capability);
  assert.equal(state.calls.filter(call => call.name === 'get_poll_detail_as_guest').length, 2);
  await actual.joinPoll(otherPollId, 'Another guest').catch(() => {});
  assert.notEqual(state.calls.filter(call => call.name === 'join_poll_as_guest')[1].args.guest_token, capability.token);
});

test('lost guest join response retries the same CSPRNG token and participant, also with failed storage', async t => {
  const { actual, state } = await fixture(t, { disk: failingStorage });
  let token;
  state.handler = (name, args) => {
    if (name !== 'join_poll_as_guest') return;
    if (!token) { token = args.guest_token; throw Error('Reply lost after commit'); }
    assert.equal(args.guest_token, token);
    return { data: { participant: state.participant, guest_token: token, created: false }, error: null };
  };
  await assert.rejects(actual.joinPoll(pollId, 'Guest'));
  const joined = await actual.joinPoll(pollId, 'Guest');
  assert.equal(joined.id, participantId);
  assert.equal(actual.get(actual.currentGuest).token, token);
  assert.equal(state.calls.length, 2);
});

test('pending guest join token survives a page reload when storage works', async t => {
  const disk = storage();
  const first = await fixture(t, { disk });
  first.state.handler = () => { throw Error('Lost response'); };
  await assert.rejects(first.actual.joinPoll(pollId, 'Guest'));
  const token = first.state.calls[0].args.guest_token;
  const second = await fixture(t, { disk });
  await second.actual.joinPoll(pollId, 'Guest');
  assert.equal(second.state.calls[0].args.guest_token, token);
  assert.equal([...disk.values.keys()].some(key => key.includes('guest-pending')), false);
});

for (const member of [false, true]) {
  const identity = member ? 'member' : 'guest';
  test(`${identity} failed/lost save retains draft and saved rows, then retries one command with same ID`, async t => {
    const { actual, state, primePage } = await fixture(t, { member });
    if (!member) await actual.joinPoll(pollId, 'Guest');
    await actual.loadPoll(pollId);
    const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
    editor.initialize(actual.get(actual.currentAvailability));
    editor.setResponse(optionId, 'maybe');
    editor.setComment('My draft');
    let firstRequest;
    state.handler = (name, args) => {
      if (name !== 'save_availability') return;
      if (!firstRequest) { firstRequest = structuredClone(args); return { data: null, error: { code: 'NETWORK', message: 'Reply lost' } }; }
      assert.deepEqual(args, firstRequest);
      return { data: snapshot({ version: 4, comment: 'Persisted normalized comment', responses: [response('maybe')], replayed: true }), error: null };
    };
    await editor.save();
    assert.equal(actual.get(editor).dirty, true);
    assert.equal(actual.get(editor).responses[optionId].status, 'maybe');
    assert.equal(actual.get(editor).comment, 'My draft');
    assert.equal(actual.get(editor).saved, false);
    assert.equal(actual.get(actual.currentAvailability).comment, 'Saved comment');
    assert.equal(actual.get(actual.currentPollResponses).length, 0);
    editor.initialize(snapshot({ version: 3, comment: 'Realtime update' }));
    assert.equal(actual.get(editor).comment, 'My draft', 'refresh cannot replace dirty draft');
    primePage(editor);
    const failedHtml = actual.render(actual.Page).body;
    // Every card is answered but nothing is saved: the finished screen offers a retry.
    assert.match(failedHtml, /Your draft is kept/);
    assert.match(failedHtml, /Couldn't save\. Try again/);
    assert.match(failedHtml, />Try again</);
    assert.doesNotMatch(failedHtml, /Your availability is saved/);
    assert.doesNotMatch(failedHtml, /can.t be saved as a guest/);
    assert.match(failedHtml, /class="pill maybe/);
    primePage(editor);
    await editor.save();
    const saved = actual.get(editor);
    assert.equal(saved.saved, true);
    assert.equal(saved.dirty, false);
    assert.equal(saved.comment, 'Persisted normalized comment');
    assert.equal(actual.get(actual.currentPollResponses)[0].note, 'Keep my note');
    assert.equal(state.calls.filter(call => call.name === 'save_availability').length, 2);
    assert.equal(firstRequest.participant_uuid, participantId);
    assert.equal(Object.hasOwn(firstRequest, 'guest_token'), !member);
    assert.deepEqual(firstRequest.responses, [{ time_option_id: optionId, status: 'maybe', note: null }]);
    primePage(editor);
    assert.match(actual.render(actual.Page).body, /Your answers are in/);
  });

  test(`${identity} version conflict keeps the draft and requires explicit reload and new operation ID`, async t => {
    const { actual, state, primePage } = await fixture(t, { member });
    if (!member) await actual.joinPoll(pollId, 'Guest');
    await actual.loadPoll(pollId);
    const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
    editor.initialize(actual.get(actual.currentAvailability));
    editor.setResponse(optionId, 'available');
    editor.setComment('Keep this draft');
    const requests = [];
    state.handler = (name, args) => {
      if (name !== 'save_availability') return;
      requests.push(args);
      return requests.length === 1
        ? { data: null, error: { code: 'PT409', message: 'Responses changed since the expected version', details: 'current_version=7' } }
        : { data: snapshot({ version: 8, comment: args.comment, responses: [response('available')] }), error: null };
    };
    await editor.save();
    assert.equal(actual.get(editor).conflict, true);
    await editor.save();
    assert.equal(requests.length, 1, 'no automatic last-write-wins retry');
    primePage(editor);
    const conflictHtml = actual.render(actual.Page).body;
    assert.match(conflictHtml, /Your answers changed on another device/);
    assert.match(conflictHtml, />Keep mine</);
    assert.match(conflictHtml, />Use the latest</);
    state.version = snapshot({ version: 7, comment: 'Other device comment', responses: [response('unavailable')] });
    await editor.reloadAfterConflict();
    assert.equal(actual.get(editor).comment, 'Keep this draft');
    assert.equal(actual.get(editor).snapshot.version, 7);
    assert.equal(actual.get(editor).snapshot.comment, 'Other device comment');
    primePage(editor);
    await editor.save();
    assert.notEqual(requests[1].request_id, requests[0].request_id);
    assert.equal(requests[1].expected_version, 7);
    assert.equal(actual.get(editor).saved, true);
  });
}

test('changed draft gets new request ID; complete save preserves notes and applies empty server response set', async t => {
  const { actual, state } = await fixture(t, { member: true });
  state.version = snapshot({ responses: [response(), response('unavailable', { id: 'second', time_option_id: secondOption, note: null })] });
  await actual.loadPoll(pollId);
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(actual.get(actual.currentAvailability));
  editor.setResponse(optionId, 'maybe');
  const requests = [];
  state.handler = (name, args) => {
    if (name !== 'save_availability') return;
    requests.push(args);
    return requests.length === 1 ? { error: { message: 'Failed' } } : { data: snapshot({ version: 9, comment: null, responses: [] }) };
  };
  await editor.save();
  editor.setComment('Changed logical save');
  await editor.save();
  assert.notEqual(requests[0].request_id, requests[1].request_id);
  assert.equal(requests[1].responses.length, 2);
  assert.equal(requests[1].responses.find(value => value.time_option_id === optionId).note, 'Keep my note');
  assert.deepEqual(actual.get(editor).responses, {});
  assert.deepEqual(actual.get(actual.currentPollResponses), []);
});

test('revoked guest capability shows lost access, clears capability, and retains failed draft', async t => {
  const { actual, state } = await fixture(t);
  await actual.joinPoll(pollId, 'Guest');
  await actual.loadPoll(pollId);
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(actual.get(actual.currentAvailability));
  editor.setComment('Unsent draft');
  state.handler = name => name === 'save_availability' ? { error: { code: '42501', message: 'Guest access denied' } } : undefined;
  await editor.save();
  assert.equal(actual.get(actual.currentGuest), null);
  assert.match(actual.get(actual.guestNotice), /Join again/);
  assert.equal(actual.get(editor).comment, 'Unsent draft');
  assert.equal(actual.get(editor).saved, false);
});

test('member join and finalization use idempotent commands and returned poll row', async t => {
  const { actual, state } = await fixture(t, { member: true });
  assert.equal((await actual.joinPoll(pollId)).id, participantId);
  await actual.loadPoll(pollId);
  const finalized = { ...poll, status: 'closed', selected_start_time: option.start_time, selected_end_time: option.end_time };
  state.handler = name => name === 'finalize_poll' ? { data: finalized } : undefined;
  await actual.setSelectedFinalDate(pollId, optionId);
  assert.deepEqual(actual.get(actual.currentPoll), finalized);
  assert.deepEqual(state.calls.find(call => call.name === 'finalize_poll').args, { poll_uuid: pollId, time_option_uuid: optionId });
  assert.equal(state.calls[0].name, 'join_poll');
});

test('join and finalization results that fail their checks are refused and not published', async t => {
  const { actual, state } = await fixture(t, { member: true });
  const { created_at, ...withoutStamp } = state.participant;
  state.handler = name => name === 'join_poll' ? { data: { participant: withoutStamp, created: true } } : undefined;
  await assert.rejects(actual.joinPoll(pollId), /join could not be confirmed/);
  state.handler = name => name === 'join_poll' ? { data: { participant: { ...state.participant, poll_id: otherPollId }, created: false } } : undefined;
  await assert.rejects(actual.joinPoll(pollId), /join could not be confirmed/);
  state.handler = undefined;
  await actual.loadPoll(pollId);
  for (const finalized of [{ ...poll, status: 'finished' }, { ...poll, selected_start_time: 'tomorrow' }, { ...poll, id: otherPollId }, null]) {
    state.handler = name => name === 'finalize_poll' ? { data: finalized } : undefined;
    await assert.rejects(actual.setSelectedFinalDate(pollId, optionId), /final time could not be confirmed/);
    assert.deepEqual(actual.get(actual.currentPoll), poll);
  }
});

test('a guest detail that fails its check keeps the capability; one for another poll drops it', async t => {
  const { actual, state } = await fixture(t);
  await actual.joinPoll(pollId, 'Guest');
  const capability = actual.get(actual.currentGuest);
  const detail = { participant_id: participantId, poll, time_options: [option], participants: [state.participant], time_option_count: 1, participant_count: 1 };
  const malformedDetails = [{ ...detail, participant_count: 2 }, { ...detail, participant_id: memberId }, { ...detail, poll: { ...poll, max_participants: '10' } }];
  const malformedPages = [{ items: [{ id: 'response', status: 'available' }], has_more: false, next_cursor: null, total_count: 1 },
    { items: [], has_more: false, next_cursor: null, total_count: 1 }];
  const malformed = [...malformedDetails.map(data => ['get_poll_detail_as_guest', data]), ...malformedPages.map(data => ['list_poll_responses_as_guest', data])];
  for (const [rpc, data] of malformed) {
    state.handler = name => name === rpc ? { data, error: null } : undefined;
    await actual.loadPoll(pollId);
    assert.equal(actual.get(actual.currentPoll), null);
    assert.equal(actual.get(actual.guestNotice), null);
  }
  state.handler = undefined;
  await actual.loadPoll(pollId);
  assert.deepEqual(actual.get(actual.currentGuest), capability);
  state.handler = name => name === 'get_poll_detail_as_guest' ? { data: { ...detail, poll: { ...poll, id: otherPollId } }, error: null } : undefined;
  await actual.loadPoll(pollId);
  assert.equal(actual.get(actual.currentGuest), null);
  assert.match(actual.get(actual.guestNotice), /Join again/);
});

test('account transition discards an in-flight save result and its editor state', async t => {
  const { actual, state } = await fixture(t, { member: true });
  await actual.loadPoll(pollId);
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(actual.get(actual.currentAvailability));
  editor.setComment('Account A draft');
  let complete;
  state.handler = name => name === 'save_availability' ? new Promise(resolve => { complete = resolve; }) : undefined;
  const saving = editor.save();
  actual.user.set(null);
  editor.initialize(actual.get(actual.currentAvailability));
  actual.user.set({ id: 'another-account' });
  complete({ data: snapshot({ version: 5, comment: 'Account A saved' }) });
  await saving;
  assert.equal(actual.get(actual.currentAvailability), null);
  assert.equal(actual.get(actual.currentPoll), null);
  assert.equal(actual.get(editor).snapshot, null);
  assert.equal(actual.get(editor).comment, '');
});


test('calendar lines distinguish busy from unchecked options and name what was checked (F16)', async t => {
  const { actual, state, primePage } = await fixture(t, { member: true });
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(snapshot());
  primePage(editor);
  const calendar = state.calendar;
  // Nothing connected: the card has no calendar section.
  let html = actual.render(actual.Page).body;
  assert.match(html, /aria-roledescription="time option"/);
  assert.doesNotMatch(html, /Your calendar|You're free/);
  calendar.calendarEnabled.set(true);
  calendar.calendarCoverage.set('primary calendar');
  html = actual.render(actual.Page).body;
  assert.match(html, /Checked Google Calendar \(primary calendar\)\./);
  assert.match(html, /You're free/);
  assert.doesNotMatch(html, /conflict on your calendar|Couldn't check|Retry calendar check/);
  calendar.calendarCoverage.set(null);
  calendar.calendarUnchecked.set(new Set([optionId]));
  calendar.calendarStatusError.set('Google Calendar couldn\'t be checked.');
  html = actual.render(actual.Page).body;
  assert.match(html, /Couldn't check your calendar/);
  assert.match(html, /Retry calendar check/);
  assert.doesNotMatch(html, /Checked Google Calendar/);
  // Google gives free/busy only, so a conflict is "Busy", never an event's title.
  calendar.calendarConflicts.set(new Set([optionId]));
  html = actual.render(actual.Page).body;
  assert.match(html, /1 conflict on your calendar/);
  assert.match(html, />Busy</);
  assert.match(html, />Google Calendar</);
  assert.doesNotMatch(html, /Couldn't check your calendar/);
  calendar.calendarBusy.set(new Map([[optionId, [{ start: option.start_time, end: option.end_time }]]]));
  html = actual.render(actual.Page).body;
  assert.match(html, /Google Calendar · \d/);
  assert.match(html, /aria-label="[^"]*1 conflict: Busy, Google Calendar · [^"]* to [^"]*\."/);
});

test('the caption names the conflict window for timed options only', async t => {
  const { actual, state, primePage } = await fixture(t, { member: true });
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(snapshot());
  primePage(editor);
  state.profile.set({ id: memberId, conflict_window_minutes: 60 });
  state.calendar.calendarEnabled.set(true);
  state.calendar.calendarCoverage.set('primary calendar');
  state.calendar.calendarConflicts.set(new Set([optionId]));
  let html = actual.render(actual.Page).body;
  assert.match(html, /Checked Google Calendar \(primary calendar\), including events within 1 hour\./);
  const [option] = actual.get(actual.currentPollTimeOptions);
  actual.currentPollTimeOptions.set([{ ...option, is_all_day: true }]);
  html = actual.render(actual.Page).body;
  assert.match(html, /Checked Google Calendar \(primary calendar\)\./);
  assert.doesNotMatch(html, /within 1 hour/);
});

test('time option rows show the answer and the tally (time option row spec)', async t => {
  const { actual } = await fixture(t, { member: true });
  const props = (overrides = {}) => ({
    option, pollZone: 'UTC', now: new Date('2026-10-23T00:00:00Z'), calendarStatus: 'free', conflictWindowLabel: null,
    summary: { available: 1, maybe: 0, unavailable: 1, noResponse: 1 }, showTallies: true, canRespond: false,
    disabled: true, response: undefined, onrespond() {}, onshowresponses() {}, ...overrides
  });
  let html = actual.render(actual.TimeOptionRow, { props: props({ canRespond: true }) }).body;
  assert.match(html, /aria-label="Your response: No response"/);
  html = actual.render(actual.TimeOptionRow, { props: props({ canRespond: true, response: 'maybe' }) }).body;
  assert.match(html, /aria-label="Your response: Maybe"/);
  assert.match(html, /role="img" aria-label="1 yes, 0 maybe, 1 no, 1 no response"/);
  assert.equal((html.match(/class="segment /g) ?? []).length, 3, 'Empty counts get no segment');
  assert.match(html, /class="segment no_response[^"]*" style="flex-grow: 1;"/);
  // Until everyone's responses load, the bar claims nothing.
  html = actual.render(actual.TimeOptionRow, { props: props({ summary: null }) }).body;
  assert.match(html, /role="img" aria-label="Loading responses"/);
  assert.match(html, /class="segment empty/);
  assert.doesNotMatch(html, /no response/);
});

test('the responses page lists everyone in the poll, blanks under No response', async t => {
  const { actual, primePage } = await fixture(t, { member: true });
  primePage(actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability }));
  actual.currentPollParticipants.update(rows => [...rows,
    { ...rows[0], id: memberId, user_id: null, anonymous_name: 'Member', comment: null, submitted_at: null },
    { ...rows[0], id: 'blank-participant', user_id: null, anonymous_name: 'Blank', comment: null, submitted_at: null }]);
  // Until everyone's responses load, nobody is listed as not responding.
  let html = actual.render(actual.ResponsesPage).body;
  assert.match(html, /Loading responses\.\.\./);
  assert.doesNotMatch(html, /No Response/);
  actual.currentPollResponses.set([
    { id: 'a', participant_id: memberId, time_option_id: optionId, status: 'unavailable', note: 'Traveling', updated_at: '2026-10-23T00:00:00Z' }
  ]);
  html = actual.render(actual.ResponsesPage).body;
  assert.match(html, /Not Available \(1\)/);
  assert.match(html, /Traveling/);
  assert.match(html, /No Response \(2\)/);
  const blanks = html.slice(html.indexOf('No Response ('));
  assert.ok(blanks.indexOf('Blank') < blanks.indexOf('Guest'), 'Blanks are listed by name');
  assert.doesNotMatch(html, /(?<!Not )Available \(|Tentative \(/, 'Empty groups are hidden');
  // A failed load ends in an error with a retry, not an endless spinner.
  actual.currentPollResponses.set(null);
  actual.currentPoll.set(null);
  html = actual.render(actual.ResponsesPage).body;
  assert.match(html, /role="alert"><p[^>]*>Responses could not be loaded\.<\/p>/);
  assert.match(html, />Retry<\/button>/);
  assert.doesNotMatch(html, /Loading responses/);
});

test('closed/expired poll hides response controls and load failure offers a retry', async t => {
  const { actual, primePage } = await fixture(t, { member: true });
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(snapshot());
  for (const closed of [{ ...poll, status: 'closed' }, { ...poll, closes_at: '2020-01-01T00:00:00Z' }]) {
    primePage(editor);
    actual.currentPoll.set(closed);
    const html = actual.render(actual.Page).body;
    assert.doesNotMatch(html, /class="response available/);
    assert.doesNotMatch(html, /Save answers/);
    assert.match(html, /no longer accepting responses/);
    // A member who can no longer answer starts on the results.
    assert.match(html, /aria-selected="true"[^>]*>Results</);
    assert.match(html, /Best first/);
  }
  primePage(editor);
  actual.availabilityLoadError.set('Could not load your saved responses. Retry before editing.');
  const html = actual.render(actual.Page).body;
  assert.match(html, /Retry loading responses/);
  assert.doesNotMatch(html, /class="response available/);
  actual.availabilityLoadError.set(null);
  actual.pollRefreshError.set('Displayed results may be out of date.');
  const stale = actual.render(actual.Page).body;
  assert.match(stale, /Displayed results may be out of date/);
  assert.match(stale, /Retry refreshing poll/);
  assert.doesNotMatch(stale, /class="response available/);
  assert.doesNotMatch(stale, /Save answers/);
});

test('failed conflict reload keeps the conflict and cannot send an unsafe retry', async t => {
  const { actual, state } = await fixture(t, { member: true });
  await actual.loadPoll(pollId);
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(actual.get(actual.currentAvailability));
  editor.setComment('Preserved');
  state.handler = name => name === 'save_availability'
    ? { error: { code: 'PT409' } } : name === 'get_availability' ? { error: { message: 'Offline' } } : undefined;
  await editor.save();
  await editor.reloadAfterConflict();
  await editor.save();
  assert.equal(actual.get(editor).conflict, true);
  assert.equal(actual.get(editor).comment, 'Preserved');
  assert.equal(state.calls.filter(call => call.name === 'save_availability').length, 1);
});


for (const member of [false, true]) {
  test(`${member ? 'member' : 'guest'} same-value edits preserve failed save request ID`, async t => {
    const { actual, state } = await fixture(t, { member });
    if (!member) await actual.joinPoll(pollId, 'Guest');
    await actual.loadPoll(pollId);
    const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
    editor.initialize(actual.get(actual.currentAvailability));
    editor.setResponse(optionId, 'maybe');
    editor.setComment('Draft');
    const requests = [];
    state.handler = (name, args) => {
      if (name !== 'save_availability') return;
      requests.push(structuredClone(args));
      return requests.length === 1 ? { error: { message: 'Lost committed reply' } }
        : { data: snapshot({ version: 3, comment: 'Draft', responses: [response('maybe')], replayed: true }) };
    };
    await editor.save();
    editor.setResponse(optionId, 'maybe');
    editor.setComment('Draft');
    await editor.save();
    assert.deepEqual(requests[1], requests[0]);
    assert.equal(actual.get(editor).saved, true);
  });
}

for (const boundary of ['destroy', 'route', 'account']) {
  test(`late guest join after ${boundary} cannot restore detail or restart its page reload`, async t => {
    const { actual, state } = await fixture(t);
    const pageSession = actual.createPollPageSession();
    pageSession.activate();
    let complete;
    state.handler = (name, args) => name === 'join_poll_as_guest'
      ? new Promise(resolve => { complete = () => resolve({ data: { participant: state.participant, guest_token: args.guest_token, created: true } }); })
      : undefined;
    let reloads = 0;
    const joining = pageSession.joinAndReload(
      () => actual.joinPoll(pollId, 'Guest'),
      async () => { reloads++; await actual.loadPoll(pollId); }
    );
    actual.cleanupPollRealtime();
    if (boundary === 'destroy') pageSession.invalidate();
    else pageSession.activate();
    if (boundary === 'route') actual.currentPoll.set({ ...poll, id: otherPollId });
    if (boundary === 'account') actual.user.set({ id: memberId });
    complete();
    await joining;
    assert.equal(reloads, 0);
    assert.equal(actual.get(actual.currentGuest), null);
    assert.equal(actual.get(actual.currentAvailability), null);
    assert.equal(state.calls.some(call => call.name === 'get_poll_detail_as_guest'), false);
    assert.equal(actual.get(actual.currentPoll)?.id ?? null, boundary === 'route' ? otherPollId : null);
  });
}

for (const command of ['get_availability', 'save_availability']) {
  test(`stale denied ${command} cannot erase a newer guest capability`, async t => {
    const { actual, state } = await fixture(t);
    await actual.joinPoll(pollId, 'Guest');
    await actual.loadPoll(pollId);
    const oldCapability = actual.get(actual.currentGuest);
    let complete;
    state.handler = name => name === command
      ? new Promise(resolve => { complete = () => resolve({ error: { code: '42501', message: 'Guest access denied' } }); })
      : undefined;
    const pending = (command === 'get_availability'
      ? actual.loadAvailability(pollId, participantId)
      : actual.saveAvailability({ pollId, participantId, requestId: crypto.randomUUID(), expectedVersion: 1, responses: [], comment: 'Old guest' }))
      .catch(error => error);
    actual.cleanupPollRealtime();
    // A current detail request detects rotation, then the user joins again.
    state.handler = name => name === 'get_poll_detail_as_guest' ? { error: { code: '42501', message: 'Guest access denied' } } : undefined;
    await actual.loadPoll(pollId);
    state.handler = undefined;
    await actual.joinPoll(pollId, 'Guest again');
    await actual.loadPoll(pollId);
    const newCapability = actual.get(actual.currentGuest);
    assert.notEqual(newCapability.token, oldCapability.token);
    complete();
    await pending;
    assert.deepEqual(actual.get(actual.currentGuest), newCapability);
    await actual.loadPoll(pollId);
    assert.deepEqual(actual.get(actual.currentGuest), newCapability);
    assert.equal(actual.get(actual.guestNotice), null);
  });
}


test('late successful join cannot replace a capability acquired after revocation', async t => {
  const { actual, state } = await fixture(t);
  await actual.joinPoll(pollId, 'Guest');
  await actual.loadPoll(pollId);
  const oldCapability = actual.get(actual.currentGuest);
  let complete;
  state.handler = (name, args) => name === 'join_poll_as_guest'
    ? new Promise(resolve => { complete = () => resolve({ data: { participant: state.participant, guest_token: args.guest_token, created: true } }); })
    : undefined;
  const oldJoin = actual.joinPoll(pollId, 'Retry guest');
  actual.cleanupPollRealtime();
  state.handler = name => name === 'get_poll_detail_as_guest' ? { error: { code: '42501', message: 'Guest access denied' } } : undefined;
  await actual.loadPoll(pollId);
  state.handler = undefined;
  await actual.joinPoll(pollId, 'Guest again');
  const newCapability = actual.get(actual.currentGuest);
  assert.notEqual(newCapability.token, oldCapability.token);
  complete();
  await oldJoin;
  assert.deepEqual(actual.get(actual.currentGuest), newCapability);
  await actual.loadPoll(pollId);
  assert.deepEqual(actual.get(actual.currentGuest), newCapability);
});

for (const member of [true, false]) {
  test(`UUID invitation offers a join then loads protected detail (${member ? 'signed in' : 'guest'})`, async t => {
    const { actual, state } = await fixture(t, { member });
    let joined = false;
    state.handler = name => {
      if (name === 'get_poll_detail' && !joined) return { data: null, error: { code: '42501', message: 'Poll access denied' } };
      if (name === 'join_poll' || name === 'join_poll_as_guest') joined = true;
    };
    await actual.loadPoll(pollId);
    assert.equal(actual.get(actual.currentPoll), null);
    assert.equal(actual.get(actual.pollRequiresMembership), true);
    const html = actual.render(actual.Page).body;
    assert.match(html, /Join Poll/);
    assert.doesNotMatch(html, /Poll not found/);
    if (!member) assert.match(html, /Enter your name/);
    assert.equal(joined, false, 'Opening a private poll does not create membership');
    await actual.joinPoll(pollId, member ? undefined : 'Sam');
    await actual.loadPoll(pollId);
    assert.equal(actual.get(actual.currentPoll)?.id, pollId);
    assert.equal(actual.get(actual.pollRequiresMembership), false);
    assert.equal(actual.get(actual.currentPollParticipants).length, 1);
  });
}

test('UUID invitation is cleared on account change and not offered on transport or invalid payload errors', async t => {
  const { actual, state } = await fixture(t, { member: true });
  state.handler = () => ({ data: null, error: { code: '42501' } });
  await actual.loadPoll(pollId);
  assert.equal(actual.get(actual.pollRequiresMembership), true);
  actual.user.set({ id: '99999999-9999-4999-8999-999999999999' });
  assert.equal(actual.get(actual.pollRequiresMembership), false);
  for (const result of [{ data: null, error: { code: 'NETWORK' } }, { data: {}, error: null }]) {
    state.handler = () => result;
    await actual.loadPoll(pollId);
    assert.equal(actual.get(actual.pollRequiresMembership), false);
  }

});

test('the owner sees Edit poll in the header while members and guests do not', async t => {
  const { actual, state, primePage } = await fixture(t, { member: true });
  primePage(actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability }));
  const ownerHtml = actual.render(actual.Page).body;
  const header = ownerHtml.slice(ownerHtml.indexOf('<header'), ownerHtml.indexOf('</header>'));
  assert.match(header, />Edit poll</);
  assert.match(header, />Share</, 'Sharing moves into the header');
  assert.doesNotMatch(ownerHtml, /share-section/);
  actual.user.set({ id: '99999999-9999-4999-8999-999999999999' });
  actual.currentPoll.set(poll); actual.currentPollParticipants.set([state.participant]);
  assert.doesNotMatch(actual.render(actual.Page).body, />Edit poll</);
  actual.user.set(null); actual.currentPoll.set(poll);
  assert.doesNotMatch(actual.render(actual.Page).body, />Edit poll</);
});

test('member leave names the membership and accepts a repeated leave', async t => {
  const { actual, state } = await fixture(t, { member: true });
  await actual.loadPoll(pollId);
  state.handler = name => name === 'leave_poll' ? { data: { left: true } } : undefined;
  await actual.leavePoll(pollId, participantId);
  state.handler = name => name === 'leave_poll' ? { data: { left: false } } : undefined;
  await actual.leavePoll(pollId, participantId);
  const sent = { poll_uuid: pollId, participant_uuid: participantId };
  assert.deepEqual(state.calls.filter(call => call.name === 'leave_poll').map(call => call.args), [sent, sent]);
});

test('a left joined poll leaves the list at once, and an older list read cannot restore it', async t => {
  const { actual, state } = await fixture(t, { member: true });
  const joined = { ...poll, creator_id: '99999999-9999-4999-8999-999999999999' };
  const summary = { participant_count: 2, time_option_count: 1, earliest_start: null, latest_start: null };
  const page = role => ({ items: role === 'member' ? [{ poll: joined, role, ...summary }] : [], has_more: false, next_cursor: null, total_count: role === 'member' ? 1 : 0 });
  const held = [];
  let hold = false;
  state.handler = (name, args) => {
    if (name === 'leave_poll') return { data: { left: true } };
    if (name !== 'list_poll_summaries') return undefined;
    const reply = { data: page(args.role_filter) };
    return hold ? new Promise(resolve => held.push(() => resolve(reply))) : reply;
  };
  await actual.loadParticipatedPolls();
  assert.deepEqual(actual.get(actual.joinedPolls).map(row => row.id), [pollId]);
  hold = true;
  const older = actual.loadParticipatedPolls();
  while (held.length < 2) await new Promise(resolve => setImmediate(resolve));
  await actual.leavePoll(pollId, participantId);
  assert.deepEqual(actual.get(actual.joinedPolls), []);
  assert.deepEqual(actual.get(actual.polls), []);
  assert.equal(actual.get(actual.pollSummaries)[pollId], undefined);
  assert.equal(actual.get(actual.pollListSections).member.total, 0);
  held.forEach(release => release());
  await older;
  assert.deepEqual(actual.get(actual.joinedPolls), []);
});

test('leave failures are explained, and an unconfirmed result is refused', async t => {
  const { actual, state } = await fixture(t, { member: true });
  for (const [result, message] of [
    [{ error: { code: '42501', message: 'Poll is not accepting changes' } }, /closed, so you can no longer leave/],
    [{ error: { code: 'PGRST202', message: 'missing' } }, /temporarily unavailable/],
    [{ error: { code: '42501', message: 'Poll access denied' } }, /changed on another device\. Reload the poll/],
    [{ error: { code: '08000', message: 'network' } }, /could not confirm that you left/],
    [{ data: { removed: true } }, /could not confirm that you left/]
  ]) {
    state.handler = name => name === 'leave_poll' ? result : undefined;
    await assert.rejects(actual.leavePoll(pollId, participantId), message);
  }
});

test('guest leave sends its capability, then discards it with a left notice', async t => {
  const { actual, state, disk } = await fixture(t);
  await actual.joinPoll(pollId, 'Guest');
  const capability = actual.get(actual.currentGuest);
  await actual.loadPoll(pollId);
  state.handler = name => name === 'leave_poll' ? { data: { left: true } } : undefined;
  await actual.leavePoll(pollId, participantId);
  assert.deepEqual(state.calls.find(call => call.name === 'leave_poll').args,
    { poll_uuid: pollId, participant_uuid: participantId, guest_token: capability.token });
  assert.equal(actual.get(actual.currentGuest), null);
  assert.match(actual.get(actual.guestNotice), /You left this poll/);
  assert.equal([...disk.values.keys()].some(key => key.startsWith('meeting-scheduler:guest')), false);
  // The next join must mint a new capability: the old one was deleted with the row.
  await actual.joinPoll(pollId, 'Guest again');
  assert.notEqual(state.calls.filter(call => call.name === 'join_poll_as_guest').at(-1).args.guest_token, capability.token);
});

test('a guest leave retried after its capability was deleted completes without an error', async t => {
  const { actual, state, disk } = await fixture(t);
  await actual.joinPoll(pollId, 'Guest');
  await actual.loadPoll(pollId);
  state.handler = name => name === 'leave_poll' ? { error: { code: '42501', message: 'Guest access denied' } } : undefined;
  await actual.leavePoll(pollId, participantId);
  assert.equal(actual.get(actual.currentGuest), null);
  assert.equal([...disk.values.keys()].some(key => key.startsWith('meeting-scheduler:guest:')), false);
  await assert.rejects(actual.leavePoll(pollId, participantId), error => error.message === 'Guest access denied');
  assert.equal(state.calls.filter(call => call.name === 'leave_poll').length, 1);
});

test('a guest who cannot leave a closed poll keeps the capability', async t => {
  const { actual, state } = await fixture(t);
  await actual.joinPoll(pollId, 'Guest');
  const capability = actual.get(actual.currentGuest);
  state.handler = name => name === 'leave_poll' ? { error: { code: '42501', message: 'Poll is not accepting changes' } } : undefined;
  await assert.rejects(actual.leavePoll(pollId, participantId), /closed/);
  assert.deepEqual(actual.get(actual.currentGuest), capability);
});

test('a guest draft captured before leaving is forgotten even after the editor changes owner', async t => {
  const { actual } = await fixture(t);
  await actual.joinPoll(pollId, 'Guest');
  await actual.loadPoll(pollId);
  const commands = { save: actual.saveAvailability, load: actual.loadAvailability };
  const owner = `guest:${participantId}`;
  const editor = actual.createAvailabilityEditor(commands);
  editor.setOwner(owner);
  editor.initialize(actual.get(actual.currentAvailability));
  editor.setComment('Unsent guest draft');
  const forgetDraft = editor.recoveryToForget();
  // Dropping the capability resets the page's editor owner, which records the draft again.
  editor.setOwner(null);
  forgetDraft();
  const reopened = actual.createAvailabilityEditor(commands);
  reopened.setOwner(owner);
  reopened.initialize(snapshot());
  assert.equal(actual.get(reopened).comment, 'Saved comment');
});

test('discarding after a leave drops the draft and its recovered copy', async t => {
  const { actual } = await fixture(t, { member: true });
  await actual.loadPoll(pollId);
  const commands = { save: actual.saveAvailability, load: actual.loadAvailability };
  const editor = actual.createAvailabilityEditor(commands);
  editor.setOwner(memberId);
  editor.initialize(actual.get(actual.currentAvailability));
  editor.setComment('Unsent draft');
  editor.discard();
  assert.equal(actual.get(editor).snapshot, null);
  assert.equal(actual.get(editor).dirty, false);
  const reopened = actual.createAvailabilityEditor(commands);
  reopened.setOwner(memberId);
  reopened.initialize(snapshot());
  assert.equal(actual.get(reopened).comment, 'Saved comment');
});

test('the participants section offers Leave Poll only to participants of an open poll', async t => {
  const { actual, state, primePage } = await fixture(t, { member: true });
  primePage(actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability }));
  assert.match(actual.render(actual.Page).body, />Leave Poll</);
  actual.currentPoll.set({ ...poll, status: 'closed' });
  assert.doesNotMatch(actual.render(actual.Page).body, />Leave Poll</);
  actual.currentPoll.set({ ...poll, closes_at: '2020-01-01T00:00:00Z' });
  assert.doesNotMatch(actual.render(actual.Page).body, />Leave Poll</);
  actual.user.set({ id: '99999999-9999-4999-8999-999999999999' });
  actual.currentPoll.set(poll); actual.currentPollParticipants.set([state.participant]);
  assert.doesNotMatch(actual.render(actual.Page).body, />Leave Poll</);
  actual.user.set(null); actual.currentPoll.set(poll); actual.currentPollParticipants.set([state.participant]);
  actual.currentGuest.set({ participantId, token: 'ab'.repeat(32) });
  assert.match(actual.render(actual.Page).body, />Leave Poll</);
});

test('a guest with nothing answered gets the card stack without tabs', async t => {
  const { actual, primePage } = await fixture(t);
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(snapshot({ responses: [] }));
  primePage(editor);
  actual.currentPollTimeOptions.set([option, { ...option, id: secondOption, start_time: '2026-11-02T12:00:00Z', end_time: '2026-11-02T13:30:00Z' }]);
  const html = actual.render(actual.Page).body;
  assert.doesNotMatch(html, /role="tablist"/, 'only the host keeps the tabs');
  assert.match(html, /0 of 2 answered/);
  assert.match(html, /aria-roledescription="time option"/);
  assert.match(html, /Option 1 of 2/);
  assert.match(html, /aria-label="Available for Sunday, November 1, [^"]+"/);
  assert.match(html, />Skip for now</);
  assert.match(html, /aria-label="Undo last answer"[^>]*disabled/);
  assert.match(html, /class="gesture-key[^"]*" aria-hidden="true"/);
  assert.doesNotMatch(html, /See group results|Add a comment/, 'the comment area comes with the finished screen');
});

test('coming back to a saved response opens Your answers with no count, no Undo and no save bar', async t => {
  const { actual, primePage } = await fixture(t);
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(snapshot({ comment: null, responses: [response('available')] }));
  primePage(editor);
  let html = actual.render(actual.Page).body;
  assert.match(html, /Your answers are in/);
  assert.match(html, /Saved Oct 2[23]\. Change any time below\./, "the date of the last change, in the viewer's zone");
  assert.match(html, /aria-expanded="true" aria-controls="your-answers"/);
  assert.doesNotMatch(html, /of 1 answered/);
  assert.doesNotMatch(html, /Undo last answer/);
  assert.doesNotMatch(html, /Unsaved changes/);
  assert.match(html, /1 available/);
  assert.match(html, /Add a comment/);
  assert.match(html, /See group results/);
  // An edit is a draft: the row says what it was, and the bar counts it.
  editor.setResponse(optionId, 'maybe');
  html = actual.render(actual.Page).body;
  assert.match(html, /Edited · was Available/);
  assert.match(html, /aria-label="[^"]*: Maybe\. Edited, was Available\."/);
  assert.match(html, /role="region" aria-label="Unsaved changes"/);
  assert.match(html, />1 unsaved change</);
  assert.match(html, />Update response</);
  assert.match(html, />Discard</);
  assert.match(html, /1 maybe/);
  // A changed comment is one more change, and its field shows.
  editor.setComment('Weeknights work');
  html = actual.render(actual.Page).body;
  assert.match(html, />2 unsaved changes</);
  assert.match(html, /Comment for /);
  editor.revert();
  assert.doesNotMatch(actual.render(actual.Page).body, /Unsaved changes/);
});

test('a saved comment shows with Edit; the host keeps the tabs', async t => {
  const { actual, primePage } = await fixture(t, { member: true });
  const editor = actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability });
  editor.initialize(snapshot({ responses: [response('unavailable')] }));
  primePage(editor);
  const html = actual.render(actual.Page).body;
  assert.match(html, /role="tablist"/);
  assert.match(html, /Your comment/);
  assert.match(html, /Saved comment/);
  assert.match(html, /aria-label="Edit your comment"/);
  assert.match(html, /1 unavailable/);
});

test('group results rank options, mark the best and show the viewer\'s saved answer', async t => {
  const { actual, state, primePage } = await fixture(t);
  primePage(actual.createAvailabilityEditor({ save: actual.saveAvailability, load: actual.loadAvailability }));
  const later = { ...option, id: secondOption, start_time: '2026-11-02T12:00:00Z', end_time: '2026-11-02T13:00:00Z' };
  actual.currentPollTimeOptions.set([option, later]);
  actual.currentPollParticipants.set([
    { ...state.participant, submitted_at: '2026-10-23T00:00:00Z' },
    { ...state.participant, id: memberId, user_id: memberId, anonymous_name: 'Dana Lee', submitted_at: '2026-10-23T00:00:00Z' },
    { ...state.participant, id: 'waiting-participant', anonymous_name: 'Sam', submitted_at: null }
  ]);
  actual.currentPollResponses.set([
    { id: 'a', participant_id: participantId, time_option_id: optionId, status: 'maybe', note: null, updated_at: '2026-10-23T00:00:00Z' },
    { id: 'b', participant_id: participantId, time_option_id: secondOption, status: 'available', note: null, updated_at: '2026-10-23T00:00:00Z' },
    { id: 'c', participant_id: memberId, time_option_id: secondOption, status: 'available', note: null, updated_at: '2026-10-23T00:00:00Z' }
  ]);
  const html = actual.render(actual.ResultsPage).body;
  assert.match(html, /Group results/);
  assert.match(html, />\s*Your answers\s*</);
  assert.match(html, /Planning · 2 of 3 answered/);
  // Two yes beats one maybe, so the later option leads and is the best so far.
  assert.ok(html.indexOf('Mon, Nov 2') < html.indexOf('Sun, Nov 1'));
  assert.match(html, /class="option[^"]* best/);
  assert.match(html, /Best so far/);
  assert.match(html, />You: Available</);
  assert.match(html, />You: Maybe</);
  assert.match(html, /aria-label="Monday, November 2, [^"]*\. Best so far\. 2 yes, 0 maybe, 0 no, 1 waiting\. You: Available\. Said yes: Guest and Dana Lee\."/);
  assert.match(html, />DL</);
  assert.match(html, /Still waiting on Sam\. Dana Lee picks the final day\./);
});
