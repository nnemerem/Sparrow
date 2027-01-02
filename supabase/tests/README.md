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
- `story_cross_posts_test.mjs` executes `20261218000020_story_cross_posts.sql`. It checks the copied media selection, 24-hour expiry, one-live-cross-post dedupe, media-less rejection, that a private account's followers-only post cannot be shared by an outsider, audience selection, reference cleanup on post delete and EXECUTE privileges.
- `story_mentions_test.mjs` executes `20261218000019_story_mentions.sql`. It checks owner-only mention writes, self-mention dropping, unknown-user and unknown-story rejection, the 20-mention ceiling, that mentions are visible exactly when the story is (public, close-friends, private, expired), cascade delete and EXECUTE privileges.
- `disappearing_messages_test.mjs` executes `20261218000018_disappearing_messages.sql`. It checks that the timer is off by default, that enabling it stamps existing messages and that the trigger stamps new ones, that expired messages stop being readable for sender and recipient, that non-participants cannot change the timer or purge another conversation, that turning the timer off clears expiries, the timer CHECK, and the EXECUTE privileges.
- `post_audience_test.mjs` executes `20261218000017_post_audience.sql`. It checks the `audience` column default and CHECK, that public/followers/close-friends posts are visible to exactly the right viewers (outsider, follower, close friend, private-account follower, author, anonymous), that `can_view_post` and the For You candidate shape inherit the narrowing through RLS, and the resulting schema objects.
- `story_highlights_test.mjs` executes `20261218000016_story_highlights.sql`. It checks that highlights follow the profile audience (private accounts hidden from outsiders, visible to followers), that highlighted stories outlive expiry without widening a close-friends audience, owner-only editing, cover fallback when the cover story is removed, the 200-story and 50-highlight ceilings, cascade delete, and function/table privileges.
- `post_tags_test.mjs` executes `20261218000015_post_tags.sql`. It checks that tags inherit the post audience (private-post tags hidden from non-followers, visible to followers and the author), author-only tag editing, wholesale set replacement with dedupe, the 20-tag ceiling, removal by the author or the tagged person, cascade delete with the post, and function/table privileges.
- `activity_status_test.mjs` executes `20261218000014_activity_status.sql`. It checks that `activity_status` has no direct role privileges, that opting out hides a user from other viewers while staying readable to themselves, that heartbeats refresh `last_seen` without re-enabling sharing, that batched reads return only opted-in users plus the caller (50-user cap), and that anonymous callers are rejected.
- `forwarded_messages_test.mjs` executes `20261218000013_forwarded_messages.sql`. It checks forwarding a text message into several conversations (dedupe, source-thread skip, 20-chat fan-out cap, destination timestamp bump), crediting the original author rather than the forwarder, the text-only rule for direct inserts and for the RPC, refusal to invent a forward source the caller cannot see, participant/anonymous/missing-row rejection, and function/trigger privileges.
- `pinned_conversations_test.mjs` executes `20261218000012_pinned_conversations.sql`. It checks per-viewer pinning (one participant's pin never touches the other's row), pin/unpin idempotence, group pins, non-participant/anonymous/missing-conversation rejection, and function/table privileges.
- `message_requests_test.mjs` executes `20261218000011_message_requests.sql`. It checks that only the first message of a direct conversation flags a request for a recipient who does not follow the sender, that replies and groups never create requests, that accepted requests are never downgraded, that delete removes the recipient row while the sender keeps the conversation, that a new conversation is a new request, that an empty conversation is removed, and the function/trigger/column privileges.
- `group_roles_test.mjs` executes `20261218000010_group_conversation_roles.sql`. It checks the owner-role backfill and insert trigger, owner demotion/removal guards, empty-group cleanup, admin/owner/member authorization for renaming, adding, role changes, removal and self-leave, ownership transfer to the earliest admin (or earliest member, tie-broken by user id), group deletion when the last participant leaves, the 100-participant ceiling, and function/table privileges.
- `private_media_storage_test.mjs` executes `20261218000007_private_media_storage.sql`. It checks private bucket configuration, exact parent references, owner staging, actual Storage RLS reads, private-account/block boundaries, Story expiry and Close Friends, chat participation/removal, immutable updates, deletion, and function privileges.

Small fixtures replace unrelated schema/helpers so each test stays focused. They do **not** prove the complete migration history, hosted Supabase grants/RLS, PostgREST behavior, hosted Storage HTTP behavior, concurrency on a hosted instance, or device behavior. Those still require the reviewed hosted dry run, the empty-project `ops/ci/supabase-hosted-media-test.py` acceptance test after an authorized apply, and authenticated/device integration checks. A local PGlite pass is not hosted proof.

The dependency-free operations gate tests cover public-key validation, Storage configuration/drift gates, disposal inventory hashes, and hosted-cleanup failure handling:

```bash
python3 -m unittest discover -s ops/ci/tests -p 'test_*.py' -v
```

These use local fixtures and mocks. They do not execute the hosted acceptance test or prove Storage backend behavior.
