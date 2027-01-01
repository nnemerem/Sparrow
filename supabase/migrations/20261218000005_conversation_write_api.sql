-- Atomic, authenticated conversation creation for the Flutter Data API client.
-- Apply after 20261218000004_owner_story_analytics.sql. The functions use a
-- fixed search path and explicit caller checks because they are SECURITY DEFINER.

BEGIN;

CREATE OR REPLACE FUNCTION public.get_or_create_sparrow_direct_conversation(
  p_target_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := auth.uid();
  v_conversation_id uuid;
  v_pair_key text;
BEGIN
  IF v_caller IS NULL
      OR coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true' THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  IF p_target_id IS NULL OR p_target_id = v_caller THEN
    RAISE EXCEPTION 'A different recipient is required'
      USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles profile WHERE profile.id = p_target_id
  ) THEN
    RAISE EXCEPTION 'Recipient profile not found' USING ERRCODE = 'P0002';
  END IF;

  -- Serialize creation for this pair so concurrent taps cannot create duplicates.
  v_pair_key := least(v_caller::text, p_target_id::text) || ':' ||
    greatest(v_caller::text, p_target_id::text);
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_pair_key, 0)
  );

  SELECT conversation.id
    INTO v_conversation_id
  FROM public.conversations conversation
  WHERE conversation.is_group = false
    AND EXISTS (
      SELECT 1 FROM public.conversation_participants participant
      WHERE participant.conversation_id = conversation.id
        AND participant.user_id = v_caller
    )
    AND EXISTS (
      SELECT 1 FROM public.conversation_participants participant
      WHERE participant.conversation_id = conversation.id
        AND participant.user_id = p_target_id
    )
    AND (
      SELECT count(*) FROM public.conversation_participants participant
      WHERE participant.conversation_id = conversation.id
    ) = 2
  ORDER BY conversation.created_at, conversation.id
  LIMIT 1;

  IF FOUND THEN
    RETURN v_conversation_id;
  END IF;

  INSERT INTO public.conversations (
    is_group, created_by, created_at, updated_at
  ) VALUES (
    false, v_caller, now(), now()
  )
  RETURNING id INTO v_conversation_id;

  INSERT INTO public.conversation_participants (
    conversation_id, user_id, created_at
  )
  SELECT v_conversation_id, participant_id, now()
  FROM (VALUES (v_caller), (p_target_id)) AS participants(participant_id);

  RETURN v_conversation_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_sparrow_group_conversation(
  p_name text,
  p_avatar_url text,
  p_participant_ids uuid[]
)
RETURNS uuid
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := auth.uid();
  v_conversation_id uuid;
  v_participants uuid[];
BEGIN
  IF v_caller IS NULL
      OR coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true' THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  IF coalesce(char_length(btrim(p_name)), 0) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'Group names must contain 1-80 characters'
      USING ERRCODE = '22023';
  END IF;

  IF p_avatar_url IS NOT NULL AND char_length(p_avatar_url) > 2048 THEN
    RAISE EXCEPTION 'Group avatar URL is too long' USING ERRCODE = '22023';
  END IF;

  SELECT array_agg(participant_id)
    INTO v_participants
  FROM (
    SELECT unnest(p_participant_ids) AS participant_id
    UNION
    SELECT v_caller
  ) AS all_participants;

  IF cardinality(v_participants) NOT BETWEEN 2 AND 100 THEN
    RAISE EXCEPTION 'Groups require 2-100 distinct participants'
      USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM unnest(v_participants) participant_id
    WHERE participant_id IS NULL
  ) THEN
    RAISE EXCEPTION 'Participant IDs cannot be null' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.conversations (
    is_group,
    created_by,
    group_name,
    group_avatar_url,
    group_owner_id,
    created_at,
    updated_at
  ) VALUES (
    true,
    v_caller,
    btrim(p_name),
    nullif(btrim(p_avatar_url), ''),
    v_caller,
    now(),
    now()
  )
  RETURNING id INTO v_conversation_id;

  -- The foreign keys validate every participant. Any failure rolls back both
  -- this insert and the conversation insert above.
  INSERT INTO public.conversation_participants (
    conversation_id, user_id, created_at
  )
  SELECT v_conversation_id, participant_id, now()
  FROM unnest(v_participants) AS participants(participant_id);

  RETURN v_conversation_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_or_create_sparrow_direct_conversation(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_sparrow_group_conversation(text, text, uuid[])
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.get_or_create_sparrow_direct_conversation(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_sparrow_group_conversation(text, text, uuid[])
  TO authenticated;

COMMIT;
