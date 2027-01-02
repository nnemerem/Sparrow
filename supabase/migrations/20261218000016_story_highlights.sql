-- Story highlights: curated story collections that outlive the 24h window.
-- Apply after 20261218000015_post_tags.sql.
--
-- A highlight groups stories the owner picked, in a fixed order, with a cover.
-- Highlights follow the same audience rule as the profile: `can_view_profile_content`
-- decides who may read them, so a private account's highlights stay private.
-- Stories inside a highlight stay readable after they expire, but only for
-- viewers who already pass the story audience check (everyone / close friends /
-- owner), so highlighting a close-friends story never widens its audience.
--
-- All writes go through SECURITY DEFINER RPCs: the tables are read-only for
-- clients, and the rules (owner-only editing, 40-char titles, 200 stories per
-- highlight, 50 highlights per account) live in one place.

BEGIN;

CREATE TABLE IF NOT EXISTS public.story_highlights (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  title text NOT NULL,
  cover_story_id uuid REFERENCES public.stories(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT story_highlights_title_check
    CHECK (char_length(btrim(title)) BETWEEN 1 AND 40)
);

CREATE INDEX IF NOT EXISTS idx_story_highlights_user
  ON public.story_highlights (user_id, created_at);

CREATE TABLE IF NOT EXISTS public.highlight_stories (
  highlight_id uuid NOT NULL REFERENCES public.story_highlights(id) ON DELETE CASCADE,
  story_id uuid NOT NULL REFERENCES public.stories(id) ON DELETE CASCADE,
  position integer NOT NULL DEFAULT 0,
  added_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (highlight_id, story_id)
);

CREATE INDEX IF NOT EXISTS idx_highlight_stories_highlight
  ON public.highlight_stories (highlight_id, position);

ALTER TABLE public.story_highlights ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.highlight_stories ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.story_highlights FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON public.highlight_stories FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.story_highlights TO authenticated;
GRANT SELECT ON public.highlight_stories TO authenticated;

DROP POLICY IF EXISTS "Highlights follow profile audience" ON public.story_highlights;
CREATE POLICY "Highlights follow profile audience" ON public.story_highlights
  FOR SELECT TO authenticated
  USING (public.can_view_profile_content(user_id));

DROP POLICY IF EXISTS "Highlight stories follow their highlight" ON public.highlight_stories;
CREATE POLICY "Highlight stories follow their highlight" ON public.highlight_stories
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.story_highlights AS highlight
      WHERE highlight.id = highlight_stories.highlight_id
        AND public.can_view_profile_content(highlight.user_id)
    )
  );

-- Highlighted stories stay readable after they expire, for viewers who already
-- pass the story audience check. Permissive policies OR together, so this only
-- adds rows; it never widens a story's audience.
DROP POLICY IF EXISTS "Highlighted stories outlive expiry for their audience" ON public.stories;
CREATE POLICY "Highlighted stories outlive expiry for their audience" ON public.stories
  FOR SELECT TO authenticated
  USING (
    public.can_view_profile_content(user_id)
    AND (
      audience = 'everyone'
      OR user_id = auth.uid()
      OR public.is_close_friend(user_id)
    )
    AND EXISTS (
      SELECT 1
      FROM public.highlight_stories AS highlight_story
      JOIN public.story_highlights AS highlight
        ON highlight.id = highlight_story.highlight_id
      WHERE highlight_story.story_id = stories.id
        AND highlight.user_id = stories.user_id
    )
  );

CREATE OR REPLACE FUNCTION public.sparrow_require_caller()
RETURNS uuid
LANGUAGE plpgsql
VOLATILE
AS $function$
DECLARE
  v_caller uuid := auth.uid();
BEGIN
  IF v_caller IS NULL
      OR coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true' THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;
  RETURN v_caller;
END;
$function$;

CREATE OR REPLACE FUNCTION public.sparrow_clean_story_ids(
  p_owner uuid,
  p_story_ids uuid[]
)
RETURNS uuid[]
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_ids uuid[];
BEGIN
  SELECT coalesce(array_agg(DISTINCT requested), ARRAY[]::uuid[])
  INTO v_ids
  FROM unnest(coalesce(p_story_ids, ARRAY[]::uuid[])) AS requested
  WHERE requested IS NOT NULL;

  IF EXISTS (
    SELECT 1
    FROM unnest(v_ids) AS requested
    WHERE NOT EXISTS (
      SELECT 1 FROM public.stories WHERE id = requested AND user_id = p_owner
    )
  ) THEN
    RAISE EXCEPTION 'You can only highlight your own stories' USING ERRCODE = '42501';
  END IF;

  RETURN v_ids;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_sparrow_highlight(
  p_title text,
  p_story_ids uuid[]
)
RETURNS uuid
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := public.sparrow_require_caller();
  v_title text := btrim(coalesce(p_title, ''));
  v_ids uuid[];
  v_highlight uuid;
  v_position integer := 0;
  v_story uuid;
BEGIN
  IF char_length(v_title) < 1 OR char_length(v_title) > 40 THEN
    RAISE EXCEPTION 'A highlight title needs 1 to 40 characters' USING ERRCODE = '22023';
  END IF;

  IF (
    SELECT count(*) FROM public.story_highlights WHERE user_id = v_caller
  ) >= 50 THEN
    RAISE EXCEPTION 'An account can keep at most 50 highlights' USING ERRCODE = '22023';
  END IF;

  v_ids := public.sparrow_clean_story_ids(v_caller, p_story_ids);
  IF cardinality(v_ids) > 200 THEN
    RAISE EXCEPTION 'A highlight can hold at most 200 stories' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.story_highlights (user_id, title, cover_story_id)
  VALUES (v_caller, v_title, v_ids[1])
  RETURNING id INTO v_highlight;

  FOREACH v_story IN ARRAY v_ids LOOP
    INSERT INTO public.highlight_stories (highlight_id, story_id, position)
    VALUES (v_highlight, v_story, v_position);
    v_position := v_position + 1;
  END LOOP;

  RETURN v_highlight;
