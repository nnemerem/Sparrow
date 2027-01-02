-- Cross-posting: add one of your posts to your story.
-- Apply after 20261218000019_story_mentions.sql.
--
-- `stories.shared_from_post_id` records where a story came from. A partial
-- unique index keeps one live cross-post per post per account, so sharing the
-- same post twice does not stack duplicate stories, and deleting the post
-- clears the reference instead of deleting the story.
--
-- `share_sparrow_post_to_story` copies the post's first media item into a
-- 24-hour story with attribution, and only works for a post the caller can
-- actually see (`can_view_post`), so a private account's post cannot be
-- cross-posted by a stranger.

BEGIN;

ALTER TABLE public.stories
  ADD COLUMN IF NOT EXISTS shared_from_post_id uuid
    REFERENCES public.posts(id) ON DELETE SET NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_stories_shared_from_post_live
  ON public.stories (shared_from_post_id)
  WHERE shared_from_post_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.share_sparrow_post_to_story(
  p_post_id uuid,
  p_caption text,
  p_audience text DEFAULT 'everyone'
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_caller uuid := auth.uid();
  v_media_url text;
  v_media_type text;
  v_story_id uuid;
  v_existing uuid;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  IF p_audience NOT IN ('everyone', 'close_friends') THEN
    RAISE EXCEPTION 'Unsupported story audience' USING ERRCODE = '22023';
  END IF;

  IF NOT public.can_view_post(p_post_id) THEN
    RAISE EXCEPTION 'Post not found or not visible' USING ERRCODE = '42501';
  END IF;

  SELECT media_item ->> 'url', media_item ->> 'type'
    INTO v_media_url, v_media_type
  FROM public.posts post_row,
       LATERAL (
         SELECT element AS media_item
         FROM jsonb_array_elements(post_row.media) AS element
         ORDER BY coalesce((element ->> 'order')::integer, 0)
         LIMIT 1
       ) first_media
  WHERE post_row.id = p_post_id;

  IF v_media_url IS NULL OR btrim(v_media_url) = '' THEN
    RAISE EXCEPTION 'Only posts with media can be shared to a story'
      USING ERRCODE = '22023';
  END IF;

  SELECT id INTO v_existing
    FROM public.stories
   WHERE shared_from_post_id = p_post_id
     AND user_id = v_caller;

  IF v_existing IS NOT NULL THEN
    RAISE EXCEPTION 'That post is already in your story'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.stories (
    user_id,
    media_url,
    thumbnail_url,
    media_type,
    caption,
    audience,
    shared_from_post_id,
    expires_at
  )
  VALUES (
    v_caller,
    v_media_url,
    CASE WHEN v_media_type = 'image' THEN v_media_url ELSE NULL END,
    CASE WHEN v_media_type IN ('image', 'video') THEN v_media_type ELSE 'image' END,
    nullif(btrim(coalesce(p_caption, '')), ''),
    p_audience,
    p_post_id,
    now() + interval '24 hours'
  )
  RETURNING id INTO v_story_id;

  RETURN v_story_id;
END
$$;

REVOKE ALL ON FUNCTION public.share_sparrow_post_to_story(uuid, text, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.share_sparrow_post_to_story(uuid, text, text)
  TO authenticated;

COMMIT;