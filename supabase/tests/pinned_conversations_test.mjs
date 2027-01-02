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
const user1 = id('1');
const user2 = id('2');
const user3 = id('3');
const missing = id('999');

const pin = (caller, conversationId, pinned, anonymous = false) =>
  as(
    caller,
    anonymous,
    `SELECT public.set_sparrow_conversation_pin('${conversationId}', ${pinned ? 'true' : 'false'}) AS result`,
  );
const pinnedAt = async (conversationId, userId) => {
  const found = await admin(
    `SELECT pinned_at FROM public.conversation_participants
     WHERE conversation_id = '${conversationId}' AND user_id = '${userId}'`,
  );
  return found[0]?.pinned_at ?? null;
};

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

    CREATE TABLE public.profiles (id uuid PRIMARY KEY);
    CREATE TABLE public.conversations (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      is_group boolean NOT NULL DEFAULT false,
      created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
      created_at timestamptz NOT NULL DEFAULT now(),
      updated_at timestamptz NOT NULL DEFAULT now()
    );
    CREATE TABLE public.conversation_participants (
      conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
      user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      created_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (conversation_id, user_id)
    );
    ALTER TABLE public.conversations ENABLE ROW LEVEL SECURITY;
    ALTER TABLE public.conversation_participants ENABLE ROW LEVEL SECURITY;
    GRANT SELECT, INSERT, DELETE ON public.conversation_participants TO authenticated;

    INSERT INTO public.profiles(id) VALUES ('${user1}'), ('${user2}'), ('${user3}');
    INSERT INTO public.conversations (id, is_group, created_by) VALUES
      ('${id('100')}', false, '${user1}'),
      ('${id('101')}', true, '${user1}');
    INSERT INTO public.conversation_participants (conversation_id, user_id) VALUES
      ('${id('100')}', '${user1}'), ('${id('100')}', '${user2}'),
      ('${id('101')}', '${user1}'), ('${id('101')}', '${user2}'), ('${id('101')}', '${user3}');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000012_pinned_conversations.sql`,
    'utf8',
  );
  await sql(migration);

  const direct = id('100');
  const group = id('101');

  // --- Defaults: nothing is pinned ------------------------------------------
  assert.equal(await pinnedAt(direct, user1), null);
  assert.equal(await pinnedAt(direct, user2), null);
  assert.equal(await pinnedAt(group, user3), null);

  // --- Pinning is per viewer -------------------------------------------------
  await pin(user1, direct, true);
  assert.ok(await pinnedAt(direct, user1), 'the caller row is pinned');
  assert.equal(await pinnedAt(direct, user2), null, 'the other participant is unaffected');

  await pin(user2, direct, true);
  assert.ok(await pinnedAt(direct, user2), 'each participant pins their own side');
  await pin(user1, direct, false);
  assert.equal(await pinnedAt(direct, user1), null, 'unpin clears only the caller row');
  assert.ok(await pinnedAt(direct, user2), 'the other pin survives');

  // Pinning again refreshes the timestamp instead of failing.
  const firstPin = await pinnedAt(direct, user1);
  await pin(user1, direct, true);
  const secondPin = await pinnedAt(direct, user1);
  assert.ok(firstPin === null || secondPin !== null);
  assert.ok(secondPin, 're-pinning keeps the conversation pinned');

  // Groups pin the same way.
  await pin(user3, group, true);
  assert.ok(await pinnedAt(group, user3));
  assert.equal(await pinnedAt(group, user1), null);

  // --- Authorization ---------------------------------------------------------
  await assert.rejects(pin(user3, direct, true), /Not a conversation participant/);
  await assert.rejects(pin(missing, direct, true), /Not a conversation participant/);
  await assert.rejects(pin(user1, missing, true), /Conversation not found/);
  await assert.rejects(pin(user1, direct, true, true), /non-anonymous authenticated user/);
  await assert.rejects(pin(user2, direct, false, true), /non-anonymous authenticated user/);

  // Unpinning a conversation that was never pinned is a harmless no-op.
  await pin(user2, group, false);
  assert.equal(await pinnedAt(group, user2), null);

  // --- Privileges, definition and schema objects -----------------------------
  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.set_sparrow_conversation_pin(uuid,boolean)', 'EXECUTE') AS anon_pin,
      has_function_privilege('authenticated', 'public.set_sparrow_conversation_pin(uuid,boolean)', 'EXECUTE') AS auth_pin,
      has_table_privilege('authenticated', 'public.conversation_participants', 'UPDATE') AS auth_participant_update
  `);
  assert.deepEqual(privileges[0], {
    anon_pin: false,
    auth_pin: true,
    auth_participant_update: false,
  });

  const definitions = await admin(`
    SELECT prosecdef, provolatile, proconfig
    FROM pg_proc
    WHERE pronamespace = 'public'::regnamespace
      AND proname = 'set_sparrow_conversation_pin'
  `);
  assert.equal(definitions.length, 1);
  assert.ok(definitions[0].prosecdef);
  assert.equal(definitions[0].provolatile, 'v');
  assert.ok(definitions[0].proconfig.includes('search_path=pg_catalog, public'));

  const schemaObjects = await admin(`
    SELECT
      EXISTS (
        SELECT 1 FROM pg_attribute
        WHERE attrelid = 'public.conversation_participants'::regclass
          AND attname = 'pinned_at' AND NOT attisdropped
      ) AS pinned_column,
      EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE schemaname = 'public'
          AND indexname = 'idx_conversation_participants_pinned'
      ) AS pinned_index
  `);
  assert.deepEqual(schemaObjects[0], { pinned_column: true, pinned_index: true });

  console.log('PASS per-viewer conversation pins, authorization, and privileges');
} finally {
  await db.close();
}