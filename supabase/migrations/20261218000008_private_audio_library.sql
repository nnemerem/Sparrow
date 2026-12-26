-- Private Cloudflare R2 audio metadata, reusable uploads, and parent access.
-- Object bytes are never public. The audio service verifies the caller's JWT
-- and authorization before issuing a short-lived S3 presigned URL. Clients
-- store opaque asset IDs, never R2 credentials, storage keys, or signed URLs.
--
-- Uploads are private by default. The owner can explicitly mark a ready upload
-- as reusable; it then appears in the community catalog immediately. There is
-- no approval queue. Attaching audio to a reel/post/story/message is a separate
-- intentional sharing path and does not require catalog visibility.

BEGIN;

CREATE TABLE public.audio_assets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  source_asset_id uuid REFERENCES public.audio_assets(id) ON DELETE SET NULL,
  kind text NOT NULL CHECK (kind IN ('original', 'extracted', 'render')),
  storage_key text NOT NULL UNIQUE,
  original_name text NOT NULL CHECK (char_length(original_name) BETWEEN 1 AND 255),
  title text NOT NULL DEFAULT 'Untitled audio' CHECK (char_length(title) BETWEEN 1 AND 255),
  mime_type text NOT NULL CHECK (char_length(mime_type) BETWEEN 3 AND 127),
  byte_size bigint NOT NULL DEFAULT 0 CHECK (byte_size >= 0),
  sha256 text CHECK (sha256 IS NULL OR sha256 ~ '^[0-9a-f]{64}$'),
  duration_ms integer CHECK (duration_ms IS NULL OR duration_ms > 0),
  sample_rate integer CHECK (sample_rate IS NULL OR sample_rate BETWEEN 8000 AND 192000),
  channels integer CHECK (channels IS NULL OR channels BETWEEN 1 AND 8),
  waveform jsonb CHECK (waveform IS NULL OR jsonb_typeof(waveform) = 'object'),
  edit_settings jsonb NOT NULL DEFAULT '{}'::jsonb
    CHECK (jsonb_typeof(edit_settings) = 'object'),
  status text NOT NULL DEFAULT 'uploading'
    CHECK (status IN ('uploading', 'processing', 'ready', 'failed', 'deleted')),
  visibility text NOT NULL DEFAULT 'private' CHECK (visibility IN ('private', 'everyone')),
  -- Written only by the checked sharing RPC/trusted service. Clients cannot
  -- forge this attestation or use a direct visibility update to publish audio.
  rights_confirmed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (visibility = 'everyone' AND rights_confirmed_at IS NOT NULL)
    OR visibility = 'private'
  )
);

CREATE INDEX audio_assets_owner_created_idx
  ON public.audio_assets(owner_id, created_at DESC);
CREATE INDEX audio_assets_source_idx
  ON public.audio_assets(source_asset_id) WHERE source_asset_id IS NOT NULL;
CREATE INDEX audio_assets_community_catalog_idx
  ON public.audio_assets(created_at DESC)
  WHERE status = 'ready' AND visibility = 'everyone'
    AND rights_confirmed_at IS NOT NULL;

-- The current primary audio for each parent is explicit for client rendering.
-- It is not an authorization grant by itself: exact link, creator, current
-- pointer, and parent audience checks are all required for playback.
ALTER TABLE public.posts
  ADD COLUMN audio_asset_id uuid REFERENCES public.audio_assets(id) ON DELETE RESTRICT;
ALTER TABLE public.reels
  ADD COLUMN audio_asset_id uuid REFERENCES public.audio_assets(id) ON DELETE RESTRICT;
ALTER TABLE public.stories
  ADD COLUMN audio_asset_id uuid REFERENCES public.audio_assets(id) ON DELETE RESTRICT;
ALTER TABLE public.messages
  ADD COLUMN audio_asset_id uuid REFERENCES public.audio_assets(id) ON DELETE RESTRICT;

CREATE INDEX posts_audio_asset_idx ON public.posts(audio_asset_id) WHERE audio_asset_id IS NOT NULL;
CREATE INDEX reels_audio_asset_idx ON public.reels(audio_asset_id) WHERE audio_asset_id IS NOT NULL;
CREATE INDEX stories_audio_asset_idx ON public.stories(audio_asset_id) WHERE audio_asset_id IS NOT NULL;
CREATE INDEX messages_audio_asset_idx ON public.messages(audio_asset_id) WHERE audio_asset_id IS NOT NULL;

