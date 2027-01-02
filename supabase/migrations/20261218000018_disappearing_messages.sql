-- Disappearing messages: an optional per-conversation timer that expires every
-- message sent afterwards.
-- Apply after 20261218000017_post_audience.sql.
--
-- `conversations.disappear_after_seconds` holds the timer (NULL = off) and is
-- restricted to the four presets the app offers. `messages.expires_at` is
-- stamped by a BEFORE INSERT trigger so a client cannot choose (or clear) its
-- own expiry while the timer is on. The messages SELECT policy hides expired
-- rows, so an expired message stops being readable by every participant —
-- including its sender — without waiting for a delete job.
--
-- `purge_sparrow_expired_messages` removes expired rows for the caller's own
-- conversations; the app calls it when a conversation is opened, so storage
-- shrinks without depending on pg_cron being enabled.

BEGIN;

ALTER TABLE public.conversations
  ADD COLUMN IF NOT EXISTS disappear_after_seconds integer;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.conversations'::regclass
      AND conname = 'conversations_disappear_seconds_check'
  ) THEN
    ALTER TABLE public.conversations
      ADD CONSTRAINT conversations_disappear_seconds_check
      CHECK (
        disappear_after_seconds IS NULL
        OR disappear_after_seconds IN (60, 3600, 86400, 604800)
      );
  END IF;
END
$$;

ALTER TABLE public.conversations
  ADD COLUMN IF NOT EXISTS disappear_set_by uuid
    REFERENCES public.profiles(id) ON DELETE SET NULL;

ALTER TABLE public.messages
  ADD COLUMN IF NOT EXISTS expires_at timestamptz;

CREATE INDEX IF NOT EXISTS idx_messages_expires_at
  ON public.messages (expires_at)
  WHERE expires_at IS NOT NULL;

-- Stamp the expiry from the conversation timer. SECURITY DEFINER so the read of
-- `conversations` is not blocked for a sender whose SELECT policy is narrower
-- than their INSERT policy.
CREATE OR REPLACE FUNCTION public.stamp_sparrow_message_expiry()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_seconds integer;
BEGIN
  SELECT disappear_after_seconds
    INTO v_seconds
    FROM public.conversations
   WHERE id = NEW.conversation_id;

  IF v_seconds IS NOT NULL AND v_seconds > 0 THEN
    NEW.expires_at := now() + make_interval(secs => v_seconds);
  END IF;

  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS stamp_sparrow_message_expiry ON public.messages;
CREATE TRIGGER stamp_sparrow_message_expiry
  BEFORE INSERT ON public.messages
  FOR EACH ROW EXECUTE FUNCTION public.stamp_sparrow_message_expiry();

-- Expired messages stop being readable: the policy replaces the participant
-- check rather than adding to it, so no other policy can leak an expired row.
DROP POLICY IF EXISTS "Messages viewable by participants" ON public.messages;
CREATE POLICY "Messages viewable by participants" ON public.messages
  FOR SELECT USING (
    public.is_conversation_participant(conversation_id)
    AND (expires_at IS NULL OR expires_at > now())
  );

-- Turn the timer on or off for a conversation. Only participants may change it,
-- and turning it off clears existing expiries so nothing is silently lost.
CREATE OR REPLACE FUNCTION public.set_sparrow_disappearing_messages(
  p_conversation_id uuid,
  p_seconds integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_caller uuid := auth.uid();
  v_seconds integer;
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  IF NOT public.is_conversation_participant(p_conversation_id) THEN
    RAISE EXCEPTION 'Not a conversation participant'
      USING ERRCODE = '42501';
  END IF;

  v_seconds := NULLIF(p_seconds, 0);

  IF v_seconds IS NOT NULL AND v_seconds NOT IN (60, 3600, 86400, 604800) THEN
    RAISE EXCEPTION 'Unsupported disappearing message timer'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.conversations
     SET disappear_after_seconds = v_seconds,
         disappear_set_by = v_caller,
         updated_at = now()
   WHERE id = p_conversation_id;

  IF v_seconds IS NULL THEN
    UPDATE public.messages
       SET expires_at = NULL
     WHERE conversation_id = p_conversation_id
       AND expires_at IS NOT NULL;
  ELSE
    -- Enabling the timer starts the clock now for the messages already there.
    UPDATE public.messages
       SET expires_at = now() + make_interval(secs => v_seconds)
     WHERE conversation_id = p_conversation_id;
  END IF;

  RETURN v_seconds;
END
$$;

-- Delete expired rows for conversations the caller is part of. Returns how many
-- rows went away so the app can report or ignore it.
CREATE OR REPLACE FUNCTION public.purge_sparrow_expired_messages()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_deleted integer;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.messages message_row
  USING public.conversation_participants participant
  WHERE participant.conversation_id = message_row.conversation_id
    AND participant.user_id = auth.uid()
    AND message_row.expires_at IS NOT NULL
    AND message_row.expires_at <= now();

  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  RETURN v_deleted;
END
$$;

REVOKE ALL ON FUNCTION public.stamp_sparrow_message_expiry() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_sparrow_disappearing_messages(uuid, integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.purge_sparrow_expired_messages() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.set_sparrow_disappearing_messages(uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.purge_sparrow_expired_messages() TO authenticated;

COMMIT;