-- Group conversation roles and member management for the Flutter Data API
-- client. Apply after 20261218000009_audio_catalog_keyset_pagination.sql.
--
-- Clients hold SELECT/INSERT/DELETE on conversation_participants but never
-- UPDATE, so the member_role column can only change through the
-- SECURITY DEFINER functions below. Every function uses a fixed search path,
-- checks auth.uid() explicitly, and is revoked from PUBLIC/anon before being
-- granted to authenticated callers.

BEGIN;

-- ---------------------------------------------------------------------------
-- Schema: per-participant role for group conversations.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute
    WHERE attrelid = 'public.conversation_participants'::regclass
      AND attname = 'member_role'
      AND NOT attisdropped
  ) THEN
    ALTER TABLE public.conversation_participants
      ADD COLUMN member_role text NOT NULL DEFAULT 'member';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.conversation_participants'::regclass
      AND conname = 'conversation_participants_member_role_check'
  ) THEN
    ALTER TABLE public.conversation_participants
      ADD CONSTRAINT conversation_participants_member_role_check
      CHECK (member_role IN ('owner', 'admin', 'member'));
  END IF;
END
$$;

-- Existing groups keep their recorded owner as the owner participant.
UPDATE public.conversation_participants AS participant
SET member_role = 'owner'
FROM public.conversations AS conversation
WHERE conversation.id = participant.conversation_id
  AND conversation.is_group
  AND participant.user_id = coalesce(
    conversation.group_owner_id,
    conversation.created_by
  )
  AND participant.member_role <> 'owner';

CREATE INDEX IF NOT EXISTS idx_conversation_participants_member_role
  ON public.conversation_participants (conversation_id, member_role);

-- ---------------------------------------------------------------------------
-- Helpers and invariant triggers.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_sparrow_group_admin(p_conversation_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.conversations AS conversation
    JOIN public.conversation_participants AS participant
      ON participant.conversation_id = conversation.id
    WHERE conversation.id = p_conversation_id
      AND conversation.is_group
      AND participant.user_id = auth.uid()
      AND participant.member_role IN ('owner', 'admin')
  );
$function$;