-- Broad pre-existing Data API grants otherwise include new columns. Keep the
-- pointer writable only through checked RPCs or the trusted service role.
CREATE OR REPLACE FUNCTION public.sparrow_guard_audio_parent_pointer()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $function$
BEGIN
  IF current_user IN ('anon', 'authenticated') THEN
    IF TG_OP = 'INSERT' THEN
      IF NEW.audio_asset_id IS NOT NULL THEN
        RAISE EXCEPTION 'Use the audio attach RPC to set primary audio'
          USING ERRCODE = '42501';
      END IF;
    ELSIF NEW.audio_asset_id IS DISTINCT FROM OLD.audio_asset_id THEN
      RAISE EXCEPTION 'Use the audio attach/detach RPC to change primary audio'
        USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_guard_audio_parent_pointer()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS posts_audio_pointer_guard ON public.posts;
CREATE TRIGGER posts_audio_pointer_guard
BEFORE INSERT OR UPDATE ON public.posts
FOR EACH ROW EXECUTE FUNCTION public.sparrow_guard_audio_parent_pointer();
DROP TRIGGER IF EXISTS reels_audio_pointer_guard ON public.reels;
CREATE TRIGGER reels_audio_pointer_guard
BEFORE INSERT OR UPDATE ON public.reels
FOR EACH ROW EXECUTE FUNCTION public.sparrow_guard_audio_parent_pointer();
DROP TRIGGER IF EXISTS stories_audio_pointer_guard ON public.stories;
CREATE TRIGGER stories_audio_pointer_guard
BEFORE INSERT OR UPDATE ON public.stories
FOR EACH ROW EXECUTE FUNCTION public.sparrow_guard_audio_parent_pointer();
DROP TRIGGER IF EXISTS messages_audio_pointer_guard ON public.messages;
CREATE TRIGGER messages_audio_pointer_guard
BEFORE INSERT OR UPDATE ON public.messages
FOR EACH ROW EXECUTE FUNCTION public.sparrow_guard_audio_parent_pointer();

CREATE TABLE public.audio_asset_links (
  asset_id uuid NOT NULL REFERENCES public.audio_assets(id) ON DELETE RESTRICT,
  parent_type text NOT NULL CHECK (parent_type IN ('post', 'reel', 'story', 'message')),
  parent_id uuid NOT NULL,
  role text NOT NULL CHECK (role IN ('original', 'extracted', 'render', 'soundtrack')),
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (asset_id, parent_type, parent_id, role)
);

-- A parent has one primary audio link. Replacement is performed in one
-- transaction, so stale links cannot retain access to the previous asset.
CREATE UNIQUE INDEX audio_asset_links_one_primary_idx
  ON public.audio_asset_links(parent_type, parent_id);
CREATE INDEX audio_asset_links_asset_idx
  ON public.audio_asset_links(asset_id, parent_type, parent_id);

CREATE TABLE public.audio_render_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  asset_id uuid NOT NULL REFERENCES public.audio_assets(id) ON DELETE CASCADE,
  owner_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  result_asset_id uuid REFERENCES public.audio_assets(id) ON DELETE SET NULL,
  settings jsonb NOT NULL CHECK (jsonb_typeof(settings) = 'object'),
  status text NOT NULL DEFAULT 'queued'
    CHECK (status IN ('queued', 'processing', 'ready', 'failed')),
  error_code text CHECK (error_code IS NULL OR char_length(error_code) BETWEEN 1 AND 80),
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0 AND attempts <= 3),
  heartbeat_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  started_at timestamptz,
  finished_at timestamptz
);

CREATE INDEX audio_render_jobs_owner_created_idx
  ON public.audio_render_jobs(owner_id, created_at DESC);
CREATE INDEX audio_render_jobs_worker_idx
  ON public.audio_render_jobs(status, created_at)
  WHERE status IN ('queued', 'processing');

