-- Message requests for direct conversations.
-- Apply after 20261218000010_group_conversation_roles.sql.
--
-- A direct conversation becomes a request for a recipient when its first
-- message arrives from someone the recipient does not follow. The state lives on the
-- recipient's conversation_participants row (request_status); the sender's row
-- stays 'none'. Accepting moves the conversation into the recipient's inbox.
-- Deleting removes the recipient's participant row (and the conversation when
-- nobody is left), so the sender keeps their copy and any later message starts
-- a fresh request. Existing rows default to 'none' and stay in the inbox.
--
-- Clients never hold UPDATE on conversation_participants, so the trigger and
-- the SECURITY DEFINER RPCs below are the only writers of request_status.

BEGIN;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute
    WHERE attrelid = 'public.conversation_participants'::regclass
      AND attname = 'request_status'
      AND NOT attisdropped
  ) THEN
    ALTER TABLE public.conversation_participants
      ADD COLUMN request_status text NOT NULL DEFAULT 'none';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.conversation_participants'::regclass
      AND conname = 'conversation_participants_request_status_check'
  ) THEN
    ALTER TABLE public.conversation_participants
      ADD CONSTRAINT conversation_participants_request_status_check
      CHECK (request_status IN ('none', 'pending', 'accepted'));
  END IF;
END
$$;

CREATE INDEX IF NOT EXISTS idx_conversation_participants_request_status
  ON public.conversation_participants (user_id, request_status);

-- ---------------------------------------------------------------------------
-- Flag the first message in a direct conversation as a request when the
-- recipient does not follow the sender. Runs for every insert path (text,
-- image, story replies), and never downgrades an accepted request.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.flag_sparrow_message_request()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_is_group boolean;
  v_recipient uuid;
  v_status text;
BEGIN
  SELECT conversation.is_group
    INTO v_is_group
  FROM public.conversations AS conversation
  WHERE conversation.id = NEW.conversation_id;

  IF NOT FOUND OR coalesce(v_is_group, false) THEN
    RETURN NEW;
  END IF;

  SELECT participant.user_id
    INTO v_recipient
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = NEW.conversation_id
    AND participant.user_id <> NEW.sender_id
  ORDER BY participant.user_id
  LIMIT 1;

  IF v_recipient IS NULL THEN
    RETURN NEW;
  END IF;

  -- Only the first message can open a request; replies in an existing thread
  -- never turn the other side into a requester.
  IF (
    SELECT count(*)
    FROM public.messages AS message
    WHERE message.conversation_id = NEW.conversation_id
  ) > 1 THEN
    RETURN NEW;
  END IF;

  SELECT participant.request_status
    INTO v_status
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = NEW.conversation_id
    AND participant.user_id = v_recipient;

  IF v_status IS DISTINCT FROM 'none' THEN
    RETURN NEW;
  END IF;

  -- Someone the recipient already follows reaches the inbox directly.
  IF EXISTS (
    SELECT 1
    FROM public.follows AS follow
    WHERE follow.follower_id = v_recipient
      AND follow.following_id = NEW.sender_id
  ) THEN
    RETURN NEW;
  END IF;

  UPDATE public.conversation_participants AS participant
  SET request_status = 'pending'
  WHERE participant.conversation_id = NEW.conversation_id
    AND participant.user_id = v_recipient;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.flag_sparrow_message_request() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.flag_sparrow_message_request()
  TO authenticated, service_role;

DROP TRIGGER IF EXISTS flag_sparrow_message_request ON public.messages;
CREATE TRIGGER flag_sparrow_message_request
  AFTER INSERT ON public.messages
  FOR EACH ROW EXECUTE FUNCTION public.flag_sparrow_message_request();

-- ---------------------------------------------------------------------------
-- RPC: accept a pending request so the conversation moves to the inbox.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.accept_sparrow_message_request(
  p_conversation_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := auth.uid();
  v_is_group boolean;
  v_status text;
BEGIN
  IF v_caller IS NULL
      OR coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true' THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  SELECT conversation.is_group
    INTO v_is_group
  FROM public.conversations AS conversation
  WHERE conversation.id = p_conversation_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Conversation not found' USING ERRCODE = 'P0002';
  END IF;

  IF coalesce(v_is_group, false) THEN
    RAISE EXCEPTION 'Not a direct conversation' USING ERRCODE = '22023';
  END IF;

  SELECT participant.request_status
    INTO v_status
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = v_caller;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not a conversation participant' USING ERRCODE = '42501';
  END IF;

  IF v_status <> 'pending' THEN
    RAISE EXCEPTION 'No pending message request' USING ERRCODE = '22023';
  END IF;

  UPDATE public.conversation_participants AS participant
  SET request_status = 'accepted'
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = v_caller;
END;
$function$;

-- ---------------------------------------------------------------------------
-- RPC: delete a pending request. The recipient leaves the conversation; the
-- sender keeps their history, and a later message from them starts a new
-- request because the recipient is no longer a participant.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.delete_sparrow_message_request(
  p_conversation_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := auth.uid();
  v_is_group boolean;
  v_status text;
BEGIN
  IF v_caller IS NULL
      OR coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true' THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  SELECT conversation.is_group
    INTO v_is_group
  FROM public.conversations AS conversation
  WHERE conversation.id = p_conversation_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Conversation not found' USING ERRCODE = 'P0002';
  END IF;

  IF coalesce(v_is_group, false) THEN
    RAISE EXCEPTION 'Not a direct conversation' USING ERRCODE = '22023';
  END IF;

  SELECT participant.request_status
    INTO v_status
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = v_caller;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not a conversation participant' USING ERRCODE = '42501';
  END IF;

  IF v_status <> 'pending' THEN
    RAISE EXCEPTION 'No pending message request' USING ERRCODE = '22023';
  END IF;

  DELETE FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = v_caller;

  IF NOT EXISTS (
    SELECT 1
    FROM public.conversation_participants AS participant
    WHERE participant.conversation_id = p_conversation_id
  ) THEN
    DELETE FROM public.conversations AS conversation
    WHERE conversation.id = p_conversation_id;
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.accept_sparrow_message_request(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.delete_sparrow_message_request(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.accept_sparrow_message_request(uuid)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.delete_sparrow_message_request(uuid)
  TO authenticated;

COMMIT;