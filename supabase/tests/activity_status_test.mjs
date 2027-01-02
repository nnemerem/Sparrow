import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { PGlite } from '@electric-sql/pglite';

const root = fileURLToPath(new URL('../..', import.meta.url));
const db = new PGlite();
const sql = (text) => db.exec(text);
const rows = async (text) => (await db.query(text)).rows;
const admin = async (text) => {
  await sql('RESET ROLE');
  return rows(text);
};
const as = async (uid, anonymous, text) => {
  const claims = JSON.stringify({ sub: uid, is_anonymous: anonymous });
  await sql(`
    SET ROLE authenticated;
    SELECT set_config('sparrow.test.claims', '${claims.replaceAll("'", "''")}', false);
  `);
  return rows(text);
};
const id = (value) => `00000000-0000-0000-0000-${value.padStart(12, '0')}`;
const alice = id('1');
const bob = id('2');
const cara = id('3');
const missing = id('999');

const visibility = (caller, visible, anonymous = false) =>
  as(
    caller,
    anonymous,
    `SELECT public.set_sparrow_activity_visibility(${visible ? 'true' : 'false'}) AS ok`,
  );
const touch = (caller, anonymous = false) =>
  as(caller, anonymous, 'SELECT public.touch_sparrow_activity() AS ok');
const activityOf = (caller, ids, anonymous = false) =>
  as(
    caller,
    anonymous,
    `SELECT user_id, last_seen, show_activity FROM public.get_sparrow_activity(ARRAY[
       ${ids.map((value) => `'${value}'::uuid`).join(', ')}
     ]::uuid[]) ORDER BY user_id`,
  );
const stored = (userId) =>
  admin(
    `SELECT show_activity, last_seen FROM public.activity_status WHERE user_id = '${userId}'`,
  );

