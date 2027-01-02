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
const alice = id('1'); // public author
const bob = id('2'); // alice follower, not a close friend
const cara = id('3'); // private author
const eve = id('4'); // cara follower + close friend
const dan = id('5'); // outsider, follows nobody
const missing = id('999');

const createHighlight = async (caller, title, storyIds, anonymous = false) => {
  const result = await as(
    caller,
    anonymous,
    `SELECT public.create_sparrow_highlight('${title.replaceAll("'", "''")}', ARRAY[
       ${storyIds.map((value) => `'${value}'::uuid`).join(', ')}
     ]::uuid[]) AS highlight_id`,
  );
  return result[0]?.highlight_id;
};
const addStories = (caller, highlightId, storyIds) =>
  as(
    caller,
    false,
    `SELECT public.add_sparrow_highlight_stories('${highlightId}', ARRAY[
       ${storyIds.map((value) => `'${value}'::uuid`).join(', ')}
     ]::uuid[]) AS added`,
  ).then((result) => result[0]?.added);
const removeStory = (caller, highlightId, storyId) =>
  as(
    caller,
    false,
    `SELECT public.remove_sparrow_highlight_story('${highlightId}', '${storyId}')`,
  );
const setCover = (caller, highlightId, storyId) =>
  as(caller, false, `SELECT public.set_sparrow_highlight_cover('${highlightId}', '${storyId}')`);
const rename = (caller, highlightId, title) =>
  as(
    caller,
    false,
    `SELECT public.rename_sparrow_highlight('${highlightId}', '${title.replaceAll("'", "''")}')`,
  );
const removeHighlight = (caller, highlightId) =>
  as(caller, false, `SELECT public.delete_sparrow_highlight('${highlightId}')`);
const highlightRow = (highlightId) =>
  admin(
    `SELECT title, cover_story_id FROM public.story_highlights WHERE id = '${highlightId}'`,
  );
const storiesIn = (highlightId) =>
  admin(
    `SELECT story_id, position FROM public.highlight_stories
     WHERE highlight_id = '${highlightId}' ORDER BY position, story_id`,
  );
const visibleHighlights = (viewer) =>
  as(viewer, false, 'SELECT id, title FROM public.story_highlights ORDER BY title');
