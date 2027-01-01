-- People tagging on posts.
-- Apply after 20261218000014_activity_status.sql.
--
-- A tag records that a post features a person. Tags inherit the post's
-- audience: the SELECT policy reuses `can_view_post`, so a tag on a private
-- account's post is invisible to non-followers exactly like the post itself.
-- Writes go through two SECURITY DEFINER RPCs so the rules (author-only
-- editing, 20-tag ceiling, a tagged person may remove their own tag) live in
-- one place instead of being spread across client code.

BEGIN;

CREATE TABLE IF NOT EXISTS public.post_tags (
  post_id uuid NOT NULL REFERENCES public.posts(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (post_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_post_tags_user
  ON public.post_tags (user_id, created_at DESC);

ALTER TABLE public.post_tags ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.post_tags FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.post_tags TO authenticated;

DROP POLICY IF EXISTS "Post tags follow post visibility" ON public.post_tags;
CREATE POLICY "Post tags follow post visibility" ON public.post_tags
  FOR SELECT TO authenticated
  USING (public.can_view_post(post_id));

CREATE OR REPLACE FUNCTION public.guard_sparrow_post_tags()
RETURNS trigger
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count
  FROM public.post_tags AS existing
  WHERE existing.post_id = NEW.post_id
    AND existing.user_id <> NEW.user_id;

  IF v_count >= 20 THEN
    RAISE EXCEPTION 'A post can tag at most 20 people' USING ERRCODE = '22023';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS guard_sparrow_post_tags ON public.post_tags;
CREATE TRIGGER guard_sparrow_post_tags
  BEFORE INSERT ON public.post_tags
  FOR EACH ROW EXECUTE FUNCTION public.guard_sparrow_post_tags();

CREATE OR REPLACE FUNCTION public.set_sparrow_post_tags(
  p_post_id uuid,
  p_user_ids uuid[]
)
RETURNS integer
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := auth.uid();
  v_ids uuid[];
  v_unknown uuid;
  v_inserted integer := 0;
BEGIN
  IF v_caller IS NULL
      OR coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true' THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.posts WHERE id = p_post_id) THEN
    RAISE EXCEPTION 'Post not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.posts WHERE id = p_post_id AND user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'Only the author can tag people in a post' USING ERRCODE = '42501';
  END IF;

  SELECT coalesce(array_agg(DISTINCT requested), ARRAY[]::uuid[])
  INTO v_ids
  FROM unnest(coalesce(p_user_ids, ARRAY[]::uuid[])) AS requested
  WHERE requested IS NOT NULL;

  IF cardinality(v_ids) > 20 THEN
    RAISE EXCEPTION 'A post can tag at most 20 people' USING ERRCODE = '22023';
  END IF;

  SELECT requested INTO v_unknown
  FROM unnest(v_ids) AS requested
  WHERE NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = requested)
  LIMIT 1;
  IF v_unknown IS NOT NULL THEN
    RAISE EXCEPTION 'Unknown tagged user' USING ERRCODE = '22023';
  END IF;

  -- Replace the whole set so the client never has to diff old and new tags.
  DELETE FROM public.post_tags WHERE post_id = p_post_id;

  INSERT INTO public.post_tags (post_id, user_id)
  SELECT p_post_id, unnest(v_ids);

  GET DIAGNOSTICS v_inserted = ROW_COUNT;
  RETURN v_inserted;
END;
$function$;

CREATE OR REPLACE FUNCTION public.remove_sparrow_post_tag(
  p_post_id uuid,
  p_user_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := auth.uid();
BEGIN
  IF v_caller IS NULL
      OR coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true' THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.posts WHERE id = p_post_id) THEN
    RAISE EXCEPTION 'Post not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.post_tags AS tag
    WHERE tag.post_id = p_post_id
      AND tag.user_id = p_user_id
  ) THEN
    RAISE EXCEPTION 'Tag not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT (
    EXISTS (SELECT 1 FROM public.posts WHERE id = p_post_id AND user_id = v_caller)
    OR p_user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'Only the author or the tagged person can remove a tag'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.post_tags
  WHERE post_id = p_post_id AND user_id = p_user_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_sparrow_post_tags()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_sparrow_post_tags(uuid, uuid[])
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.remove_sparrow_post_tag(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_sparrow_post_tags(uuid, uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_sparrow_post_tag(uuid, uuid) TO authenticated;

COMMIT;