REVOKE ALL ON FUNCTION public.is_sparrow_group_admin(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_sparrow_group_admin(uuid)
  TO authenticated, service_role;

-- Whoever inserts the recorded group owner becomes the owner participant, no
-- matter which insert path (RPC or direct table write) created the row.
CREATE OR REPLACE FUNCTION public.assign_sparrow_group_owner_role()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_is_group boolean;
  v_owner uuid;
BEGIN
  SELECT conversation.is_group,
         coalesce(conversation.group_owner_id, conversation.created_by)
    INTO v_is_group, v_owner
  FROM public.conversations AS conversation
  WHERE conversation.id = NEW.conversation_id;

  IF coalesce(v_is_group, false)
      AND v_owner IS NOT NULL
      AND NEW.user_id = v_owner THEN
    NEW.member_role := 'owner';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.assign_sparrow_group_owner_role() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.assign_sparrow_group_owner_role()
  TO authenticated, service_role;

DROP TRIGGER IF EXISTS assign_sparrow_group_owner_role
  ON public.conversation_participants;
CREATE TRIGGER assign_sparrow_group_owner_role
  BEFORE INSERT ON public.conversation_participants
  FOR EACH ROW EXECUTE FUNCTION public.assign_sparrow_group_owner_role();

-- The owner participant may not be demoted or deleted while other members
-- remain. Ownership moves through remove_sparrow_group_participant, which
-- transfers group_owner_id/created_by before deleting the previous owner.
CREATE OR REPLACE FUNCTION public.guard_sparrow_group_owner_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_is_group boolean;
  v_owner uuid;
BEGIN
  SELECT conversation.is_group,
         coalesce(conversation.group_owner_id, conversation.created_by)
    INTO v_is_group, v_owner
  FROM public.conversations AS conversation
  WHERE conversation.id = OLD.conversation_id;

  IF coalesce(v_is_group, false)
      AND OLD.user_id = v_owner
      AND OLD.member_role = 'owner' THEN
    IF TG_OP = 'DELETE' THEN
      IF EXISTS (
        SELECT 1
        FROM public.conversation_participants AS participant
        WHERE participant.conversation_id = OLD.conversation_id
          AND participant.user_id <> OLD.user_id
      ) THEN
        RAISE EXCEPTION 'Transfer group ownership before removing the owner'
          USING ERRCODE = '23514';
      END IF;
    ELSIF TG_OP = 'UPDATE' THEN
      IF NEW.member_role IS DISTINCT FROM 'owner' THEN
        RAISE EXCEPTION 'The group owner role cannot be changed directly'
          USING ERRCODE = '23514';
      END IF;
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_sparrow_group_owner_change() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.guard_sparrow_group_owner_change()
  TO authenticated, service_role;

DROP TRIGGER IF EXISTS guard_sparrow_group_owner_removal
  ON public.conversation_participants;
CREATE TRIGGER guard_sparrow_group_owner_removal
  BEFORE DELETE ON public.conversation_participants
  FOR EACH ROW EXECUTE FUNCTION public.guard_sparrow_group_owner_change();

DROP TRIGGER IF EXISTS guard_sparrow_group_owner_role
  ON public.conversation_participants;
CREATE TRIGGER guard_sparrow_group_owner_role
  BEFORE UPDATE OF member_role ON public.conversation_participants
  FOR EACH ROW EXECUTE FUNCTION public.guard_sparrow_group_owner_change();

-- A group whose last participant leaves disappears instead of lingering as an
-- unreachable row.
CREATE OR REPLACE FUNCTION public.cleanup_empty_sparrow_conversations()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.conversation_participants AS participant
    WHERE participant.conversation_id = OLD.conversation_id
  ) THEN
    DELETE FROM public.conversations AS conversation
    WHERE conversation.id = OLD.conversation_id
      AND conversation.is_group;
  END IF;

  RETURN OLD;
END;
$function$;

REVOKE ALL ON FUNCTION public.cleanup_empty_sparrow_conversations() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cleanup_empty_sparrow_conversations()
  TO authenticated, service_role;

DROP TRIGGER IF EXISTS cleanup_empty_sparrow_conversations
  ON public.conversation_participants;
CREATE TRIGGER cleanup_empty_sparrow_conversations
  AFTER DELETE ON public.conversation_participants
  FOR EACH ROW EXECUTE FUNCTION public.cleanup_empty_sparrow_conversations();

