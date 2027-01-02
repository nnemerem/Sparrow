-- Per-post audience controls: public, followers, or close friends.
-- Apply after 20261218000016_story_highlights.sql.
--
-- `posts.audience` narrows who may read a post inside the account's existing
-- audience: a public post is visible to everyone who can view the profile, a
-- followers post only to accepted followers, and a close-friends post only to
-- the owner's close friends. The profile-level rule (`can_view_profile_content`)
-- still applies on top, so a private account's followers-only post is never
-- wider than the account itself.
--
-- The policies read `follows` as the viewer, which already has SELECT on that
-- table; no new grants are introduced.
--
-- The posts SELECT policy and `can_view_post` are replaced (not added) so
-- comments, likes, tags and the For You feed — which is SECURITY INVOKER and
-- therefore runs under the caller's RLS — all inherit the audience rule
-- without touching the feed RPC itself.

BEGIN;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute
    WHERE attrelid = 'public.posts'::regclass
      AND attname = 'audience'
      AND NOT attisdropped
  ) THEN
    ALTER TABLE public.posts
      ADD COLUMN audience text NOT NULL DEFAULT 'public';
  END IF;
END
$$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.posts'::regclass
      AND conname = 'posts_audience_check'
  ) THEN
    ALTER TABLE public.posts
      ADD CONSTRAINT posts_audience_check
      CHECK (audience IN ('public', 'followers', 'close_friends'));
  END IF;
END
$$;

CREATE INDEX IF NOT EXISTS idx_posts_audience
  ON public.posts (audience, created_at DESC);

-- Comments, likes, tags and other post-scoped rows follow the post audience.
CREATE OR REPLACE FUNCTION public.can_view_post(p_post_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.posts post_row
    WHERE post_row.id = p_post_id
      AND public.can_view_profile_content(post_row.user_id)
      AND (
        post_row.audience = 'public'
        OR post_row.user_id = auth.uid()
        OR (
          post_row.audience = 'followers'
          AND EXISTS (
            SELECT 1
            FROM public.follows accepted_follow
            WHERE accepted_follow.follower_id = auth.uid()
              AND accepted_follow.following_id = post_row.user_id
          )
        )
        OR (
          post_row.audience = 'close_friends'
          AND public.is_close_friend(post_row.user_id)
        )
      )
  );
$$;

DROP POLICY IF EXISTS "Posts visible to account audience" ON public.posts;
CREATE POLICY "Posts visible to account audience" ON public.posts
  FOR SELECT
  USING (
    public.can_view_profile_content(user_id)
    AND (
      audience = 'public'
      OR user_id = auth.uid()
      OR (
        audience = 'followers'
        AND EXISTS (
          SELECT 1
          FROM public.follows accepted_follow
          WHERE accepted_follow.follower_id = auth.uid()
            AND accepted_follow.following_id = posts.user_id
        )
      )
      OR (
        audience = 'close_friends'
        AND public.is_close_friend(user_id)
      )
    )
  );

COMMIT;