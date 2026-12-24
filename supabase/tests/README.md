# Supabase policy tests

Run with Node.js 22:

```bash
npm ci
npm test
```

The tests use PGlite (PostgreSQL compiled to WebAssembly) with non-superuser roles and the real migration files:

- `owner_story_analytics_test.mjs` executes the previous Stories policy, story-view/reaction policies, and `20261218000004_owner_story_analytics.sql`. It checks owner history and non-owner/anonymous RLS boundaries.
- `conversation_write_api_test.mjs` executes `20261218000005_conversation_write_api.sql`. It checks direct-conversation reuse, atomic group creation/rollback, invalid and anonymous calls, function volatility/search paths, and execute privileges.
- `for_you_pagination_test.mjs` executes `20261218000006_deterministic_feed_pagination.sql`. It pages through equal-timestamp/equal-score posts, checks deterministic gapless pages in that static fixture, and verifies the supporting indexes, function attributes, and execute privileges.

Small fixtures replace unrelated schema/helpers so each test stays focused. They do **not** prove the complete migration history, hosted Supabase grants/RLS, PostgREST behavior, Storage policies, concurrency on a hosted instance, or device behavior. Those still require the reviewed hosted dry run and authenticated integration checks.
