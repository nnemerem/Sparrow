-- Pinned conversations for the Flutter Data API client.
-- Apply after 20261218000011_message_requests.sql.
--
-- Pinning is per viewer: conversation_participants.pinned_at records when the
-- signed-in user pinned that conversation, so two participants can pin
-- different sides of the same thread. Clients never hold UPDATE on
-- conversation_participants, so the SECURITY DEFINER RPC below is the only
-- writer.

BEGIN;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute
    WHERE attrelid = 'public.conversation_participants'::regclass
      AND attname = 'pinned_at'
      AND NOT attisdropped
  ) THEN
    ALTER TABLE public.conversation_participants
      ADD COLUMN pinned_at timestamptz;
  END IF;
END
$$;

CREATE INDEX IF NOT EXISTS idx_conversation_participants_pinned
  ON public.conversation_participants (user_id, pinned_at)
  WHERE pinned_at IS NOT NULL;

CREATE OR REPLACE FUNCTION public.set_sparrow_conversation_pin(
  p_conversation_id uuid,
  p_pinned boolean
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

  IF NOT EXISTS (
    SELECT 1
    FROM public.conversations AS conversation
    WHERE conversation.id = p_conversation_id
  ) THEN
    RAISE EXCEPTION 'Conversation not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.conversation_participants AS participant
    WHERE participant.conversation_id = p_conversation_id
      AND participant.user_id = v_caller
  ) THEN
    RAISE EXCEPTION 'Not a conversation participant' USING ERRCODE = '42501';
  END IF;

  UPDATE public.conversation_participants AS participant
  SET pinned_at = CASE WHEN p_pinned THEN now() ELSE NULL END
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = v_caller;
END;
$function$;

REVOKE ALL ON FUNCTION public.set_sparrow_conversation_pin(uuid, boolean)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_sparrow_conversation_pin(uuid, boolean)
  TO authenticated;

COMMIT;