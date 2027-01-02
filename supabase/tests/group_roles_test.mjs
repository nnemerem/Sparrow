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
const missingUser = id('999');

const rpc = (caller, fn, params, anonymous = false) =>
  as(caller, anonymous, `SELECT public.${fn}(${params}) AS result`);
const uuidArray = (values) => `ARRAY[${values.map((value) => `'${value}'`).join(',')}]::uuid[]`;
const participantsOf = (conversationId) =>
  admin(
    `SELECT user_id, member_role FROM public.conversation_participants
     WHERE conversation_id = '${conversationId}' ORDER BY user_id`,
  );
const roleOf = async (conversationId, userId) => {
  const found = await admin(
    `SELECT member_role FROM public.conversation_participants
     WHERE conversation_id = '${conversationId}' AND user_id = '${userId}'`,
  );
  return found[0]?.member_role;
};
const conversationRow = async (conversationId) =>
  (
    await admin(
      `SELECT is_group, group_name, group_avatar_url, group_owner_id, created_by
       FROM public.conversations WHERE id = '${conversationId}'`,
    )
  )[0];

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
    -- Mirror the production client grants: no UPDATE on participants.
    GRANT SELECT, INSERT, DELETE ON public.conversation_participants TO authenticated;

    INSERT INTO public.profiles(id) VALUES
      ('${user1}'), ('${user2}'), ('${user3}'), ('${user4}');

    -- A pre-migration group and a direct conversation, seeded before the
    -- migration runs so the backfill is exercised.
    INSERT INTO public.conversations (id, is_group, created_by, group_name, group_owner_id, created_at, updated_at)
    VALUES ('${id('100')}', true, '${user1}', 'Legacy group', '${user1}', now(), now());
    INSERT INTO public.conversation_participants (conversation_id, user_id, created_at) VALUES
      ('${id('100')}', '${user1}', now()),
      ('${id('100')}', '${user2}', now());
    INSERT INTO public.conversations (id, is_group, created_by, created_at, updated_at)
    VALUES ('${id('101')}', false, '${user1}', now(), now());
    INSERT INTO public.conversation_participants (conversation_id, user_id, created_at) VALUES
      ('${id('101')}', '${user1}', now()),
      ('${id('101')}', '${user3}', now());
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000010_group_conversation_roles.sql`,
    'utf8',
  );
  await sql(migration);

  // --- Backfill and insert trigger -----------------------------------------
  assert.equal(await roleOf(id('100'), user1), 'owner', 'legacy group owner is backfilled');
  assert.equal(await roleOf(id('100'), user2), 'member', 'legacy members stay members');
  assert.equal(await roleOf(id('101'), user1), 'member', 'direct conversations stay member');
  assert.equal(await roleOf(id('101'), user3), 'member', 'direct conversations stay member');

  // A group seeded after the migration: the recorded owner becomes owner even
  // when the row is inserted as a plain member.
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by, group_name, group_owner_id, created_at, updated_at)
    VALUES ('${id('200')}', true, '${user1}', 'Weekend plans', '${user1}', now(), now());
    INSERT INTO public.conversation_participants (conversation_id, user_id, member_role, created_at) VALUES
      ('${id('200')}', '${user1}', 'member', now()),
      ('${id('200')}', '${user2}', 'admin', now()),
      ('${id('200')}', '${user3}', 'member', now() + interval '1 second'),
      ('${id('200')}', '${user4}', 'member', now() + interval '2 seconds');
  `);
  assert.equal(await roleOf(id('200'), user1), 'owner', 'insert trigger assigns the owner role');
  assert.equal(await roleOf(id('200'), user2), 'admin', 'explicit admin role is preserved');
  assert.deepEqual(
    (await participantsOf(id('200'))).map((row) => row.member_role),
    ['owner', 'admin', 'member', 'member'],
  );

  // --- Owner invariants -----------------------------------------------------
  await assert.rejects(
    admin(
      `UPDATE public.conversation_participants SET member_role = 'member'
       WHERE conversation_id = '${id('200')}' AND user_id = '${user1}'`,
    ),
    /owner role cannot be changed directly/,
  );
  await assert.rejects(
    admin(
      `DELETE FROM public.conversation_participants
       WHERE conversation_id = '${id('200')}' AND user_id = '${user1}'`,
    ),
    /Transfer group ownership/,
  );

  // A group whose only participant leaves is removed by the cleanup trigger.
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by, group_name, group_owner_id, created_at, updated_at)
    VALUES ('${id('201')}', true, '${user4}', 'Solo group', '${user4}', now(), now());
    INSERT INTO public.conversation_participants (conversation_id, user_id) VALUES
      ('${id('201')}', '${user4}');
  `);
  await admin(
    `DELETE FROM public.conversation_participants
     WHERE conversation_id = '${id('201')}' AND user_id = '${user4}'`,
  );
  assert.equal(
    (await admin(`SELECT id FROM public.conversations WHERE id = '${id('201')}'`)).length,
    0,
    'the last participant leaving deletes the group',
  );

  // --- update_sparrow_group_details ----------------------------------------
  const group = id('200');
  const direct = id('101');
  const updateDetails = (caller, name, avatar, anonymous = false) =>
    rpc(
      caller,
      'update_sparrow_group_details',
      `'${group}', ${name === null ? 'NULL' : `'${name}'`}, ${avatar === null ? 'NULL' : `'${avatar}'`}`,
      anonymous,
    );

  await updateDetails(user1, '  Weekend  ', '  https://cdn.example/group.png  ');
  let row = await conversationRow(group);
  assert.equal(row.group_name, 'Weekend');
  assert.equal(row.group_avatar_url, 'https://cdn.example/group.png');

  await updateDetails(user2, 'Admin rename', null);
  assert.equal((await conversationRow(group)).group_name, 'Admin rename');
  assert.equal((await conversationRow(group)).group_avatar_url, null, 'null avatar clears the avatar');

  await assert.rejects(updateDetails(user3, 'Member rename', null), /Only group admins/);
  await assert.rejects(updateDetails(id('900'), 'Outsider rename', null), /Not a group participant/);
  await assert.rejects(updateDetails(user1, '', null), /Group names must contain 1-80 characters/);
  await assert.rejects(updateDetails(user1, 'x'.repeat(81), null), /Group names must contain 1-80 characters/);
  const longAvatar = 'https://cdn.example/' + 'a'.repeat(2040);
  await assert.rejects(updateDetails(user1, 'Valid', longAvatar), /Group avatar URL is too long/);
  await assert.rejects(updateDetails(user1, 'Anonymous', null, true), /non-anonymous authenticated user/);
  await assert.rejects(
    rpc(user1, 'update_sparrow_group_details', `'${direct}', 'Direct', NULL`),
    /Not a group conversation/,
  );
  await assert.rejects(
    rpc(user1, 'update_sparrow_group_details', `'${missingUser}', 'Missing', NULL`),
    /Group conversation not found/,
  );

  // --- add_sparrow_group_participants --------------------------------------
  const addPeople = (caller, conversationId, values, anonymous = false) =>
    rpc(
      caller,
      'add_sparrow_group_participants',
      `'${conversationId}', ${values === null ? 'NULL' : uuidArray(values)}`,
      anonymous,
    );

  // user4 is already in group 200; use a fresh group for additions.
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by, group_name, group_owner_id, created_at, updated_at)
    VALUES ('${id('202')}', true, '${user1}', 'Add test', '${user1}', now(), now());
    INSERT INTO public.conversation_participants (conversation_id, user_id, member_role, created_at) VALUES
      ('${id('202')}', '${user1}', 'member', now()),
      ('${id('202')}', '${user2}', 'admin', now() + interval '1 second');
  `);
  const addGroup = id('202');
  assert.equal((await addPeople(user2, addGroup, [user3, user4]))[0].result, 2, 'admin adds two members');
  assert.equal((await addPeople(user1, addGroup, [user3, user4]))[0].result, 0, 'duplicates add nothing');
  assert.equal(await roleOf(addGroup, user3), 'member', 'added members start as members');
  assert.equal((await participantsOf(addGroup)).length, 4);

  await assert.rejects(addPeople(user3, addGroup, [id('900')]), /Only group admins can add participants/);
  await assert.rejects(addPeople(id('900'), addGroup, [id('901')]), /Not a group participant/);
  await assert.rejects(addPeople(user1, addGroup, null), /Participant IDs are required/);
  await assert.rejects(addPeople(user1, addGroup, []), /between 1 and 100 distinct participant IDs/);
  await assert.rejects(
    rpc(user1, 'add_sparrow_group_participants', `'${addGroup}', ARRAY[NULL]::uuid[]`),
    /Participant IDs cannot be null/,
  );
  await assert.rejects(addPeople(user1, addGroup, [missingUser]), /Unknown participant profile/);
  await assert.rejects(addPeople(user1, addGroup, [user1], true), /non-anonymous authenticated user/);
  await assert.rejects(addPeople(user1, direct, [user4]), /Not a group conversation/);
  await assert.rejects(addPeople(user1, missingUser, [user4]), /Group conversation not found/);

  // 100-participant ceiling: 99 present, adding two must fail, adding one fits.
  const extraProfiles = Array.from({ length: 100 }, (_, index) => id(String(1000 + index)));
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by, group_name, group_owner_id, created_at, updated_at)
    VALUES ('${id('203')}', true, '${user1}', 'Big group', '${user1}', now(), now());
    INSERT INTO public.profiles(id) VALUES ${extraProfiles.map((value) => `('${value}')`).join(',')};
    INSERT INTO public.conversation_participants (conversation_id, user_id, created_at)
    SELECT '${id('203')}', profile_id, now() FROM unnest(ARRAY[${extraProfiles
      .slice(0, 98)
      .map((value) => `'${value}'`)
      .join(',')}]::uuid[]) AS profile_id;
    INSERT INTO public.conversation_participants (conversation_id, user_id, created_at)
    VALUES ('${id('203')}', '${user1}', now());
  `);
  const bigGroup = id('203');
  assert.equal((await participantsOf(bigGroup)).length, 99);
  await assert.rejects(
    addPeople(user1, bigGroup, [extraProfiles[98], extraProfiles[99]]),
    /limited to 100 participants/,
  );
  assert.equal((await addPeople(user1, bigGroup, [extraProfiles[98]]))[0].result, 1);
  assert.equal((await participantsOf(bigGroup)).length, 100);
  await assert.rejects(addPeople(user1, bigGroup, [extraProfiles[99]]), /limited to 100 participants/);
  assert.equal((await addPeople(user1, bigGroup, [extraProfiles[98]]))[0].result, 0, 'existing member is not counted against the cap');

  // --- set_sparrow_group_role ----------------------------------------------
  const setRole = (caller, conversationId, target, role, anonymous = false) =>
    rpc(caller, 'set_sparrow_group_role', `'${conversationId}', '${target}', '${role}'`, anonymous);

  await setRole(user1, group, user3, 'admin');
  assert.equal(await roleOf(group, user3), 'admin');
  await setRole(user1, group, user2, 'member');
  assert.equal(await roleOf(group, user2), 'member', 'owner can demote an admin');
  await setRole(user1, group, user2, 'admin');
  assert.equal(await roleOf(group, user2), 'admin');

  await assert.rejects(setRole(user2, group, user3, 'member'), /Only the group owner can change roles/);
  await assert.rejects(setRole(user4, group, user3, 'admin'), /Only the group owner/);
  await assert.rejects(setRole(id('900'), group, user3, 'admin'), /Not a group participant/);
  await assert.rejects(setRole(user1, group, user1, 'member'), /owner role cannot be changed/);
  await assert.rejects(setRole(user1, group, user3, 'superadmin'), /Roles must be admin or member/);
  await assert.rejects(setRole(user1, group, missingUser, 'admin'), /Participant not found/);
  await assert.rejects(setRole(user1, group, user3, 'admin', true), /non-anonymous authenticated user/);
  await assert.rejects(setRole(user1, direct, user3, 'admin'), /Not a group conversation/);
  await assert.rejects(setRole(user1, missingUser, user3, 'admin'), /Group conversation not found/);
  await setRole(user1, group, user3, 'member');
  assert.equal(await roleOf(group, user3), 'member', 'owner restored the member role');

  // --- remove_sparrow_group_participant ------------------------------------
  const removePerson = (caller, conversationId, target, anonymous = false) =>
    rpc(caller, 'remove_sparrow_group_participant', `'${conversationId}', '${target}'`, anonymous);

  // group 200: owner user1, admin user2, member user3, member user4.
  await assert.rejects(removePerson(user3, group, user4), /Only group admins can remove members/);
  await assert.rejects(removePerson(user2, group, user1), /Group admins can only remove members/);
  await setRole(user1, group, user3, 'admin');
  await assert.rejects(removePerson(user2, group, user3), /Group admins can only remove members/);
  await setRole(user1, group, user3, 'member');

  await removePerson(user2, group, user4);
  assert.equal(await roleOf(group, user4), undefined, 'admin removed a member');
  await assert.rejects(removePerson(user4, group, user3), /Not a group participant/);
  await assert.rejects(removePerson(user1, group, user4, true), /non-anonymous authenticated user/);
  await assert.rejects(removePerson(user1, group, missingUser), /Participant not found/);
  await assert.rejects(removePerson(user1, direct, user3), /Not a group conversation/);
  await assert.rejects(removePerson(user1, missingUser, user3), /Group conversation not found/);

  // A plain member may leave, but only themselves.
  await removePerson(user3, group, user3);
  assert.equal(await roleOf(group, user3), undefined, 'member left the group');
  assert.equal((await participantsOf(group)).length, 2, 'owner and admin remain');

  // Owner leaving hands ownership to the earliest admin.
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by, group_name, group_owner_id, created_at, updated_at)
    VALUES ('${id('204')}', true, '${user1}', 'Handover', '${user1}', now(), now());
    INSERT INTO public.conversation_participants (conversation_id, user_id, member_role, created_at) VALUES
      ('${id('204')}', '${user1}', 'member', now()),
      ('${id('204')}', '${user3}', 'member', now() + interval '1 second'),
      ('${id('204')}', '${user2}', 'admin', now() + interval '2 seconds'),
      ('${id('204')}', '${user4}', 'member', now() + interval '3 seconds');
  `);
  const handover = id('204');
  await removePerson(user1, handover, user1);
  assert.equal(await roleOf(handover, user1), undefined, 'previous owner row is gone');
  assert.equal(await roleOf(handover, user2), 'owner', 'earliest admin becomes owner');
  assert.equal(await roleOf(handover, user3), 'member', 'earlier member does not jump the admin');
  row = await conversationRow(handover);
  assert.equal(row.group_owner_id, user2);
  assert.equal(row.created_by, user2, 'created_by follows ownership');
  await assert.rejects(removePerson(user1, handover, user3), /Not a group participant/);
  await rpc(user2, 'update_sparrow_group_details', `'${handover}', 'New owner name', NULL`);
  assert.equal((await conversationRow(handover)).group_name, 'New owner name');

  // Owner leaving with no admin picks the earliest member; ties break on user_id.
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by, group_name, group_owner_id, created_at, updated_at)
    VALUES ('${id('205')}', true, '${user1}', 'No admins', '${user1}', now(), now());
    INSERT INTO public.conversation_participants (conversation_id, user_id, created_at) VALUES
      ('${id('205')}', '${user1}', now()),
      ('${id('205')}', '${user4}', now() + interval '1 second'),
      ('${id('205')}', '${user3}', now() + interval '1 second');
  `);
  await removePerson(user1, id('205'), user1);
  assert.equal(await roleOf(id('205'), user3), 'owner', 'equal timestamps break ties by user id');
  assert.equal((await conversationRow(id('205'))).group_owner_id, user3);

  // Owner leaving as the final participant removes the group.
  await adminExec(`
    INSERT INTO public.conversations (id, is_group, created_by, group_name, group_owner_id, created_at, updated_at)
    VALUES ('${id('206')}', true, '${user1}', 'Last one', '${user1}', now(), now());
    INSERT INTO public.conversation_participants (conversation_id, user_id) VALUES
      ('${id('206')}', '${user1}');
  `);
  await removePerson(user1, id('206'), user1);
  assert.equal(
    (await admin(`SELECT id FROM public.conversations WHERE id = '${id('206')}'`)).length,
    0,
    'the owner leaving an empty group deletes it',
  );

  // --- Privileges, definitions and schema objects ---------------------------
  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.update_sparrow_group_details(uuid,text,text)', 'EXECUTE') AS anon_update,
      has_function_privilege('authenticated', 'public.update_sparrow_group_details(uuid,text,text)', 'EXECUTE') AS auth_update,
      has_function_privilege('anon', 'public.add_sparrow_group_participants(uuid,uuid[])', 'EXECUTE') AS anon_add,
      has_function_privilege('authenticated', 'public.add_sparrow_group_participants(uuid,uuid[])', 'EXECUTE') AS auth_add,
      has_function_privilege('anon', 'public.set_sparrow_group_role(uuid,uuid,text)', 'EXECUTE') AS anon_role,
      has_function_privilege('authenticated', 'public.set_sparrow_group_role(uuid,uuid,text)', 'EXECUTE') AS auth_role,
      has_function_privilege('anon', 'public.remove_sparrow_group_participant(uuid,uuid)', 'EXECUTE') AS anon_remove,
      has_function_privilege('authenticated', 'public.remove_sparrow_group_participant(uuid,uuid)', 'EXECUTE') AS auth_remove,
      has_function_privilege('anon', 'public.is_sparrow_group_admin(uuid)', 'EXECUTE') AS anon_helper,
      has_function_privilege('authenticated', 'public.is_sparrow_group_admin(uuid)', 'EXECUTE') AS auth_helper,
      has_function_privilege('service_role', 'public.is_sparrow_group_admin(uuid)', 'EXECUTE') AS service_helper,
      has_table_privilege('authenticated', 'public.conversation_participants', 'UPDATE') AS auth_participant_update,
      has_table_privilege('authenticated', 'public.conversation_participants', 'SELECT') AS auth_participant_select
  `);
  assert.deepEqual(privileges[0], {
    anon_update: false,
    auth_update: true,
    anon_add: false,
    auth_add: true,
    anon_role: false,
    auth_role: true,
    anon_remove: false,
    auth_remove: true,
    anon_helper: false,
    auth_helper: true,
    service_helper: true,
    auth_participant_update: false,
    auth_participant_select: true,
  });

  const definitions = await admin(`
    SELECT proname, provolatile, prosecdef, proconfig
    FROM pg_proc
    WHERE pronamespace = 'public'::regnamespace
      AND proname IN (
        'update_sparrow_group_details',
        'add_sparrow_group_participants',
        'set_sparrow_group_role',
        'remove_sparrow_group_participant',
        'is_sparrow_group_admin'
      )
    ORDER BY proname
  `);
  assert.equal(definitions.length, 5);
  for (const definition of definitions) {
    assert.ok(definition.prosecdef, `${definition.proname} is SECURITY DEFINER`);
    assert.ok(definition.proconfig.includes('search_path=pg_catalog, public'));
  }
  assert.equal(
    definitions.find((row) => row.proname === 'is_sparrow_group_admin').provolatile,
    's',
    'the admin helper is STABLE',
  );
  for (const name of [
    'update_sparrow_group_details',
    'add_sparrow_group_participants',
    'set_sparrow_group_role',
    'remove_sparrow_group_participant',
  ]) {
    assert.equal(definitions.find((row) => row.proname === name).provolatile, 'v');
  }

  const schemaObjects = await admin(`
    SELECT
      EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.conversation_participants'::regclass
          AND conname = 'conversation_participants_member_role_check'
      ) AS role_check,
      EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE schemaname = 'public'
          AND indexname = 'idx_conversation_participants_member_role'
      ) AS role_index,
      (SELECT count(*) FROM pg_trigger
        WHERE tgrelid = 'public.conversation_participants'::regclass
          AND NOT tgisinternal
          AND tgname IN (
            'assign_sparrow_group_owner_role',
            'guard_sparrow_group_owner_removal',
            'guard_sparrow_group_owner_role',
            'cleanup_empty_sparrow_conversations'
          ))::integer AS trigger_count
  `);
  assert.deepEqual(schemaObjects[0], { role_check: true, role_index: true, trigger_count: 4 });

  console.log('PASS group conversation roles, ownership transfer, and authorization checks');
} finally {
  await db.close();
}