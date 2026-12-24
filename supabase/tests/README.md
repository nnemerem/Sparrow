# Supabase policy tests

Run with Node.js 22:

```bash
npm ci
npm test
```

`owner_story_analytics_test.mjs` uses PGlite (PostgreSQL compiled to WebAssembly) with RLS enabled and non-superuser roles. It executes the previous Stories policy, story-view/reaction policies, and `20261218000004_owner_story_analytics.sql` from the real migration files. Small fixtures replace unrelated profile/audience helpers so the test stays focused.

The test proves the owner-history branch and non-owner/anonymous boundaries in that PostgreSQL fixture. It does **not** prove the complete migration history, hosted Supabase grants/RLS, PostgREST behavior, Storage policies, or device behavior. Those still require the reviewed hosted dry run and authenticated integration checks.
