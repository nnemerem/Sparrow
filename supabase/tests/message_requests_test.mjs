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
const user1 = id('1');
const user2 = id('2');
const user3 = id('3');
const user4 = id('4');
const missing = id('999');

const rpc = (caller, fn, params, anonymous = false) =>
  as(caller, anonymous, `SELECT public.${fn}(${params}) AS result`);
const statusOf = async (conversationId, userId) => {
  const found = await admin(
    `SELECT request_status FROM public.conversation_participants
     WHERE conversation_id = '${conversationId}' AND user_id = '${userId}'`,
  );
  return found[0]?.request_status;
};
const participantIds = (conversationId) =>
  admin(
    `SELECT user_id FROM public.conversation_participants
     WHERE conversation_id = '${conversationId}' ORDER BY user_id`,
  );
const messageCount = async (conversationId) =>
  (
    await admin(
      `SELECT count(*)::integer AS count FROM public.messages WHERE conversation_id = '${conversationId}'`,
    )
  )[0].count;
const conversationExists = async (conversationId) =>
  (
    await admin(
      `SELECT id FROM public.conversations WHERE id = '${conversationId}'`,
    )
  ).length > 0;
const send = (conversationId, senderId, content = 'hello') =>
  adminExec(`
    INSERT INTO public.messages (conversation_id, sender_id, content)
    VALUES ('${conversationId}', '${senderId}', '${content}');
  `);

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
      group_owner_id uuid REFERENCES public.profiles(id),
      created_at timestamptz NOT NULL DEFAULT now(),
      updated_at timestamptz NOT NULL DEFAULT now()
    );
    CREATE TABLE public.conversation_participants (
      conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
      user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      created_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (conversation_id, user_id)
    );
    CREATE TABLE public.follows (
      follower_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      following_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      created_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (follower_id, following_id)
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
    ALTER TABLE public.follows ENABLE ROW LEVEL SECURITY;
    ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;

    INSERT INTO public.profiles(id) VALUES
      ('${user1}'), ('${user2}'), ('${user3}'), ('${user4}');

    -- user2 follows user1; nobody else follows anyone.
    INSERT INTO public.follows (follower_id, following_id) VALUES ('${user2}', '${user1}');

    INSERT INTO public.conversations (id, is_group, created_by) VALUES
      ('${id('100')}', false, '${user1}'),
      ('${id('101')}', false, '${user1}'),
      ('${id('102')}', true, '${user1}');
    INSERT INTO public.conversation_participants (conversation_id, user_id) VALUES
      ('${id('100')}', '${user1}'), ('${id('100')}', '${user2}'),
      ('${id('101')}', '${user1}'), ('${id('101')}', '${user3}'),
      ('${id('102')}', '${user1}'), ('${id('102')}', '${user2}'), ('${id('102')}', '${user3}');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000011_message_requests.sql`,
    'utf8',
  );
  await sql(migration);

  const inboxChat = id('100'); // user2 follows user1
  const requestChat = id('101'); // user3 does not follow user1
  const groupChat = id('102');

  // --- Backfill: existing rows stay in the inbox ---------------------------
  assert.equal(await statusOf(inboxChat, user1), 'none');
  assert.equal(await statusOf(inboxChat, user2), 'none');
  assert.equal(await statusOf(requestChat, user1), 'none');
  assert.equal(await statusOf(requestChat, user3), 'none');
  assert.equal(await statusOf(groupChat, user3), 'none');

  // --- Trigger: first message decides, follows keep the inbox ---------------
  await send(inboxChat, user1, 'hi from someone you follow');
  assert.equal(await statusOf(inboxChat, user2), 'none', 'a followed sender stays in the inbox');
  assert.equal(await statusOf(inboxChat, user1), 'none');

  await send(requestChat, user1, 'hi from a stranger');
  assert.equal(await statusOf(requestChat, user3), 'pending', 'first message from a non-followed sender is a request');
  assert.equal(await statusOf(requestChat, user1), 'none', 'the sender never gets a request');

  // Replies do not create a request for the other side, and do not reset state.
  await send(requestChat, user3, 'reply while pending');
  assert.equal(await statusOf(requestChat, user1), 'none', 'a reply never flags the original sender');
  assert.equal(await statusOf(requestChat, user3), 'pending');
  await send(requestChat, user1, 'follow up');
  assert.equal(await statusOf(requestChat, user3), 'pending');

  // Group conversations never create requests.
  await send(groupChat, user1, 'group hello');
  assert.equal(await statusOf(groupChat, user2), 'none');
  assert.equal(await statusOf(groupChat, user3), 'none');

  // --- accept_sparrow_message_request --------------------------------------
  const accept = (caller, conversationId, anonymous = false) =>
    rpc(caller, 'accept_sparrow_message_request', `'${conversationId}'`, anonymous);

  await accept(user3, requestChat);
  assert.equal(await statusOf(requestChat, user3), 'accepted');
  assert.equal(await statusOf(requestChat, user1), 'none');
  await send(requestChat, user1, 'after accept');
  assert.equal(await statusOf(requestChat, user3), 'accepted', 'acceptance is not downgraded');

  await assert.rejects(accept(user3, requestChat), /No pending message request/);
  await assert.rejects(accept(user1, requestChat), /No pending message request/);
  await assert.rejects(accept(user4, requestChat), /Not a conversation participant/);
  await assert.rejects(accept(user1, groupChat), /Not a direct conversation/);
  await assert.rejects(accept(user3, missing), /Conversation not found/);
  await assert.rejects(accept(user3, requestChat, true), /non-anonymous authenticated user/);

  // --- delete_sparrow_message_request --------------------------------------
  const remove = (caller, conversationId, anonymous = false) =>
    rpc(caller, 'delete_sparrow_message_request', `'${conversationId}'`, anonymous);

  // Fresh request: user1 -> user4 (user4 follows nobody).
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by) VALUES ('${id('103')}', false, '${user1}');
    INSERT INTO public.conversation_participants (conversation_id, user_id) VALUES
      ('${id('103')}', '${user1}'), ('${id('103')}', '${user4}');
  `);
  const pendingChat = id('103');
  await send(pendingChat, user1, 'hello stranger');
  assert.equal(await statusOf(pendingChat, user4), 'pending');

  await assert.rejects(remove(user1, pendingChat), /No pending message request/);
  await assert.rejects(remove(user2, pendingChat), /Not a conversation participant/);
  await assert.rejects(remove(user4, groupChat), /Not a direct conversation/);
  await assert.rejects(remove(user4, missing), /Conversation not found/);
  await assert.rejects(remove(user4, pendingChat, true), /non-anonymous authenticated user/);

  await remove(user4, pendingChat);
  assert.equal(await statusOf(pendingChat, user4), undefined, 'deleting removes the recipient row');
  assert.deepEqual(
    (await participantIds(pendingChat)).map((row) => row.user_id),
    [user1],
    'the sender keeps the conversation',
  );
  assert.equal(await messageCount(pendingChat), 1, 'the sender keeps their messages');
  assert.equal(await conversationExists(pendingChat), true);

  // The deleted recipient is gone for good: no new request row appears when
  // the sender writes again, and they cannot act on the conversation.
  await send(pendingChat, user1, 'another message');
  assert.equal(await statusOf(pendingChat, user4), undefined);
  assert.deepEqual((await participantIds(pendingChat)).map((row) => row.user_id), [user1]);
  await assert.rejects(remove(user4, pendingChat), /Not a conversation participant/);
  await assert.rejects(accept(user4, pendingChat), /Not a conversation participant/);

  // A later message from the same sender in a brand-new conversation is a
  // fresh request.
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by) VALUES ('${id('104')}', false, '${user1}');
    INSERT INTO public.conversation_participants (conversation_id, user_id) VALUES
      ('${id('104')}', '${user1}'), ('${id('104')}', '${user4}');
  `);
  await send(id('104'), user1, 'new thread');
  assert.equal(await statusOf(id('104'), user4), 'pending', 'a new conversation is a new request');

  // Deleting the last remaining participant row removes the conversation.
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by) VALUES ('${id('105')}', false, '${user1}');
    INSERT INTO public.conversation_participants (conversation_id, user_id) VALUES
      ('${id('105')}', '${user1}'), ('${id('105')}', '${user3}');
  `);
  await send(id('105'), user1, 'last one');
  assert.equal(await statusOf(id('105'), user3), 'pending');
  await adminExec(
    `DELETE FROM public.conversation_participants WHERE conversation_id = '${id('105')}' AND user_id = '${user1}';`,
  );
  await remove(user3, id('105'));
  assert.equal(await conversationExists(id('105')), false, 'an empty conversation is removed');

  // --- Privileges, definitions and schema objects ---------------------------
  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.accept_sparrow_message_request(uuid)', 'EXECUTE') AS anon_accept,
      has_function_privilege('authenticated', 'public.accept_sparrow_message_request(uuid)', 'EXECUTE') AS auth_accept,
      has_function_privilege('anon', 'public.delete_sparrow_message_request(uuid)', 'EXECUTE') AS anon_delete,
      has_function_privilege('authenticated', 'public.delete_sparrow_message_request(uuid)', 'EXECUTE') AS auth_delete,
      has_function_privilege('anon', 'public.flag_sparrow_message_request()', 'EXECUTE') AS anon_trigger,
      has_function_privilege('authenticated', 'public.flag_sparrow_message_request()', 'EXECUTE') AS auth_trigger,
      has_table_privilege('authenticated', 'public.conversation_participants', 'UPDATE') AS auth_participant_update
  `);
  assert.deepEqual(privileges[0], {
    anon_accept: false,
    auth_accept: true,
    anon_delete: false,
    auth_delete: true,
    anon_trigger: false,
    auth_trigger: true,
    auth_participant_update: false,
  });

  const definitions = await admin(`
    SELECT proname, provolatile, prosecdef, proconfig
    FROM pg_proc
    WHERE pronamespace = 'public'::regnamespace
      AND proname IN (
        'accept_sparrow_message_request',
        'delete_sparrow_message_request',
        'flag_sparrow_message_request'
      )
    ORDER BY proname
  `);
  assert.equal(definitions.length, 3);
  for (const definition of definitions) {
    assert.ok(definition.prosecdef, `${definition.proname} is SECURITY DEFINER`);
    assert.ok(definition.proconfig.includes('search_path=pg_catalog, public'));
    assert.equal(definition.provolatile, 'v');
  }

  const schemaObjects = await admin(`
    SELECT
      EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.conversation_participants'::regclass
          AND conname = 'conversation_participants_request_status_check'
      ) AS status_check,
      EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE schemaname = 'public'
          AND indexname = 'idx_conversation_participants_request_status'
      ) AS status_index,
      EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgrelid = 'public.messages'::regclass
          AND NOT tgisinternal
          AND tgname = 'flag_sparrow_message_request'
      ) AS message_trigger,
      (
        SELECT column_default FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'conversation_participants'
          AND column_name = 'request_status'
      ) AS status_default
  `);
  assert.deepEqual(schemaObjects[0], {
    status_check: true,
    status_index: true,
    message_trigger: true,
    status_default: "'none'::text",
  });

  console.log('PASS message request flagging, accept/delete RPCs, and authorization checks');
} finally {
  await db.close();
}