-- Activity status: "Active now" / "Active 5m ago" with an opt-out.
-- Apply after 20261218000013_forwarded_messages.sql.
--
-- `activity_status` is a private table: no role has direct privileges on it.
-- Everything goes through three SECURITY DEFINER RPCs so the visibility rule
-- lives in one place — a user's last-seen time is only readable by people who
-- are allowed to see it (they opted in), and always by the user themselves so
-- the settings screen can show the current choice.

BEGIN;

CREATE TABLE IF NOT EXISTS public.activity_status (
  user_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  show_activity boolean NOT NULL DEFAULT true,
  last_seen timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.activity_status ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.activity_status FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.set_sparrow_activity_visibility(p_visible boolean)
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

  INSERT INTO public.activity_status (user_id, show_activity, last_seen, updated_at)
  VALUES (v_caller, coalesce(p_visible, true), now(), now())
  ON CONFLICT (user_id) DO UPDATE
  SET show_activity = EXCLUDED.show_activity,
      updated_at = now();
END;
$function$;

CREATE OR REPLACE FUNCTION public.touch_sparrow_activity()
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

  INSERT INTO public.activity_status (user_id, show_activity, last_seen, updated_at)
  VALUES (v_caller, true, now(), now())
  ON CONFLICT (user_id) DO UPDATE
  SET last_seen = now(),
      updated_at = now();
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_sparrow_activity(p_user_ids uuid[])
RETURNS TABLE (user_id uuid, last_seen timestamptz, show_activity boolean)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_caller uuid := auth.uid();
  v_ids uuid[];
BEGIN
  IF v_caller IS NULL
      OR coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true' THEN
    RAISE EXCEPTION 'A non-anonymous authenticated user is required'
      USING ERRCODE = '42501';
  END IF;

  IF p_user_ids IS NULL THEN
    RETURN;
  END IF;

  SELECT coalesce(array_agg(DISTINCT requested), ARRAY[]::uuid[])
  INTO v_ids
  FROM unnest(p_user_ids) AS requested
  WHERE requested IS NOT NULL;

  IF cardinality(v_ids) > 50 THEN
    RAISE EXCEPTION 'Request activity for at most 50 users at once' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  SELECT activity.user_id, activity.last_seen, activity.show_activity
  FROM public.activity_status AS activity
  WHERE activity.user_id = ANY (v_ids)
    -- Your own row is always visible to you so the setting can be read back;
    -- everyone else only sees users who opted in.
    AND (activity.show_activity OR activity.user_id = v_caller);
END;
$function$;

REVOKE ALL ON FUNCTION public.set_sparrow_activity_visibility(boolean)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.touch_sparrow_activity()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_sparrow_activity(uuid[])
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_sparrow_activity_visibility(boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.touch_sparrow_activity() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_sparrow_activity(uuid[]) TO authenticated;

COMMIT;