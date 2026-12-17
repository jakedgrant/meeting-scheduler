import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

// The swipe poll's gesture rules, labels, draft counting and editor, bundled from the web source.
const requireWeb = createRequire(new URL('../apps/web/package.json', import.meta.url));
const { build } = requireWeb('esbuild');
const root = resolve(fileURLToPath(new URL('..', import.meta.url)));
const lib = join(root, 'apps/web/src/lib');
const directory = await mkdtemp(join(tmpdir(), 'web-swipe-poll-'));
const output = join(directory, 'bundle.mjs');
await build({
  stdin: {
    contents: `export * from '${lib}/swipe-poll.ts'; export * from '${lib}/leave-save.ts'; export {createAvailabilityEditor, forgetDeviceDrafts} from '${lib}/availability-editor.ts'; export {get} from 'svelte/store';`,
    resolveDir: join(root, 'apps/web')
  },
  outfile: output, bundle: true, platform: 'node', format: 'esm', tsconfigRaw: {}
});
const swipe = await import(pathToFileURL(output));
test.after(() => rm(directory, { recursive: true, force: true }));

const pollId = '11111111-1111-4111-8111-111111111111';
const participantId = '22222222-2222-4222-8222-222222222222';
const optionA = '44444444-4444-4444-8444-44444444444a';
const optionB = '44444444-4444-4444-8444-44444444444b';
const saved = (status, id = optionA) => ({ id: `r-${id}`, time_option_id: id, status, note: null, updated_at: '2026-12-16T18:00:00Z' });
const snapshot = (overrides = {}) => ({ participant_id: participantId, poll_id: pollId, version: 1, comment: null, responses: [], ...overrides });

test('a drag answers only past 90 px; up wins only when it is more up than sideways', () => {
  assert.equal(swipe.swipeAnswer(91, 0), 'available');
  assert.equal(swipe.swipeAnswer(-91, 0), 'unavailable');
  assert.equal(swipe.swipeAnswer(0, -91), 'maybe');
  assert.equal(swipe.swipeAnswer(90, 0), null, 'exactly the threshold springs back');
  assert.equal(swipe.swipeAnswer(0, 200), null, 'down never answers');
  assert.equal(swipe.swipeAnswer(100, -95), 'available', 'more sideways than up');
  assert.equal(swipe.swipeAnswer(95, -100), 'maybe', 'more up than sideways');
});

test('the stamp leads after 8 px and is fully on at the threshold; the tint is 12% of it', () => {
  assert.equal(swipe.leadingAnswer(8, 0), null);
  assert.equal(swipe.leadingAnswer(9, 0), 'available');
  assert.equal(swipe.leadingAnswer(-3, -20), 'maybe');
  assert.deepEqual(swipe.dragProgress(45, 0), { stamp: 0.5, tint: 0.06, promote: 0.375 });
  assert.equal(swipe.dragProgress(90, 0).stamp, 1);
  assert.equal(swipe.dragProgress(300, 0).stamp, 1);
  assert.equal(swipe.dragProgress(120, 0).promote, 1, 'the card behind is in front at 120 px');
  assert.equal(swipe.dragProgress(0, 50).stamp, 0, 'down travel shows nothing');
});

test('skip sends the top card to the back, and a lone card stays', () => {
  assert.deepEqual(swipe.skipped(['a', 'b', 'c']), ['b', 'c', 'a']);
  assert.deepEqual(swipe.skipped(['a']), ['a']);
});

test('the stack resumes the unanswered cards in their stored order, then any others', () => {
  const options = [{ id: 'a' }, { id: 'b' }, { id: 'c' }, { id: 'd' }];
  assert.deepEqual(swipe.stackOrder(options, new Set()), ['a', 'b', 'c', 'd']);
  assert.deepEqual(swipe.stackOrder(options, new Set(['b']), ['c', 'b', 'gone', 'a']), ['c', 'a', 'd']);
  assert.deepEqual(swipe.stackOrder(options, new Set(['a', 'b', 'c', 'd'])), []);
});

