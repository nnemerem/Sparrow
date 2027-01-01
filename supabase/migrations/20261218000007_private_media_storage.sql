-- Private, audience-aware Supabase Storage for Sparrow media.
--
-- Object paths are:
--   avatars: <owner-uuid>/<object-uuid>
--   posts/reels/stories/chat: <owner-uuid>/<parent-row-uuid>/<object-uuid>
--
-- Uploads may be staged before their parent row is inserted. Owners can read
-- their own unreferenced staged objects; once a parent references an object,
-- the normal audience/expiry/participation checks apply even to its owner.
-- Every other user requires the saved parent row to reference the exact object.
-- Public avatars remain public; every other bucket requires an authorized signed URL.

INSERT INTO storage.buckets
  (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  ('avatars', 'avatars', true, 5242880,
   ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]),
  ('posts', 'posts', false, 52428800,
   ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime']::text[]),
  ('reels', 'reels', false, 104857600,
   ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime']::text[]),
  ('stories', 'stories', false, 52428800,
   ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime']::text[]),
  ('chat', 'chat', false, 26214400,
   ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime']::text[])
ON CONFLICT (id) DO UPDATE SET
  name = EXCLUDED.name,
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

-- Normalize only unambiguous legacy URLs using the new path shape. Ambiguous
-- legacy paths fail closed instead of being guessed into an authorized object.
CREATE OR REPLACE FUNCTION public.sparrow_normalize_media_reference(p_value text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog
AS $function$
DECLARE
  match text[];
BEGIN
  IF p_value IS NULL THEN
    RETURN NULL;
  END IF;
  match := regexp_match(
    p_value,
    '^https?://[^/]+/storage/v1/object/public/(posts|reels|stories)/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})$'
  );
  IF match IS NOT NULL THEN
    RETURN 'supabase://' || match[1] || '/' || match[2];
  END IF;
  RETURN p_value;
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_normalize_media_reference(text) FROM PUBLIC;

UPDATE public.posts post_row
SET media = COALESCE(
  (
    SELECT jsonb_agg(
      CASE
        WHEN jsonb_typeof(entry.value) = 'object'
         AND entry.value ? 'url'
        THEN jsonb_set(
          entry.value,
          '{url}',
          to_jsonb(public.sparrow_normalize_media_reference(entry.value ->> 'url')),
          false
        )
        ELSE entry.value
      END
      ORDER BY entry.ordinality
    )
    FROM jsonb_array_elements(post_row.media) WITH ORDINALITY
      AS entry(value, ordinality)
  ),
  '[]'::jsonb
)
WHERE jsonb_typeof(post_row.media) = 'array'
  AND EXISTS (
    SELECT 1
    FROM jsonb_array_elements(post_row.media) AS entry(value)
    WHERE jsonb_typeof(entry.value) = 'object'
      AND (entry.value ->> 'url') ~ '^https?://[^/]+/storage/v1/object/public/posts/'
  );

UPDATE public.reels
SET video_url = public.sparrow_normalize_media_reference(video_url),
    thumbnail_url = public.sparrow_normalize_media_reference(thumbnail_url)
WHERE video_url ~ '^https?://[^/]+/storage/v1/object/public/reels/'
   OR thumbnail_url ~ '^https?://[^/]+/storage/v1/object/public/reels/';

UPDATE public.stories
SET media_url = public.sparrow_normalize_media_reference(media_url),
    thumbnail_url = public.sparrow_normalize_media_reference(thumbnail_url)
WHERE media_url ~ '^https?://[^/]+/storage/v1/object/public/stories/'
   OR thumbnail_url ~ '^https?://[^/]+/storage/v1/object/public/stories/';

DROP FUNCTION public.sparrow_normalize_media_reference(text);

CREATE OR REPLACE FUNCTION public.sparrow_valid_media_upload(
  p_bucket_id text,
  p_object_name text,
  p_owner_id text
)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog
AS $function$
DECLARE
  parts text[];
  uuid_pattern constant text := '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}';
BEGIN
  IF p_owner_id IS NULL OR p_owner_id !~ ('^' || uuid_pattern || '$') THEN
    RETURN false;
  END IF;
  parts := string_to_array(COALESCE(p_object_name, ''), '/');
  IF p_bucket_id = 'avatars' THEN
    RETURN array_length(parts, 1) = 2
      AND parts[1] = p_owner_id
      AND parts[2] ~ ('^' || uuid_pattern || '$');
  END IF;
  IF p_bucket_id IN ('posts', 'reels', 'stories', 'chat') THEN
    RETURN array_length(parts, 1) = 3
      AND parts[1] = p_owner_id
      AND parts[2] ~ ('^' || uuid_pattern || '$')
      AND parts[3] ~ ('^' || uuid_pattern || '$');
  END IF;
  RETURN false;
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_valid_media_upload(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sparrow_valid_media_upload(text, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.sparrow_can_read_media(
  p_bucket_id text,
  p_object_name text,
  p_storage_owner_id text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
  parts text[];
  owner_uuid uuid;
  parent_uuid uuid;
  object_reference text;
  reference_exists boolean;
BEGIN
  IF p_storage_owner_id IS NULL OR p_object_name IS NULL THEN
    RETURN false;
  END IF;
  parts := string_to_array(p_object_name, '/');
  IF array_length(parts, 1) <> 3 THEN
    RETURN false;
  END IF;

  BEGIN
    owner_uuid := parts[1]::uuid;
    parent_uuid := parts[2]::uuid;
    IF parts[3] !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' THEN
      RETURN false;
    END IF;
  EXCEPTION WHEN invalid_text_representation THEN
    RETURN false;
  END;

  IF p_storage_owner_id <> owner_uuid::text THEN
    RETURN false;
  END IF;
  object_reference := 'supabase://' || p_bucket_id || '/' || p_object_name;

  -- Determine whether this exact object is already attached to a parent row.
  -- This security-definer lookup is deliberately internal: callers receive only
  -- the final authorization boolean, not parent-row contents or existence.
  SELECT EXISTS (
    SELECT 1
    FROM public.posts post_row
    CROSS JOIN LATERAL jsonb_array_elements(
      CASE WHEN jsonb_typeof(post_row.media) = 'array'
        THEN post_row.media ELSE '[]'::jsonb END
    ) AS media_item(value)
    WHERE post_row.id = parent_uuid
      AND post_row.user_id = owner_uuid
      AND media_item.value ->> 'url' = object_reference
    UNION ALL
    SELECT 1 FROM public.reels reel_row
    WHERE reel_row.id = parent_uuid
      AND reel_row.user_id = owner_uuid
      AND object_reference IN (reel_row.video_url, reel_row.thumbnail_url)
    UNION ALL
    SELECT 1 FROM public.stories story_row
    WHERE story_row.id = parent_uuid
      AND story_row.user_id = owner_uuid
      AND object_reference IN (story_row.media_url, story_row.thumbnail_url)
    UNION ALL
    SELECT 1 FROM public.messages message_row
    WHERE message_row.id = parent_uuid
      AND message_row.sender_id = owner_uuid
      AND message_row.media_url = object_reference
  ) INTO reference_exists;

  -- Owners may read an unreferenced object while staging its upload. Once a
  -- parent references it, the normal audience/expiry/participation checks below
  -- are mandatory; in particular this does not bypass expired Stories or chat
  -- removal. Other users and anonymous callers never receive this staging branch.
  IF auth.uid() IS NOT NULL
     AND p_storage_owner_id = auth.uid()::text
     AND public.sparrow_valid_media_upload(p_bucket_id, p_object_name, auth.uid()::text)
     AND NOT reference_exists THEN
    RETURN true;
  END IF;

  IF p_bucket_id = 'posts' THEN
    RETURN EXISTS (
      SELECT 1
      FROM public.posts post_row
      CROSS JOIN LATERAL jsonb_array_elements(
        CASE WHEN jsonb_typeof(post_row.media) = 'array'
          THEN post_row.media ELSE '[]'::jsonb END
      ) AS media_item(value)
      WHERE post_row.id = parent_uuid
        AND post_row.user_id = owner_uuid
        AND media_item.value ->> 'url' = object_reference
        AND public.can_view_post(post_row.id)
    );
  END IF;

  IF p_bucket_id = 'reels' THEN
    RETURN EXISTS (
      SELECT 1
      FROM public.reels reel_row
      WHERE reel_row.id = parent_uuid
        AND reel_row.user_id = owner_uuid
        AND object_reference IN (reel_row.video_url, reel_row.thumbnail_url)
        AND public.can_view_reel(reel_row.id)
    );
  END IF;

  IF p_bucket_id = 'stories' THEN
    RETURN EXISTS (
      SELECT 1
      FROM public.stories story_row
      WHERE story_row.id = parent_uuid
        AND story_row.user_id = owner_uuid
        AND object_reference IN (story_row.media_url, story_row.thumbnail_url)
        AND story_row.expires_at > now()
        AND public.can_view_profile_content(story_row.user_id)
        AND (
          story_row.audience = 'everyone'
          OR (
            auth.uid() IS NOT NULL
            AND (
              story_row.user_id = auth.uid()
              OR public.is_close_friend(story_row.user_id)
            )
          )
        )
    );
  END IF;

  IF p_bucket_id = 'chat' THEN
    RETURN auth.uid() IS NOT NULL AND EXISTS (
      SELECT 1
      FROM public.messages message_row
      WHERE message_row.id = parent_uuid
        AND message_row.sender_id = owner_uuid
        AND message_row.media_url = object_reference
        AND public.is_conversation_participant(message_row.conversation_id)
    );
  END IF;

  RETURN false;
END;
$function$;

REVOKE ALL ON FUNCTION public.sparrow_can_read_media(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sparrow_can_read_media(text, text, text) TO anon, authenticated;

ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;

-- Remove the broad example policies from the original setup notes if they were
-- previously created manually, then install the reviewed policies below.
DROP POLICY IF EXISTS "Public read" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated upload" ON storage.objects;
DROP POLICY IF EXISTS "Own update" ON storage.objects;
DROP POLICY IF EXISTS "Own delete" ON storage.objects;
DROP POLICY IF EXISTS "Sparrow media read" ON storage.objects;
DROP POLICY IF EXISTS "Sparrow media owner staging read" ON storage.objects;
DROP POLICY IF EXISTS "Sparrow media owner upload" ON storage.objects;
DROP POLICY IF EXISTS "Sparrow media owner delete" ON storage.objects;

CREATE POLICY "Sparrow media read"
ON storage.objects FOR SELECT
TO anon, authenticated
USING (
  bucket_id = 'avatars'
  OR public.sparrow_can_read_media(bucket_id, name, owner_id)
);

-- The shared authorization function limits this policy to unreferenced staging
-- objects or published objects that independently pass their normal checks.
CREATE POLICY "Sparrow media owner staging read"
ON storage.objects FOR SELECT
TO authenticated
USING (
  auth.uid() IS NOT NULL
  AND owner_id = auth.uid()::text
  AND public.sparrow_valid_media_upload(bucket_id, name, auth.uid()::text)
  AND public.sparrow_can_read_media(bucket_id, name, owner_id)
);

CREATE POLICY "Sparrow media owner upload"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  auth.uid() IS NOT NULL
  AND owner_id = auth.uid()::text
  AND public.sparrow_valid_media_upload(bucket_id, name, auth.uid()::text)
);

-- Deliberately no UPDATE policy: clients use upsert=false and immutable paths.
CREATE POLICY "Sparrow media owner delete"
ON storage.objects FOR DELETE
TO authenticated
USING (
  auth.uid() IS NOT NULL
  AND owner_id = auth.uid()::text
  AND public.sparrow_valid_media_upload(bucket_id, name, auth.uid()::text)
);
