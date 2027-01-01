-- Allow creators to read their own expired stories and associated analytics.
-- Other users retain the existing expiry, account-audience, and close-friends
-- restrictions. Apply only after 20261218000003_production_data_api.sql.

BEGIN;

DROP POLICY IF EXISTS "Stories are viewable by everyone" ON public.stories;
DROP POLICY IF EXISTS "Stories are viewable by audience" ON public.stories;
DROP POLICY IF EXISTS "Stories visible to account audience" ON public.stories;

CREATE POLICY "Stories visible to account audience"
  ON public.stories FOR SELECT
  USING (
    auth.uid() = user_id
    OR (
      expires_at > now()
      AND public.can_view_profile_content(user_id)
      AND (
        audience = 'everyone'
        OR public.is_close_friend(user_id)
      )
    )
  );

-- The existing story_views and story_reactions owner policies use EXISTS
-- subqueries against public.stories. This owner branch lets those subqueries
-- see expired owned stories too, without exposing them to other viewers.
-- No table grant is broadened and RLS remains enabled.

COMMIT;