const visibleStories = (viewer) =>
  as(viewer, false, 'SELECT id FROM public.stories ORDER BY id');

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
    CREATE TABLE public.stories (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE,
      media_url text,
      media_type text CHECK (media_type IN ('image', 'video')),
      caption text,
      audience text NOT NULL DEFAULT 'everyone' CHECK (audience IN ('everyone', 'close_friends')),
      expires_at timestamptz NOT NULL,
      created_at timestamptz NOT NULL DEFAULT now()
    );
    ALTER TABLE public.stories ENABLE ROW LEVEL SECURITY;
    GRANT SELECT ON public.stories TO authenticated;

    -- Copied from 20261215000002_enforce_private_account_content.sql and
    -- 20260101000013_close_friends_story_audience.sql so this fixture runs the
    -- real audience rules the highlight policies build on.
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
    GRANT EXECUTE ON FUNCTION public.can_view_profile_content(uuid), public.is_close_friend(uuid)
      TO anon, authenticated;

    CREATE POLICY "Stories visible to account audience" ON public.stories
      FOR SELECT TO authenticated
      USING (
        expires_at > now()
        AND public.can_view_profile_content(user_id)
        AND (audience = 'everyone' OR user_id = auth.uid() OR public.is_close_friend(user_id))
      );

    INSERT INTO public.profiles(id, username, is_private) VALUES
      ('${alice}', 'alice', false),
      ('${bob}', 'bob', false),
      ('${cara}', 'cara', true),
      ('${eve}', 'eve', false),
      ('${dan}', 'dan', false);
    INSERT INTO public.follows (follower_id, following_id) VALUES
      ('${bob}', '${alice}'), ('${eve}', '${cara}');
    INSERT INTO public.close_friends (user_id, friend_id) VALUES ('${cara}', '${eve}');

    -- alice: one live story, one expired story, one close-friends story.
    INSERT INTO public.stories (id, user_id, media_url, media_type, audience, expires_at) VALUES
      ('${id('200')}', '${alice}', 'a/live.jpg', 'image', 'everyone', now() + interval '1 hour'),
      ('${id('201')}', '${alice}', 'a/old.jpg', 'image', 'everyone', now() - interval '1 hour'),
      ('${id('202')}', '${alice}', 'a/close.jpg', 'image', 'close_friends', now() + interval '1 hour'),
      ('${id('203')}', '${alice}', 'a/live2.jpg', 'image', 'everyone', now() + interval '1 hour');
    -- cara (private): one live story.
    INSERT INTO public.stories (id, user_id, media_url, media_type, audience, expires_at) VALUES
      ('${id('210')}', '${cara}', 'c/live.jpg', 'image', 'everyone', now() + interval '1 hour');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000016_story_highlights.sql`,
    'utf8',
  );
  await sql(migration);

  const live = id('200');
  const expired = id('201');
  const closeFriendsStory = id('202');
  const live2 = id('203');
  const caraStory = id('210');

  // --- Before any highlight, expired stories are invisible to viewers -------
  assert.deepEqual(
    (await visibleStories(bob)).map((row) => row.id),
    [id('203'), live].sort(),
    'bob sees alice live stories only',
  );

  // --- Creating a highlight --------------------------------------------------
  const highlightId = await createHighlight(alice, 'Studio days', [live, expired]);
  assert.ok(highlightId, 'a highlight id is returned');

  let stored = await highlightRow(highlightId);
  assert.equal(stored[0].title, 'Studio days');
  assert.equal(stored[0].cover_story_id, live, 'the first story becomes the cover');
  assert.deepEqual(
    (await storiesIn(highlightId)).map((row) => [row.story_id, row.position]),
    [
      [live, 0],
      [expired, 1],
    ],
  );

  // --- Highlighted stories outlive expiry, for the same audience -------------
  assert.deepEqual(
    (await visibleStories(bob)).map((row) => row.id),
    [expired, id('203'), live].sort(),
    'an expired highlighted story becomes readable',
  );

  // A close-friends story stays close-friends even when highlighted.
  const closeHighlight = await createHighlight(alice, 'Close circle', [closeFriendsStory]);
  assert.ok(!(await visibleStories(bob)).some((row) => row.id === closeFriendsStory),
    'highlighting never widens a close-friends story');
  const aliceSeesClose = await visibleStories(alice);
  assert.ok(aliceSeesClose.some((row) => row.id === closeFriendsStory));

  // --- Audience: highlights follow the profile -------------------------------
  assert.deepEqual(
    (await visibleHighlights(bob)).map((row) => row.title),
    ['Close circle', 'Studio days'],
  );
  const privateHighlight = await createHighlight(cara, 'Cara picks', [caraStory]);
  assert.ok(privateHighlight);
  assert.deepEqual(
    (await visibleHighlights(dan)).map((row) => row.title),
    ['Close circle', 'Studio days'],
    'an outsider sees no highlights from a private account',
  );
  assert.deepEqual(
    (await visibleHighlights(eve)).map((row) => row.title),
    ['Cara picks', 'Close circle', 'Studio days'],
    'a follower of the private account sees their highlights',
  );

  // --- Owner-only editing ----------------------------------------------------
  await assert.rejects(addStories(bob, highlightId, [live2]), /Only the owner can edit a highlight/);
  await assert.rejects(removeStory(bob, highlightId, live), /Only the owner can edit a highlight/);
  await assert.rejects(setCover(bob, highlightId, expired), /Only the owner can edit a highlight/);
  await assert.rejects(rename(bob, highlightId, 'Nope'), /Only the owner can edit a highlight/);
  await assert.rejects(removeHighlight(bob, highlightId), /Only the owner can delete a highlight/);
  await assert.rejects(addStories(alice, missing, [live2]), /Highlight not found/);
  await assert.rejects(createHighlight(alice, '', [live]), /1 to 40 characters/);
  await assert.rejects(createHighlight(alice, 'x'.repeat(41), [live]), /1 to 40 characters/);
  await assert.rejects(createHighlight(alice, 'Nope', [caraStory]), /only highlight your own stories/);
  await assert.rejects(createHighlight(alice, 'Anon', [live], true), /non-anonymous authenticated user/);

  // --- Adding and removing stories -------------------------------------------
  assert.equal(await addStories(alice, highlightId, [live2, live2]), 1, 'duplicates are skipped');
  assert.deepEqual(
    (await storiesIn(highlightId)).map((row) => row.story_id),
    [live, expired, live2],
    'new stories append in order',
  );

  await setCover(alice, highlightId, expired);
  assert.equal((await highlightRow(highlightId))[0].cover_story_id, expired);
  await assert.rejects(setCover(alice, highlightId, caraStory), /not in this highlight/);

  await removeStory(alice, highlightId, expired);
  stored = await highlightRow(highlightId);
  assert.equal(stored[0].cover_story_id, live, 'removing the cover falls back to the next story');
  await assert.rejects(removeStory(alice, highlightId, expired), /not in this highlight/);

  await rename(alice, highlightId, '  Studio days  ');
  assert.equal((await highlightRow(highlightId))[0].title, 'Studio days', 'titles are trimmed');
  await assert.rejects(rename(alice, highlightId, '   '), /1 to 40 characters/);

  // --- Ceilings --------------------------------------------------------------
  const crowd = Array.from({ length: 200 }, (_, index) => id(String(400 + index)));
  await admin(`
    INSERT INTO public.stories (id, user_id, media_url, media_type, expires_at)
    SELECT unnest(ARRAY[${crowd.map((value) => `'${value}'::uuid`).join(', ')}]),
           '${alice}', 'a/x.jpg', 'image', now() + interval '1 hour'
  `);
  const bigHighlight = await createHighlight(alice, 'Big', crowd);
  assert.equal(await addStories(alice, bigHighlight, [crowd[0]]), 0, 'a story already inside is skipped');
  await assert.rejects(addStories(alice, bigHighlight, [live2]), /at most 200 stories/);

  // 50 highlights per account: alice already has three (Studio days, Close
  // circle, Big), so 47 more fit and the next one is refused.
  let created = 0;
  let ceilingError = null;
  for (let index = 0; index < 60; index++) {
    try {
      await createHighlight(alice, `Extra ${index}`, [live]);
      created += 1;
    } catch (error) {
      ceilingError = String(error?.message ?? error);
      break;
    }
  }
  assert.equal(created, 47, 'alice can create up to the 50-highlight ceiling');
  assert.match(ceilingError ?? '', /at most 50 highlights/);

  // --- Deleting a highlight removes its stories ------------------------------
  await removeHighlight(alice, highlightId);
  assert.deepEqual(await highlightRow(highlightId), []);
  assert.deepEqual(await storiesIn(highlightId), []);
  await assert.rejects(removeHighlight(alice, highlightId), /Only the owner can delete a highlight/);

  // --- Privileges and schema objects ----------------------------------------
  const privileges = await admin(`
    SELECT
      has_table_privilege('authenticated', 'public.story_highlights', 'SELECT') AS auth_highlight_select,
      has_table_privilege('authenticated', 'public.story_highlights', 'INSERT') AS auth_highlight_insert,
      has_table_privilege('authenticated', 'public.story_highlights', 'DELETE') AS auth_highlight_delete,
      has_table_privilege('authenticated', 'public.highlight_stories', 'SELECT') AS auth_story_select,
      has_table_privilege('authenticated', 'public.highlight_stories', 'INSERT') AS auth_story_insert,
      has_function_privilege('anon', 'public.create_sparrow_highlight(text,uuid[])', 'EXECUTE') AS anon_create,
      has_function_privilege('authenticated', 'public.create_sparrow_highlight(text,uuid[])', 'EXECUTE') AS auth_create,
      has_function_privilege('authenticated', 'public.delete_sparrow_highlight(uuid)', 'EXECUTE') AS auth_delete
  `);
  assert.deepEqual(privileges[0], {
    auth_highlight_select: true,
    auth_highlight_insert: false,
    auth_highlight_delete: false,
    auth_story_select: true,
    auth_story_insert: false,
    anon_create: false,
    auth_create: true,
    auth_delete: true,
  });

  const definitions = await admin(`
    SELECT proname, prosecdef, proconfig
    FROM pg_proc
    WHERE pronamespace = 'public'::regnamespace
      AND proname IN (
        'create_sparrow_highlight', 'add_sparrow_highlight_stories',
        'remove_sparrow_highlight_story', 'set_sparrow_highlight_cover',
        'rename_sparrow_highlight', 'delete_sparrow_highlight'
      )
    ORDER BY proname
  `);
  assert.equal(definitions.length, 6);
  for (const definition of definitions) {
    assert.ok(definition.prosecdef, `${definition.proname} is SECURITY DEFINER`);
    assert.ok(definition.proconfig.includes('search_path=pg_catalog, public'));
  }

  const schemaObjects = await admin(`
    SELECT
      EXISTS (SELECT 1 FROM pg_tables WHERE schemaname = 'public' AND tablename = 'story_highlights') AS highlights_table,
      EXISTS (SELECT 1 FROM pg_tables WHERE schemaname = 'public' AND tablename = 'highlight_stories') AS stories_table,
      EXISTS (SELECT 1 FROM pg_class WHERE relname = 'story_highlights' AND relrowsecurity) AS highlights_rls,
      EXISTS (SELECT 1 FROM pg_class WHERE relname = 'highlight_stories' AND relrowsecurity) AS stories_rls,
      EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'stories'
          AND policyname = 'Highlighted stories outlive expiry for their audience'
      ) AS expiry_policy
  `);
  assert.deepEqual(schemaObjects[0], {
    highlights_table: true,
    stories_table: true,
    highlights_rls: true,
    stories_rls: true,
    expiry_policy: true,
  });

  console.log('PASS story highlights audience, expiry, owner-only editing, ceilings, and privileges');
} finally {
  await db.close();
}