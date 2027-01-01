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
const alice = id('1'); // author of the public post
const bob = id('2'); // tagged on the public post
const cara = id('3'); // tagged on the private post
const dan = id('4'); // outsider: follows nobody, blocked by nobody
const eve = id('5'); // follower of the private author
const missing = id('999');

const setTags = async (caller, postId, userIds, anonymous = false) => {
  const result = await as(
    caller,
    anonymous,
    `SELECT public.set_sparrow_post_tags('${postId}', ARRAY[
       ${userIds.map((value) => `'${value}'::uuid`).join(', ')}
     ]::uuid[]) AS tagged`,
  );
  return result[0]?.tagged;
};
const removeTag = (caller, postId, userId, anonymous = false) =>
  as(
    caller,
    anonymous,
    `SELECT public.remove_sparrow_post_tag('${postId}', '${userId}') AS removed`,
  );
const tagsOf = (postId) =>
  admin(
    `SELECT user_id FROM public.post_tags WHERE post_id = '${postId}' ORDER BY user_id`,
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
      is_private boolean NOT NULL DEFAULT false
    );
    CREATE TABLE public.follows (
      follower_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      following_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      created_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (follower_id, following_id)
    );
    CREATE TABLE public.blocked_accounts (
      blocker_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      blocked_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      created_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (blocker_id, blocked_id)
    );
    CREATE TABLE public.posts (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE,
      caption text,
      created_at timestamptz NOT NULL DEFAULT now()
    );
    ALTER TABLE public.posts ENABLE ROW LEVEL SECURITY;
    GRANT SELECT ON public.posts TO authenticated;

    -- Copied from 20261215000002_enforce_private_account_content.sql so this
    -- fixture exercises the real audience rule the tag policy depends on.
    CREATE FUNCTION public.can_view_profile_content(p_owner_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT CASE
        WHEN p_owner_id IS NULL THEN false
        WHEN p_owner_id = auth.uid() THEN true
        ELSE
          NOT EXISTS (
            SELECT 1 FROM public.blocked_accounts block_edge
            WHERE (block_edge.blocker_id = p_owner_id AND block_edge.blocked_id = auth.uid())
               OR (block_edge.blocker_id = auth.uid() AND block_edge.blocked_id = p_owner_id)
          )
          AND EXISTS (
            SELECT 1 FROM public.profiles owner_profile
            WHERE owner_profile.id = p_owner_id
              AND (
                owner_profile.is_private = false
                OR EXISTS (
                  SELECT 1 FROM public.follows accepted_follow
                  WHERE accepted_follow.follower_id = auth.uid()
                    AND accepted_follow.following_id = p_owner_id
                )
              )
          )
      END;
    $$;
    CREATE FUNCTION public.can_view_post(p_post_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (
        SELECT 1 FROM public.posts post_row
        WHERE post_row.id = p_post_id
          AND public.can_view_profile_content(post_row.user_id)
      );
    $$;
    GRANT EXECUTE ON FUNCTION public.can_view_profile_content(uuid), public.can_view_post(uuid)
      TO anon, authenticated;

    INSERT INTO public.profiles(id, username, is_private) VALUES
      ('${alice}', 'alice', false),
      ('${bob}', 'bob', false),
      ('${cara}', 'cara', true),
      ('${dan}', 'dan', false),
      ('${eve}', 'eve', false);
    -- eve follows cara (the private author); dan follows nobody.
    INSERT INTO public.follows (follower_id, following_id) VALUES ('${eve}', '${cara}');
    INSERT INTO public.posts (id, user_id, caption) VALUES
      ('${id('100')}', '${alice}', 'public post'),
      ('${id('101')}', '${cara}', 'private post');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000015_post_tags.sql`,
    'utf8',
  );
  await sql(migration);

  const publicPost = id('100');
  const privatePost = id('101');

  // --- Author tags people; the set is replaced wholesale ---------------------
  assert.equal(await setTags(alice, publicPost, [bob, cara]), 2);
  assert.deepEqual(
    (await tagsOf(publicPost)).map((row) => row.user_id),
    [bob, cara],
  );

  assert.equal(await setTags(alice, publicPost, [bob, bob, dan]), 2, 'dedupes');
  assert.deepEqual(
    (await tagsOf(publicPost)).map((row) => row.user_id),
    [bob, dan],
    're-setting replaces the previous tags',
  );

  assert.equal(await setTags(alice, publicPost, []), 0);
  assert.deepEqual(await tagsOf(publicPost), [], 'an empty list clears every tag');

  await setTags(alice, publicPost, [bob, cara]);

  // --- Audience: tags are only as visible as the post -----------------------
  const outsiderSees = await as(
    dan,
    false,
    `SELECT DISTINCT post_id FROM public.post_tags ORDER BY post_id`,
  );
  assert.deepEqual(
    outsiderSees.map((row) => row.post_id),
    [publicPost],
    'a non-follower sees tags on public posts only',
  );

  await setTags(cara, privatePost, [dan]);
  const outsiderSeesPrivate = await as(
    dan,
    false,
    `SELECT DISTINCT post_id FROM public.post_tags WHERE post_id = '${privatePost}'`,
  );
  assert.deepEqual(outsiderSeesPrivate, [], 'private post tags are hidden from non-followers');

  const followerSeesPrivate = await as(
    eve,
    false,
    `SELECT DISTINCT post_id FROM public.post_tags WHERE post_id = '${privatePost}'`,
  );
  assert.deepEqual(followerSeesPrivate.map((row) => row.post_id), [privatePost]);

  const authorSeesOwn = await as(
    cara,
    false,
    `SELECT DISTINCT post_id FROM public.post_tags WHERE post_id = '${privatePost}'`,
  );
  assert.deepEqual(authorSeesOwn.map((row) => row.post_id), [privatePost]);

  // --- Only the author edits tags -------------------------------------------
  await assert.rejects(setTags(bob, publicPost, [cara]), /Only the author can tag people/);
  await assert.rejects(setTags(alice, missing, [bob]), /Post not found/);
  await assert.rejects(setTags(alice, publicPost, [missing]), /Unknown tagged user/);
  await assert.rejects(setTags(alice, publicPost, [bob], true), /non-anonymous authenticated user/);

  // --- The 20-tag ceiling ---------------------------------------------------
  const crowd = Array.from({ length: 20 }, (_, i) => id(String(500 + i)));
  await admin(`
    INSERT INTO public.profiles(id, username)
    SELECT unnest(ARRAY[${crowd.map((value) => `'${value}'::uuid`).join(', ')}]), 'x'
  `);
  assert.equal(await setTags(alice, publicPost, crowd), 20);
  await assert.rejects(
    setTags(alice, publicPost, [...crowd, dan]),
    /at most 20 people/,
  );
  assert.equal(await setTags(alice, publicPost, [bob]), 1, 'a smaller set still fits');

  // --- Removing a tag: author or the tagged person --------------------------
  await setTags(alice, publicPost, [bob, cara]);
  await removeTag(cara, publicPost, cara);
  assert.deepEqual(
    (await tagsOf(publicPost)).map((row) => row.user_id),
    [bob],
    'the tagged person can remove their own tag',
  );
  await assert.rejects(removeTag(dan, publicPost, bob), /Only the author or the tagged person/);
  await assert.rejects(removeTag(alice, publicPost, dan), /Tag not found/);
  await assert.rejects(removeTag(alice, missing, bob), /Post not found/);
  await assert.rejects(removeTag(alice, publicPost, bob, true), /non-anonymous authenticated user/);
  await removeTag(alice, publicPost, bob);
  assert.deepEqual(await tagsOf(publicPost), [], 'the author can remove any tag');

  // --- Deleting the post removes its tags -----------------------------------
  await setTags(alice, publicPost, [bob]);
  await admin(`DELETE FROM public.posts WHERE id = '${publicPost}'`);
  assert.deepEqual(await tagsOf(publicPost), []);

  // --- Privileges and schema objects ----------------------------------------
  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.set_sparrow_post_tags(uuid,uuid[])', 'EXECUTE') AS anon_set,
      has_function_privilege('authenticated', 'public.set_sparrow_post_tags(uuid,uuid[])', 'EXECUTE') AS auth_set,
      has_function_privilege('authenticated', 'public.remove_sparrow_post_tag(uuid,uuid)', 'EXECUTE') AS auth_remove,
      has_table_privilege('authenticated', 'public.post_tags', 'SELECT') AS auth_select,
      has_table_privilege('authenticated', 'public.post_tags', 'INSERT') AS auth_insert,
      has_table_privilege('authenticated', 'public.post_tags', 'DELETE') AS auth_delete
  `);
  assert.deepEqual(privileges[0], {
    anon_set: false,
    auth_set: true,
    auth_remove: true,
    auth_select: true,
    auth_insert: false,
    auth_delete: false,
  });

  const definitions = await admin(`
    SELECT proname, prosecdef, provolatile, proconfig
    FROM pg_proc
    WHERE pronamespace = 'public'::regnamespace
      AND proname IN ('set_sparrow_post_tags', 'remove_sparrow_post_tag', 'guard_sparrow_post_tags')
    ORDER BY proname
  `);
  assert.equal(definitions.length, 3);
  for (const definition of definitions) {
    assert.ok(definition.prosecdef, `${definition.proname} is SECURITY DEFINER`);
    assert.equal(definition.provolatile, 'v');
    assert.ok(definition.proconfig.includes('search_path=pg_catalog, public'));
  }

  const schemaObjects = await admin(`
    SELECT
      EXISTS (
        SELECT 1 FROM pg_tables WHERE schemaname = 'public' AND tablename = 'post_tags'
      ) AS tags_table,
      EXISTS (
        SELECT 1 FROM pg_class WHERE relname = 'post_tags' AND relrowsecurity
      ) AS rls_enabled,
      EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'post_tags'
          AND policyname = 'Post tags follow post visibility'
      ) AS visibility_policy,
      EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgrelid = 'public.post_tags'::regclass
          AND tgname = 'guard_sparrow_post_tags' AND NOT tgisinternal
      ) AS cap_trigger,
      EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE schemaname = 'public' AND indexname = 'idx_post_tags_user'
      ) AS user_index
  `);
  assert.deepEqual(schemaObjects[0], {
    tags_table: true,
    rls_enabled: true,
    visibility_policy: true,
    cap_trigger: true,
    user_index: true,
  });

  console.log('PASS post tags inherit post audience, author-only editing, tag removal, and privileges');
} finally {
  await db.close();
}