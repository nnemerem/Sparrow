import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { PGlite } from '@electric-sql/pglite';

const root = fileURLToPath(new URL('../..', import.meta.url));
const migration = await readFile(`${root}supabase/migrations/20261218000008_private_audio_library.sql`, 'utf8');
const catalogPaginationMigration = await readFile(`${root}supabase/migrations/20261218000009_audio_catalog_keyset_pagination.sql`, 'utf8');
const db = new PGlite();
const sql = (text) => db.exec(text);
const rows = async (text) => (await db.query(text)).rows;
const id = (value) => `00000000-0000-4000-8000-${value.padStart(12, '0')}`;
const owner = id('1');
const other = id('2');
const friend = id('3');
const moderator = id('4');
const stranger = id('5');
const asset = id('10');
const secondAsset = id('11');
const publicPost = id('20');
const secondPost = id('21');
const reel = id('22');
const story = id('23');
const message = id('24');
const conversation = id('25');
const otherReel = id('26');
const job = id('30');

const admin = async (text) => {
  await sql("RESET ROLE; SELECT set_config('sparrow.test.claims', '', false)");
  return rows(text);
};
const as = async (uid, anonymous, text, role = null) => {
  const currentRole = role ?? (anonymous ? 'anon' : 'authenticated');
  const claims = uid ? JSON.stringify({ sub: uid }) : '{}';
  await sql(`
    SET ROLE ${currentRole};
    SELECT set_config('sparrow.test.claims', '${claims.replaceAll("'", "''")}', false);
  `);
  return rows(text);
};
const canRead = (uid, assetId = asset) => as(
  uid, false, `SELECT public.sparrow_can_read_audio('${assetId}') AS allowed`,
).then((result) => result[0].allowed);
const canReadParent = (uid, parentType, parentId, assetId = asset) => as(
  uid, false, `SELECT public.sparrow_can_read_audio_parent('${assetId}', '${parentType}', '${parentId}') AS allowed`,
).then((result) => result[0].allowed);
const share = (uid, assetId, reusable = true, rights = true) => as(
  uid, false, `SELECT public.sparrow_set_audio_reusable('${assetId}', ${reusable}, ${rights})`,
);
const insertAsset = (assetId, ownerId = owner) => admin(`
  INSERT INTO public.audio_assets(
    id, owner_id, kind, storage_key, original_name, title, mime_type,
    byte_size, sha256, duration_ms, sample_rate, channels, status
  ) VALUES (
    '${assetId}', '${ownerId}', 'original', '${ownerId}/${assetId}/original',
    'voice.wav', 'Voice', 'audio/wav', 1000, '${'a'.repeat(64)}',
    10000, 48000, 2, 'ready'
  )
`);

