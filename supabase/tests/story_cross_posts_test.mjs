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
const cara = id('3'); // private author
const eve = id('4'); // cara follower
const dan = id('5'); // outsider

const share = (caller, postId, caption = 'shared', audience = 'everyone') =>
  as(
    caller,
    false,
    `SELECT public.share_sparrow_post_to_story('${postId}', '${caption.replaceAll("'", "''")}', '${audience}') AS story_id`,
  ).then((result) => result[0]?.story_id);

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
      media jsonb NOT NULL DEFAULT '[]'::jsonb,
      audience text NOT NULL DEFAULT 'public' CHECK (audience IN ('public', 'followers', 'close_friends')),
      created_at timestamptz NOT NULL DEFAULT now()
    );
    ALTER TABLE public.posts ENABLE ROW LEVEL SECURITY;
    GRANT SELECT ON public.posts TO authenticated;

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
    GRANT EXECUTE ON FUNCTION public.can_view_profile_content(uuid) TO anon, authenticated;

    -- Copied from 20261218000017_post_audience.sql: the audience-aware
    -- post-scoped helper cross-posting depends on.
    CREATE FUNCTION public.can_view_post(p_post_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (
        SELECT 1 FROM public.posts post_row
        WHERE post_row.id = p_post_id
          AND public.can_view_profile_content(post_row.user_id)
          AND (
            post_row.audience = 'public'
            OR post_row.user_id = auth.uid()
            OR (
              post_row.audience = 'followers'
              AND EXISTS (
                SELECT 1 FROM public.follows accepted_follow
                WHERE accepted_follow.follower_id = auth.uid()
                  AND accepted_follow.following_id = post_row.user_id
              )
            )
            OR (
              post_row.audience = 'close_friends'
              AND EXISTS (
                SELECT 1 FROM public.close_friends
                WHERE user_id = post_row.user_id AND friend_id = auth.uid()
              )
            )
          )
      );
    $$;
    GRANT EXECUTE ON FUNCTION public.can_view_post(uuid) TO anon, authenticated;

    CREATE POLICY "Posts visible to account audience" ON public.posts
      FOR SELECT USING (public.can_view_profile_content(user_id));

    CREATE TABLE public.stories (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE,
      media_url text,
      thumbnail_url text,
      media_type text CHECK (media_type IN ('image', 'video')),
      caption text,
      audience text NOT NULL DEFAULT 'everyone' CHECK (audience IN ('everyone', 'close_friends')),
      expires_at timestamptz NOT NULL,
      created_at timestamptz NOT NULL DEFAULT now()
    );
    ALTER TABLE public.stories ENABLE ROW LEVEL SECURITY;
    GRANT SELECT, INSERT ON public.stories TO authenticated;
    CREATE POLICY "Stories visible to account audience" ON public.stories
      FOR SELECT TO authenticated
      USING (
        expires_at > now()
        AND public.can_view_profile_content(user_id)
        AND (audience = 'everyone' OR user_id = auth.uid())
      );

    INSERT INTO public.profiles(id, username, is_private) VALUES
      ('${alice}', 'alice', false),
      ('${bob}', 'bob', false),
      ('${cara}', 'cara', true),
      ('${eve}', 'eve', false),
      ('${dan}', 'dan', false);
    INSERT INTO public.follows (follower_id, following_id) VALUES ('${eve}', '${cara}');

    INSERT INTO public.posts (id, user_id, caption, media, audience) VALUES
      ('${id('300')}', '${alice}', 'a photo post', '[{"url": "a/first.jpg", "type": "image", "order": 0}, {"url": "a/second.jpg", "type": "image", "order": 1}]'::jsonb, 'public'),
      ('${id('301')}', '${alice}', 'a carousel', '[{"url": "a/car.jpg", "type": "image", "order": 0}]'::jsonb, 'public'),
      ('${id('302')}', '${alice}', 'no media', '[]'::jsonb, 'public'),
      ('${id('303')}', '${cara}', 'private photo', '[{"url": "c/private.jpg", "type": "image", "order": 0}]'::jsonb, 'public'),
      ('${id('304')}', '${alice}', 'followers only', '[{"url": "a/followers.jpg", "type": "image", "order": 0}]'::jsonb, 'followers');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000020_story_cross_posts.sql`,
    'utf8',
  );
  await sql(migration);

  const photo = id('300');
  const carousel = id('301');
  const noMedia = id('302');
  const privatePost = id('303');
  const followersPost = id('304');

  // --- Sharing your own post ----------------------------------------------
  const storyId = await share(alice, photo);
  assert.ok(storyId, 'the RPC returns the new story id');
  const story = (
    await admin(
      `SELECT user_id, media_url, media_type, caption, audience, shared_from_post_id,
              expires_at > now() AS live
       FROM public.stories WHERE id = '${storyId}'`,
    )
  )[0];
  assert.equal(story.media_url, 'a/first.jpg', 'the first media item is used');
  assert.equal(story.media_type, 'image');
  assert.equal(story.shared_from_post_id, photo);
  assert.equal(story.user_id, alice);
  assert.equal(story.live, true, 'a cross-posted story lasts 24 hours');

  // --- One live cross-post per post ---------------------------------------
  await assert.rejects(share(alice, photo), /already in your story/);

  // --- Someone else's carousel can be shared with their media -------------
  await share(bob, carousel, 'look at this');
  assert.equal(
    (
      await admin(
        `SELECT media_url FROM public.stories WHERE shared_from_post_id = '${carousel}'`,
      )
    )[0].media_url,
    'a/car.jpg',
  );

  // --- Media-less posts are rejected --------------------------------------
  await assert.rejects(share(alice, noMedia), /Only posts with media/);

  // --- Private accounts cannot be cross-posted by outsiders ----------------
  await assert.rejects(share(dan, privatePost), /Post not found or not visible/);
  await share(eve, privatePost);
  assert.equal(
    (
      await admin(
        `SELECT count(*)::integer AS count FROM public.stories
          WHERE shared_from_post_id = '${privatePost}' AND user_id = '${eve}'`,
      )
    )[0].count,
    1,
    'an approved follower can share a private post they can see',
  );

  // --- Audience narrowing on the source post still applies -----------------
  await assert.rejects(share(dan, followersPost), /Post not found or not visible/);

  // --- Audiences ------------------------------------------------------------
  const closeStory = await share(alice, followersPost, 'close only', 'close_friends');
  assert.equal(
    (
      await admin(
        `SELECT audience FROM public.stories WHERE id = '${closeStory}'`,
      )
    )[0].audience,
    'close_friends',
  );
  await assert.rejects(share(alice, followersPost, 'x', 'nobody'), /Unsupported story audience/);

  // --- Deleting the post clears the reference, not the story ---------------
  await adminExec(`DELETE FROM public.posts WHERE id = '${carousel}'`);
  assert.deepEqual(
    await admin(
      `SELECT shared_from_post_id FROM public.stories WHERE shared_from_post_id IS NULL
       AND media_url = 'a/car.jpg'`,
    ),
    [{ shared_from_post_id: null }],
    'the story survives with its attribution cleared',
  );

  // --- Privileges -----------------------------------------------------------
  const privileges = await admin(`
    SELECT
      has_function_privilege('anon', 'public.share_sparrow_post_to_story(uuid, text, text)', 'EXECUTE') AS anon_share,
      has_function_privilege('authenticated', 'public.share_sparrow_post_to_story(uuid, text, text)', 'EXECUTE') AS auth_share,
      prosecdef FROM pg_proc WHERE proname = 'share_sparrow_post_to_story'
  `);
  assert.deepEqual(privileges[0], {
    anon_share: false,
    auth_share: true,
    prosecdef: true,
  });

  console.log('PASS cross-posted stories, media selection, dedupe, audience and privileges');
} finally {
  await db.close();
}