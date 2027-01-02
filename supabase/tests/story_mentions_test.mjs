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
const alice = id('1'); // public author
const bob = id('2'); // alice follower
const cara = id('3'); // private author
const eve = id('4'); // cara follower + close friend
const dan = id('5'); // outsider
const missing = id('999');

const setMentions = (caller, storyId, userIds) =>
  as(
    caller,
    false,
    `SELECT public.set_sparrow_story_mentions('${storyId}', ARRAY[
       ${userIds.map((value) => `'${value}'::uuid`).join(', ')}
     ]::uuid[]) AS saved`,
  ).then((result) => result[0]?.saved);
const mentionedIds = (viewer, storyId) =>
  as(
    viewer,
    false,
    `SELECT mentioned_user_id FROM public.story_mentions
      WHERE story_id = '${storyId}' ORDER BY mentioned_user_id`,
  ).then((result) => result.map((row) => row.mentioned_user_id));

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
    -- 20260101000013_close_friends_story_audience.sql.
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

    INSERT INTO public.stories (id, user_id, media_url, media_type, audience, expires_at) VALUES
      ('${id('200')}', '${alice}', 'a/live.jpg', 'image', 'everyone', now() + interval '1 hour'),
      ('${id('201')}', '${alice}', 'a/old.jpg', 'image', 'everyone', now() - interval '1 hour'),
      ('${id('202')}', '${alice}', 'a/close.jpg', 'image', 'close_friends', now() + interval '1 hour'),
      ('${id('210')}', '${cara}', 'c/live.jpg', 'image', 'everyone', now() + interval '1 hour');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000019_story_mentions.sql`,
    'utf8',
  );
  await sql(migration);

  const live = id('200');
  const expired = id('201');
  const closeStory = id('202');
  const caraStory = id('210');

  // --- Empty until the owner writes mentions --------------------------------
  assert.deepEqual(await mentionedIds(alice, live), []);
  assert.equal(await setMentions(alice, live, [bob, eve]), 2);
  assert.deepEqual(await mentionedIds(alice, live), [bob, eve]);
  assert.deepEqual(await mentionedIds(bob, live), [bob, eve]);
  assert.deepEqual(await mentionedIds(dan, live), [bob, eve], 'a public story is visible to outsiders');

  // --- Replacing the set ----------------------------------------------------
  assert.equal(await setMentions(alice, live, [bob]), 1);
  assert.deepEqual(await mentionedIds(alice, live), [bob]);
  assert.equal(await setMentions(alice, live, []), 0, 'an empty caption clears mentions');
  assert.deepEqual(await mentionedIds(alice, live), []);

  // --- Authorization --------------------------------------------------------
  await assert.rejects(
    setMentions(bob, live, [alice]),
    /Only the owner can mention people in a story/,
  );
  await assert.rejects(setMentions(alice, missing, [bob]), /Story not found/);
  assert.equal(
    await setMentions(alice, live, [alice]),
    0,
    'a self-mention is dropped rather than stored',
  );
  assert.deepEqual(await mentionedIds(alice, live), []);
  await assert.rejects(setMentions(alice, live, [missing]), /Unknown mentioned user/);

  // --- Ceiling --------------------------------------------------------------
  const crowd = Array.from({ length: 20 }, (_, index) => id(String(700 + index)));
  await adminExec(`
    INSERT INTO public.profiles(id, username) VALUES
      ${crowd.map((value, index) => `('${value}', 'user${index}')`).join(', ')};
  `);
  assert.equal(await setMentions(alice, live, crowd), 20);
  await assert.rejects(
    setMentions(alice, live, [...crowd, bob]),
    /A story can mention at most 20 people/,
  );

  // --- Visibility follows the story ----------------------------------------
  assert.deepEqual(
    await mentionedIds(cara, closeStory),
    [],
    'a close-friends story hides its mentions from a non-close-friend',
  );
  await setMentions(alice, closeStory, [bob]);
  assert.deepEqual(await mentionedIds(bob, closeStory), []);
  assert.deepEqual(await mentionedIds(dan, closeStory), []);

  await setMentions(alice, expired, [bob]);
  assert.deepEqual(
    await mentionedIds(bob, expired),
    [],
    'an expired story hides its mentions',
  );

  await setMentions(cara, caraStory, [bob, dan]);
  assert.deepEqual(
    await mentionedIds(eve, caraStory),
    [bob, dan],
    'a private account’s follower who can see the story sees its mentions',
  );
  assert.deepEqual(
    await mentionedIds(dan, caraStory),
    [],
    'an outsider cannot see a private account’s story mentions',
  );

  // --- Cascade --------------------------------------------------------------
  await adminExec(`DELETE FROM public.stories WHERE id = '${live}'`);
  assert.deepEqual(
    await admin(
      `SELECT count(*)::integer AS count FROM public.story_mentions WHERE story_id = '${live}'`,
    ),
    [{ count: 0 }],
  );

  // --- Privileges -----------------------------------------------------------
  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.set_sparrow_story_mentions(uuid, uuid[])', 'EXECUTE') AS anon_set,
      has_function_privilege('authenticated', 'public.set_sparrow_story_mentions(uuid, uuid[])', 'EXECUTE') AS auth_set,
      has_function_privilege('authenticated', 'public.guard_sparrow_story_mention()', 'EXECUTE') AS auth_trigger,
      prosecdef FROM pg_proc WHERE proname = 'set_sparrow_story_mentions'
  `);
  assert.deepEqual(privileges[0], {
    anon_set: false,
    auth_set: true,
    auth_trigger: false,
    prosecdef: true,
  });

  console.log('PASS story mention authorization, visibility, ceiling, cascade and privileges');
} finally {
  await db.close();
}