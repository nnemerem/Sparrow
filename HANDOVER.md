# Sparrow — Agent Handover

## Project identity

**Sparrow** is a Flutter social app built from the BookNest codebase/template and shaped toward a highly detailed Instagram-like experience. **Ripple** was the earlier name chosen for this same app; references to Ripple in older docs are historical, not a separate project.

## Repository reality

- Flutter / Dart app in `lib/`, Supabase backend integration in `lib/services/` and `supabase/`.
- Current application identifier/name comes from `pubspec.yaml` (`sparrow`) and `SparrowConstants.appName`.
- The product is substantial but not feature-complete or verified equivalent to Instagram. Use `docs/INSTAGRAM_PARITY.md` for the source-reviewed feature inventory, gaps, and verification gates.
- `docs/LAUNCH_AUDIT.md` describes legacy BookNest release work; do not assume every statement applies to the current Sparrow product without checking the code.
- The old README and this handover previously described an earlier Ripple implementation and were misleading. Keep project documentation anchored to the actual current code and call out source-only versus verified functionality.

## Product parity guardrails

Instagram is the default design and behavior reference **except** for (1) limited Sparrow-specific terminology, (2) a deliberately different recommendation system, (3) Sparrow's customized colors and gradients, and (4) owner-requested custom features. Preserve those exceptions. The existing recommender is not YouTube's algorithm; do not claim otherwise. Audit any large rewrite for accidental terminology, palette, feature, or recommendation regressions before calling parity work complete.

## Current work in progress

The `Sparrow` baseline already contains the merged work from earlier sessions: locally persisted notification preferences, feed post menus (Copy link, Share, Report, Not interested with Undo and For You exclusion), Sparrow deep-link normalization, the For You feed RPC and ranking MVP, deterministic keyset pagination for chronological feeds, private media/audio storage migrations, owner story analytics, the conversation write API, Reel playback/trim work, the debug APK/iOS workflows, and refreshed README/setup/handover docs. `docs/INSTAGRAM_PARITY.md` is the source-reviewed inventory; treat its "Current gate" and per-row gaps as the live checklist.

This branch (`arena/145b491d-sparrow`) adds three P1 direct-messaging slices on top of that baseline — group conversation management, direct message requests and pinned chats:

- Migration `20261218000010_group_conversation_roles.sql` adds `conversation_participants.member_role` (`owner`/`admin`/`member`) with owner backfill for existing groups, an insert trigger that assigns the recorded group owner, guard triggers that block direct owner demotion/removal while other members remain, and an empty-group cleanup trigger. SECURITY DEFINER RPCs (fixed search path, revoked from PUBLIC/anon, granted to authenticated) implement `update_sparrow_group_details`, `add_sparrow_group_participants` (100-participant ceiling), `set_sparrow_group_role` (owner only) and `remove_sparrow_group_participant` (owner/admin/member rules, self-leave, ownership transfer to the earliest admin or earliest member, group deletion when the last participant leaves). Clients keep SELECT/INSERT/DELETE but never UPDATE on `conversation_participants`, so roles only change through the RPCs.
- `lib/core/utils/group_conversation.dart` holds pure role/permission/ordering/display helpers shared by the UI; `conversationDisplayName` now prefers the group name, so the DMs list no longer labels a group after a random member.
- `SupabaseService` group methods now call the RPCs (`getGroupMembers`, `updateGroupConversation`, `addGroupParticipants`, `removeGroupParticipant`, `leaveGroupConversation`, `setGroupMemberRole`).
- `GroupInfoSheet` / `GroupMemberList` (`lib/presentation/components/group_info_sheet.dart`) show the member list with role badges and permission-aware actions (rename, add people, make/remove admin, remove member, leave with an owner-handover warning). The chat header shows the group name, avatar and member count and opens the sheet; group messages show sender names; the DMs tile shows the group avatar/name.
- Migration `20261218000011_message_requests.sql` adds `conversation_participants.request_status` (`none`/`pending`/`accepted`), a `messages` insert trigger that flags the **first** message of a direct conversation as a request when the recipient does not follow the sender (replies and groups never flag; accepted requests are never downgraded), and `accept_sparrow_message_request` / `delete_sparrow_message_request` RPCs. Deleting removes the recipient's participant row (and the conversation when nobody is left) while the sender keeps their history; a later message in a new conversation is a fresh request. Pure helpers live in `lib/core/utils/message_requests.dart`.
- The DMs list splits inbox from pending requests (`Message requests · N pending` row opens a sheet with Accept/Delete per request); the chat shows a `MessageRequestBanner` with a locked composer until the request is accepted, and Delete returns to the DMs list.
- Migration `20261218000012_pinned_conversations.sql` adds `conversation_participants.pinned_at` and `set_sparrow_conversation_pin(uuid, boolean)` so each viewer pins their own side of a thread. The DMs list sorts pinned chats first (`compareConversationsPinnedFirst` in `lib/core/utils/conversation_pin.dart`), shows a pin indicator, and a long-press action sheet toggles Pin/Unpin.

