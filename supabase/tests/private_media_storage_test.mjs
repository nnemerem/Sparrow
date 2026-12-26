import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { PGlite } from '@electric-sql/pglite';

const root = fileURLToPath(new URL('../..', import.meta.url));
const db = new PGlite();
const sql = (text) => db.exec(text);
const rows = async (text) => (await db.query(text)).rows;
const id = (value) => `00000000-0000-0000-0000-${value.padStart(12, '0')}`;
const owner = id('1');
const other = id('2');
const friend = id('3');
const privateOwner = id('4');
const postId = id('10');
const reelId = id('11');
const publicStoryId = id('12');
const closeStoryId = id('13');
const expiredStoryId = id('14');
const conversationId = id('15');
const messageId = id('16');
const privatePostId = id('17');
const objectId = id('20');
const otherObjectId = id('21');
const avatarObjectId = id('22');
const postPath = `${owner}/${postId}/${objectId}`;
const postReference = `supabase://posts/${postPath}`;
const reelPath = `${owner}/${reelId}/${objectId}`;
const reelReference = `supabase://reels/${reelPath}`;
const publicStoryPath = `${owner}/${publicStoryId}/${objectId}`;
const publicStoryReference = `supabase://stories/${publicStoryPath}`;
const closeStoryPath = `${owner}/${closeStoryId}/${otherObjectId}`;
const closeStoryReference = `supabase://stories/${closeStoryPath}`;
const expiredStoryPath = `${owner}/${expiredStoryId}/${avatarObjectId}`;
const expiredStoryReference = `supabase://stories/${expiredStoryPath}`;
const messagePath = `${owner}/${messageId}/${objectId}`;
const messageReference = `supabase://chat/${messagePath}`;
const privatePostPath = `${privateOwner}/${privatePostId}/${objectId}`;
const privatePostReference = `supabase://posts/${privatePostPath}`;

const admin = async (text) => {
  await sql("RESET ROLE; SELECT set_config('sparrow.test.claims', '', false)");
  return rows(text);
};
const as = async (uid, anonymous, text) => {
  const role = anonymous ? 'anon' : 'authenticated';
  const claims = uid ? JSON.stringify({ sub: uid }) : '{}';
  await sql(`
    SET ROLE ${role};
    SELECT set_config('sparrow.test.claims', '${claims.replaceAll("'", "''")}', false);
  `);
  return rows(text);
};
const canRead = (uid, anonymous, bucket, path, storageOwner = owner) => as(
  uid,
  anonymous,
  `SELECT public.sparrow_can_read_media('${bucket}', '${path}', '${storageOwner}') AS allowed`,
).then((result) => result[0].allowed);
const insertObject = (uid, anonymous, bucket, path, storageOwner = uid) => as(
  uid,
  anonymous,
  `INSERT INTO storage.objects(bucket_id, name, owner_id)
   VALUES ('${bucket}', '${path}', '${storageOwner}') RETURNING name`,
);

