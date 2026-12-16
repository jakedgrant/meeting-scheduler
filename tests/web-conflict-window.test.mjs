import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

// The conflict window choices and caption, bundled from the web source.
const requireWeb = createRequire(new URL('../apps/web/package.json', import.meta.url));
const { build } = requireWeb('esbuild');
const root = resolve(fileURLToPath(new URL('..', import.meta.url)));
const directory = await mkdtemp(join(tmpdir(), 'web-conflict-window-'));
const output = join(directory, 'bundle.mjs');
await build({
  stdin: { contents: `export * from '${join(root, 'apps/web/src/lib/conflict-window.ts')}';`, resolveDir: join(root, 'apps/web') },
  outfile: output, bundle: true, platform: 'node', format: 'esm', tsconfigRaw: {}
});
const window = await import(pathToFileURL(output));
test.after(() => rm(directory, { recursive: true, force: true }));

test('the choices match the profiles column check', () => {
  assert.deepEqual(window.CONFLICT_WINDOWS.map(choice => choice.minutes), Array.from({ length: 13 }, (_, step) => step * 15));
  assert.deepEqual(window.CONFLICT_WINDOWS.slice(0, 6).map(choice => choice.label),
    ['None', '15 minutes', '30 minutes', '45 minutes', '1 hour', '1 hour, 15 minutes']);
  assert.equal(window.CONFLICT_WINDOWS.at(-1).label, '3 hours');
});

test('a missing profile, a profile without the column or an unknown choice means no window', () => {
  for (const value of [undefined, null, 50, 195, -15]) assert.equal(window.conflictWindow(value), 0, String(value));
  assert.equal(window.conflictWindow(60), 60);
});

test('the caption names the window only when there is one', () => {
  assert.equal(window.conflictWindowPhrase(0), '');
  assert.equal(window.conflictWindowPhrase(15), ', including events within 15 minutes');
  assert.equal(window.conflictWindowPhrase(60), ', including events within 1 hour');
});

test('the label is the chosen window, or null with none', () => {
  assert.equal(window.conflictWindowLabel(0), null);
  assert.equal(window.conflictWindowLabel(120), '2 hours');
  assert.equal(window.conflictWindowLabel(165), '2 hours, 45 minutes');
});
