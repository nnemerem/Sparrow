-- Fix saved Chirp/Reel integrity and make upserts deterministic.
--
-- The original saved_posts primary key (user_id, post_id, reel_id) forces
-- both nullable media columns to be NOT NULL in PostgreSQL. That conflicts
-- with the app's exactly-one-media rule. The original collection UNIQUE
-- constraint also permits duplicates because NULL values are distinct.
--
-- Review and apply this migration before using the corresponding app upserts.

BEGIN;

-- ---------------------------------------------------------------------------
-- saved_posts: one row per saved Chirp OR Reel
-- ---------------------------------------------------------------------------
ALTER TABLE public.saved_posts DROP CONSTRAINT IF EXISTS saved_posts_pkey;
ALTER TABLE public.saved_posts DROP CONSTRAINT IF EXISTS saved_posts_media_xor;
ALTER TABLE public.saved_posts DROP CONSTRAINT IF EXISTS saved_posts_user_post_unique;
ALTER TABLE public.saved_posts DROP CONSTRAINT IF EXISTS saved_posts_user_reel_unique;

-- Use the pg_catalog function explicitly: hosted Supabase also exposes
-- extensions.uuid_generate_v4(), which is not on this migration role's search_path.
ALTER TABLE public.saved_posts
  ADD COLUMN IF NOT EXISTS id UUID DEFAULT pg_catalog.gen_random_uuid();
ALTER TABLE public.saved_posts
  ALTER COLUMN id SET DEFAULT pg_catalog.gen_random_uuid();
UPDATE public.saved_posts SET id = pg_catalog.gen_random_uuid() WHERE id IS NULL;

ALTER TABLE public.saved_posts ALTER COLUMN post_id DROP NOT NULL;
ALTER TABLE public.saved_posts ALTER COLUMN reel_id DROP NOT NULL;

-- Preserve both associations if a legacy row somehow contains two media IDs.
INSERT INTO public.saved_posts (user_id, post_id, reel_id, created_at)
SELECT user_id, NULL, reel_id, created_at
FROM public.saved_posts
WHERE post_id IS NOT NULL AND reel_id IS NOT NULL;

UPDATE public.saved_posts
SET reel_id = NULL
WHERE post_id IS NOT NULL AND reel_id IS NOT NULL;

DELETE FROM public.saved_posts
WHERE post_id IS NULL AND reel_id IS NULL;

-- Remove duplicates before adding the pair-specific unique constraints.
DELETE FROM public.saved_posts older
USING public.saved_posts newer
WHERE older.id < newer.id
  AND older.user_id = newer.user_id
  AND (
    (older.post_id IS NOT NULL AND older.post_id = newer.post_id)
    OR (older.reel_id IS NOT NULL AND older.reel_id = newer.reel_id)
  );

ALTER TABLE public.saved_posts ALTER COLUMN id SET NOT NULL;
ALTER TABLE public.saved_posts
  ADD CONSTRAINT saved_posts_pkey PRIMARY KEY (id);
ALTER TABLE public.saved_posts
  ADD CONSTRAINT saved_posts_media_xor
  CHECK ((post_id IS NOT NULL) <> (reel_id IS NOT NULL));
ALTER TABLE public.saved_posts
  ADD CONSTRAINT saved_posts_user_post_unique UNIQUE (user_id, post_id);
ALTER TABLE public.saved_posts
  ADD CONSTRAINT saved_posts_user_reel_unique UNIQUE (user_id, reel_id);

-- ---------------------------------------------------------------------------
-- saved_collection_items: prevent duplicate Chirps/Reels in a collection
-- ---------------------------------------------------------------------------
ALTER TABLE public.saved_collection_items
  DROP CONSTRAINT IF EXISTS saved_collection_items_collection_id_post_id_reel_id_key;
ALTER TABLE public.saved_collection_items
  DROP CONSTRAINT IF EXISTS saved_collection_items_collection_post_unique;
ALTER TABLE public.saved_collection_items
  DROP CONSTRAINT IF EXISTS saved_collection_items_collection_reel_unique;
ALTER TABLE public.saved_collection_items
  DROP CONSTRAINT IF EXISTS saved_collection_items_media_xor;

-- Preserve both associations if a legacy row somehow contains two media IDs.
INSERT INTO public.saved_collection_items (collection_id, post_id, reel_id, created_at)
SELECT collection_id, NULL, reel_id, created_at
FROM public.saved_collection_items
WHERE post_id IS NOT NULL AND reel_id IS NOT NULL;

UPDATE public.saved_collection_items
SET reel_id = NULL
WHERE post_id IS NOT NULL AND reel_id IS NOT NULL;

DELETE FROM public.saved_collection_items
WHERE post_id IS NULL AND reel_id IS NULL;

DELETE FROM public.saved_collection_items older
USING public.saved_collection_items newer
WHERE older.id < newer.id
  AND older.collection_id = newer.collection_id
  AND (
    (older.post_id IS NOT NULL AND older.post_id = newer.post_id)
    OR (older.reel_id IS NOT NULL AND older.reel_id = newer.reel_id)
  );

ALTER TABLE public.saved_collection_items
  ADD CONSTRAINT saved_collection_items_collection_post_unique
  UNIQUE (collection_id, post_id);
ALTER TABLE public.saved_collection_items
  ADD CONSTRAINT saved_collection_items_collection_reel_unique
  UNIQUE (collection_id, reel_id);
ALTER TABLE public.saved_collection_items
  ADD CONSTRAINT saved_collection_items_media_xor
  CHECK ((post_id IS NOT NULL) <> (reel_id IS NOT NULL));

-- ---------------------------------------------------------------------------
-- RLS: PostgREST upserts update the conflicting row. The original policies
-- only covered SELECT/INSERT/DELETE, so duplicate saves could fail even with
-- valid unique indexes. Keep every old and new row scoped to its owner.
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users can update own saved posts" ON public.saved_posts;
CREATE POLICY "Users can update own saved posts" ON public.saved_posts
  FOR UPDATE
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can update items in own collections" ON public.saved_collection_items;
CREATE POLICY "Users can update items in own collections" ON public.saved_collection_items
  FOR UPDATE
  USING (
    EXISTS (
      SELECT 1 FROM public.saved_collections sc
      WHERE sc.id = saved_collection_items.collection_id
        AND sc.user_id = auth.uid()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.saved_collections sc
      WHERE sc.id = saved_collection_items.collection_id
        AND sc.user_id = auth.uid()
    )
  );

COMMIT;
