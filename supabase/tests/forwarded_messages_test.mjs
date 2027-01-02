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
// Direct table writes run as the table owner (PGlite denies non-owner writes on
// RLS-enabled tables); the claims still make auth.uid() report the acting user so
// the forwarding trigger sees a real caller. RPC calls below run as `authenticated`
// to exercise the EXECUTE grants.
const asOwner = async (uid, text) => {
  const claims = JSON.stringify({ sub: uid, is_anonymous: false });
  await sql(`
    RESET ROLE;
    SELECT set_config('sparrow.test.claims', '${claims.replaceAll("'", "''")}', false);
  `);
  return rows(text);
};
const id = (value) => `00000000-0000-0000-0000-${value.padStart(12, '0')}`;
const user1 = id('1');
const user2 = id('2');
const user3 = id('3');
const user4 = id('4');
const missing = id('999');

const forward = (caller, messageId, destinations, anonymous = false) =>
  as(
    caller,
    anonymous,
    `SELECT public.forward_sparrow_message('${messageId}', ARRAY[
       ${destinations.map((d) => `'${d}'::uuid`).join(', ')}
     ]::uuid[]) AS forwarded`,
  );
const insertMessage = (caller, conversationId, senderId, content) =>
  asOwner(
    caller,
    `INSERT INTO public.messages (conversation_id, sender_id, content, message_type)
     VALUES ('${conversationId}', '${senderId}', '${content.replaceAll("'", "''")}', 'text')
     RETURNING id`,
  );
