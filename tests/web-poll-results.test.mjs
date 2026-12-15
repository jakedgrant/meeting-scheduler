import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

// The lines and picks on the poll page's Results tab, bundled from the web source.
const requireWeb = createRequire(new URL('../apps/web/package.json', import.meta.url));
const { build } = requireWeb('esbuild');
const root = resolve(fileURLToPath(new URL('..', import.meta.url)));
const directory = await mkdtemp(join(tmpdir(), 'web-poll-results-'));
const output = join(directory, 'bundle.mjs');
await build({
  stdin: { contents: `export * from '${join(root, 'apps/web/src/lib/poll-results.ts')}';`, resolveDir: join(root, 'apps/web') },
  outfile: output, bundle: true, platform: 'node', format: 'esm', tsconfigRaw: {}
});
const results = await import(pathToFileURL(output));
test.after(() => rm(directory, { recursive: true, force: true }));

const summary = (available, maybe = 0, unavailable = 0, noResponse = 0) => ({ available, maybe, unavailable, noResponse });
const person = (name, submitted = false, profile = null) =>
  ({ anonymous_name: profile ? null : name, profiles: profile ? { display_name: profile } : null, submitted_at: submitted ? '2026-12-01T00:00:00Z' : null });

test('a participant is named by profile, then by the name they joined with, then Anonymous', () => {
  assert.equal(results.participantName(person('Sam', false, 'Samantha')), 'Samantha');
  assert.equal(results.participantName(person('Sam')), 'Sam');
  assert.equal(results.participantName({ anonymous_name: '', profiles: { display_name: null } }), 'Anonymous');
});

test('the best day is the top ranked option, only when someone can make it', () => {
  const ranked = [{ id: 'a' }, { id: 'b' }];
  assert.equal(results.bestOptionId(ranked, new Map([['a', summary(2)], ['b', summary(1)]])), 'a');
  assert.equal(results.bestOptionId(ranked, new Map([['a', summary(0, 3)], ['b', summary(0, 1)]])), null);
  assert.equal(results.bestOptionId(ranked, null), null, 'Nothing is called best while responses load');
  assert.equal(results.bestOptionId([], new Map()), null);
});

test('the Results tab shows four options before the disclosure, which names how many it hides', () => {
  assert.equal(results.LEADING_OPTION_COUNT, 4);
  assert.equal(results.moreOptionsLabel(3, false), 'Show 3 more');
  assert.equal(results.moreOptionsLabel(3, true), 'Show fewer');
});

test('counts read yes, maybe, no', () => {
  assert.equal(results.countsLabel(summary(6, 1, 0, 2)), '6 yes · 1 maybe · 0 no');
});

test('the waiting line names who has not answered, and counts past three', () => {
  assert.equal(results.waitingLine([person('Dana', true), person('Sam'), person('Priya')]), 'Still waiting on Sam and Priya');
  assert.equal(results.waitingLine([person('Sam')]), 'Still waiting on Sam');
  assert.equal(results.waitingLine(['A', 'B', 'C', 'D', 'E'].map(name => person(name))), 'Still waiting on A, B, and 3 others');
  assert.equal(results.waitingLine([person('Dana', true)]), null);
});

test('the answered count counts participants who sent answers', () => {
  assert.equal(results.answeredLabel([person('Dana', true), person('Sam'), person('Priya', true)]), '2 of 3 answered');
  assert.equal(results.answeredLabel([]), '0 of 0 answered');
});

test('yes names keep roster order, take each participant\'s last answer, and skip anyone not in the poll', () => {
  const roster = [{ id: 'bo', ...person('Bo') }, { id: 'cy', ...person('Cy') }];
  const answer = (participant, option, status) => ({ participant_id: participant, time_option_id: option, status });
  const names = results.yesNamesByOption(roster, [
    answer('cy', 'second', 'maybe'),
    answer('cy', 'second', 'available'),
    answer('bo', 'second', 'available'),
    answer('left', 'second', 'available'),
    answer('bo', 'first', 'unavailable')
  ]);
  assert.deepEqual(names.get('second'), ['Bo', 'Cy']);
  assert.equal(names.has('first'), false);
});
