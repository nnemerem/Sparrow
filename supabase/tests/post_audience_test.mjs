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
const alice = id('1'); // author
const bob = id('2'); // follower, not a close friend
const cara = id('3'); // close friend of alice
const dan = id('4'); // outsider: follows nobody
const eve = id('5'); // follower of private author
const privateAuthor = id('6');

const visiblePostIds = (viewer) =>
  as(viewer, false, 'SELECT id FROM public.posts ORDER BY id').then((result) =>
    result.map((row) => row.id),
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
    CREATE TABLE public.close_friends (
      user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      friend_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      created_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (user_id, friend_id)
    );
    CREATE TABLE public.posts (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE,
      caption text,
      created_at timestamptz NOT NULL DEFAULT now()
    );
    ALTER TABLE public.posts ENABLE ROW LEVEL SECURITY;
    GRANT SELECT ON public.posts TO authenticated, anon;
    -- The posts policy evaluates follow state as the viewer, so the viewer
    -- needs SELECT on follows (as it has on the hosted project).
    GRANT SELECT ON public.follows TO authenticated, anon;

    -- Copied from 20261215000002_enforce_private_account_content.sql and
    -- 20260101000013_close_friends_story_audience.sql: the account-level rules
    -- the per-post audience narrows.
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
    CREATE FUNCTION public.is_close_friend(p_owner_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (
        SELECT 1 FROM public.close_friends
        WHERE user_id = p_owner_id AND friend_id = auth.uid()
      );
    $$;
    CREATE FUNCTION public.can_view_post(p_post_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (
        SELECT 1 FROM public.posts post_row
        WHERE post_row.id = p_post_id
          AND public.can_view_profile_content(post_row.user_id)
      );
    $$;
    GRANT EXECUTE ON FUNCTION public.can_view_profile_content(uuid), public.is_close_friend(uuid),
      public.can_view_post(uuid) TO anon, authenticated;

    -- The pre-audience policy, so the migration has something to replace.
    CREATE POLICY "Posts visible to account audience" ON public.posts
      FOR SELECT USING (public.can_view_profile_content(user_id));

    INSERT INTO public.profiles(id, username, is_private) VALUES
      ('${alice}', 'alice', false),
      ('${bob}', 'bob', false),
      ('${cara}', 'cara', false),
      ('${dan}', 'dan', false),
      ('${eve}', 'eve', false),
      ('${privateAuthor}', 'private', true);
    INSERT INTO public.follows (follower_id, following_id) VALUES
      ('${bob}', '${alice}'), ('${cara}', '${alice}'),
      ('${eve}', '${privateAuthor}');
    INSERT INTO public.close_friends (user_id, friend_id) VALUES ('${alice}', '${cara}');

    INSERT INTO public.posts (id, user_id, caption) VALUES
      ('${id('300')}', '${alice}', 'public post'),
      ('${id('301')}', '${alice}', 'followers post'),
      ('${id('302')}', '${alice}', 'close friends post'),
      ('${id('303')}', '${privateAuthor}', 'private followers post');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000017_post_audience.sql`,
    'utf8',
  );
  await sql(migration);

  // --- The column defaults to public ----------------------------------------
  const defaults = await admin(
    `SELECT audience FROM public.posts ORDER BY id`,
  );
  assert.deepEqual(
    defaults.map((row) => row.audience),
    ['public', 'public', 'public', 'public'],
  );
  assert.deepEqual(
    await visiblePostIds(dan),
    [id('300'), id('301'), id('302')],
    'before narrowing, every public-account post is visible to an outsider',
  );

  // --- Narrow the audience ---------------------------------------------------
  await admin(`UPDATE public.posts SET audience = 'followers' WHERE id = '${id('301')}'`);
  await admin(`UPDATE public.posts SET audience = 'close_friends' WHERE id = '${id('302')}'`);
  await admin(`UPDATE public.posts SET audience = 'followers' WHERE id = '${id('303')}'`);

  await assert.rejects(
    admin(`UPDATE public.posts SET audience = 'nobody' WHERE id = '${id('300')}'`),
    /posts_audience_check/,
  );

  // --- Who sees what ---------------------------------------------------------
  assert.deepEqual(await visiblePostIds(dan), [id('300')], 'an outsider sees public posts only');
  assert.deepEqual(
    await visiblePostIds(bob),
    [id('300'), id('301')],
    'a follower sees public and followers posts',
  );
  assert.deepEqual(
    await visiblePostIds(cara),
    [id('300'), id('301'), id('302')],
    'a close friend also sees close-friends posts',
  );
  assert.deepEqual(
    await visiblePostIds(eve),
    [id('300'), id('303')],
    'a follower of a private account sees its followers posts, but not another account\'s',
  );
  assert.deepEqual(
    (await visiblePostIds(alice)).filter((postId) => postId.startsWith('00000000-0000-0000-0000-0000000003')),
    [id('300'), id('301'), id('302')],
    'the author always sees their own posts',
  );

  // --- The post-scoped helpers inherit the audience --------------------------
  const canView = (viewer, postId) =>
    as(viewer, false, `SELECT public.can_view_post('${postId}') AS ok`).then(
      (result) => result[0].ok,
    );
  assert.equal(await canView(dan, id('301')), false, 'comments/likes/tags stay hidden too');
  assert.equal(await canView(bob, id('301')), true);
  assert.equal(await canView(bob, id('302')), false);
  assert.equal(await canView(cara, id('302')), true);
  assert.equal(await canView(eve, id('303')), true);
  assert.equal(await canView(dan, id('303')), false);

  // --- The For You candidate query inherits it through RLS -------------------
  // get_for_you_posts is SECURITY INVOKER, so the same SELECT policy filters
  // its candidate set; this is the shape of that query.
  const candidateQuery = (viewer) =>
    as(
      viewer,
      false,
      `SELECT p.id FROM public.posts p
       WHERE public.can_view_profile_content(p.user_id)
       ORDER BY p.id`,
    ).then((result) => result.map((row) => row.id));
  assert.deepEqual(await candidateQuery(bob), [id('300'), id('301')]);
  assert.deepEqual(await candidateQuery(dan), [id('300')]);

  // --- Unauthenticated callers still see public posts ------------------------
  const anonRows = await sql(`
    RESET ROLE;
    SET ROLE anon;
    SELECT id FROM public.posts ORDER BY id;
  `).then(() => rows('SELECT id FROM public.posts ORDER BY id'));
  assert.deepEqual(anonRows.map((row) => row.id), [id('300')]);

  // --- Schema objects --------------------------------------------------------
  const schemaObjects = await admin(`
    SELECT
      EXISTS (
        SELECT 1 FROM pg_attribute
        WHERE attrelid = 'public.posts'::regclass
          AND attname = 'audience' AND NOT attisdropped
      ) AS audience_column,
      EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.posts'::regclass AND conname = 'posts_audience_check'
      ) AS audience_check,
      EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE schemaname = 'public' AND indexname = 'idx_posts_audience'
      ) AS audience_index,
      EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'posts'
          AND policyname = 'Posts visible to account audience'
      ) AS posts_policy
  `);
  assert.deepEqual(schemaObjects[0], {
    audience_column: true,
    audience_check: true,
    audience_index: true,
    posts_policy: true,
  });

  console.log('PASS per-post audience narrowing, post-scoped helpers, and RLS-fed candidate queries');
} finally {
  await db.close();
}