-- ---------------------------------------------------------------------------
-- RPC: update group name and avatar (owner or admin).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.update_sparrow_group_details(
  p_conversation_id uuid,
  p_name text,
  p_avatar_url text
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
  v_caller_role text;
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
    RAISE EXCEPTION 'Group conversation not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT coalesce(v_is_group, false) THEN
    RAISE EXCEPTION 'Not a group conversation' USING ERRCODE = '22023';
  END IF;

  SELECT participant.member_role
    INTO v_caller_role
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = v_caller;

  IF v_caller_role IS NULL THEN
    RAISE EXCEPTION 'Not a group participant' USING ERRCODE = '42501';
  END IF;

  IF v_caller_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only group admins can edit group details'
      USING ERRCODE = '42501';
  END IF;

  IF coalesce(char_length(btrim(p_name)), 0) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'Group names must contain 1-80 characters'
      USING ERRCODE = '22023';
  END IF;

  IF p_avatar_url IS NOT NULL AND char_length(p_avatar_url) > 2048 THEN
    RAISE EXCEPTION 'Group avatar URL is too long' USING ERRCODE = '22023';
  END IF;

  UPDATE public.conversations AS conversation
  SET group_name = btrim(p_name),
      group_avatar_url = nullif(btrim(p_avatar_url), ''),
      updated_at = now()
  WHERE conversation.id = p_conversation_id;
END;
$function$;

-- ---------------------------------------------------------------------------
-- RPC: add participants (owner or admin). Returns the number of new rows.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.add_sparrow_group_participants(
  p_conversation_id uuid,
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
  v_is_group boolean;
  v_caller_role text;
  v_ids uuid[];
  v_new_count integer;
  v_existing_count integer;
  v_inserted integer;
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
    RAISE EXCEPTION 'Group conversation not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT coalesce(v_is_group, false) THEN
    RAISE EXCEPTION 'Not a group conversation' USING ERRCODE = '22023';
  END IF;

  SELECT participant.member_role
    INTO v_caller_role
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = v_caller;

  IF v_caller_role IS NULL THEN
    RAISE EXCEPTION 'Not a group participant' USING ERRCODE = '42501';
  END IF;

  IF v_caller_role NOT IN ('owner', 'admin') THEN
    RAISE EXCEPTION 'Only group admins can add participants'
      USING ERRCODE = '42501';
  END IF;

  IF p_user_ids IS NULL THEN
    RAISE EXCEPTION 'Participant IDs are required' USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM unnest(p_user_ids) AS candidate(candidate_id)
    WHERE candidate.candidate_id IS NULL
  ) THEN
    RAISE EXCEPTION 'Participant IDs cannot be null' USING ERRCODE = '22023';
  END IF;

  SELECT array_agg(DISTINCT candidate.candidate_id)
    INTO v_ids
  FROM unnest(p_user_ids) AS candidate(candidate_id);

  IF coalesce(cardinality(v_ids), 0) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Provide between 1 and 100 distinct participant IDs'
      USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM unnest(v_ids) AS candidate(candidate_id)
    WHERE NOT EXISTS (
      SELECT 1 FROM public.profiles AS profile
      WHERE profile.id = candidate.candidate_id
    )
  ) THEN
    RAISE EXCEPTION 'Unknown participant profile' USING ERRCODE = '22023';
  END IF;

  SELECT count(*)::integer
    INTO v_existing_count
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id;

  SELECT count(*)::integer
    INTO v_new_count
  FROM unnest(v_ids) AS candidate(candidate_id)
  WHERE NOT EXISTS (
    SELECT 1 FROM public.conversation_participants AS participant
    WHERE participant.conversation_id = p_conversation_id
      AND participant.user_id = candidate.candidate_id
  );

  IF v_existing_count + v_new_count > 100 THEN
    RAISE EXCEPTION 'Groups are limited to 100 participants'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.conversation_participants AS participant (
    conversation_id, user_id, member_role, created_at
  )
  SELECT p_conversation_id, candidate.candidate_id, 'member', now()
  FROM unnest(v_ids) AS candidate(candidate_id)
  ON CONFLICT (conversation_id, user_id) DO NOTHING;

  GET DIAGNOSTICS v_inserted = ROW_COUNT;

  IF v_inserted > 0 THEN
    UPDATE public.conversations AS conversation
    SET updated_at = now()
    WHERE conversation.id = p_conversation_id;
  END IF;

  RETURN v_inserted;
END;
$function$;

