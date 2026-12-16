import { PGlite } from '@electric-sql/pglite';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { bootstrapCreationDatabase } from './helpers/creation-database.mjs';

const migration = '20261216000000_profile_conflict_window.sql';
const deny = error => error.code === '42501';
const violatesCheck = error => error.code === '23514';

test('the calendar conflict window is stored per account', async t => {
  const db = new PGlite(); t.after(() => db.close());
  const rows = async (sql, params = []) => (await db.query(sql, params)).rows;
  const user = async (id = randomUUID()) => {
    await db.query('INSERT INTO auth.users(id,email) VALUES($1,$2)', [id, `${id}@test.invalid`]);
    return id;
  };
  const as = async (id, action, role = id ? 'authenticated' : 'anon') => {
    await db.query("SELECT set_config('request.jwt.claim.sub',$1,false)", [id ?? '']);
    await db.query("SELECT set_config('request.jwt.claims',$1,false)", [JSON.stringify({ role, sub: id })]);
    await db.exec(`SET ROLE ${role}`);
    try { return await action(); } finally { await db.exec('RESET ROLE'); }
  };
  const windowOf = async id =>
    (await rows('SELECT conflict_window_minutes AS minutes FROM public.profiles WHERE id=$1', [id]))[0].minutes;

  // An account that signed up before the migration.
  let existing;
  await bootstrapCreationDatabase(db, async name => { if (name === migration) existing = await user(); });
  const owner = await user();
  const peer = await user();

  await t.test('existing and new accounts start with no window', async () => {
    assert.equal(await windowOf(existing), 0);
    assert.equal(await windowOf(owner), 0);
  });

  await t.test('the owner saves a window with the owner-row update and reads it through get_my_profile', async () => {
    await as(owner, async () => {
      await db.query('UPDATE public.profiles SET conflict_window_minutes=60 WHERE id=$1', [owner]);
      const [own] = await rows('SELECT conflict_window_minutes FROM public.get_my_profile()');
      assert.equal(own.conflict_window_minutes, 60);
      await assert.rejects(db.query('SELECT conflict_window_minutes FROM public.profiles'), deny);
    });
  });

  await t.test('only the offered choices are stored', async () => {
    for (let minutes = 0; minutes <= 180; minutes += 15) {
      await as(owner, () => db.query('UPDATE public.profiles SET conflict_window_minutes=$1 WHERE id=$2', [minutes, owner]));
      assert.equal(await windowOf(owner), minutes);
    }
    for (const minutes of [-15, 1, 50, 195, 240]) {
      await as(owner, () => assert.rejects(
        db.query('UPDATE public.profiles SET conflict_window_minutes=$1 WHERE id=$2', [minutes, owner]), violatesCheck));
    }
    await as(owner, () => assert.rejects(
      db.query('UPDATE public.profiles SET conflict_window_minutes=NULL WHERE id=$1', [owner]), error => error.code === '23502'));
  });

  await t.test("another account's window cannot be changed, and signed-out callers cannot write", async () => {
    await as(peer, () => db.query('UPDATE public.profiles SET conflict_window_minutes=15 WHERE id=$1', [owner]));
    assert.equal(await windowOf(owner), 180);
    await as(null, () => assert.rejects(
      db.query('UPDATE public.profiles SET conflict_window_minutes=15 WHERE id=$1', [owner]), deny));
  });
});