END;
$function$;

CREATE OR REPLACE FUNCTION public.add_sparrow_highlight_stories(
  p_highlight_id uuid,
  p_story_ids uuid[]
)
RETURNS integer
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := public.sparrow_require_caller();
  v_ids uuid[];
  v_story uuid;
  v_next integer;
  v_added integer := 0;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.story_highlights WHERE id = p_highlight_id
  ) THEN
    RAISE EXCEPTION 'Highlight not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.story_highlights
    WHERE id = p_highlight_id AND user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'Only the owner can edit a highlight' USING ERRCODE = '42501';
  END IF;

  v_ids := public.sparrow_clean_story_ids(v_caller, p_story_ids);
  IF cardinality(v_ids) = 0 THEN
    RETURN 0;
  END IF;

  SELECT coalesce(max(position), -1) + 1 INTO v_next
  FROM public.highlight_stories WHERE highlight_id = p_highlight_id;

  FOREACH v_story IN ARRAY v_ids LOOP
    IF EXISTS (
      SELECT 1 FROM public.highlight_stories
      WHERE highlight_id = p_highlight_id AND story_id = v_story
    ) THEN
      CONTINUE;
    END IF;

    IF (
      SELECT count(*) FROM public.highlight_stories WHERE highlight_id = p_highlight_id
    ) >= 200 THEN
      RAISE EXCEPTION 'A highlight can hold at most 200 stories' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.highlight_stories (highlight_id, story_id, position)
    VALUES (p_highlight_id, v_story, v_next);
    v_next := v_next + 1;
    v_added := v_added + 1;
  END LOOP;

  UPDATE public.story_highlights SET updated_at = now() WHERE id = p_highlight_id;
  RETURN v_added;
END;
$function$;

CREATE OR REPLACE FUNCTION public.remove_sparrow_highlight_story(
  p_highlight_id uuid,
  p_story_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := public.sparrow_require_caller();
  v_cover uuid;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.story_highlights
    WHERE id = p_highlight_id AND user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'Only the owner can edit a highlight' USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.highlight_stories
  WHERE highlight_id = p_highlight_id AND story_id = p_story_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'That story is not in this highlight' USING ERRCODE = 'P0002';
  END IF;

  -- If the removed story was the cover, fall back to the next story.
  SELECT cover_story_id INTO v_cover FROM public.story_highlights WHERE id = p_highlight_id;
  IF v_cover IS NOT NULL AND v_cover = p_story_id THEN
    UPDATE public.story_highlights AS highlight
    SET cover_story_id = (
          SELECT remaining.story_id
          FROM public.highlight_stories AS remaining
          WHERE remaining.highlight_id = p_highlight_id
          ORDER BY remaining.position, remaining.story_id
          LIMIT 1
        ),
        updated_at = now()
    WHERE highlight.id = p_highlight_id;
  ELSE
    UPDATE public.story_highlights SET updated_at = now() WHERE id = p_highlight_id;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_sparrow_highlight_cover(
  p_highlight_id uuid,
  p_story_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := public.sparrow_require_caller();
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.story_highlights
    WHERE id = p_highlight_id AND user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'Only the owner can edit a highlight' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.highlight_stories
    WHERE highlight_id = p_highlight_id AND story_id = p_story_id
  ) THEN
    RAISE EXCEPTION 'That story is not in this highlight' USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.story_highlights
  SET cover_story_id = p_story_id, updated_at = now()
  WHERE id = p_highlight_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.rename_sparrow_highlight(
  p_highlight_id uuid,
  p_title text
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := public.sparrow_require_caller();
  v_title text := btrim(coalesce(p_title, ''));
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.story_highlights
    WHERE id = p_highlight_id AND user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'Only the owner can edit a highlight' USING ERRCODE = '42501';
  END IF;

  IF char_length(v_title) < 1 OR char_length(v_title) > 40 THEN
    RAISE EXCEPTION 'A highlight title needs 1 to 40 characters' USING ERRCODE = '22023';
  END IF;

  UPDATE public.story_highlights
  SET title = v_title, updated_at = now()
  WHERE id = p_highlight_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.delete_sparrow_highlight(p_highlight_id uuid)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := public.sparrow_require_caller();
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.story_highlights
    WHERE id = p_highlight_id AND user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'Only the owner can delete a highlight' USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.story_highlights WHERE id = p_highlight_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_require_caller()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.sparrow_clean_story_ids(uuid, uuid[])
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_sparrow_highlight(text, uuid[])
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.add_sparrow_highlight_stories(uuid, uuid[])
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.remove_sparrow_highlight_story(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_sparrow_highlight_cover(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.rename_sparrow_highlight(uuid, text)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.delete_sparrow_highlight(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_sparrow_highlight(text, uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.add_sparrow_highlight_stories(uuid, uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_sparrow_highlight_story(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_sparrow_highlight_cover(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rename_sparrow_highlight(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.delete_sparrow_highlight(uuid) TO authenticated;

COMMIT;