test('the stored stack survives bad storage and clears when empty', () => {
  const values = new Map();
  const storage = { getItem: key => values.get(key) ?? null, setItem: (key, value) => values.set(key, value), removeItem: key => values.delete(key) };
  const key = swipe.stackKey('owner', pollId);
  swipe.writeStoredStack(storage, key, ['b', 'a']);
  assert.deepEqual(swipe.readStoredStack(storage, key), ['b', 'a']);
  swipe.writeStoredStack(storage, key, []);
  assert.equal(values.has(key), false);
  values.set(key, '{not json');
  assert.deepEqual(swipe.readStoredStack(storage, key), []);
  const throwing = { getItem() { throw Error('SecurityError'); }, setItem() { throw Error('QuotaExceeded'); }, removeItem() { throw Error('SecurityError'); } };
  assert.deepEqual(swipe.readStoredStack(throwing, key), []);
  assert.doesNotThrow(() => swipe.writeStoredStack(throwing, key, ['a']));
});

test('count chips leave out answers with none', () => {
  const counts = swipe.statusCounts(['available', 'available', 'unavailable']);
  assert.deepEqual(swipe.countChips(counts).map(chip => chip.label), ['2 available', '1 unavailable']);
});

test('unsaved changes count edited answers plus a changed comment, ignoring surrounding spaces', () => {
  const draft = { [optionA]: { status: 'maybe' }, [optionB]: { status: 'available' } };
  const responses = [saved('available', optionA), saved('available', optionB)];
  assert.equal(swipe.unsavedChangeCount(draft, responses, 'Hi', 'Hi'), 1);
  assert.equal(swipe.unsavedChangeCount(draft, responses, '  Hi ', 'Hi'), 1, 'spaces alone are no change');
  assert.equal(swipe.unsavedChangeCount(draft, responses, 'Hello', 'Hi'), 2);
  assert.equal(swipe.unsavedChangeCount({ [optionA]: { status: 'available' }, [optionB]: { status: 'available' } }, responses, '', null), 0);
  assert.equal(swipe.unsavedLabel(1), '1 unsaved change');
  assert.equal(swipe.unsavedLabel(3), '3 unsaved changes');
});

test('cards read dates, durations and times the way the design shows them', () => {
  const card = swipe.optionCard({ id: 'x', start_time: '2027-01-16T01:00:00Z', end_time: '2027-01-16T02:30:00Z', is_all_day: false }, 1, 'UTC', 'America/Chicago');
  assert.deepEqual(
    { weekday: card.weekday, date: card.date, short: card.short, long: card.long, time: card.time, length: card.length },
    { weekday: 'Friday', date: 'Jan 15', short: 'Fri, Jan 15', long: 'Friday, January 15', time: '7–8:30 PM', length: '1 hr 30 min' });
  const allDay = swipe.optionCard({ id: 'y', start_time: '2027-01-24T06:00:00Z', end_time: '2027-01-25T06:00:00Z', is_all_day: true }, 5, 'America/Chicago', 'Pacific/Auckland');
  assert.equal(allDay.date, 'Jan 24');
  assert.equal(allDay.time, 'All day');
  assert.equal(allDay.length, 'Any time that day');
  assert.equal(swipe.durationLabel({ start_time: '2027-01-01T00:00:00Z', end_time: '2027-01-01T00:45:00Z', is_all_day: false }), '45 min');
  assert.equal(swipe.durationLabel({ start_time: '2027-01-01T00:00:00Z', end_time: '2027-01-01T02:00:00Z', is_all_day: false }), '2 hr');
  assert.equal(swipe.spokenTime('7–8:30 PM'), '7 to 8:30 PM');
});

