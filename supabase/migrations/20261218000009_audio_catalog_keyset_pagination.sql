-- Support stable descending (created_at, id) keyset pagination in the
-- reusable-audio catalog. Apply after 20261218000008_private_audio_library.sql.
-- This is a forward migration; the private-audio history remains unchanged.

BEGIN;

DROP INDEX IF EXISTS public.audio_assets_community_catalog_idx;
CREATE INDEX audio_assets_community_catalog_idx
  ON public.audio_assets (created_at DESC, id DESC)
  WHERE status = 'ready' AND visibility = 'everyone'
    AND rights_confirmed_at IS NOT NULL;

COMMIT;