const messagesIn = (conversationId) =>
  admin(
    `SELECT id, sender_id, content, message_type, forwarded_from_id
     FROM public.messages WHERE conversation_id = '${conversationId}'
     ORDER BY created_at, id`,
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

    CREATE TABLE public.profiles (
      id uuid PRIMARY KEY,
      username text NOT NULL DEFAULT '',
      display_name text NOT NULL DEFAULT ''
    );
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
    CREATE TABLE public.messages (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      conversation_id uuid REFERENCES public.conversations(id) ON DELETE CASCADE,
      sender_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE,
      content text,
      media_url text,
      media_type text CHECK (media_type IN ('image', 'video')),
      message_type text DEFAULT 'text' CHECK (message_type IN ('text', 'image', 'video')),
      is_read boolean DEFAULT false,
      created_at timestamptz NOT NULL DEFAULT now()
    );
    ALTER TABLE public.conversations ENABLE ROW LEVEL SECURITY;
    ALTER TABLE public.conversation_participants ENABLE ROW LEVEL SECURITY;
    ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
    GRANT SELECT, INSERT, UPDATE, DELETE ON public.messages TO authenticated;
    GRANT SELECT, INSERT, DELETE ON public.conversation_participants TO authenticated;

    INSERT INTO public.profiles(id, username) VALUES
      ('${user1}', 'alice'), ('${user2}', 'bob'), ('${user3}', 'cara'), ('${user4}', 'dan');
    -- c1: alice <-> bob (direct, where the original message lives)
    -- c2: alice <-> cara (destination)
    -- c3: alice, bob, cara (group destination)
    -- c4: bob <-> cara (alice is NOT a participant)
    INSERT INTO public.conversations (id, is_group, created_by) VALUES
      ('${id('100')}', false, '${user1}'),
      ('${id('101')}', false, '${user1}'),
      ('${id('102')}', true, '${user1}'),
      ('${id('103')}', false, '${user2}');
    INSERT INTO public.conversation_participants (conversation_id, user_id) VALUES
      ('${id('100')}', '${user1}'), ('${id('100')}', '${user2}'),
      ('${id('101')}', '${user1}'), ('${id('101')}', '${user3}'),
      ('${id('102')}', '${user1}'), ('${id('102')}', '${user2}'), ('${id('102')}', '${user3}'),
      ('${id('103')}', '${user2}'), ('${id('103')}', '${user3}');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000013_forwarded_messages.sql`,
    'utf8',
  );
  await sql(migration);

  const c1 = id('100');
  const c2 = id('101');
  const c3 = id('102');
  const c4 = id('103');

  // --- Seed the original message from alice in c1 ---------------------------
  const [original] = await insertMessage(user1, c1, user1, 'Meet at the studio at 6');
  const originalId = original.id;
  await as(user2, false, `UPDATE public.messages SET is_read = true WHERE id = '${originalId}'`);
  await admin(`UPDATE public.conversations SET updated_at = now() - interval '1 hour' WHERE id IN ('${c1}', '${c2}', '${c3}')`);

  // --- Forward to a direct and a group conversation -------------------------
  const [forwarded] = await forward(user1, originalId, [c2, c3]);
  assert.equal(forwarded.forwarded, 2);

  const inC2 = await messagesIn(c2);
  const inC3 = await messagesIn(c3);
  assert.equal(inC2.length, 1);
  assert.equal(inC3.length, 1);
  assert.equal(inC2[0].content, 'Meet at the studio at 6');
  assert.equal(inC2[0].sender_id, user1, 'the forwarder is the sender of the copy');
  assert.equal(inC2[0].forwarded_from_id, user1, 'the original author is recorded');
  assert.equal(inC2[0].message_type, 'text');
  assert.equal(inC3[0].forwarded_from_id, user1);

  // Destination conversations are bumped so the DMs list reorders.
  const bumped = await admin(
    `SELECT id, updated_at > now() - interval '1 minute' AS recent
     FROM public.conversations WHERE id IN ('${c1}', '${c2}', '${c3}')
     ORDER BY id`,
  );
  assert.deepEqual(
    bumped.map((row) => [row.id, row.recent]),
    [
      [c1, false],
      [c2, true],
      [c3, true],
    ],
  );

  // --- Forwarding a message authored by someone else ------------------------
  const [bobMessage] = await insertMessage(user2, c1, user2, 'I will bring the tapes');
  const [bobForward] = await forward(user1, bobMessage.id, [c2]);
  assert.equal(bobForward.forwarded, 1);
  const inC2After = await messagesIn(c2);
  const latest = inC2After.at(-1);
  assert.equal(latest.sender_id, user1);
  assert.equal(latest.forwarded_from_id, user2, 'the original author, not the forwarder');

  // --- Fan-out rules --------------------------------------------------------
  const [deduped] = await forward(user1, originalId, [c2, c2, c3]);
  assert.equal(deduped.forwarded, 2, 'duplicate destinations collapse');

  const [sameThread] = await forward(user1, originalId, [c1, c2]);
  assert.equal(sameThread.forwarded, 1, 'the source thread is skipped');

  await assert.rejects(forward(user1, originalId, []), /Choose at least one conversation/);
  await assert.rejects(forward(user1, originalId, [c1]), /Choose at least one conversation/);
  await assert.rejects(
    forward(user1, originalId, Array.from({ length: 21 }, (_, i) => id(String(200 + i)))),
    /at most 20 conversations/,
  );

  // --- Authorization --------------------------------------------------------
  await assert.rejects(forward(user1, missing, [c2]), /Message not found/);
  await assert.rejects(forward(user4, originalId, [c2]), /Not a conversation participant/);
  await assert.rejects(forward(user1, originalId, [c4]), /Not a conversation participant/);
  await assert.rejects(forward(user1, originalId, [missing]), /Conversation not found/);
  await assert.rejects(forward(user1, originalId, [c2], true), /non-anonymous authenticated user/);

  // Bob may forward alice's message too — he is a participant of the source.
  const [bobForwardsAlice] = await forward(user2, originalId, [c3]);
  assert.equal(bobForwardsAlice.forwarded, 1);
  const inC3After = await messagesIn(c3);
  assert.equal(inC3After.at(-1).forwarded_from_id, user1);

  // --- Text-only rule, enforced for direct inserts and for the RPC ---------
  const [imageMessage] = await asOwner(
    user1,
    `INSERT INTO public.messages (conversation_id, sender_id, content, media_url, media_type, message_type)
     VALUES ('${c1}', '${user1}', '', 'alice/x.jpg', 'image', 'image') RETURNING id`,
  );
  await assert.rejects(forward(user1, imageMessage.id, [c2]), /Only text messages can be forwarded/);
  await assert.rejects(
    asOwner(
      user1,
      `INSERT INTO public.messages (conversation_id, sender_id, content, forwarded_from_id, media_url)
       VALUES ('${c1}', '${user1}', 'x', '${user2}', 'alice/y.jpg')`,
    ),
    /Only text messages can be forwarded/,
  );

  const [blank] = await insertMessage(user1, c1, user1, '   ');
  await assert.rejects(forward(user1, blank.id, [c2]), /Nothing to forward/);

  // --- The trigger refuses to invent a forward source ------------------------
  await assert.rejects(
    asOwner(
      user1,
      `INSERT INTO public.messages (conversation_id, sender_id, content, forwarded_from_id)
       VALUES ('${c2}', '${user1}', 'x', '${user4}')`,
    ),
    /Forward source is not visible to the sender/,
  );
  // ...and allows a source the caller can actually see.
  const [labelled] = await asOwner(
    user1,
    `INSERT INTO public.messages (conversation_id, sender_id, content, forwarded_from_id)
     VALUES ('${c2}', '${user1}', 'hi', '${user2}') RETURNING forwarded_from_id`,
  );
  assert.equal(labelled.forwarded_from_id, user2);

  // --- Privileges and schema objects ----------------------------------------
  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.forward_sparrow_message(uuid,uuid[])', 'EXECUTE') AS anon_forward,
      has_function_privilege('authenticated', 'public.forward_sparrow_message(uuid,uuid[])', 'EXECUTE') AS auth_forward,
      has_function_privilege('authenticated', 'public.guard_sparrow_forwarded_message()', 'EXECUTE') AS auth_trigger
  `);
  assert.deepEqual(privileges[0], { anon_forward: false, auth_forward: true, auth_trigger: false });

  const definitions = await admin(`
    SELECT proname, prosecdef, provolatile, proconfig
    FROM pg_proc
    WHERE pronamespace = 'public'::regnamespace
      AND proname IN ('forward_sparrow_message', 'guard_sparrow_forwarded_message')
    ORDER BY proname
  `);
  assert.equal(definitions.length, 2);
  for (const definition of definitions) {
    assert.ok(definition.prosecdef, `${definition.proname} is SECURITY DEFINER`);
    assert.equal(definition.provolatile, 'v');
    assert.ok(definition.proconfig.includes('search_path=pg_catalog, public'));
  }

  const schemaObjects = await admin(`
    SELECT
      EXISTS (
        SELECT 1 FROM pg_attribute
        WHERE attrelid = 'public.messages'::regclass
          AND attname = 'forwarded_from_id' AND NOT attisdropped
      ) AS forwarded_column,
      EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgrelid = 'public.messages'::regclass
          AND tgname = 'guard_sparrow_forwarded_message' AND NOT tgisinternal
      ) AS guard_trigger,
      EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE schemaname = 'public' AND indexname = 'idx_messages_forwarded_from'
      ) AS forwarded_index
  `);
  assert.deepEqual(schemaObjects[0], {
    forwarded_column: true,
    guard_trigger: true,
    forwarded_index: true,
  });

  console.log('PASS message forwarding fan-out, text-only guard, forward-source integrity, and privileges');
} finally {
  await db.close();
}