test('the calendar section follows the Google free/busy check and never names an event', () => {
  const base = { connected: true, loading: false, busy: false, unchecked: false, intervals: [], viewerZone: 'UTC' };
  assert.deepEqual(swipe.cardCalendar({ ...base, connected: false }), { kind: 'hidden' });
  assert.deepEqual(swipe.cardCalendar({ ...base, loading: true }), { kind: 'loading' });
  assert.deepEqual(swipe.cardCalendar({ ...base, unchecked: true }), { kind: 'failed' });
  assert.deepEqual(swipe.cardCalendar(base), { kind: 'free' });
  assert.deepEqual(swipe.cardCalendar({ ...base, busy: true }), { kind: 'busy', rows: [{ title: 'Busy', source: 'Google Calendar' }] });
  const twoBusy = swipe.cardCalendar({ ...base, busy: true, intervals: [
    { start: '2027-01-15T18:30:00Z', end: '2027-01-15T19:30:00Z' }, { start: '2027-01-15T21:00:00Z', end: '2027-01-15T22:00:00Z' }] });
  assert.deepEqual(twoBusy.rows.map(row => row.source), ['Google Calendar · 6:30–7:30 PM', 'Google Calendar · 9–10 PM']);
  assert.equal(swipe.calendarHeading(twoBusy), '2 conflicts on your calendar');
  assert.equal(swipe.calendarHeading({ kind: 'free' }), 'Your calendar');
  const card = swipe.optionCard({ id: 'x', start_time: '2027-01-15T19:00:00Z', end_time: '2027-01-15T20:30:00Z', is_all_day: false }, 1, 'UTC', 'UTC');
  assert.equal(swipe.cardLabel(card, { kind: 'free' }), "Friday, January 15, 7 to 8:30 PM. You're free.");
  assert.match(swipe.cardLabel(card, twoBusy), /2 conflicts: Busy, Google Calendar · 6:30 to 7:30 PM; Busy/);
});

test('initials and the saved date for the finished screen', () => {
  assert.equal(swipe.initials('Dana Lee'), 'DL');
  assert.equal(swipe.initials('mike'), 'M');
  assert.equal(swipe.savedDateLabel([saved('available')], 'UTC'), 'Dec 16');
  assert.equal(swipe.savedDateLabel([], 'UTC'), null);
});

test('the undo save sends the version before the leave-save over the version it made', () => {
  const previous = snapshot({ version: 3, comment: 'Old', responses: [saved('unavailable', optionB), saved('available', optionA)] });
  const current = snapshot({ version: 4, comment: 'New', responses: [saved('maybe', optionA)] });
  const save = swipe.undoSave(previous, current);
  assert.equal(save.expectedVersion, 4);
  assert.equal(save.comment, 'Old');
  assert.deepEqual(save.responses.map(entry => [entry.time_option_id, entry.status]), [[optionA, 'available'], [optionB, 'unavailable']]);
  assert.match(save.requestId, /^[0-9a-f-]{36}$/);
});

function editorWith(handlers = {}) {
  const calls = [];
  const editor = swipe.createAvailabilityEditor({
    save: async save => { calls.push(save); return handlers.save ? handlers.save(save) : snapshot({ version: save.expectedVersion + 1, comment: save.comment, responses: save.responses.map(entry => saved(entry.status, entry.time_option_id)) }); },
    load: async () => handlers.load ? handlers.load() : snapshot({ version: 9, responses: [saved('unavailable')] })
  });
  return { editor, calls };
}

test('clearing an answer and reverting leave no draft behind', async () => {
  const { editor, calls } = editorWith();
  editor.initialize(snapshot({ responses: [saved('available')] }));
  editor.setResponse(optionB, 'maybe');
  editor.clearResponse(optionB);
  assert.equal(swipe.get(editor).responses[optionB], undefined);
  editor.setResponse(optionA, 'unavailable');
  editor.revert();
  const state = swipe.get(editor);
  assert.equal(state.responses[optionA].status, 'available');
  assert.equal(state.dirty, false);
  assert.equal(calls.length, 0, 'Discard sends nothing');
});

