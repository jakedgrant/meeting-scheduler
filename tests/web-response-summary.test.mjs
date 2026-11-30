import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

// Poll results counted against the roster, bundled from the web source.
const requireWeb = createRequire(new URL('../apps/web/package.json', import.meta.url));
const { build } = requireWeb('esbuild');
const root = resolve(fileURLToPath(new URL('..', import.meta.url)));
const directory = await mkdtemp(join(tmpdir(), 'web-response-summary-'));
const output = join(directory, 'bundle.mjs');
await build({
  stdin: { contents: `export * from '${join(root, 'apps/web/src/lib/response-summary.ts')}';`, resolveDir: join(root, 'apps/web') },
  outfile: output, bundle: true, platform: 'node', format: 'esm', tsconfigRaw: {}
});
const summary = await import(pathToFileURL(output));
test.after(() => rm(directory, { recursive: true, force: true }));

const options = [{ id: 'first' }, { id: 'second' }];
const participants = ['ana', 'ben', 'cy', 'dee', 'eli'].map(id => ({ id }));
const answer = (participant_id, time_option_id, status) => ({ participant_id, time_option_id, status });

test('every participant lands in exactly one bucket per option', () => {
  const summaries = summary.responseSummaries(options, participants, [
    answer('ana', 'first', 'available'), answer('ben', 'first', 'available'),
    answer('ana', 'second', 'maybe'), answer('cy', 'second', 'unavailable')
  ]);
  assert.deepEqual(summaries.get('first'), { available: 2, maybe: 0, unavailable: 0, noResponse: 3 });
  assert.deepEqual(summaries.get('second'), { available: 0, maybe: 1, unavailable: 1, noResponse: 3 });
});

test('someone who answered nothing counts as no response on every option', () => {
  const summaries = summary.responseSummaries(options, participants, []);
  for (const option of options) assert.deepEqual(summaries.get(option.id), { available: 0, maybe: 0, unavailable: 0, noResponse: 5 });
});

test('responses outside the roster or the options are ignored', () => {
  const summaries = summary.responseSummaries(options, [{ id: 'ana' }], [
    answer('departed', 'first', 'available'), answer('ana', 'removed-option', 'available')
  ]);
  assert.deepEqual(summaries.get('first'), { available: 0, maybe: 0, unavailable: 0, noResponse: 1 });
  assert.equal(summaries.has('removed-option'), false);
});

test('a repeated answer counts its participant once, last answer winning', () => {
  const summaries = summary.responseSummaries(options, [{ id: 'ana' }], [
    answer('ana', 'first', 'unavailable'), answer('ana', 'first', 'available')
  ]);
  assert.deepEqual(summaries.get('first'), { available: 1, maybe: 0, unavailable: 0, noResponse: 0 });
});

test('unloaded responses give no summaries, not all no-response', () => {
  assert.equal(summary.responseSummaries(options, participants, null), null);
});

test('tally segments keep yes, maybe, no, no-response order and skip empty counts', () => {
  assert.deepEqual(summary.tallySegments({ available: 2, maybe: 0, unavailable: 1, noResponse: 2 }),
    [{ outcome: 'available', count: 2 }, { outcome: 'unavailable', count: 1 }, { outcome: 'no_response', count: 2 }]);
  assert.deepEqual(summary.tallySegments({ available: 0, maybe: 0, unavailable: 0, noResponse: 0 }), []);
});

test('the tally label names every count', () => {
  assert.equal(summary.tallyLabel({ available: 2, maybe: 1, unavailable: 0, noResponse: 2 }), '2 yes, 1 maybe, 0 no, 2 no response');
});

test('ranking: most yes, most maybe, fewest no, then earliest start', () => {
  const option = (id, start_time) => ({ id, start_time });
  const ranked = summary.rankTimeOptions([
    option('late-tie', '2026-12-03T00:00:00Z'),
    option('conflict', '2026-12-01T00:00:00Z'),
    option('early-tie', '2026-12-02T00:00:00Z'),
    option('more-maybe', '2026-12-04T00:00:00Z'),
    option('most-yes', '2026-12-05T00:00:00Z')
  ], new Map([
    ['late-tie', { available: 1, maybe: 0, unavailable: 0, noResponse: 4 }],
    ['conflict', { available: 1, maybe: 0, unavailable: 2, noResponse: 2 }],
    ['early-tie', { available: 1, maybe: 0, unavailable: 0, noResponse: 4 }],
    ['more-maybe', { available: 1, maybe: 1, unavailable: 3, noResponse: 0 }],
    ['most-yes', { available: 3, maybe: 0, unavailable: 2, noResponse: 0 }]
  ]));
  assert.deepEqual(ranked.map(entry => entry.id), ['most-yes', 'more-maybe', 'early-tie', 'late-tie', 'conflict']);
});

test('without summaries the options keep their order', () => {
  const ordered = [{ id: 'b', start_time: '2026-12-02T00:00:00Z' }, { id: 'a', start_time: '2026-12-01T00:00:00Z' }];
  assert.deepEqual(summary.rankTimeOptions(ordered, null).map(entry => entry.id), ['b', 'a']);
});
