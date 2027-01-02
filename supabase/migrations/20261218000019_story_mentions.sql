-- Story mentions: who a story's caption @-mentioned.
-- Apply after 20261218000018_disappearing_messages.sql.
--
-- A mention row exists only while the story is readable: the SELECT policy
-- follows the stories table's own RLS, so an expired story, a private
-- account's story or a close-friends story hides its mentions for exactly the
-- people who cannot see the story.
--
-- Only the story owner may attach mentions, and only to real profiles. The
-- RPC replaces the whole set, matching how the composer edits a caption.

BEGIN;

CREATE TABLE IF NOT EXISTS public.story_mentions (
  story_id uuid NOT NULL REFERENCES public.stories(id) ON DELETE CASCADE,
  mentioned_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (story_id, mentioned_user_id)
);

CREATE INDEX IF NOT EXISTS idx_story_mentions_user
  ON public.story_mentions (mentioned_user_id, created_at DESC);

ALTER TABLE public.story_mentions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.story_mentions FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, DELETE ON public.story_mentions TO authenticated;

-- Readable exactly when the story itself is readable.
DROP POLICY IF EXISTS "Story mentions follow their story" ON public.story_mentions;
CREATE POLICY "Story mentions follow their story" ON public.story_mentions
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.stories story_row
      WHERE story_row.id = story_mentions.story_id
    )
  );

DROP POLICY IF EXISTS "Owners mention people in their story" ON public.story_mentions;
CREATE POLICY "Owners mention people in their story" ON public.story_mentions
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.stories story_row
      WHERE story_row.id = story_mentions.story_id
        AND story_row.user_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS "Owners remove story mentions" ON public.story_mentions;
CREATE POLICY "Owners remove story mentions" ON public.story_mentions
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.stories story_row
      WHERE story_row.id = story_mentions.story_id
        AND story_row.user_id = auth.uid()
    )
  );

-- Self-mentions are meaningless and the ceiling keeps a story readable.
CREATE OR REPLACE FUNCTION public.guard_sparrow_story_mention()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_owner uuid;
  v_count integer;
BEGIN
  SELECT user_id INTO v_owner FROM public.stories WHERE id = NEW.story_id;

  IF NEW.mentioned_user_id = v_owner THEN
    RAISE EXCEPTION 'You cannot mention yourself in a story'
      USING ERRCODE = '22023';
  END IF;

  SELECT count(*) INTO v_count
    FROM public.story_mentions
   WHERE story_id = NEW.story_id;

  IF v_count >= 20 THEN
    RAISE EXCEPTION 'A story can mention at most 20 people'
      USING ERRCODE = '22023';
  END IF;

  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS guard_sparrow_story_mention ON public.story_mentions;
CREATE TRIGGER guard_sparrow_story_mention
  BEFORE INSERT ON public.story_mentions
  FOR EACH ROW EXECUTE FUNCTION public.guard_sparrow_story_mention();

CREATE OR REPLACE FUNCTION public.set_sparrow_story_mentions(
  p_story_id uuid,
  p_user_ids uuid[]
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_caller uuid := auth.uid();
  v_owner uuid;
  v_ids uuid[];
  v_count integer := 0;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  SELECT user_id INTO v_owner FROM public.stories WHERE id = p_story_id;
  IF v_owner IS NULL THEN
    RAISE EXCEPTION 'Story not found' USING ERRCODE = 'P0002';
  END IF;
  IF v_owner <> v_caller THEN
    RAISE EXCEPTION 'Only the owner can mention people in a story'
      USING ERRCODE = '42501';
  END IF;

  SELECT coalesce(array_agg(DISTINCT mentioned), ARRAY[]::uuid[])
    INTO v_ids
    FROM unnest(coalesce(p_user_ids, ARRAY[]::uuid[])) AS t(mentioned)
   WHERE mentioned IS NOT NULL
     AND mentioned <> v_owner;

  IF coalesce(array_length(v_ids, 1), 0) > 20 THEN
    RAISE EXCEPTION 'A story can mention at most 20 people'
      USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM unnest(v_ids) AS t(mentioned)
    WHERE NOT EXISTS (
      SELECT 1 FROM public.profiles profile_row WHERE profile_row.id = t.mentioned
    )
  ) THEN
    RAISE EXCEPTION 'Unknown mentioned user' USING ERRCODE = '22023';
  END IF;

  DELETE FROM public.story_mentions WHERE story_id = p_story_id;

  INSERT INTO public.story_mentions (story_id, mentioned_user_id)
  SELECT p_story_id, t.mentioned
  FROM unnest(v_ids) AS t(mentioned);

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END
$$;

REVOKE ALL ON FUNCTION public.guard_sparrow_story_mention() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_sparrow_story_mentions(uuid, uuid[]) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_sparrow_story_mentions(uuid, uuid[]) TO authenticated;

COMMIT;