-- Reports use the app's existing moderation processes; reusable uploads do
-- not depend on a separate audio-approval queue.
CREATE TABLE public.audio_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  asset_id uuid NOT NULL REFERENCES public.audio_assets(id) ON DELETE CASCADE,
  reporter_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  reason text NOT NULL CHECK (char_length(reason) BETWEEN 3 AND 120),
  details text NOT NULL DEFAULT '' CHECK (char_length(details) <= 2000),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'resolved', 'dismissed')),
  moderator_note text NOT NULL DEFAULT '' CHECK (char_length(moderator_note) <= 2000),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX audio_reports_queue_idx ON public.audio_reports(status, created_at DESC);
CREATE INDEX audio_reports_reporter_idx ON public.audio_reports(reporter_id, created_at DESC);

ALTER TABLE public.audio_assets ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audio_asset_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audio_render_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audio_reports ENABLE ROW LEVEL SECURITY;

-- Library preview/metadata access. Parent-only shares deliberately do not
-- satisfy this function: the backend uses it when no parent was supplied.
CREATE OR REPLACE FUNCTION public.sparrow_can_read_audio(p_asset_id uuid)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  asset public.audio_assets%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR p_asset_id IS NULL THEN RETURN false; END IF;
  SELECT * INTO asset FROM public.audio_assets WHERE id = p_asset_id;
  IF NOT FOUND OR asset.status = 'deleted' THEN RETURN false; END IF;
  IF asset.owner_id = auth.uid() OR public.is_sparrow_moderator() THEN RETURN true; END IF;
  RETURN asset.status = 'ready'
    AND asset.visibility = 'everyone'
    AND asset.rights_confirmed_at IS NOT NULL
    AND public.can_view_profile_content(asset.owner_id);
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_can_read_audio(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sparrow_can_read_audio(uuid) TO authenticated, service_role;

-- Exact-parent authorization. created_by must be the parent author/sender,
-- which lets a reel creator attach somebody else's explicitly reusable sound
-- without transferring ownership of the original asset.
CREATE OR REPLACE FUNCTION public.sparrow_can_read_audio_parent(
  p_asset_id uuid,
  p_parent_type text,
  p_parent_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  asset public.audio_assets%ROWTYPE;
  exact_link boolean;
BEGIN
  IF auth.uid() IS NULL OR p_asset_id IS NULL OR p_parent_id IS NULL THEN RETURN false; END IF;
  SELECT * INTO asset FROM public.audio_assets WHERE id = p_asset_id;
  IF NOT FOUND OR asset.status <> 'ready' THEN RETURN false; END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.audio_asset_links link
    WHERE link.asset_id = asset.id
      AND link.parent_type = p_parent_type
      AND link.parent_id = p_parent_id
      AND (
        (p_parent_type = 'post' AND EXISTS (
          SELECT 1 FROM public.posts parent
          WHERE parent.id = p_parent_id AND parent.user_id = link.created_by
            AND parent.audio_asset_id = asset.id
        ))
        OR (p_parent_type = 'reel' AND EXISTS (
          SELECT 1 FROM public.reels parent
          WHERE parent.id = p_parent_id AND parent.user_id = link.created_by
            AND parent.audio_asset_id = asset.id
        ))
        OR (p_parent_type = 'story' AND EXISTS (
          SELECT 1 FROM public.stories parent
          WHERE parent.id = p_parent_id AND parent.user_id = link.created_by
            AND parent.audio_asset_id = asset.id
        ))
        OR (p_parent_type = 'message' AND EXISTS (
          SELECT 1 FROM public.messages parent
          WHERE parent.id = p_parent_id AND parent.sender_id = link.created_by
            AND parent.audio_asset_id = asset.id
        ))
      )
  ) INTO exact_link;
  IF NOT exact_link THEN RETURN false; END IF;
  IF asset.owner_id = auth.uid() OR public.is_sparrow_moderator() THEN RETURN true; END IF;

  RETURN (
    (p_parent_type = 'post' AND EXISTS (
      SELECT 1 FROM public.posts parent WHERE parent.id = p_parent_id
        AND public.can_view_post(parent.id)
    ))
    OR (p_parent_type = 'reel' AND EXISTS (
      SELECT 1 FROM public.reels parent WHERE parent.id = p_parent_id
        AND public.can_view_reel(parent.id)
    ))
    OR (p_parent_type = 'story' AND EXISTS (
      SELECT 1 FROM public.stories parent
      WHERE parent.id = p_parent_id AND parent.expires_at > now()
        AND public.can_view_profile_content(parent.user_id)
        AND (parent.audience = 'everyone' OR parent.user_id = auth.uid()
          OR public.is_close_friend(parent.user_id))
    ))
    OR (p_parent_type = 'message' AND EXISTS (
      SELECT 1 FROM public.messages parent
      WHERE parent.id = p_parent_id
        AND public.is_conversation_participant(parent.conversation_id)
    ))
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_can_read_audio_parent(uuid, text, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sparrow_can_read_audio_parent(uuid, text, uuid) TO authenticated, service_role;

-- Metadata shown alongside an authorized parent may be visible even when the
-- asset is not in the reusable catalog. This function is not used for an
-- unparented backend playback request.
CREATE OR REPLACE FUNCTION public.sparrow_can_read_audio_linked(p_asset_id uuid)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
BEGIN
  IF auth.uid() IS NULL OR p_asset_id IS NULL THEN RETURN false; END IF;
  RETURN EXISTS (
    SELECT 1 FROM public.audio_asset_links link
    WHERE link.asset_id = p_asset_id
      AND public.sparrow_can_read_audio_parent(
        p_asset_id, link.parent_type, link.parent_id
      )
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_can_read_audio_linked(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sparrow_can_read_audio_linked(uuid) TO authenticated, service_role;

CREATE POLICY "Audio metadata owner and authorized audience read"
ON public.audio_assets FOR SELECT TO authenticated
USING (
  public.sparrow_can_read_audio(id)
  OR public.sparrow_can_read_audio_linked(id)
);

-- Clients may rename only. Sharing and revocation go through the RPC below;
-- ownership, keys, status, rights attestation, and bytes are not client-writable.
CREATE POLICY "Audio owners update title"
ON public.audio_assets FOR UPDATE TO authenticated
USING (owner_id = auth.uid())
WITH CHECK (owner_id = auth.uid());

CREATE OR REPLACE FUNCTION public.sparrow_set_audio_reusable(
  p_asset_id uuid,
  p_reusable boolean,
  p_rights_confirmed boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  asset public.audio_assets%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_reusable IS NULL OR p_rights_confirmed IS NULL THEN
    RAISE EXCEPTION 'Sharing choice and rights confirmation are required' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO asset FROM public.audio_assets WHERE id = p_asset_id;
  IF NOT FOUND OR asset.owner_id <> auth.uid() THEN
    RAISE EXCEPTION 'Audio asset is not available for sharing' USING ERRCODE = '42501';
  END IF;
  IF asset.status <> 'ready' THEN
    RAISE EXCEPTION 'Only ready audio can be shared' USING ERRCODE = '42501';
  END IF;
  IF p_reusable AND NOT p_rights_confirmed THEN
    RAISE EXCEPTION 'Confirm ownership or permission before sharing' USING ERRCODE = '42501';
  END IF;

  UPDATE public.audio_assets
  SET visibility = CASE WHEN p_reusable THEN 'everyone' ELSE 'private' END,
      rights_confirmed_at = CASE
        WHEN p_reusable THEN COALESCE(rights_confirmed_at, now())
        ELSE NULL
      END,
      updated_at = now()
  WHERE id = p_asset_id;
END;
$function$;

-- Links are written only through the checked RPCs below or the trusted service.
CREATE OR REPLACE FUNCTION public.sparrow_attach_audio(
  p_asset_id uuid,
  p_parent_type text,
  p_parent_id uuid,
  p_role text DEFAULT 'soundtrack'
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  asset public.audio_assets%ROWTYPE;
  parent_author uuid;
  participant boolean := true;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO asset FROM public.audio_assets WHERE id = p_asset_id;
  IF NOT FOUND OR asset.status <> 'ready' THEN
    RAISE EXCEPTION 'Audio asset is not available for attachment' USING ERRCODE = '42501';
  END IF;
  IF asset.owner_id <> auth.uid() AND NOT (
    asset.visibility = 'everyone'
    AND asset.rights_confirmed_at IS NOT NULL
    AND public.can_view_profile_content(asset.owner_id)
  ) THEN
    RAISE EXCEPTION 'Audio asset is not available for attachment' USING ERRCODE = '42501';
  END IF;

  IF p_parent_type = 'post' THEN
    SELECT parent.user_id INTO parent_author FROM public.posts parent WHERE parent.id = p_parent_id;
  ELSIF p_parent_type = 'reel' THEN
    SELECT parent.user_id INTO parent_author FROM public.reels parent WHERE parent.id = p_parent_id;
  ELSIF p_parent_type = 'story' THEN
    SELECT parent.user_id INTO parent_author FROM public.stories parent WHERE parent.id = p_parent_id;
  ELSIF p_parent_type = 'message' THEN
    SELECT parent.sender_id INTO parent_author FROM public.messages parent WHERE parent.id = p_parent_id;
    SELECT public.is_conversation_participant(parent.conversation_id) INTO participant
    FROM public.messages parent WHERE parent.id = p_parent_id;
  ELSE
    parent_author := NULL;
  END IF;

  IF parent_author IS DISTINCT FROM auth.uid() OR NOT participant OR p_role IS NULL
     OR p_role NOT IN ('original', 'extracted', 'render', 'soundtrack')
     OR (asset.owner_id <> auth.uid() AND p_role <> 'soundtrack') THEN
    RAISE EXCEPTION 'Audio parent or role is not authorized' USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.audio_asset_links
  WHERE parent_type = p_parent_type AND parent_id = p_parent_id;
  INSERT INTO public.audio_asset_links(asset_id, parent_type, parent_id, role, created_by)
  VALUES (p_asset_id, p_parent_type, p_parent_id, p_role, auth.uid());

  IF p_parent_type = 'post' THEN
    UPDATE public.posts SET audio_asset_id = p_asset_id WHERE id = p_parent_id;
  ELSIF p_parent_type = 'reel' THEN
    UPDATE public.reels SET audio_asset_id = p_asset_id WHERE id = p_parent_id;
  ELSIF p_parent_type = 'story' THEN
    UPDATE public.stories SET audio_asset_id = p_asset_id WHERE id = p_parent_id;
  ELSE
    UPDATE public.messages SET audio_asset_id = p_asset_id WHERE id = p_parent_id;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.sparrow_detach_audio(
  p_asset_id uuid,
  p_parent_type text,
  p_parent_id uuid,
  p_role text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  parent_author uuid;
  participant boolean := true;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_parent_type = 'post' THEN
    SELECT parent.user_id INTO parent_author FROM public.posts parent WHERE parent.id = p_parent_id;
  ELSIF p_parent_type = 'reel' THEN
    SELECT parent.user_id INTO parent_author FROM public.reels parent WHERE parent.id = p_parent_id;
  ELSIF p_parent_type = 'story' THEN
    SELECT parent.user_id INTO parent_author FROM public.stories parent WHERE parent.id = p_parent_id;
  ELSIF p_parent_type = 'message' THEN
    SELECT parent.sender_id INTO parent_author FROM public.messages parent WHERE parent.id = p_parent_id;
    SELECT public.is_conversation_participant(parent.conversation_id) INTO participant
    FROM public.messages parent WHERE parent.id = p_parent_id;
  END IF;

  IF parent_author IS DISTINCT FROM auth.uid() OR NOT participant
     OR p_role IS NULL OR p_role NOT IN ('original', 'extracted', 'render', 'soundtrack') THEN
    RAISE EXCEPTION 'Audio link is not authorized' USING ERRCODE = '42501';
  END IF;
  DELETE FROM public.audio_asset_links
  WHERE asset_id = p_asset_id AND parent_type = p_parent_type
    AND parent_id = p_parent_id AND role = p_role AND created_by = auth.uid();

  IF NOT EXISTS (
    SELECT 1 FROM public.audio_asset_links link
    WHERE link.parent_type = p_parent_type AND link.parent_id = p_parent_id
  ) THEN
    IF p_parent_type = 'post' THEN
      UPDATE public.posts SET audio_asset_id = NULL
      WHERE id = p_parent_id AND audio_asset_id = p_asset_id;
    ELSIF p_parent_type = 'reel' THEN
      UPDATE public.reels SET audio_asset_id = NULL
      WHERE id = p_parent_id AND audio_asset_id = p_asset_id;
    ELSIF p_parent_type = 'story' THEN
      UPDATE public.stories SET audio_asset_id = NULL
      WHERE id = p_parent_id AND audio_asset_id = p_asset_id;
    ELSIF p_parent_type = 'message' THEN
      UPDATE public.messages SET audio_asset_id = NULL
      WHERE id = p_parent_id AND audio_asset_id = p_asset_id;
    END IF;
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_set_audio_reusable(uuid, boolean, boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.sparrow_attach_audio(uuid, text, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.sparrow_detach_audio(uuid, text, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sparrow_set_audio_reusable(uuid, boolean, boolean) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sparrow_attach_audio(uuid, text, uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sparrow_detach_audio(uuid, text, uuid, text) TO authenticated, service_role;

CREATE POLICY "Audio render job owner and moderator read"
ON public.audio_render_jobs FOR SELECT TO authenticated
USING (owner_id = auth.uid() OR public.is_sparrow_moderator());

CREATE POLICY "Audio reporters and moderators read reports"
ON public.audio_reports FOR SELECT TO authenticated
USING (reporter_id = auth.uid() OR public.is_sparrow_moderator());
CREATE POLICY "Authorized users report readable audio"
ON public.audio_reports FOR INSERT TO authenticated
WITH CHECK (
  reporter_id = auth.uid()
  AND (public.sparrow_can_read_audio(asset_id) OR public.sparrow_can_read_audio_linked(asset_id))
);
CREATE POLICY "Moderators resolve audio reports"
ON public.audio_reports FOR UPDATE TO authenticated
USING (public.is_sparrow_moderator())
WITH CHECK (public.is_sparrow_moderator());

-- Atomic worker claim. ONLY the service role may execute this function.
CREATE OR REPLACE FUNCTION public.sparrow_claim_audio_render_job()
RETURNS SETOF public.audio_render_jobs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
BEGIN
  RETURN QUERY
  UPDATE public.audio_render_jobs job
  SET status = 'processing', attempts = job.attempts + 1, heartbeat_at = now(),
      started_at = COALESCE(job.started_at, now()), finished_at = NULL, error_code = NULL
  WHERE job.id = (
    SELECT candidate.id FROM public.audio_render_jobs candidate
    WHERE candidate.status = 'queued' OR (
      candidate.status = 'processing' AND candidate.attempts < 3
      AND candidate.heartbeat_at < now() - interval '5 minutes'
    )
    ORDER BY candidate.created_at
    FOR UPDATE SKIP LOCKED LIMIT 1
  )
  RETURNING *;
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_claim_audio_render_job() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.sparrow_claim_audio_render_job() TO service_role;

CREATE OR REPLACE FUNCTION public.sparrow_audio_updated_at()
RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog AS $function$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.sparrow_audio_updated_at() FROM PUBLIC, anon, authenticated, service_role;
DROP TRIGGER IF EXISTS audio_assets_updated_at ON public.audio_assets;
CREATE TRIGGER audio_assets_updated_at BEFORE UPDATE ON public.audio_assets
FOR EACH ROW EXECUTE FUNCTION public.sparrow_audio_updated_at();
DROP TRIGGER IF EXISTS audio_reports_updated_at ON public.audio_reports;
CREATE TRIGGER audio_reports_updated_at BEFORE UPDATE ON public.audio_reports
FOR EACH ROW EXECUTE FUNCTION public.sparrow_audio_updated_at();

-- Explicit least-privilege API surface.
REVOKE ALL ON public.audio_assets FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON public.audio_asset_links FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON public.audio_render_jobs FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON public.audio_reports FROM PUBLIC, anon, authenticated, service_role;
GRANT ALL ON public.audio_assets TO service_role;
GRANT ALL ON public.audio_asset_links TO service_role;
GRANT ALL ON public.audio_render_jobs TO service_role;
GRANT ALL ON public.audio_reports TO service_role;

GRANT SELECT (
  id, owner_id, source_asset_id, kind, original_name, title, mime_type,
  byte_size, sha256, duration_ms, sample_rate, channels, waveform,
  edit_settings, status, visibility, created_at, updated_at
) ON public.audio_assets TO authenticated;
GRANT UPDATE (title) ON public.audio_assets TO authenticated;
GRANT SELECT ON public.audio_render_jobs TO authenticated;
GRANT SELECT, INSERT ON public.audio_reports TO authenticated;
GRANT UPDATE (status, moderator_note) ON public.audio_reports TO authenticated;

COMMIT;
