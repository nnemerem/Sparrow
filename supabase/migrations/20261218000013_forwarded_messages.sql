-- Forwarding a text message into other conversations.
-- Apply after 20261218000012_pinned_conversations.sql.
--
-- Forwarding copies the text of a message the caller can already read into
-- other conversations they participate in. The copy records who originally
-- wrote it in `forwarded_from_id` so clients can label it "Forwarded from
-- @name". Media is deliberately out of scope: private media objects are
-- scoped to the conversation that uploaded them, so copying a media
-- reference into another thread would produce an unreadable message. The
-- trigger enforces that, and also refuses to label a forward with a sender the
-- caller could not have seen.

BEGIN;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute
    WHERE attrelid = 'public.messages'::regclass
      AND attname = 'forwarded_from_id'
      AND NOT attisdropped
  ) THEN
    ALTER TABLE public.messages
      ADD COLUMN forwarded_from_id uuid
      REFERENCES public.profiles(id) ON DELETE SET NULL;
  END IF;
END
$$;

CREATE INDEX IF NOT EXISTS idx_messages_forwarded_from
  ON public.messages (forwarded_from_id)
  WHERE forwarded_from_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.guard_sparrow_forwarded_message()
RETURNS trigger
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := auth.uid();
BEGIN
  IF NEW.forwarded_from_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.media_url IS NOT NULL
      OR NEW.media_type IS NOT NULL
      OR coalesce(NEW.message_type, 'text') <> 'text' THEN
    RAISE EXCEPTION 'Only text messages can be forwarded' USING ERRCODE = '22023';
  END IF;

  IF v_caller IS NULL
      OR NOT EXISTS (
        SELECT 1
        FROM public.messages AS original
        JOIN public.conversation_participants AS participant
          ON participant.conversation_id = original.conversation_id
         AND participant.user_id = v_caller
        WHERE original.sender_id = NEW.forwarded_from_id
      ) THEN
    RAISE EXCEPTION 'Forward source is not visible to the sender' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS guard_sparrow_forwarded_message ON public.messages;
CREATE TRIGGER guard_sparrow_forwarded_message
  BEFORE INSERT ON public.messages
  FOR EACH ROW EXECUTE FUNCTION public.guard_sparrow_forwarded_message();

CREATE OR REPLACE FUNCTION public.forward_sparrow_message(
  p_message_id uuid,
  p_destination_conversation_ids uuid[]
)
RETURNS integer
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := auth.uid();
  v_source public.messages%ROWTYPE;
  v_destination uuid;
  v_destinations uuid[] := ARRAY[]::uuid[];
  v_forwarded integer := 0;
BEGIN
  IF v_caller IS NULL
      OR coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true' THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_source FROM public.messages WHERE id = p_message_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Message not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.conversation_participants AS participant
    WHERE participant.conversation_id = v_source.conversation_id
      AND participant.user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'Not a conversation participant' USING ERRCODE = '42501';
  END IF;

  IF v_source.media_url IS NOT NULL
      OR v_source.media_type IS NOT NULL
      OR coalesce(v_source.message_type, 'text') <> 'text' THEN
    RAISE EXCEPTION 'Only text messages can be forwarded' USING ERRCODE = '22023';
  END IF;

  IF coalesce(btrim(v_source.content), '') = '' THEN
    RAISE EXCEPTION 'Nothing to forward' USING ERRCODE = '22023';
  END IF;

  IF p_destination_conversation_ids IS NULL OR cardinality(p_destination_conversation_ids) = 0 THEN
    RAISE EXCEPTION 'Choose at least one conversation' USING ERRCODE = '22023';
  END IF;

  -- Deduplicate, drop the source thread itself, and cap the fan-out.
  SELECT coalesce(array_agg(DISTINCT destination), ARRAY[]::uuid[])
  INTO v_destinations
  FROM unnest(p_destination_conversation_ids) AS destination
  WHERE destination IS NOT NULL AND destination <> v_source.conversation_id;

  IF cardinality(v_destinations) = 0 THEN
    RAISE EXCEPTION 'Choose at least one conversation' USING ERRCODE = '22023';
  END IF;

  IF cardinality(v_destinations) > 20 THEN
    RAISE EXCEPTION 'Forward to at most 20 conversations at once' USING ERRCODE = '22023';
  END IF;

  FOREACH v_destination IN ARRAY v_destinations LOOP
    IF NOT EXISTS (
      SELECT 1 FROM public.conversations WHERE id = v_destination
    ) THEN
      RAISE EXCEPTION 'Conversation not found' USING ERRCODE = 'P0002';
    END IF;

    IF NOT EXISTS (
      SELECT 1
      FROM public.conversation_participants AS participant
      WHERE participant.conversation_id = v_destination
        AND participant.user_id = v_caller
    ) THEN
      RAISE EXCEPTION 'Not a conversation participant' USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.messages (
      conversation_id, sender_id, content, message_type, forwarded_from_id
    ) VALUES (
      v_destination, v_caller, v_source.content, 'text', v_source.sender_id
    );

    UPDATE public.conversations
    SET updated_at = now()
    WHERE id = v_destination;

    v_forwarded := v_forwarded + 1;
  END LOOP;

  RETURN v_forwarded;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_sparrow_forwarded_message()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.forward_sparrow_message(uuid, uuid[])
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.forward_sparrow_message(uuid, uuid[])
  TO authenticated;

COMMIT;