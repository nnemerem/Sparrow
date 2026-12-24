-- Make offset pagination deterministic when timestamps or rank scores tie.
-- Apply after 20261218000005_conversation_write_api.sql. The already-applied
-- 20261215000004_for_you_feed_rpc.sql file remains unchanged; this forward
-- migration replaces only its function and adds supporting indexes.

BEGIN;

CREATE INDEX IF NOT EXISTS posts_created_id_pagination_idx
  ON public.posts (created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS posts_user_created_id_pagination_idx
  ON public.posts (user_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS reels_created_id_pagination_idx
  ON public.reels (created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS notifications_user_created_id_pagination_idx
  ON public.notifications (user_id, created_at DESC, id DESC);

CREATE OR REPLACE FUNCTION public.get_for_you_posts(
  p_limit integer DEFAULT 11,
  p_offset integer DEFAULT 0
)
RETURNS TABLE (
  post jsonb,
  like_count bigint,
  comment_count bigint,
  viewer_liked boolean
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
  WITH latest_intents AS (
    SELECT intent.query_text, intent.signal_type, intent.created_at
    FROM public.search_intent_events intent
    WHERE intent.user_id = auth.uid()
      AND intent.created_at >= now() - interval '48 hours'
    ORDER BY intent.created_at DESC, intent.id DESC
    LIMIT 10
  ),
  -- Candidate generation is bounded before engagement counts and ranking:
  -- recent discovery (300), followed creators (150), saved-caption topics (100),
  -- and session-search topics (150), deduplicated before reranking.
  candidate_ids AS (
    (
      SELECT p.id
      FROM public.posts p
      WHERE public.can_view_profile_content(p.user_id)
        AND p.created_at >= now() - interval '90 days'
        AND NOT EXISTS (
          SELECT 1 FROM public.post_feedback feedback
          WHERE feedback.user_id = auth.uid()
            AND feedback.post_id = p.id
            AND feedback.feedback_type = 'not_interested'
        )
      ORDER BY p.created_at DESC, p.id DESC
      LIMIT 300
    )
    UNION
    (
      SELECT p.id
      FROM public.posts p
      JOIN public.follows f
        ON f.following_id = p.user_id AND f.follower_id = auth.uid()
      WHERE public.can_view_profile_content(p.user_id)
        AND p.created_at >= now() - interval '90 days'
        AND NOT EXISTS (
          SELECT 1 FROM public.post_feedback feedback
          WHERE feedback.user_id = auth.uid()
            AND feedback.post_id = p.id
            AND feedback.feedback_type = 'not_interested'
        )
      ORDER BY p.created_at DESC, p.id DESC
      LIMIT 150
    )
    UNION
    (
      SELECT p.id
      FROM public.posts p
      WHERE public.can_view_profile_content(p.user_id)
        AND p.created_at >= now() - interval '90 days'
        AND EXISTS (
          SELECT 1
          FROM public.saved_posts saved
          JOIN public.posts saved_post ON saved_post.id = saved.post_id
          WHERE saved.user_id = auth.uid()
            AND saved.post_id IS NOT NULL
            AND to_tsvector('simple', coalesce(p.caption, ''))
              @@ plainto_tsquery('simple', saved_post.caption)
        )
        AND NOT EXISTS (
          SELECT 1 FROM public.post_feedback feedback
          WHERE feedback.user_id = auth.uid()
            AND feedback.post_id = p.id
            AND feedback.feedback_type = 'not_interested'
        )
      ORDER BY p.created_at DESC, p.id DESC
      LIMIT 100
    )
    UNION
    (
      SELECT p.id
      FROM public.posts p
      WHERE public.can_view_profile_content(p.user_id)
        AND p.created_at >= now() - interval '90 days'
        AND EXISTS (
          SELECT 1 FROM latest_intents intent
          WHERE to_tsvector('simple', coalesce(p.caption, ''))
            @@ plainto_tsquery('simple', intent.query_text)
        )
        AND NOT EXISTS (
          SELECT 1 FROM public.post_feedback feedback
          WHERE feedback.user_id = auth.uid()
            AND feedback.post_id = p.id
            AND feedback.feedback_type = 'not_interested'
        )
      ORDER BY p.created_at DESC, p.id DESC
      LIMIT 150
    )
  ),
  candidates AS (
    SELECT
      p.id,
      p.user_id,
      p.caption,
      p.location,
      p.media,
      p.post_type,
      p.created_at,
      p.updated_at,
      profile.username,
      profile.display_name,
      profile.avatar_url,
      COALESCE(likes.like_count, 0)::bigint AS like_count,
      COALESCE(comments.comment_count, 0)::bigint AS comment_count,
      COALESCE(reposts.repost_count, 0)::bigint AS repost_count,
      EXISTS (
        SELECT 1
        FROM public.post_likes viewer_like
        WHERE viewer_like.post_id = p.id
          AND viewer_like.user_id = auth.uid()
      ) AS viewer_liked,
      (
        1.0 + 0.5 * COALESCE(likes.like_count, 0)
          + 2.0 * COALESCE(comments.comment_count, 0)
          + 3.0 * COALESCE(reposts.repost_count, 0)
      ) / POWER(
        1.0 + GREATEST(
          EXTRACT(EPOCH FROM (now() - COALESCE(p.created_at, now()))) / 86400.0,
          0.0
        ),
        1.25
      ) * (
        1.0
        + 0.7 * LEAST(
          (CASE WHEN EXISTS (
            SELECT 1 FROM public.follows f
            WHERE f.follower_id = auth.uid() AND f.following_id = p.user_id
          ) THEN 0.5 ELSE 0.0 END)
          + 0.1 * (
            SELECT count(*)::double precision
            FROM public.saved_posts saved
            JOIN public.posts saved_post ON saved_post.id = saved.post_id
            WHERE saved.user_id = auth.uid()
              AND saved.post_id IS NOT NULL
              AND p.caption IS NOT NULL
              AND saved_post.caption IS NOT NULL
              AND to_tsvector('simple', p.caption)
                @@ plainto_tsquery('simple', saved_post.caption)
          ),
          1.0
        )
        + 0.3 * COALESCE((
          SELECT LEAST(sum(
            CASE intent.signal_type
              WHEN 'watch' THEN 2.0
              WHEN 'share' THEN 1.75
              WHEN 'save' THEN 1.5
              ELSE 1.0
            END
            * exp(-GREATEST(EXTRACT(EPOCH FROM (now() - intent.created_at)), 0.0) / 86400.0)
          ), 3.0)
          FROM latest_intents intent
          WHERE to_tsvector('simple', coalesce(p.caption, ''))
            @@ plainto_tsquery('simple', intent.query_text)
        ), 0.0)
      ) AS rank_score
    FROM candidate_ids selected
    JOIN public.posts p ON p.id = selected.id
    JOIN public.profiles profile ON profile.id = p.user_id
    LEFT JOIN LATERAL (
      SELECT count(*)::bigint AS like_count
      FROM public.post_likes l
      WHERE l.post_id = p.id
    ) likes ON true
    LEFT JOIN LATERAL (
      SELECT count(*)::bigint AS comment_count
      FROM public.post_comments c
      WHERE c.post_id = p.id
    ) comments ON true
    LEFT JOIN LATERAL (
      SELECT count(*)::bigint AS repost_count
      FROM public.post_reposts repost
      WHERE repost.post_id = p.id
    ) reposts ON true
    WHERE public.can_view_profile_content(p.user_id)
      AND (auth.uid() IS NULL OR p.user_id <> auth.uid())
      AND p.created_at >= now() - interval '90 days'
      AND NOT EXISTS (
        SELECT 1
        FROM public.post_feedback feedback
        WHERE feedback.user_id = auth.uid()
          AND feedback.post_id = p.id
          AND feedback.feedback_type = 'not_interested'
      )
  ),
  -- Stage one: bound the expensive reranking set. The score already includes
  -- recent session intent, so fresh query-matched posts can enter this pool.
  candidate_pool AS (
    SELECT *
    FROM candidates
    ORDER BY rank_score DESC, created_at DESC, id DESC
    LIMIT 500
  ),
  -- Stage two: creator diversity is applied after candidate generation.
  diversified AS (
    SELECT
      candidate_pool.*,
      row_number() OVER (
        PARTITION BY candidate_pool.user_id
        ORDER BY candidate_pool.rank_score DESC, candidate_pool.created_at DESC, candidate_pool.id DESC
      ) AS creator_post_rank
    FROM candidate_pool
  )
  SELECT
    jsonb_build_object(
      'id', diversified.id,
      'user_id', diversified.user_id,
      'caption', diversified.caption,
      'location', diversified.location,
      'media', diversified.media,
      'post_type', diversified.post_type,
      'created_at', diversified.created_at,
      'updated_at', diversified.updated_at,
      'profiles', jsonb_build_object(
        'id', diversified.user_id,
        'username', diversified.username,
        'display_name', diversified.display_name,
        'avatar_url', diversified.avatar_url
      )
    ) AS post,
    diversified.like_count,
    diversified.comment_count,
    diversified.viewer_liked
  FROM diversified
  WHERE diversified.creator_post_rank <= 3
  ORDER BY diversified.rank_score DESC, diversified.created_at DESC, diversified.id DESC
  LIMIT LEAST(GREATEST(COALESCE(p_limit, 11), 1), 50)
  OFFSET LEAST(GREATEST(COALESCE(p_offset, 0), 0), 10000);
$$;

REVOKE ALL ON FUNCTION public.get_for_you_posts(integer, integer)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_for_you_posts(integer, integer)
  TO anon, authenticated, service_role;

COMMIT;