test('an edit made while a save is in flight stays a draft on the new version', async () => {
  let release;
  const { editor } = editorWith({ save: save => new Promise(resolve => { release = () => resolve(snapshot({ version: 2, responses: save.responses.map(entry => saved(entry.status, entry.time_option_id)) })); }) });
  editor.initialize(snapshot({ responses: [saved('available')] }));
  editor.setResponse(optionA, 'maybe');
  const saving = editor.save();
  editor.setResponse(optionA, 'unavailable');
  release();
  assert.equal(await saving, true);
  const state = swipe.get(editor);
  assert.equal(state.snapshot.version, 2);
  assert.equal(state.snapshot.responses[0].status, 'maybe');
  assert.equal(state.responses[optionA].status, 'unavailable');
  assert.equal(state.dirty, true);
});

test('the save sent while leaving reuses its request ID for the next save', async () => {
  const { editor, calls } = editorWith();
  editor.initialize(snapshot({ responses: [saved('available')] }));
  editor.setResponse(optionA, 'maybe');
  const pending = editor.pendingSave();
  assert.equal(pending.expectedVersion, 1);
  await editor.save();
  assert.equal(calls[0].requestId, pending.requestId);
});

test('a draft based on an older saved version opens as a change from another device', async () => {
  const values = new Map();
  globalThis.localStorage = { getItem: key => values.get(key) ?? null, setItem: (key, value) => values.set(key, value), removeItem: key => values.delete(key) };
  try {
    const first = editorWith().editor;
    first.setOwner('member');
    first.initialize(snapshot({ responses: [saved('available')] }));
    first.setResponse(optionA, 'maybe');
    assert.equal(values.size, 1, 'the draft is kept on the device');
    // Another device saved version 5 meanwhile.
    const { editor, calls } = editorWith({ load: () => snapshot({ version: 5, responses: [saved('unavailable')] }) });
    editor.setOwner('member');
    editor.initialize(snapshot({ version: 5, responses: [saved('unavailable')] }));
    assert.equal(swipe.get(editor).conflict, true);
    assert.match(swipe.get(editor).error, /changed on another device/);
    assert.equal(swipe.get(editor).responses[optionA].status, 'maybe', 'the draft is kept until the person chooses');
    // Keep mine: adopt version 5, then save this device's draft over it.
    assert.equal(await editor.keepMine(), true);
    assert.equal(calls.at(-1).expectedVersion, 5);
    assert.equal(calls.at(-1).responses[0].status, 'maybe');
    assert.equal(values.size, 0, 'a successful save forgets the draft');
  } finally {
    delete globalThis.localStorage;
  }
});

test('Use the latest drops the draft for the newest saved version', async () => {
  const { editor, calls } = editorWith({
    save: () => { throw { code: 'PT409', message: 'Responses changed since the expected version' }; },
    load: () => snapshot({ version: 7, comment: 'From the phone', responses: [saved('unavailable')] })
  });
  editor.initialize(snapshot({ responses: [saved('available')] }));
  editor.setResponse(optionA, 'maybe');
  assert.equal(await editor.save(), false);
  assert.equal(swipe.get(editor).conflict, true);
  await editor.useLatest();
  const state = swipe.get(editor);
  assert.equal(state.conflict, false);
  assert.equal(state.dirty, false);
  assert.equal(state.responses[optionA].status, 'unavailable');
  assert.equal(state.comment, 'From the phone');
  assert.equal(calls.length, 1);
});

test('signing out drops only that account\'s kept drafts and card orders', () => {
  const store = new Map([
    ['meeting-scheduler:availability:user-a:poll:participant', '{"comment":"private"}'],
    ['meeting-scheduler:swipe-stack:user-a:poll', '["x"]'],
    ['meeting-scheduler:availability:user-b:poll:participant', '{}'],
    ['unrelated', '1']
  ]);
  globalThis.localStorage = {
    get length() { return store.size; },
    key: index => [...store.keys()][index] ?? null,
    getItem: key => store.get(key) ?? null,
    setItem: (key, value) => store.set(key, value),
    removeItem: key => store.delete(key)
  };
  try {
    swipe.forgetDeviceDrafts('user-a');
    assert.deepEqual([...store.keys()], ['meeting-scheduler:availability:user-b:poll:participant', 'unrelated']);
  } finally {
    delete globalThis.localStorage;
  }
});