try {
  await sql(`
    CREATE SCHEMA auth;
    CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$
      SELECT coalesce(nullif(current_setting('sparrow.test.claims', true), '')::jsonb, '{}'::jsonb)
    $$;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
      SELECT nullif(auth.jwt() ->> 'sub', '')::uuid
    $$;
    CREATE ROLE anon NOLOGIN;
    CREATE ROLE authenticated NOLOGIN;
    CREATE ROLE service_role NOLOGIN;
    GRANT USAGE ON SCHEMA auth, public TO anon, authenticated, service_role;
    GRANT EXECUTE ON FUNCTION auth.jwt(), auth.uid() TO anon, authenticated, service_role;

    CREATE TABLE public.profiles (id uuid PRIMARY KEY, is_private boolean NOT NULL DEFAULT false);
    CREATE TABLE public.follows (follower_id uuid, following_id uuid, PRIMARY KEY(follower_id, following_id));
    CREATE TABLE public.blocked_accounts (blocker_id uuid, blocked_id uuid, PRIMARY KEY(blocker_id, blocked_id));
    CREATE TABLE public.close_friends (user_id uuid, friend_id uuid, PRIMARY KEY(user_id, friend_id));
    CREATE TABLE public.sparrow_moderators (user_id uuid PRIMARY KEY);
    CREATE TABLE public.posts (
      id uuid PRIMARY KEY, user_id uuid NOT NULL, media jsonb NOT NULL DEFAULT '[]'::jsonb
    );
    CREATE TABLE public.reels (id uuid PRIMARY KEY, user_id uuid NOT NULL, video_url text);
    CREATE TABLE public.stories (
      id uuid PRIMARY KEY, user_id uuid NOT NULL, media_url text,
      expires_at timestamptz NOT NULL, audience text NOT NULL DEFAULT 'everyone'
    );
    CREATE TABLE public.messages (
      id uuid PRIMARY KEY, conversation_id uuid NOT NULL, sender_id uuid NOT NULL, media_url text
    );
    CREATE TABLE public.conversation_participants (conversation_id uuid, user_id uuid, PRIMARY KEY(conversation_id, user_id));

    CREATE OR REPLACE FUNCTION public.is_sparrow_moderator() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (SELECT 1 FROM public.sparrow_moderators WHERE user_id = auth.uid())
    $$;
    CREATE OR REPLACE FUNCTION public.can_view_profile_content(p_owner uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (
        SELECT 1 FROM public.profiles profile
        WHERE profile.id = p_owner AND (
          profile.id = auth.uid() OR (
            NOT EXISTS (SELECT 1 FROM public.blocked_accounts block
              WHERE (block.blocker_id = p_owner AND block.blocked_id = auth.uid())
                 OR (block.blocker_id = auth.uid() AND block.blocked_id = p_owner))
            AND (NOT profile.is_private OR EXISTS (
              SELECT 1 FROM public.follows follow
              WHERE follow.follower_id = auth.uid() AND follow.following_id = p_owner
            ))
          )
        )
      )
    $$;
    CREATE OR REPLACE FUNCTION public.can_view_post(p_post uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (SELECT 1 FROM public.posts post WHERE post.id = p_post
        AND public.can_view_profile_content(post.user_id))
    $$;
    CREATE OR REPLACE FUNCTION public.can_view_reel(p_reel uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (SELECT 1 FROM public.reels reel WHERE reel.id = p_reel
        AND public.can_view_profile_content(reel.user_id))
    $$;
    CREATE OR REPLACE FUNCTION public.is_close_friend(p_owner uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT auth.uid() = p_owner OR EXISTS (SELECT 1 FROM public.close_friends close
        WHERE close.user_id = p_owner AND close.friend_id = auth.uid())
    $$;
    CREATE OR REPLACE FUNCTION public.is_conversation_participant(p_conversation uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
      SELECT EXISTS (SELECT 1 FROM public.conversation_participants participant
        WHERE participant.conversation_id = p_conversation AND participant.user_id = auth.uid())
    $$;
    GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO authenticated, service_role;

    INSERT INTO public.profiles(id, is_private) VALUES
      ('${owner}', false), ('${other}', false), ('${friend}', false),
      ('${moderator}', false), ('${stranger}', true);
    INSERT INTO public.sparrow_moderators(user_id) VALUES ('${moderator}');
    INSERT INTO public.posts(id, user_id) VALUES
      ('${publicPost}', '${owner}'), ('${secondPost}', '${owner}');
    INSERT INTO public.reels(id, user_id) VALUES
      ('${reel}', '${owner}'), ('${otherReel}', '${other}');
    INSERT INTO public.stories(id, user_id, expires_at, audience) VALUES
      ('${story}', '${owner}', now() + interval '1 hour', 'close_friends');
    INSERT INTO public.messages(id, conversation_id, sender_id) VALUES
      ('${message}', '${conversation}', '${owner}');
    INSERT INTO public.conversation_participants VALUES
      ('${conversation}', '${owner}'), ('${conversation}', '${other}');
  `);

  await sql(migration);
  await sql(catalogPaginationMigration);
  const catalogIndexes = await admin(`
    SELECT indexdef FROM pg_indexes
    WHERE schemaname = 'public' AND indexname = 'audio_assets_community_catalog_idx'
  `);
  assert.equal(catalogIndexes.length, 1);
  assert.match(catalogIndexes[0].indexdef, /\(created_at DESC, id DESC\)/);
  await admin(`
    GRANT SELECT, INSERT, UPDATE ON public.posts, public.reels, public.stories, public.messages
      TO authenticated;
  `);
  await insertAsset(asset);
  await insertAsset(secondAsset);

  // New pointer columns inherit broad table grants, but cannot bypass the RPC.
  for (const [table, parentId] of [
    ['posts', publicPost], ['reels', reel], ['stories', story], ['messages', message],
  ]) {
    await assert.rejects(
      as(owner, false, `UPDATE public.${table} SET audio_asset_id = '${asset}' WHERE id = '${parentId}'`),
      /attach\/detach RPC/,
      `${table} pointer UPDATE must use the RPC`,
    );
  }
  await as(owner, false, `UPDATE public.posts SET media = '[]'::jsonb WHERE id = '${publicPost}'`);
  for (const [table, values] of [
    ['posts', `'${id('40')}', '${owner}', '${asset}'`],
    ['reels', `'${id('41')}', '${owner}', '${asset}'`],
    ['stories', `'${id('42')}', '${owner}', now() + interval '1 hour', '${asset}'`],
    ['messages', `'${id('43')}', '${conversation}', '${owner}', '${asset}'`],
  ]) {
    const columns = table === 'stories'
      ? 'id, user_id, expires_at, audio_asset_id'
      : table === 'messages'
        ? 'id, conversation_id, sender_id, audio_asset_id'
        : 'id, user_id, audio_asset_id';
    await assert.rejects(
      as(owner, false, `INSERT INTO public.${table}(${columns}) VALUES (${values})`),
      /attach RPC/,
      `${table} pointer INSERT must use the RPC`,
    );
  }

  // Private staging, least-privilege columns, and explicit reusable sharing.
  assert.equal(await canRead(owner), true);
  assert.equal(await canRead(other), false);
  assert.equal((await as(owner, false, `SELECT title, waveform FROM public.audio_assets WHERE id = '${asset}'`)).length, 1);
  assert.equal((await as(other, false, `SELECT title FROM public.audio_assets WHERE id = '${asset}'`)).length, 0);
  await assert.rejects(as(owner, false, `SELECT storage_key FROM public.audio_assets WHERE id = '${asset}'`), /permission denied/);
  await assert.rejects(as(owner, false, `SELECT rights_confirmed_at FROM public.audio_assets WHERE id = '${asset}'`), /permission denied/);
  await assert.rejects(as(owner, false, `UPDATE public.audio_assets SET visibility = 'everyone' WHERE id = '${asset}'`), /permission denied/);
  await assert.rejects(as(owner, false, `UPDATE public.audio_assets SET rights_confirmed_at = now() WHERE id = '${asset}'`), /permission denied/);
  await assert.rejects(as(owner, false, `INSERT INTO public.audio_assets(owner_id, kind, storage_key, original_name, mime_type)
    VALUES ('${owner}', 'original', 'forged', 'x', 'audio/wav')`), /permission denied/);
  await as(owner, false, `UPDATE public.audio_assets SET title = 'Renamed' WHERE id = '${asset}'`);
  await assert.rejects(share(owner, asset, true, false), /Confirm ownership/);
  await assert.rejects(share(other, asset), /not available for sharing/);
  await share(owner, asset);
  assert.equal(await canRead(other), true, 'explicitly reusable audio is immediately readable');
  assert.equal((await as(other, false, `SELECT title FROM public.audio_assets
    WHERE id = '${asset}' AND visibility = 'everyone' AND status = 'ready'`)).length, 1);
  assert.equal((await admin(`SELECT rights_confirmed_at IS NOT NULL AS confirmed FROM public.audio_assets WHERE id = '${asset}'`))[0].confirmed, true);
  await admin(`UPDATE public.profiles SET is_private = true WHERE id = '${owner}'`);
  assert.equal(await canRead(other), false, 'catalog sharing still observes profile privacy');
  await admin(`UPDATE public.profiles SET is_private = false WHERE id = '${owner}'`);
  await share(owner, asset, false, false);
  assert.equal(await canRead(other), false);
  assert.equal((await admin(`SELECT visibility, rights_confirmed_at FROM public.audio_assets WHERE id = '${asset}'`))[0].rights_confirmed_at, null);

  // Another creator can attach only an explicitly reusable sound, as soundtrack.
  await assert.rejects(
    as(other, false, `SELECT public.sparrow_attach_audio('${asset}', 'reel', '${otherReel}', 'soundtrack')`),
    /not available/,
  );
  await share(owner, asset);
  await assert.rejects(
    as(other, false, `SELECT public.sparrow_attach_audio('${asset}', 'reel', '${otherReel}', 'original')`),
    /parent or role/,
  );
  await assert.rejects(as(other, false, `INSERT INTO public.audio_asset_links(asset_id, parent_type, parent_id, role, created_by)
    VALUES ('${asset}', 'reel', '${otherReel}', 'soundtrack', '${other}')`), /permission denied/);
  await as(other, false, `SELECT public.sparrow_attach_audio('${asset}', 'reel', '${otherReel}', 'soundtrack')`);
  const communityLink = (await admin(`SELECT asset_id, created_by, role FROM public.audio_asset_links
    WHERE parent_type = 'reel' AND parent_id = '${otherReel}'`))[0];
  assert.equal(communityLink.asset_id, asset);
  assert.equal(communityLink.created_by, other);
  assert.equal(communityLink.role, 'soundtrack');
  assert.equal((await admin(`SELECT owner_id FROM public.audio_assets WHERE id = '${asset}'`))[0].owner_id, owner);
  assert.equal(await canReadParent(friend, 'reel', otherReel), true);

  // Catalog revocation removes discovery/unparented access but does not break
  // an already published reel. Exact parent access remains independently valid.
  await share(owner, asset, false, false);
  assert.equal(await canRead(friend), false);
  assert.equal(await canReadParent(friend, 'reel', otherReel), true);
  assert.equal((await as(friend, false, `SELECT title FROM public.audio_assets WHERE id = '${asset}'`)).length, 1);
  await admin(`UPDATE public.reels SET audio_asset_id = NULL WHERE id = '${otherReel}'`);
  assert.equal(await canReadParent(friend, 'reel', otherReel), false, 'a stale link fails closed');
  assert.equal(await canReadParent(moderator, 'reel', otherReel), false, 'moderator role does not validate a stale pointer');
  await share(owner, asset);
  await as(other, false, `SELECT public.sparrow_attach_audio('${asset}', 'reel', '${otherReel}', 'soundtrack')`);

  // Replacement removes the previous link and pointer in the same transaction.
  await share(owner, secondAsset);
  await as(other, false, `SELECT public.sparrow_attach_audio('${secondAsset}', 'reel', '${otherReel}', 'soundtrack')`);
  assert.equal((await admin(`SELECT audio_asset_id FROM public.reels WHERE id = '${otherReel}'`))[0].audio_asset_id, secondAsset);
  assert.equal((await admin(`SELECT * FROM public.audio_asset_links WHERE parent_id = '${otherReel}' AND asset_id = '${asset}'`)).length, 0);
  assert.equal(await canReadParent(friend, 'reel', otherReel, asset), false);
  assert.equal(await canReadParent(friend, 'reel', otherReel, secondAsset), true);
  await assert.rejects(
    as(owner, false, `SELECT public.sparrow_detach_audio('${secondAsset}', 'reel', '${otherReel}', 'soundtrack')`),
    /not authorized/,
    'the original uploader cannot mutate another creator’s reel',
  );
  await as(other, false, `SELECT public.sparrow_detach_audio('${secondAsset}', 'reel', '${otherReel}', 'soundtrack')`);
  assert.equal((await admin(`SELECT audio_asset_id FROM public.reels WHERE id = '${otherReel}'`))[0].audio_asset_id, null);
  assert.equal((await admin(`SELECT * FROM public.audio_asset_links WHERE parent_id = '${otherReel}'`)).length, 0);
  await share(owner, asset, false, false);
  await share(owner, secondAsset, false, false);

  // Parent-only sharing never becomes an unparented library playback grant.
  await as(owner, false, `SELECT public.sparrow_attach_audio('${asset}', 'post', '${publicPost}', 'soundtrack')`);
  assert.equal(await canRead(other), false);
  assert.equal(await canReadParent(other, 'post', publicPost), true);
  await as(owner, false, `SELECT public.sparrow_attach_audio('${asset}', 'story', '${story}', 'original')`);
  await admin(`INSERT INTO public.close_friends VALUES ('${owner}', '${friend}')`);
  assert.equal(await canReadParent(other, 'post', publicPost), true);
  assert.equal(await canReadParent(other, 'story', story), false);
  assert.equal(await canReadParent(friend, 'story', story), true);
  assert.equal(await canRead(other), false, 'a public post is not a universal playback key');
  await admin(`DELETE FROM public.audio_asset_links WHERE asset_id = '${asset}' AND parent_type = 'post'`);
  assert.equal(await canReadParent(other, 'post', publicPost), false, 'a pointer without its exact link is not a grant');
  await admin(`UPDATE public.stories SET expires_at = now() - interval '1 second' WHERE id = '${story}'`);
  assert.equal(await canReadParent(friend, 'story', story), false, 'story expiry is rechecked');
  assert.equal(await canRead(owner), true, 'owners retain access to their own source bytes');

  // Chat participation is rechecked for listeners and mutation.
  await admin(`DELETE FROM public.audio_asset_links WHERE asset_id = '${asset}'`);
  await admin(`UPDATE public.stories SET expires_at = now() + interval '1 hour' WHERE id = '${story}'`);
  await as(owner, false, `SELECT public.sparrow_attach_audio('${asset}', 'message', '${message}', 'original')`);
  assert.equal(await canReadParent(other, 'message', message), true);
  assert.equal(await canReadParent(friend, 'message', message), false);
  assert.equal(await canRead(other), false);
  await admin(`DELETE FROM public.conversation_participants WHERE conversation_id = '${conversation}' AND user_id = '${other}'`);
  assert.equal(await canReadParent(other, 'message', message), false);
  await assert.rejects(
    as(other, false, `SELECT public.sparrow_detach_audio('${asset}', 'message', '${message}', 'original')`),
    /not authorized/,
  );
  await admin(`DELETE FROM public.conversation_participants WHERE conversation_id = '${conversation}' AND user_id = '${owner}'`);
  await assert.rejects(
    as(owner, false, `SELECT public.sparrow_detach_audio('${asset}', 'message', '${message}', 'original')`),
    /not authorized/,
    'a removed sender cannot mutate the message audio link',
  );
  await admin(`INSERT INTO public.conversation_participants VALUES
    ('${conversation}', '${owner}'), ('${conversation}', '${other}')`);
  await as(owner, false, `SELECT public.sparrow_detach_audio('${asset}', 'message', '${message}', 'original')`);
  assert.equal((await admin(`SELECT audio_asset_id FROM public.messages WHERE id = '${message}'`))[0].audio_asset_id, null);

  // Reports remain private to reporter/moderators; sharing needs no approval.
  await share(owner, asset);
  await as(other, false, `INSERT INTO public.audio_reports(asset_id, reporter_id, reason)
    VALUES ('${asset}', '${other}', 'Copyright concern')`);
  assert.equal((await as(other, false, `SELECT * FROM public.audio_reports`)).length, 1);
  assert.equal((await as(friend, false, `SELECT * FROM public.audio_reports`)).length, 0);
  await as(other, false, `UPDATE public.audio_reports SET status = 'resolved'`);
  assert.equal((await admin(`SELECT status FROM public.audio_reports`))[0].status, 'open');
  await as(moderator, false, `UPDATE public.audio_reports SET status = 'resolved', moderator_note = 'Reviewed'`);
  assert.equal((await admin(`SELECT status FROM public.audio_reports`))[0].status, 'resolved');

  // Worker claims are service-only, atomic, and bounded by attempts/heartbeat.
  await admin(`INSERT INTO public.audio_render_jobs(id, asset_id, owner_id, settings)
    VALUES ('${job}', '${asset}', '${owner}', '{"speed":1,"pitchSemitones":0,"channelMode":"stereo","format":"wav","range":"full","startMs":0,"endMs":10000}')`);
  assert.equal((await as(owner, false, `SELECT * FROM public.audio_render_jobs WHERE id = '${job}'`)).length, 1);
  assert.equal((await as(other, false, `SELECT * FROM public.audio_render_jobs WHERE id = '${job}'`)).length, 0);
  await assert.rejects(as(owner, false, `SELECT * FROM public.sparrow_claim_audio_render_job()`), /permission denied/);
  const claimed = await as(null, false, `SELECT * FROM public.sparrow_claim_audio_render_job()`, 'service_role');
  assert.equal(claimed.length, 1);
  assert.equal(claimed[0].status, 'processing');
  assert.equal(claimed[0].attempts, 1);
  assert.equal((await as(null, false, `SELECT * FROM public.sparrow_claim_audio_render_job()`, 'service_role')).length, 0);
  await admin(`UPDATE public.audio_render_jobs SET heartbeat_at = now() - interval '6 minutes' WHERE id = '${job}'`);
  const recovered = await as(null, false, `SELECT * FROM public.sparrow_claim_audio_render_job()`, 'service_role');
  assert.equal(recovered.length, 1);
  assert.equal(recovered[0].attempts, 2);
  await admin(`UPDATE public.audio_render_jobs SET attempts = 3, heartbeat_at = now() - interval '6 minutes' WHERE id = '${job}'`);
  assert.equal((await as(null, false, `SELECT * FROM public.sparrow_claim_audio_render_job()`, 'service_role')).length, 0);

  await admin(`UPDATE public.audio_assets SET status = 'deleted' WHERE id = '${secondAsset}'`);
  assert.equal(await canRead(owner, secondAsset), false);
  assert.equal(await canRead(moderator, secondAsset), false);

  console.log('audio_library_test: sharing, parent-access, reports, worker claims, and catalog keyset index passed');
} finally {
  await db.close();
}