-- ---------------------------------------------------------------------------
-- RPC: promote or demote a member (owner only).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_sparrow_group_role(
  p_conversation_id uuid,
  p_user_id uuid,
  p_role text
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
  v_caller_role text;
  v_target_role text;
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
    RAISE EXCEPTION 'Group conversation not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT coalesce(v_is_group, false) THEN
    RAISE EXCEPTION 'Not a group conversation' USING ERRCODE = '22023';
  END IF;

  SELECT participant.member_role
    INTO v_caller_role
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = v_caller;

  IF v_caller_role IS NULL THEN
    RAISE EXCEPTION 'Not a group participant' USING ERRCODE = '42501';
  END IF;

  IF v_caller_role <> 'owner' THEN
    RAISE EXCEPTION 'Only the group owner can change roles'
      USING ERRCODE = '42501';
  END IF;

  IF p_role IS NULL OR p_role NOT IN ('admin', 'member') THEN
    RAISE EXCEPTION 'Roles must be admin or member' USING ERRCODE = '22023';
  END IF;

  SELECT participant.member_role
    INTO v_target_role
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = p_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Participant not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_target_role = 'owner' THEN
    RAISE EXCEPTION 'The group owner role cannot be changed'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.conversation_participants AS participant
  SET member_role = p_role
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = p_user_id;
END;
$function$;

-- ---------------------------------------------------------------------------
-- RPC: remove a participant, or leave the group yourself. Owners may remove
-- admins and members; admins may remove members; members may only remove
-- themselves. When the owner leaves, ownership passes to the earliest admin
-- (or earliest member when there is no admin) before the owner row is
-- deleted. Removing the final participant deletes the group.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.remove_sparrow_group_participant(
  p_conversation_id uuid,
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
  v_is_group boolean;
  v_caller_role text;
  v_target_role text;
  v_successor uuid;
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
    RAISE EXCEPTION 'Group conversation not found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT coalesce(v_is_group, false) THEN
    RAISE EXCEPTION 'Not a group conversation' USING ERRCODE = '22023';
  END IF;

  SELECT participant.member_role
    INTO v_caller_role
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = v_caller;

  IF v_caller_role IS NULL THEN
    RAISE EXCEPTION 'Not a group participant' USING ERRCODE = '42501';
  END IF;

  SELECT participant.member_role
    INTO v_target_role
  FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = p_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Participant not found' USING ERRCODE = 'P0002';
  END IF;

  IF p_user_id <> v_caller THEN
    IF v_caller_role = 'owner' THEN
      IF v_target_role = 'owner' THEN
        RAISE EXCEPTION 'The group owner cannot be removed'
          USING ERRCODE = '42501';
      END IF;
    ELSIF v_caller_role = 'admin' THEN
      IF v_target_role <> 'member' THEN
        RAISE EXCEPTION 'Group admins can only remove members'
          USING ERRCODE = '42501';
      END IF;
    ELSE
      RAISE EXCEPTION 'Only group admins can remove members'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Transfer ownership before deleting the owner row so the guard trigger
  -- and every authorization check keep a valid owner at all times.
  IF v_target_role = 'owner' THEN
    SELECT participant.user_id
      INTO v_successor
    FROM public.conversation_participants AS participant
    WHERE participant.conversation_id = p_conversation_id
      AND participant.user_id <> p_user_id
    ORDER BY (participant.member_role = 'admin') DESC,
             participant.created_at,
             participant.user_id
    LIMIT 1;

    IF v_successor IS NOT NULL THEN
      UPDATE public.conversations AS conversation
      SET group_owner_id = v_successor,
          created_by = v_successor,
          updated_at = now()
      WHERE conversation.id = p_conversation_id;

      UPDATE public.conversation_participants AS participant
      SET member_role = 'owner'
      WHERE participant.conversation_id = p_conversation_id
        AND participant.user_id = v_successor;
    END IF;
  END IF;

  DELETE FROM public.conversation_participants AS participant
  WHERE participant.conversation_id = p_conversation_id
    AND participant.user_id = p_user_id;

  UPDATE public.conversations AS conversation
  SET updated_at = now()
  WHERE conversation.id = p_conversation_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.update_sparrow_group_details(uuid, text, text)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.add_sparrow_group_participants(uuid, uuid[])
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_sparrow_group_role(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.remove_sparrow_group_participant(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.update_sparrow_group_details(uuid, text, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.add_sparrow_group_participants(uuid, uuid[])
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_sparrow_group_role(uuid, uuid, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_sparrow_group_participant(uuid, uuid)
  TO authenticated;

COMMIT;