Verification: PGlite `supabase/tests/group_roles_test.mjs` covers backfill, triggers, the full authorization matrix, ownership transfer/tie-breaks, the 100-participant ceiling, empty-group cleanup and privileges; `supabase/tests/message_requests_test.mjs` covers first-message flagging, follow bypass, reply/group immunity, accept/delete authorization, sender-history retention, fresh-request and empty-conversation cleanup, and privileges; `supabase/tests/pinned_conversations_test.mjs` covers per-viewer pin isolation, idempotent pin/unpin, group pins, non-participant/anonymous/missing-conversation rejection and privileges. Dart tests cover the helpers, the member-list widget permissions, group display names, request partitioning, the request banner and pinned-first ordering. CI runs `53156232900`, `53193434851` and `53194139317` passed analysis, the full Flutter suite, the Supabase policy suites, operations tests and the lockfile check. `20261218000010_group_conversation_roles.sql`, `20261218000011_message_requests.sql` and `20261218000012_pinned_conversations.sql` are **not** hosted-applied or hosted-verified; they need a reviewed dry run, separate apply authorization and authenticated negative tests, like `20261218000007`–`20261218000009`.

Still open (see `docs/INSTAGRAM_PARITY.md`): hosted verification of the unapplied migrations and private media/audio, voice/video notes, forwarding, disappearing messages, online controls, jump-to-result navigation, people tagging, audience controls, structured locations, story highlights, resumable uploads with truthful byte progress, backend preference sync, localization and the remaining accessibility/device gates.

Current working branch: `arena/145b491d-sparrow`. Commit and push to this branch; open a PR from it when the slice is verified.

## Validation notes

- Local (no Flutter/Dart SDK in this sandbox): `git diff --check`, `python3 tools/dart_static_audit.py` (0 violations), `python3 -m unittest discover -s ops/ci/tests -p 'test_*.py'` (17 tests), `npm test --prefix supabase/tests` (all eight PGlite suites, including `group_roles_test.mjs`, `message_requests_test.mjs` and `pinned_conversations_test.mjs`) and `npm test --prefix backend/audio-service` (27 tests) pass.
- Flutter analyze/tests and the Android build run only in GitHub Actions. CI runs `53156232900`, `53193434851` and `53194139317` on `arena/145b491d-sparrow` passed Analyze, the full Flutter test suite, the Supabase policy suites, operations tests, the audio/Reel media service checks, the real FFmpeg smoke and the lockfile check.
- The hosted Supabase project, RLS/storage policies, push configuration and physical-device behavior remain unverified from this repository; do not describe migrations `20261218000007`–`20261218000012`, group management, message requests, pinned chats or private media as deployed or production-ready without hosted evidence.
- The signed iOS workflow requires Apple signing secrets that are not configured here; its earlier failure was a missing-secret gate, not a code failure.

## Working principles

1. Continue building Sparrow (formerly Ripple), not an imagined clean-room clone or the obsolete separate Ripple handover.
2. Prefer a concrete user-visible improvement with tests over broad completion claims.
3. Check the parity tracker and the source before claiming a feature works. UI presence is not proof of backend, RLS, device, or end-to-end correctness.
4. Do not claim push notifications, scheduling, video editing, or other integration-heavy features work merely because a screen/control exists.
5. Do not change app version or create release tags unless explicitly requested.
