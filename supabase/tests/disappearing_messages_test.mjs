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
const adminExec = async (text) => {
  await sql('RESET ROLE');
  await sql(text);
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
const rpc = (caller, fn, params, anonymous = false) =>
  as(caller, anonymous, `SELECT public.${fn}(${params}) AS result`);
const send = (conversationId, senderId, content) =>
  adminExec(`
    INSERT INTO public.messages (conversation_id, sender_id, content)
    VALUES ('${conversationId}', '${senderId}', '${content}');
  `);
const visibleMessages = (viewer, conversationId) =>
  as(
    viewer,
    false,
    `SELECT content FROM public.messages
      WHERE conversation_id = '${conversationId}' ORDER BY created_at, content`,
  ).then((result) => result.map((row) => row.content));
const messageIds = (conversationId) =>
  admin(
    `SELECT id FROM public.messages
      WHERE conversation_id = '${conversationId}' ORDER BY created_at`,
  ).then((result) => result.map((row) => row.id));
const expireMessage = (messageId) =>
  adminExec(`UPDATE public.messages SET expires_at = now() - interval '1 minute' WHERE id = '${messageId}'`);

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
    CREATE TABLE public.messages (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      conversation_id uuid REFERENCES public.conversations(id) ON DELETE CASCADE,
      sender_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE,
      content text,
      created_at timestamptz NOT NULL DEFAULT now()
    );
    ALTER TABLE public.conversations ENABLE ROW LEVEL SECURITY;
    ALTER TABLE public.conversation_participants ENABLE ROW LEVEL SECURITY;
    ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
    GRANT SELECT, INSERT, UPDATE, DELETE ON public.messages TO authenticated;
    GRANT SELECT, INSERT, UPDATE ON public.conversations TO authenticated;
    GRANT SELECT ON public.conversation_participants TO authenticated;

    -- Copied from 20261218000003_production_data_api.sql: the helper and the
    -- messages policies the timer narrows.
    CREATE FUNCTION public.is_conversation_participant(p_conversation_id uuid)
    RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (
        SELECT 1 FROM public.conversation_participants
        WHERE conversation_id = p_conversation_id AND user_id = auth.uid()
      );
    $$;
    GRANT EXECUTE ON FUNCTION public.is_conversation_participant(uuid) TO authenticated;

    CREATE POLICY "Messages viewable by participants" ON public.messages
      FOR SELECT USING (public.is_conversation_participant(conversation_id));
    CREATE POLICY "Participants can send messages" ON public.messages
      FOR INSERT WITH CHECK (
        auth.uid() = sender_id
        AND public.is_conversation_participant(conversation_id)
      );

    INSERT INTO public.profiles(id) VALUES ('${alice}'), ('${bob}'), ('${cara}');
    INSERT INTO public.conversations (id, is_group, created_by) VALUES
      ('${id('100')}', false, '${alice}'),
      ('${id('101')}', true, '${alice}'),
      ('${id('102')}', false, '${alice}'),
      ('${id('103')}', false, '${bob}');
    INSERT INTO public.conversation_participants (conversation_id, user_id) VALUES
      ('${id('100')}', '${alice}'), ('${id('100')}', '${bob}'),
      ('${id('101')}', '${alice}'), ('${id('101')}', '${bob}'),
      ('${id('101')}', '${cara}'), ('${id('102')}', '${alice}'),
      ('${id('102')}', '${cara}'),
      ('${id('103')}', '${bob}'),
      ('${id('103')}', '${cara}');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000018_disappearing_messages.sql`,
    'utf8',
  );
  await sql(migration);

  // --- Off by default --------------------------------------------------------
  const timers = await admin(
    `SELECT disappear_after_seconds FROM public.conversations ORDER BY id`,
  );
  assert.deepEqual(timers.map((row) => row.disappear_after_seconds), [
    null,
    null,
    null,
    null,
  ]);
  await send(id('100'), alice, 'before the timer');
  assert.deepEqual(
    await admin(
      `SELECT expires_at FROM public.messages WHERE conversation_id = '${id('100')}'`,
    ),
    [{ expires_at: null }],
    'no timer means no expiry',
  );

  // --- Turning the timer on -------------------------------------------------
  const setTimer = (caller, conversationId, seconds) =>
    rpc(caller, 'set_sparrow_disappearing_messages', `'${conversationId}', ${seconds}`);
  assert.equal((await setTimer(alice, id('100'), 3600))[0].result, 3600);
  assert.deepEqual(
    await admin(
      `SELECT disappear_after_seconds FROM public.conversations WHERE id = '${id('100')}'`,
    ),
    [{ disappear_after_seconds: 3600 }],
  );
  const existing = await admin(
    `SELECT expires_at IS NOT NULL AS stamped FROM public.messages
      WHERE conversation_id = '${id('100')}'`,
  );
  assert.deepEqual(existing, [{ stamped: true }], 'enabling starts the clock for existing messages');

  await send(id('100'), bob, 'after the timer');
  const after = await admin(
    `SELECT expires_at > now() AS future FROM public.messages
      WHERE conversation_id = '${id('100')}' AND content = 'after the timer'`,
  );
  assert.deepEqual(after, [{ future: true }], 'new messages are stamped by the trigger');

  // --- Authorization -------------------------------------------------------
  await assert.rejects(
    setTimer(cara, id('100'), 3600),
    /Not a conversation participant/,
    'a non-participant cannot change the timer',
  );
  await assert.rejects(
    setTimer(bob, id('102'), 3600),
    /Not a conversation participant/,
    'bob is not a participant of 102',
  );
  await assert.rejects(setTimer(alice, id('100'), 30), /Unsupported disappearing message timer/);
  assert.equal((await setTimer(alice, id('100'), 86400))[0].result, 86400);
  assert.equal((await setTimer(alice, id('100'), 0))[0].result, null);
  assert.deepEqual(
    await admin(
      `SELECT count(*)::integer AS stamped FROM public.messages
        WHERE conversation_id = '${id('100')}' AND expires_at IS NOT NULL`,
    ),
    [{ stamped: 0 }],
    'turning the timer off clears existing expiries',
  );
  assert.equal((await setTimer(alice, id('100'), 604800))[0].result, 604800);
  await assert.rejects(
    adminExec(
      `UPDATE public.conversations SET disappear_after_seconds = 45 WHERE id = '${id('100')}'`,
    ),
    /conversations_disappear_seconds_check/,
  );

  // --- Expired messages stop being readable --------------------------------
  const ids = await messageIds(id('100'));
  await expireMessage(ids[0]);
  assert.deepEqual(
    await visibleMessages(alice, id('100')),
    ['after the timer'],
    'the sender no longer sees an expired message',
  );
  assert.deepEqual(
    await visibleMessages(bob, id('100')),
    ['after the timer'],
    'the recipient no longer sees an expired message',
  );

  // --- Purging --------------------------------------------------------------
  await expireMessage(ids[1]);
  assert.equal((await rpc(alice, 'purge_sparrow_expired_messages', ''))[0].result, 2);
  assert.deepEqual(
    await admin(
      `SELECT count(*)::integer AS count FROM public.messages WHERE conversation_id = '${id('100')}'`,
    ),
    [{ count: 0 }],
  );
  assert.equal(
    (await rpc(alice, 'purge_sparrow_expired_messages', ''))[0].result,
    0,
    'purging twice is a no-op',
  );

  // --- A purge cannot reach a conversation the caller is not part of --------
  await send(id('103'), bob, 'bob and cara');
  const caraIds = await messageIds(id('103'));
  await adminExec(
    `UPDATE public.messages SET expires_at = now() - interval '1 minute' WHERE id = '${caraIds[0]}'`,
  );
  assert.equal((await rpc(alice, 'purge_sparrow_expired_messages', ''))[0].result, 0);
  assert.equal(
    (
      await admin(
        `SELECT count(*)::integer AS count FROM public.messages WHERE conversation_id = '${id('103')}'`,
      )
    )[0].count,
    1,
    'a caller outside the conversation cannot purge it',
  );

  // --- Privileges -----------------------------------------------------------
  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.set_sparrow_disappearing_messages(uuid, integer)', 'EXECUTE') AS anon_set,
      has_function_privilege('anon', 'public.purge_sparrow_expired_messages()', 'EXECUTE') AS anon_purge,
      has_function_privilege('authenticated', 'public.set_sparrow_disappearing_messages(uuid, integer)', 'EXECUTE') AS auth_set,
      has_function_privilege('authenticated', 'public.purge_sparrow_expired_messages()', 'EXECUTE') AS auth_purge,
      has_function_privilege('authenticated', 'public.stamp_sparrow_message_expiry()', 'EXECUTE') AS auth_trigger,
      prosecdef FROM pg_proc WHERE proname = 'purge_sparrow_expired_messages'
  `);
  assert.deepEqual(privileges[0], {
    anon_set: false,
    anon_purge: false,
    auth_set: true,
    auth_purge: true,
    auth_trigger: false,
    prosecdef: true,
  });

  console.log('PASS disappearing message timers, expiry visibility, purge scoping, and privileges');
} finally {
  await db.close();
}