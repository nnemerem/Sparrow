import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { PGlite } from '@electric-sql/pglite';

// Focused PostgreSQL policy test. Fixtures replace unrelated profile/audience
// helpers; the previous Stories policy, story view/reaction policies, and new
// migration are read from the real migration files. This is not a hosted
// Supabase verification and does not replace authenticated integration tests.
const root = fileURLToPath(new URL('../..', import.meta.url));
const migrationPath = (name) => `${root}/supabase/migrations/${name}`;
const db = new PGlite();
const sql = (text) => db.exec(text);
const rows = async (text) => (await db.query(text)).rows;
const as = async (role, uid, text) => {
  await sql(
    `SET ROLE ${role}; SELECT set_config('sparrow.test.uid', '${uid ?? ''}', false);`,
  );
  return rows(text);
};

try {
  await sql(`
    CREATE SCHEMA auth;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
      SELECT nullif(current_setting('sparrow.test.uid', true), '')::uuid
    $$;
    CREATE ROLE anon NOLOGIN;
    CREATE ROLE authenticated NOLOGIN;
    GRANT USAGE ON SCHEMA auth, public TO anon, authenticated;
    GRANT EXECUTE ON FUNCTION auth.uid() TO anon, authenticated;
    CREATE TABLE public.profiles (
      id uuid PRIMARY KEY,
      is_private boolean NOT NULL DEFAULT false
    );
    CREATE TABLE public.stories (
      id uuid PRIMARY KEY,
      user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
      caption text,
      expires_at timestamptz NOT NULL,
      audience text NOT NULL DEFAULT 'everyone',
      created_at timestamptz NOT NULL DEFAULT now()
    );
    CREATE FUNCTION public.can_view_profile_content(p_owner_id uuid)
    RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path = pg_catalog, public AS $$
      SELECT p_owner_id = auth.uid() OR EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = p_owner_id AND p.is_private = false
      )
    $$;
    CREATE FUNCTION public.is_close_friend(p_owner_id uuid)
    RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path = pg_catalog, public AS $$ SELECT false $$;
    GRANT EXECUTE ON FUNCTION public.can_view_profile_content(uuid), public.is_close_friend(uuid) TO anon, authenticated;
    ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
    ALTER TABLE public.stories ENABLE ROW LEVEL SECURITY;
  `);

  const privacy = await readFile(
    migrationPath('20261215000002_enforce_private_account_content.sql'),
    'utf8',
  );
  const policyStart = privacy.indexOf(
    'DROP POLICY IF EXISTS "Stories are viewable by everyone"',
  );
  const policyEnd = privacy.indexOf('\n-- Comments and reaction', policyStart);
  assert.ok(policyStart >= 0 && policyEnd > policyStart);
  await sql(privacy.slice(policyStart, policyEnd));

  await sql(
    await readFile(
      migrationPath('20260101000014_story_reactions.sql'),
      'utf8',
    ),
  );

  const production = await readFile(
    migrationPath('20261218000003_production_data_api.sql'),
    'utf8',
  );
  const viewsStart = production.indexOf(
    'CREATE TABLE IF NOT EXISTS public.story_views',
  );
  const viewsEnd = production.indexOf(
    '-- ---------------------------------------------------------------------------\n-- Narrow RLS corrections',
    viewsStart,
  );
  assert.ok(viewsStart >= 0 && viewsEnd > viewsStart);
  await sql(production.slice(viewsStart, viewsEnd));

  await sql(`
    GRANT SELECT ON public.profiles, public.stories, public.story_views, public.story_reactions TO anon, authenticated;
    INSERT INTO public.profiles(id, is_private) VALUES
      ('00000000-0000-0000-0000-000000000001', false),
      ('00000000-0000-0000-0000-000000000002', false),
      ('00000000-0000-0000-0000-000000000003', false);
    INSERT INTO public.stories(id, user_id, expires_at) VALUES
      ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', now() + interval '1 day'),
      ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000001', now() - interval '1 day');
    INSERT INTO public.story_views(user_id, story_id) VALUES
      ('00000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001'),
      ('00000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002'),
      ('00000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000002');
    INSERT INTO public.story_reactions(story_id, user_id, emoji) VALUES
      ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002', '🔥'),
      ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000003', '❤️');
  `);

  const owner = '00000000-0000-0000-0000-000000000001';
  const viewer = '00000000-0000-0000-0000-000000000002';
  const migration = await readFile(
    migrationPath('20261218000004_owner_story_analytics.sql'),
    'utf8',
  );
  await sql(migration);
  await sql(migration); // Verify that the reviewed policy correction is rerunnable.

  assert.equal(
    (await as('authenticated', owner, 'SELECT id FROM public.stories')).length,
    2,
    'owner reads active and expired stories',
  );
  assert.equal(
    (await as('authenticated', owner, 'SELECT * FROM public.story_views')).length,
    3,
    'owner reads all story views',
  );
  assert.equal(
    (await as('authenticated', owner, 'SELECT * FROM public.story_reactions')).length,
    2,
    'owner reads all story reactions',
  );
  assert.equal(
    (await as('authenticated', viewer, 'SELECT id FROM public.stories')).length,
    1,
    'other user cannot read expired story',
  );
  assert.equal(
    (await as('authenticated', viewer, 'SELECT * FROM public.story_views')).length,
    2,
    'viewer reads only own views',
  );
  assert.equal(
    (await as('authenticated', viewer, 'SELECT * FROM public.story_reactions')).length,
    1,
    'viewer reads only own reaction',
  );
  assert.equal(
    (await as('anon', null, 'SELECT id FROM public.stories')).length,
    1,
    'anonymous reads only active public story',
  );
  assert.equal(
    (await as('anon', null, 'SELECT * FROM public.story_views')).length,
    0,
    'anonymous reads no views',
  );
  assert.equal(
    (await as('anon', null, 'SELECT * FROM public.story_reactions')).length,
    0,
    'anonymous reads no reactions',
  );

  console.log(
    'PASS owner expired-story history and non-owner/anonymous RLS boundaries (9 assertions)',
  );
} finally {
  await db.close();
}