try {
  await sql(`
    CREATE SCHEMA auth;
    CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$
      SELECT coalesce(
        nullif(current_setting('sparrow.test.claims', true), '')::jsonb,
        '{}'::jsonb
      )
    $$;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
      SELECT nullif(auth.jwt() ->> 'sub', '')::uuid
    $$;
    CREATE ROLE anon NOLOGIN;
    CREATE ROLE authenticated NOLOGIN;
    CREATE ROLE service_role NOLOGIN;
    GRANT USAGE ON SCHEMA auth, public TO anon, authenticated;
    GRANT EXECUTE ON FUNCTION auth.jwt(), auth.uid() TO anon, authenticated;

    CREATE TABLE public.profiles (id uuid PRIMARY KEY, username text NOT NULL DEFAULT '');
    INSERT INTO public.profiles(id, username) VALUES
      ('${alice}', 'alice'), ('${bob}', 'bob'), ('${cara}', 'cara');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000014_activity_status.sql`,
    'utf8',
  );
  await sql(migration);

  // --- Nothing is stored until a client reports activity ---------------------
  assert.deepEqual(await stored(alice), []);

  // --- Touching creates a visible row ---------------------------------------
  await touch(alice);
  const firstTouch = await stored(alice);
  assert.equal(firstTouch.length, 1);
  assert.equal(firstTouch[0].show_activity, true, 'activity is visible by default');
  assert.ok(firstTouch[0].last_seen, 'last_seen is recorded');

  // --- Opting out hides the row from other viewers, not from yourself --------
  await visibility(alice, false);
  assert.equal((await stored(alice))[0].show_activity, false);
  assert.deepEqual(await activityOf(bob, [alice]), [], 'bob cannot see a hidden user');
  const ownHidden = await activityOf(alice, [alice]);
  assert.equal(ownHidden.length, 1, 'you can always read your own row');
  assert.equal(ownHidden[0].show_activity, false);

  // --- Opting back in makes it readable again --------------------------------
  await visibility(alice, true);
  const bobSees = await activityOf(bob, [alice]);
  assert.equal(bobSees.length, 1);
  assert.equal(bobSees[0].show_activity, true);

  // --- Touching preserves the visibility choice ------------------------------
  await visibility(bob, false);
  const beforeTouch = (await stored(bob))[0].last_seen;
  await new Promise((resolve) => setTimeout(resolve, 15));
  await touch(bob);
  const afterTouch = await stored(bob);
  assert.equal(afterTouch[0].show_activity, false, 'a heartbeat does not re-enable sharing');
  assert.ok(
    new Date(afterTouch[0].last_seen).getTime() >= new Date(beforeTouch).getTime(),
    'the heartbeat refreshes last_seen',
  );
  assert.deepEqual(await activityOf(alice, [bob]), [], 'a hidden user stays hidden');

  // --- Batched reads mix visible, hidden and unknown users -------------------
  await touch(cara);
  const batch = await activityOf(alice, [alice, bob, cara, missing]);
  assert.deepEqual(
    batch.map((row) => [row.user_id, row.show_activity]),
    [
      [alice, true],
      [cara, true],
    ],
    'only opted-in users plus the caller are returned',
  );

  // --- Input validation ------------------------------------------------------
  assert.deepEqual(await activityOf(alice, []), []);
  await assert.rejects(
    activityOf(alice, Array.from({ length: 51 }, (_, i) => id(String(300 + i)))),
    /at most 50 users/,
  );
  await assert.rejects(touch(alice, true), /non-anonymous authenticated user/);
  await assert.rejects(visibility(alice, false, true), /non-anonymous authenticated user/);
  await assert.rejects(activityOf(alice, [bob], true), /non-anonymous authenticated user/);

  // --- The table itself is private ------------------------------------------
  await assert.rejects(
    as(alice, false, 'SELECT user_id FROM public.activity_status'),
    /permission denied/,
  );
  await assert.rejects(
    as(alice, false, `INSERT INTO public.activity_status (user_id) VALUES ('${alice}')`),
    /permission denied/,
  );

  // --- Privileges, definition and schema objects -----------------------------
  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.get_sparrow_activity(uuid[])', 'EXECUTE') AS anon_read,
      has_function_privilege('authenticated', 'public.get_sparrow_activity(uuid[])', 'EXECUTE') AS auth_read,
      has_function_privilege('authenticated', 'public.touch_sparrow_activity()', 'EXECUTE') AS auth_touch,
      has_function_privilege('authenticated', 'public.set_sparrow_activity_visibility(boolean)', 'EXECUTE') AS auth_visibility,
      has_table_privilege('authenticated', 'public.activity_status', 'SELECT') AS auth_table_select,
      has_table_privilege('authenticated', 'public.activity_status', 'UPDATE') AS auth_table_update
  `);
  assert.deepEqual(privileges[0], {
    anon_read: false,
    auth_read: true,
    auth_touch: true,
    auth_visibility: true,
    auth_table_select: false,
    auth_table_update: false,
  });

  const definitions = await admin(`
    SELECT proname, prosecdef, provolatile, proconfig
    FROM pg_proc
    WHERE pronamespace = 'public'::regnamespace
      AND proname IN ('get_sparrow_activity', 'touch_sparrow_activity', 'set_sparrow_activity_visibility')
    ORDER BY proname
  `);
  assert.equal(definitions.length, 3);
  for (const definition of definitions) {
    assert.ok(definition.prosecdef, `${definition.proname} is SECURITY DEFINER`);
    assert.ok(definition.proconfig.includes('search_path=pg_catalog, public'));
  }
  const stable = definitions.find((row) => row.proname === 'get_sparrow_activity');
  assert.equal(stable.provolatile, 's', 'the read RPC is STABLE');
  const writers = definitions.filter((row) => row.proname !== 'get_sparrow_activity');
  for (const writer of writers) {
    assert.equal(writer.provolatile, 'v', `${writer.proname} is VOLATILE`);
  }

  const schemaObjects = await admin(`
    SELECT
      EXISTS (
        SELECT 1 FROM pg_tables
        WHERE schemaname = 'public' AND tablename = 'activity_status'
      ) AS activity_table,
      EXISTS (
        SELECT 1 FROM pg_class
        WHERE relname = 'activity_status' AND relrowsecurity
      ) AS rls_enabled
  `);
  assert.deepEqual(schemaObjects[0], { activity_table: true, rls_enabled: true });

  console.log('PASS activity status opt-out, heartbeat, batched reads, and private-table privileges');
} finally {
  await db.close();
}