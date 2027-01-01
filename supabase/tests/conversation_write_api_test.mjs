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
const missingUser = id('999');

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
      created_by uuid REFERENCES public.profiles(id),
      group_name text,
      group_avatar_url text,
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
    ALTER TABLE public.conversations ENABLE ROW LEVEL SECURITY;
    ALTER TABLE public.conversation_participants ENABLE ROW LEVEL SECURITY;
    INSERT INTO public.profiles(id) VALUES ('${user1}'), ('${user2}'), ('${user3}');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000005_conversation_write_api.sql`,
    'utf8',
  );
  await sql(migration);

  const directCall = (caller, target, anonymous = false) => as(
    caller,
    anonymous,
    `SELECT public.get_or_create_sparrow_direct_conversation('${target}') AS id`,
  );
  const first = await directCall(user1, user2);
  const conversationId = first[0].id;
  assert.ok(conversationId);
  assert.equal((await directCall(user1, user2))[0].id, conversationId);
  assert.equal((await directCall(user2, user1))[0].id, conversationId);
  assert.equal(
    (await admin('SELECT * FROM public.conversations')).length,
    1,
    'concurrent-style repeated calls reuse one direct conversation',
  );
  const directParticipants = await admin(
    `SELECT * FROM public.conversation_participants WHERE conversation_id = '${conversationId}'`,
  );
  assert.equal(directParticipants.length, 2);
  assert.ok(directParticipants.every((row) => row.created_at !== null));

  await assert.rejects(directCall(user1, user1), /different recipient/);
  await assert.rejects(directCall(user1, missingUser), /Recipient profile not found/);
  await assert.rejects(directCall(user1, user2, true), /non-anonymous authenticated user/);
  assert.equal((await admin('SELECT * FROM public.conversations')).length, 1);

  const otherDirect = await directCall(user3, user1);
  assert.notEqual(otherDirect[0].id, conversationId, 'a third user cannot read/reuse another pair');

  const groupCall = (caller, name, participants, anonymous = false) => as(
    caller,
    anonymous,
    `SELECT public.create_sparrow_group_conversation(
      '${name}',
      NULL,
      ARRAY[${participants.map((value) => `'${value}'`).join(',')}]::uuid[]
    ) AS id`,
  );
  const group = await groupCall(user1, '  Weekend  ', [user2, user3, user2]);
  const groupId = group[0].id;
  const groupRow = (await admin(
    `SELECT * FROM public.conversations WHERE id = '${groupId}'`,
  ))[0];
  assert.equal(groupRow.group_name, 'Weekend');
  assert.equal(groupRow.is_group, true);
  assert.equal(groupRow.group_owner_id, user1);
  assert.equal(
    (await admin(
      `SELECT * FROM public.conversation_participants WHERE conversation_id = '${groupId}'`,
    )).length,
    3,
    'group contains the caller and two distinct other participants',
  );

  const conversationsBeforeRollback = (await admin(
    'SELECT * FROM public.conversations',
  )).length;
  await assert.rejects(groupCall(user1, 'Invalid member', [missingUser]));
  assert.equal(
    (await admin('SELECT * FROM public.conversations')).length,
    conversationsBeforeRollback,
    'invalid participant rolls back the group insert atomically',
  );
  await assert.rejects(groupCall(user1, '', [user2]), /Group names/);
  await assert.rejects(groupCall(user1, 'Only me', []), /2-100 distinct participants/);
  await assert.rejects(
    groupCall(user1, 'Anonymous', [user2], true),
    /non-anonymous authenticated user/,
  );

  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.get_or_create_sparrow_direct_conversation(uuid)', 'EXECUTE') AS anon_direct,
      has_function_privilege('authenticated', 'public.get_or_create_sparrow_direct_conversation(uuid)', 'EXECUTE') AS auth_direct,
      has_function_privilege('anon', 'public.create_sparrow_group_conversation(text,text,uuid[])', 'EXECUTE') AS anon_group,
      has_function_privilege('authenticated', 'public.create_sparrow_group_conversation(text,text,uuid[])', 'EXECUTE') AS auth_group
  `);
  assert.deepEqual(privileges[0], {
    anon_direct: false,
    auth_direct: true,
    anon_group: false,
    auth_group: true,
  });

  const definitions = await admin(`
    SELECT proname, provolatile, prosecdef, proconfig
    FROM pg_proc
    WHERE pronamespace = 'public'::regnamespace
      AND proname IN (
        'get_or_create_sparrow_direct_conversation',
        'create_sparrow_group_conversation'
      )
    ORDER BY proname
  `);
  assert.equal(definitions.length, 2);
  assert.ok(definitions.every((row) => row.provolatile === 'v' && row.prosecdef));
  assert.ok(definitions.every((row) => row.proconfig.includes('search_path=pg_catalog, public')));

  console.log('PASS atomic direct/group conversation RPC and authorization checks');
} finally {
  await db.close();
}
