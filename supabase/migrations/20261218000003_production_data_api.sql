-- Production Data API privileges and the missing story-view relation.
--
-- RLS remains the authorization boundary. Table privileges only make the
-- operations allowed by the reviewed policies reachable; they do not bypass
-- RLS. Future public objects are denied by default and need an explicit grant.

BEGIN;

-- ---------------------------------------------------------------------------
-- Story views used by Feed and StoryViewersScreen.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.story_views (
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  story_id uuid NOT NULL REFERENCES public.stories(id) ON DELETE CASCADE,
  viewed_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, story_id)
);

CREATE INDEX IF NOT EXISTS story_views_story_viewed_idx
  ON public.story_views(story_id, viewed_at DESC);

ALTER TABLE public.story_views ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Story owners and viewers can read story views" ON public.story_views;
CREATE POLICY "Story owners and viewers can read story views"
  ON public.story_views FOR SELECT
  USING (
    auth.uid() = user_id
    OR EXISTS (
      SELECT 1 FROM public.stories story
      WHERE story.id = story_id AND story.user_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS "Viewers can record visible story views" ON public.story_views;
CREATE POLICY "Viewers can record visible story views"
  ON public.story_views FOR INSERT
  WITH CHECK (
    auth.uid() = user_id
    AND EXISTS (
      SELECT 1 FROM public.stories story
      WHERE story.id = story_id
        AND story.expires_at > now()
        AND public.can_view_profile_content(story.user_id)
        AND (
          story.audience = 'everyone'
          OR story.user_id = auth.uid()
          OR public.is_close_friend(story.user_id)
        )
    )
  );

-- ---------------------------------------------------------------------------
-- Narrow RLS corrections: ownership and authorship cannot be reassigned.
-- ---------------------------------------------------------------------------
-- The original participant policy queried conversation_participants from a
-- policy on conversation_participants, causing infinite recursion. This
-- security-definer predicate returns only a boolean and has a fixed search path.
CREATE OR REPLACE FUNCTION public.is_conversation_participant(p_conversation_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.conversation_participants participant
    WHERE participant.conversation_id = p_conversation_id
      AND participant.user_id = auth.uid()
  );
$function$;

REVOKE ALL ON FUNCTION public.is_conversation_participant(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_conversation_participant(uuid) TO authenticated, service_role;

ALTER TABLE public.conversations
  ADD COLUMN IF NOT EXISTS created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL;
UPDATE public.conversations
SET created_by = group_owner_id
WHERE created_by IS NULL AND group_owner_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.is_conversation_creator(p_conversation_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.conversations conversation
    WHERE conversation.id = p_conversation_id
      AND conversation.created_by = auth.uid()
  );
$function$;

REVOKE ALL ON FUNCTION public.is_conversation_creator(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_conversation_creator(uuid) TO authenticated, service_role;

ALTER TABLE public.notifications
  ADD COLUMN IF NOT EXISTS actor_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE;

DROP POLICY IF EXISTS "Users can view own conversations" ON public.conversations;
CREATE POLICY "Users can view own conversations" ON public.conversations
  FOR SELECT USING (public.is_conversation_participant(id));

DROP POLICY IF EXISTS "Users can create conversations" ON public.conversations;
CREATE POLICY "Users can create conversations" ON public.conversations
  FOR INSERT WITH CHECK (
    auth.uid() = created_by
    AND (NOT is_group OR group_owner_id = auth.uid())
  );

DROP POLICY IF EXISTS "Group owners can update conversations" ON public.conversations;
CREATE POLICY "Group owners can update conversations" ON public.conversations
  FOR UPDATE
  USING (auth.uid() = group_owner_id AND is_group)
  WITH CHECK (auth.uid() = group_owner_id AND is_group AND auth.uid() = created_by);

DROP POLICY IF EXISTS "Participants viewable in own conversations" ON public.conversation_participants;
CREATE POLICY "Participants viewable in own conversations"
  ON public.conversation_participants FOR SELECT
  USING (public.is_conversation_participant(conversation_id));

DROP POLICY IF EXISTS "Users can add participants" ON public.conversation_participants;
CREATE POLICY "Conversation creators can add participants"
  ON public.conversation_participants FOR INSERT
  WITH CHECK (public.is_conversation_creator(conversation_id));

DROP POLICY IF EXISTS "Group owners can remove participants" ON public.conversation_participants;
CREATE POLICY "Group owners can remove participants"
  ON public.conversation_participants FOR DELETE
  USING (
    EXISTS (
      SELECT 1 FROM public.conversations conversation
      WHERE conversation.id = conversation_id
        AND conversation.is_group
        AND conversation.group_owner_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS "Messages viewable by participants" ON public.messages;
CREATE POLICY "Messages viewable by participants" ON public.messages
  FOR SELECT USING (public.is_conversation_participant(conversation_id));

DROP POLICY IF EXISTS "Users can edit own messages" ON public.messages;
CREATE POLICY "Users can edit own messages" ON public.messages
  FOR UPDATE
  USING (auth.uid() = sender_id AND public.is_conversation_participant(conversation_id))
  WITH CHECK (auth.uid() = sender_id AND public.is_conversation_participant(conversation_id));

DROP POLICY IF EXISTS "Users can delete own messages" ON public.messages;
CREATE POLICY "Users can delete own messages" ON public.messages
  FOR DELETE
  USING (auth.uid() = sender_id AND public.is_conversation_participant(conversation_id));

DROP POLICY IF EXISTS "Actors can create notifications" ON public.notifications;
CREATE POLICY "Actors can create notifications" ON public.notifications
  FOR INSERT WITH CHECK (
    auth.uid() = actor_id
    AND type IN (
      'post_like', 'reel_like', 'profile_review', 'follow_request', 'follow',
      'follow_request_accepted', 'post_comment', 'reel_comment', 'mention',
      'rechirp', 'comment_reaction', 'story_question_response',
      'story_reaction', 'story_reply'
    )
  );

DROP POLICY IF EXISTS "Moderators view content flags" ON public.content_flags;
CREATE POLICY "Moderators view content flags" ON public.content_flags
  FOR SELECT USING (public.is_sparrow_moderator());
DROP POLICY IF EXISTS "Moderators resolve content flags" ON public.content_flags;
CREATE POLICY "Moderators resolve content flags" ON public.content_flags
  FOR UPDATE
  USING (public.is_sparrow_moderator())
  WITH CHECK (public.is_sparrow_moderator());

DROP POLICY IF EXISTS "Users can update own profile" ON public.profiles;
CREATE POLICY "Users can update own profile" ON public.profiles
  FOR UPDATE
  USING (auth.uid() = id)
  WITH CHECK (auth.uid() = id);

DROP POLICY IF EXISTS "Users can update own posts" ON public.posts;
CREATE POLICY "Users can update own posts" ON public.posts
  FOR UPDATE
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can update own reels" ON public.reels;
CREATE POLICY "Users can update own reels" ON public.reels
  FOR UPDATE
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can update own comments" ON public.post_comments;
CREATE POLICY "Users can update own comments" ON public.post_comments
  FOR UPDATE
  USING (auth.uid() = user_id AND public.can_view_post(post_id))
  WITH CHECK (auth.uid() = user_id AND public.can_view_post(post_id));

DROP POLICY IF EXISTS "Users can update own comments" ON public.reel_comments;
CREATE POLICY "Users can update own comments" ON public.reel_comments
  FOR UPDATE
  USING (auth.uid() = user_id AND public.can_view_reel(reel_id))
  WITH CHECK (auth.uid() = user_id AND public.can_view_reel(reel_id));

DROP POLICY IF EXISTS "Participants can send messages" ON public.messages;
CREATE POLICY "Participants can send messages" ON public.messages
  FOR INSERT
  WITH CHECK (
    auth.uid() = sender_id
    AND public.is_conversation_participant(conversation_id)
  );

-- A direct insert must not bypass the private-account follow-request flow.
-- accept_follow_request remains the narrow security-definer path for approval.
DROP POLICY IF EXISTS "Users can follow" ON public.follows;
CREATE POLICY "Users can follow" ON public.follows
  FOR INSERT
  WITH CHECK (
    auth.uid() = follower_id
    AND follower_id <> following_id
    AND EXISTS (
      SELECT 1 FROM public.profiles profile
      WHERE profile.id = following_id AND profile.is_private = false
    )
  );

-- ---------------------------------------------------------------------------
-- Security-definer search paths and explicit RPC execute privileges.
-- Trigger functions are not exposed as RPCs.
-- ---------------------------------------------------------------------------
ALTER FUNCTION public.accept_follow_request(uuid) SET search_path = pg_catalog, public;
ALTER FUNCTION public.enforce_profile_chirp_pin_limit() SET search_path = pg_catalog, public;
ALTER FUNCTION public.set_profile_chirp_pin(uuid, boolean) SET search_path = pg_catalog, public;
ALTER FUNCTION public.is_close_friend(uuid) SET search_path = pg_catalog, public;
ALTER FUNCTION public.validate_story_sticker_response() SET search_path = pg_catalog, public;

REVOKE ALL ON FUNCTION public.accept_follow_request(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.can_view_profile_content(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.can_view_post(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.can_view_reel(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.can_view_post_comment(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.can_view_reel_comment(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.enforce_profile_chirp_pin_limit() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_for_you_posts(integer, integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.is_close_friend(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.is_conversation_participant(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.is_conversation_creator(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.is_sparrow_moderator() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_profile_chirp_pin(uuid, boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.sync_profile_posts_count() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.validate_story_sticker_response() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.can_view_profile_content(uuid) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_view_post(uuid) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_view_reel(uuid) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_view_post_comment(uuid) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_view_reel_comment(uuid) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_close_friend(uuid) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_conversation_participant(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_conversation_creator(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_for_you_posts(integer, integer) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accept_follow_request(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_profile_chirp_pin(uuid, boolean) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_sparrow_moderator() TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Table privileges. First remove legacy/default grants, then grant only the
-- operations represented by the final RLS policies and client/RPC requirements.
-- ---------------------------------------------------------------------------
REVOKE CREATE ON SCHEMA public FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

DO $table_grants$
DECLARE
  v_table text;
  v_privileges text;
BEGIN
  FOR v_table IN
    SELECT c.relname
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
  LOOP
    EXECUTE format(
      'REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated, service_role',
      v_table
    );
    EXECUTE format(
      'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.%I TO service_role',
      v_table
    );
  END LOOP;

  FOR v_table, v_privileges IN
    SELECT * FROM (VALUES
      ('appeals', 'SELECT, INSERT, UPDATE'),
      ('blocked_accounts', 'SELECT, INSERT, DELETE'),
      ('close_friends', 'SELECT, INSERT, DELETE'),
      ('comment_filters', 'SELECT, INSERT, UPDATE'),
      ('comment_typing_indicators', 'SELECT, INSERT, UPDATE, DELETE'),
      ('conversation_participants', 'SELECT, INSERT, DELETE'),
      ('conversations', 'SELECT, INSERT, UPDATE'),
      ('content_flags', 'SELECT, UPDATE'),
      ('favorite_accounts', 'SELECT, INSERT, DELETE'),
      ('follow_requests', 'SELECT, INSERT, DELETE'),
      ('follows', 'SELECT, INSERT, DELETE'),
      ('hidden_words', 'SELECT, INSERT, DELETE'),
      ('message_reactions', 'SELECT, INSERT, DELETE'),
      ('messages', 'SELECT, INSERT, UPDATE, DELETE'),
      ('notifications', 'SELECT, INSERT, UPDATE'),
      ('post_comment_likes', 'SELECT, INSERT, DELETE'),
      ('post_comment_reactions', 'SELECT, INSERT, UPDATE, DELETE'),
      ('post_comments', 'SELECT, INSERT, UPDATE, DELETE'),
      ('post_feedback', 'SELECT, INSERT, DELETE'),
      ('post_likes', 'SELECT, INSERT, DELETE'),
      ('post_reposts', 'SELECT, INSERT, DELETE'),
      ('posts', 'SELECT, INSERT, UPDATE, DELETE'),
      ('profile_private', 'SELECT, INSERT, UPDATE, DELETE'),
      ('profile_review_helpful_votes', 'SELECT, INSERT, DELETE'),
      ('profile_reviews', 'SELECT, INSERT, UPDATE, DELETE'),
      ('profiles', 'SELECT, INSERT, UPDATE'),
      ('reel_comment_likes', 'SELECT, INSERT, DELETE'),
      ('reel_comment_reactions', 'SELECT, INSERT, UPDATE, DELETE'),
      ('reel_comments', 'SELECT, INSERT, UPDATE, DELETE'),
      ('reel_likes', 'SELECT, INSERT, DELETE'),
      ('reel_reposts', 'SELECT, INSERT, DELETE'),
      ('reels', 'SELECT, INSERT, UPDATE, DELETE'),
      ('reports', 'SELECT, INSERT, UPDATE'),
      ('restricted_accounts', 'SELECT, INSERT, DELETE'),
      ('saved_collection_items', 'SELECT, INSERT, UPDATE, DELETE'),
      ('saved_collections', 'SELECT, INSERT, UPDATE, DELETE'),
      ('saved_posts', 'SELECT, INSERT, UPDATE, DELETE'),
      ('search_intent_events', 'SELECT, INSERT, DELETE'),
      ('stories', 'SELECT, INSERT, DELETE'),
      ('story_poll_votes', 'SELECT, INSERT, UPDATE, DELETE'),
      ('story_question_responses', 'SELECT, INSERT'),
      ('story_reactions', 'SELECT, INSERT, UPDATE, DELETE'),
      ('story_views', 'SELECT, INSERT'),
      ('typing_indicators', 'SELECT, INSERT, UPDATE, DELETE')
    ) AS grants(table_name, privileges)
  LOOP
    IF to_regclass('public.' || quote_ident(v_table)) IS NULL THEN
      RAISE EXCEPTION 'Required table public.% is missing', v_table;
    END IF;
    EXECUTE format(
      'GRANT %s ON TABLE public.%I TO authenticated',
      v_privileges,
      v_table
    );
  END LOOP;

  -- Anonymous SELECT is limited to public-audience relations plus three
  -- owner-scoped relations referenced by the security-invoker For You RPC.
  -- Their auth.uid()=user_id policies return no rows to anonymous callers.
  FOR v_table IN
    SELECT * FROM (VALUES
      ('profiles'), ('posts'), ('reels'), ('stories'), ('follows'),
      ('post_likes'), ('reel_likes'), ('post_comments'), ('reel_comments'),
      ('post_comment_likes'), ('reel_comment_likes'),
      ('post_comment_reactions'), ('reel_comment_reactions'),
      ('post_reposts'), ('reel_reposts'), ('profile_reviews'),
      ('profile_review_helpful_votes'), ('story_poll_votes'),
      ('saved_posts'), ('post_feedback'), ('search_intent_events')
    ) AS grants(table_name)
  LOOP
    EXECUTE format('GRANT SELECT ON TABLE public.%I TO anon', v_table);
  END LOOP;
END
$table_grants$;

DO $sequence_grants$
DECLARE
  v_sequence text;
BEGIN
  FOR v_sequence IN
    SELECT c.relname
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind = 'S'
  LOOP
    EXECUTE format(
      'REVOKE ALL ON SEQUENCE public.%I FROM PUBLIC, anon, authenticated, service_role',
      v_sequence
    );
  END LOOP;
END
$sequence_grants$;

GRANT USAGE, SELECT ON SEQUENCE public.search_intent_events_id_seq TO authenticated, service_role;

-- Notification recipients may mark their own rows read, but cannot rewrite the
-- sender, type, title, body, or payload through the Data API.
REVOKE UPDATE ON TABLE public.notifications FROM authenticated;
GRANT UPDATE (is_read) ON TABLE public.notifications TO authenticated;

-- Secure defaults for objects created by the migration role in the future.
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM PUBLIC, anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated, service_role;

-- Fail closed rather than granting access to a table with RLS accidentally off.
DO $rls_guard$
DECLARE
  v_tables text;
BEGIN
  SELECT string_agg(c.relname, ', ' ORDER BY c.relname)
    INTO v_tables
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relkind IN ('r', 'p')
    AND NOT c.relrowsecurity;

  IF v_tables IS NOT NULL THEN
    RAISE EXCEPTION 'RLS must be enabled before Data API grants: %', v_tables;
  END IF;
END
$rls_guard$;

COMMIT;