try {
  await sql(`
    CREATE SCHEMA auth;
    CREATE SCHEMA storage;
    CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$
      SELECT coalesce(nullif(current_setting('sparrow.test.claims', true), '')::jsonb, '{}'::jsonb)
    $$;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
      SELECT nullif(auth.jwt() ->> 'sub', '')::uuid
    $$;
    CREATE ROLE anon NOLOGIN;
    CREATE ROLE authenticated NOLOGIN;
    CREATE ROLE service_role NOLOGIN;
    GRANT USAGE ON SCHEMA auth, public, storage TO anon, authenticated;
    GRANT EXECUTE ON FUNCTION auth.jwt(), auth.uid() TO anon, authenticated;

    CREATE TABLE storage.buckets (
      id text PRIMARY KEY,
      name text NOT NULL,
      public boolean NOT NULL DEFAULT false,
      file_size_limit bigint,
      allowed_mime_types text[]
    );
    CREATE TABLE storage.objects (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
      bucket_id text NOT NULL REFERENCES storage.buckets(id) ON DELETE CASCADE,
      name text NOT NULL,
      owner_id text,
      created_at timestamptz NOT NULL DEFAULT now(),
      UNIQUE(bucket_id, name)
    );
    ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
    GRANT SELECT ON storage.buckets TO anon, authenticated;
    GRANT SELECT, INSERT, UPDATE, DELETE ON storage.objects TO anon, authenticated;
    CREATE POLICY "Public read" ON storage.objects FOR SELECT USING (true);
    CREATE POLICY "Authenticated upload" ON storage.objects FOR INSERT WITH CHECK (auth.uid() IS NOT NULL);
    CREATE POLICY "Own update" ON storage.objects FOR UPDATE USING (auth.uid()::text = owner_id);
    CREATE POLICY "Own delete" ON storage.objects FOR DELETE USING (auth.uid()::text = owner_id);

    CREATE TABLE public.profiles (id uuid PRIMARY KEY, is_private boolean NOT NULL DEFAULT false);
    CREATE TABLE public.follows (follower_id uuid, following_id uuid, PRIMARY KEY(follower_id, following_id));
    CREATE TABLE public.blocked_accounts (blocker_id uuid, blocked_id uuid, PRIMARY KEY(blocker_id, blocked_id));
    CREATE TABLE public.close_friends (user_id uuid, friend_id uuid, PRIMARY KEY(user_id, friend_id));
    CREATE TABLE public.posts (
      id uuid PRIMARY KEY,
      user_id uuid NOT NULL,
      media jsonb NOT NULL DEFAULT '[]'::jsonb
    );
    CREATE TABLE public.reels (
      id uuid PRIMARY KEY,
      user_id uuid NOT NULL,
      video_url text NOT NULL,
      thumbnail_url text
    );
    CREATE TABLE public.stories (
      id uuid PRIMARY KEY,
      user_id uuid NOT NULL,
      media_url text,
      thumbnail_url text,
      expires_at timestamptz NOT NULL,
      audience text NOT NULL DEFAULT 'everyone'
    );
    CREATE TABLE public.conversations (id uuid PRIMARY KEY);
    CREATE TABLE public.conversation_participants (
      conversation_id uuid NOT NULL,
      user_id uuid NOT NULL,
      PRIMARY KEY(conversation_id, user_id)
    );
    CREATE TABLE public.messages (
      id uuid PRIMARY KEY,
      conversation_id uuid NOT NULL,
      sender_id uuid NOT NULL,
      media_url text
    );

    CREATE FUNCTION public.can_view_profile_content(p_owner_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT CASE WHEN p_owner_id IS NULL THEN false WHEN p_owner_id = auth.uid() THEN true
      ELSE NOT EXISTS (SELECT 1 FROM public.blocked_accounts b WHERE
        (b.blocker_id = p_owner_id AND b.blocked_id = auth.uid()) OR
        (b.blocker_id = auth.uid() AND b.blocked_id = p_owner_id))
      AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = p_owner_id AND
        (p.is_private = false OR EXISTS (SELECT 1 FROM public.follows f
          WHERE f.follower_id = auth.uid() AND f.following_id = p_owner_id))) END
    $$;
    CREATE FUNCTION public.can_view_post(p_post_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (SELECT 1 FROM public.posts p WHERE p.id = p_post_id
        AND public.can_view_profile_content(p.user_id))
    $$;
    CREATE FUNCTION public.can_view_reel(p_reel_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (SELECT 1 FROM public.reels r WHERE r.id = p_reel_id
        AND public.can_view_profile_content(r.user_id))
    $$;
    CREATE FUNCTION public.is_close_friend(p_owner_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (SELECT 1 FROM public.close_friends cf
        WHERE cf.user_id = p_owner_id AND cf.friend_id = auth.uid())
    $$;
    CREATE FUNCTION public.is_conversation_participant(p_conversation_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (SELECT 1 FROM public.conversation_participants cp
        WHERE cp.conversation_id = p_conversation_id AND cp.user_id = auth.uid())
    $$;
    GRANT EXECUTE ON FUNCTION public.can_view_profile_content(uuid),
      public.can_view_post(uuid), public.can_view_reel(uuid),
      public.is_close_friend(uuid), public.is_conversation_participant(uuid)
      TO anon, authenticated;

    INSERT INTO public.profiles(id, is_private) VALUES
      ('${owner}', false), ('${other}', false), ('${friend}', false), ('${privateOwner}', true);
    INSERT INTO public.posts(id, user_id, media) VALUES
      ('${postId}', '${owner}', '[{"url":"https://project.supabase.co/storage/v1/object/public/posts/${postPath}","type":"image"}]'),
      ('${privatePostId}', '${privateOwner}', '[{"url":"${privatePostReference}"}]');
    INSERT INTO public.reels(id, user_id, video_url) VALUES
      ('${reelId}', '${owner}', 'https://project.supabase.co/storage/v1/object/public/reels/${reelPath}');
    INSERT INTO public.stories(id, user_id, media_url, expires_at, audience) VALUES
      ('${publicStoryId}', '${owner}', 'https://project.supabase.co/storage/v1/object/public/stories/${publicStoryPath}', now() + interval '1 hour', 'everyone'),
      ('${closeStoryId}', '${owner}', '${closeStoryReference}', now() + interval '1 hour', 'close_friends'),
      ('${expiredStoryId}', '${owner}', '${expiredStoryReference}', now() - interval '1 second', 'everyone');
    INSERT INTO public.conversations(id) VALUES ('${conversationId}');
    INSERT INTO public.conversation_participants(conversation_id, user_id) VALUES
      ('${conversationId}', '${owner}'), ('${conversationId}', '${other}');
    INSERT INTO public.messages(id, conversation_id, sender_id, media_url) VALUES
      ('${messageId}', '${conversationId}', '${owner}', '${messageReference}');
  `);

  const migration = await readFile(
    `${root}/supabase/migrations/20261218000007_private_media_storage.sql`,
    'utf8',
  );
  await sql(migration);

  const buckets = await admin('SELECT id, public, file_size_limit, allowed_mime_types FROM storage.buckets ORDER BY id');
  assert.deepEqual(buckets.map((row) => row.id), ['avatars', 'chat', 'posts', 'reels', 'stories']);
  assert.equal(buckets.find((row) => row.id === 'avatars').public, true);
  assert.ok(buckets.filter((row) => row.id !== 'avatars').every((row) => !row.public));
  assert.equal(buckets.find((row) => row.id === 'avatars').file_size_limit, 5242880);
  assert.equal(buckets.find((row) => row.id === 'reels').file_size_limit, 104857600);

  const normalized = await admin(`
    SELECT (SELECT media -> 0 ->> 'url' FROM public.posts WHERE id = '${postId}') AS post,
      (SELECT video_url FROM public.reels WHERE id = '${reelId}') AS reel,
      (SELECT media_url FROM public.stories WHERE id = '${publicStoryId}') AS story
  `);
  assert.deepEqual(normalized[0], { post: postReference, reel: reelReference, story: publicStoryReference });

  const malformedPostId = id('18');
  const malformedPostPath = `${owner}/${malformedPostId}/${otherObjectId}`;
  await admin(`INSERT INTO public.posts(id, user_id, media) VALUES
    ('${malformedPostId}', '${owner}', '{"url":"not-an-array"}')`);
  await admin(`INSERT INTO storage.objects(bucket_id, name, owner_id) VALUES
    ('posts', '${malformedPostPath}', '${owner}')`);
  assert.equal(await canRead(other, false, 'posts', malformedPostPath), false, 'malformed post metadata fails closed without a SQL error');
  assert.equal((await as(other, false, `SELECT name FROM storage.objects WHERE bucket_id = 'posts' AND name = '${malformedPostPath}'`)).length, 0);

  assert.equal((await admin('SELECT count(*)::int AS count FROM pg_policies WHERE schemaname = \'storage\' AND policyname IN (\'Public read\', \'Authenticated upload\', \'Own update\', \'Own delete\')'))[0].count, 0);
  assert.equal(await canRead(other, false, 'posts', postPath), true, 'another user can read a public post reference');
  assert.equal(await canRead(null, true, 'posts', postPath), true, 'anonymous can read a public post reference');
  assert.equal(await canRead(other, false, 'posts', `${owner}/${postId}/${otherObjectId}`), false, 'an unreferenced object in the same folder is denied');
  assert.equal(await canRead(other, false, 'posts', postPath, other), false, 'a spoofed Storage owner is denied');
  assert.equal(await canRead(other, false, 'reels', reelPath), true);
  assert.equal(await canRead(null, true, 'reels', reelPath), true);

  assert.equal(await canRead(other, false, 'posts', privatePostPath, privateOwner), false, 'private account media is denied to a non-follower');
  assert.equal(await canRead(null, true, 'posts', privatePostPath, privateOwner), false, 'private account media is denied anonymously');
  await admin(`INSERT INTO public.follows VALUES ('${other}', '${privateOwner}')`);
  assert.equal(await canRead(other, false, 'posts', privatePostPath, privateOwner), true, 'an accepted follower can read private account media');
  await admin(`INSERT INTO public.blocked_accounts VALUES ('${privateOwner}', '${other}')`);
  assert.equal(await canRead(other, false, 'posts', privatePostPath, privateOwner), false, 'a block revokes media read access');

  assert.equal(await canRead(null, true, 'stories', publicStoryPath), true, 'anonymous can read an unexpired public story');
  assert.equal(await canRead(owner, false, 'stories', expiredStoryPath), false, 'even the owner cannot sign an expired story');
  assert.equal(await canRead(other, false, 'stories', closeStoryPath), false, 'Close Friends denies a non-friend');
  assert.equal(await canRead(null, true, 'stories', closeStoryPath), false, 'Close Friends denies anonymous');
  await admin(`INSERT INTO public.close_friends VALUES ('${owner}', '${friend}')`);
  assert.equal(await canRead(friend, false, 'stories', closeStoryPath), true, 'a close friend can read the story');
  assert.equal(await canRead(owner, false, 'stories', closeStoryPath), true, 'the story owner can read their Close Friends story');

  assert.equal(await canRead(other, false, 'chat', messagePath), true, 'a conversation participant can read chat media');
  assert.equal(await canRead(friend, false, 'chat', messagePath), false, 'a non-participant cannot read chat media');
  assert.equal(await canRead(null, true, 'chat', messagePath), false, 'chat media is never anonymous');

  const stagingPath = `${owner}/${id('30')}/${id('31')}`;
  assert.equal(await canRead(owner, false, 'posts', stagingPath), true, 'an owner can authorize an unreferenced staging object');
  assert.equal(await canRead(other, false, 'posts', stagingPath), false, 'another user cannot use the owner staging branch');
  await insertObject(owner, false, 'posts', stagingPath);
  assert.equal((await as(owner, false, `SELECT name FROM storage.objects WHERE bucket_id = 'posts' AND name = '${stagingPath}'`)).length, 1, 'the owner staging RLS policy permits the staged read');
  assert.equal((await as(other, false, `SELECT name FROM storage.objects WHERE bucket_id = 'posts' AND name = '${stagingPath}'`)).length, 0, 'the owner staging RLS policy does not leak to another user');
  await insertObject(owner, false, 'avatars', `${owner}/${avatarObjectId}`);
  await assert.rejects(insertObject(owner, false, 'posts', `${other}/${id('30')}/${id('31')}`), /row-level security/);
  await assert.rejects(insertObject(owner, false, 'posts', 'not-a-valid-path'), /row-level security/);
  await assert.rejects(insertObject(null, true, 'posts', postPath, owner), /row-level security|permission denied/);
  await assert.rejects(insertObject(other, false, 'posts', postPath, owner), /row-level security/);

  await admin(`INSERT INTO storage.objects(bucket_id, name, owner_id) VALUES
    ('posts', '${postPath}', '${owner}'),
    ('stories', '${expiredStoryPath}', '${owner}'),
    ('chat', '${messagePath}', '${owner}')`);
  assert.equal((await as(owner, false, `SELECT name FROM storage.objects WHERE bucket_id = 'stories' AND name = '${expiredStoryPath}'`)).length, 0, 'owner staging RLS does not bypass Story expiry');
  assert.equal((await as(other, false, `SELECT name FROM storage.objects WHERE bucket_id = 'posts' AND name = '${postPath}'`)).length, 1);
  assert.equal((await as(null, true, `SELECT name FROM storage.objects WHERE bucket_id = 'posts' AND name = '${postPath}'`)).length, 1);
  await admin(`DELETE FROM public.conversation_participants WHERE conversation_id = '${conversationId}' AND user_id = '${owner}'`);
  assert.equal(await canRead(owner, false, 'chat', messagePath), false, 'a removed sender cannot use staging access for published chat media');
  assert.equal((await as(owner, false, `SELECT name FROM storage.objects WHERE bucket_id = 'chat' AND name = '${messagePath}'`)).length, 0, 'owner staging RLS does not bypass chat participation');
  await as(other, false, `UPDATE storage.objects SET owner_id = '${other}' WHERE bucket_id = 'posts' AND name = '${postPath}'`);
  assert.equal((await admin(`SELECT owner_id FROM storage.objects WHERE bucket_id = 'posts' AND name = '${postPath}'`))[0].owner_id, owner, 'no UPDATE policy leaves ownership unchanged');
  await as(owner, false, `UPDATE storage.objects SET owner_id = '${other}' WHERE bucket_id = 'posts' AND name = '${stagingPath}'`);
  assert.equal((await admin(`SELECT owner_id FROM storage.objects WHERE bucket_id = 'posts' AND name = '${stagingPath}'`))[0].owner_id, owner, 'even owners cannot overwrite immutable objects');
  await as(other, false, `DELETE FROM storage.objects WHERE bucket_id = 'posts' AND name = '${postPath}'`);
  assert.equal((await as(other, false, `SELECT name FROM storage.objects WHERE bucket_id = 'posts' AND name = '${postPath}'`)).length, 1, 'denied delete leaves the object intact');
  await as(owner, false, `DELETE FROM storage.objects WHERE bucket_id = 'posts' AND name = '${stagingPath}'`);
  assert.equal((await admin(`SELECT name FROM storage.objects WHERE bucket_id = 'posts' AND name = '${stagingPath}'`)).length, 0, 'the owner can delete a staged object');

  const privileges = await admin(`
    SELECT has_function_privilege('anon', 'public.sparrow_valid_media_upload(text,text,text)', 'EXECUTE') AS anon_upload,
      has_function_privilege('authenticated', 'public.sparrow_valid_media_upload(text,text,text)', 'EXECUTE') AS auth_upload,
      has_function_privilege('anon', 'public.sparrow_can_read_media(text,text,text)', 'EXECUTE') AS anon_read,
      has_function_privilege('authenticated', 'public.sparrow_can_read_media(text,text,text)', 'EXECUTE') AS auth_read
  `);
  assert.deepEqual(privileges[0], { anon_upload: false, auth_upload: true, anon_read: true, auth_read: true });

  console.log('PASS private Storage buckets, signed-read authorization, staging uploads, and owner/other/anonymous boundaries');
} finally {
  await db.close();
}
