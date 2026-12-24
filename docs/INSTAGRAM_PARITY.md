# Sparrow social-feature parity tracker

**Purpose:** a practical, evidence-based tracker for social-network feature coverage. This is a product scope and verification plan—not a claim that Sparrow is equivalent to Instagram or production-ready.

## Non-negotiable product exceptions

The product target is Instagram's layout, navigation, gestures, visual hierarchy, and interaction behavior, with only these intentional differences:

1. **Terminology:** limited, owner-approved Sparrow vocabulary, including the existing Chirp/Flutter terms. Parity work must not globally rename these to generic social-app terms.
2. **Recommendations:** Sparrow may intentionally use a different recommendation system. The current SQL/text heuristic is not YouTube's algorithm and must never be labeled as such. A future YouTube-style system requires its own implementation, evaluation, and verification.
3. **Color:** Sparrow's customized palette and gradients are intentional. Do not substitute Instagram's colors during layout-parity work.
4. **Custom features:** owner-requested features must be preserved. When necessary, expose them through custom option controls while keeping the default screen layout Instagram-faithful.

Any other visual or behavioral difference is a parity gap, not an intentional exception.

**Last full source inventory:** 2026-11-22. **Focused source delta check:** 2026-12-18 (feed/Explore/Reels pagination, internal back-stack navigation, saved media, profile pins/counts, real-row creator analytics, moderation/appeals, atomic conversation writes, removal of simulated surfaces, and CI/Supabase/release workflows). The inventory describes code found in this repository; it does **not** certify a deployed Supabase project, hosted RLS behavior, third-party configuration, production operations, or real-device behavior. The 28-migration recovery history passed PostgreSQL grammar and fresh/upgrade PGlite checks before its authorized hosted apply; PGlite does not prove real Supabase grants, JWT/RLS, PostgREST, Storage, or production compatibility. Static parsing and actionlint are not Flutter analyzer/test or device verification. Recheck source and hosted CI when updating this document; mark an item functionally verified only after its end-to-end acceptance checks pass.

## How to read this tracker

- **Present (source):** implementation exists in this repository; integration and deployment are not implied.
- **Partial:** some necessary user-facing or service surfaces exist, but meaningful gaps remain.
- **Not implemented:** no meaningful implementation was identified in the source review.
- **Verification required:** deployment, security, real-device, or operational validation remains outstanding.

This tracker intentionally uses no completion percentages: a percentage would imply a measurable denominator and verified behavior that this source review does not provide.

## Feature inventory

| # | Area | Source status | Present in the repository | Main gaps / acceptance checks |
|---|---|---|---|---|
| 01 | Authentication and accounts | Partial; verification required | Email/password registration and login; confirmation and resend flow; unconfirmed-login recovery; password-reset email initiation; session restoration; guest mode and auth guards; user-friendly backend errors; profile creation after confirmed authentication and repair if missing. | Verify signup (confirmation on/off), resend throttling, login, reset-link completion, session refresh/expiry, guest restrictions and logout against the active project. Add OAuth, MFA/passkeys, trusted-session management and secure server-backed deactivation/deletion. |
| 02 | Profiles | Partial; verification required | Profile display/edit, avatar, username, bio and website; profile tabs/share/navigation; private-account setting; reviews and helpful votes; block/restrict entry points; profile pinning UI/service with a three-pin migration; `20261215000002_enforce_private_account_content.sql` and `20261215000003_secure_profile_private_fields.sql` are included in the applied 28-file history and provide audience-aware content RLS and owner-only sensitive fields. | The hosted smoke test does not prove every authorization boundary. Verify private profile/follow-request behavior and all new SELECT/INSERT rules under authenticated, anonymous, followed, unfollowed and blocked users. Database RLS does not protect media already exposed through public Storage URLs: make private-content buckets private and use signed/authorized media delivery before claiming private accounts are secure. Add reliable public web profile URLs and QR codes; complete follower-list privacy checks. |
| 03 | Home feed | Partial; verification required | For You (frontend wired to the server RPC included in the applied 28-file history, with two-stage ranking: bounded candidate generation (up to 700 items from recent, followed, saved-caption and session-search sources), top-500 engagement/personalization reranking, then creator diversity; base freshness score weights comments and reposts more than likes, and combines with a 70% long-term proxy combining followed creators and capped saved-caption matches, plus 30% short-term intent using up to ten recent signals with 24-hour exponential decay and a 48-hour cutoff; debounced searches, successful saves, share-sheet opens and Reel playback reaching 70% add best-effort account-scoped signals), Following and Favorites feeds; refresh and pagination; story bar and viewed treatment; unread notification badge; loading and empty states; feed-specific retry/error states for initial and paginated loads; request-generation guard prevents stale in-flight pages from replacing a newly selected feed mode; account-scoped search-intent capture expires old rows during later searches; post-level Not interested action with device-local persistence, undo and best-effort account-level feedback using `20261215000004_for_you_feed_rpc.sql`; report action opens the report flow. If signed in but the feedback write fails, the device hide remains active and the UI reports that the account preference could not be removed on Undo. | Personalization from explicit interests/relationships, stronger freshness and content-quality signals, sponsored content, richer user controls and end-to-end feed resilience verification. Validate pagination against changing data and active RLS. |
| 04 | Posts and publishing | Partial; verification required | Photo, carousel and video Chirps; captions and hashtag suggestions; owner caption editing/deletion; device-local drafts with autosave/resume/delete and retained media; location field; per-media accessibility descriptions; threaded-reply service/UI. | Add people tagging, audience controls, cross-posting and structured location. Verify upload size/type limits, retry/cleanup, ownership and storage policies. Validate draft recovery on device restart and low-storage conditions. |
| 05 | Stories | Partial; verification required | Photo/video/text stories; drawing, text and emoji elements; expiry/viewed state; paced viewer and viewer list; replies to DMs; polls and vote results; question responses/inbox; Close Friends selector; emoji reactions with owner notifications. | Verify the applied story-response, reaction and audience migrations/RLS plus the pending owner-history correction. Add mentions, location/music stickers and highlights. Test expiry, audience privacy and response notification journeys on devices. |
| 06 | Reels | Partial; verification required | Reels feed and detail; playback, like/save and comments; contextual search; optional creator-selected gallery cover; optional creator-written visual description stored for screen-reader semantics; optional music title and artist-credit text stored with the reel (metadata only). | The cover is a user-selected still image—not a generated video thumbnail. Verify the applied accessibility-description migration and upload/read path. Add actual trim/export (current trim slider is UI state only), creator-side speed effects, audio library/attribution, original audio, voiceover, visual effects/transitions, captions, remix/collaboration and creator insights. Playback speed can be cycled in the viewer; it does not modify or export the source video. |
| 07 | Interactions | Partial; verification required | Likes and double-tap animation; comments, deletion, replies and comment reactions/likes; share links with Sparrow custom-scheme route normalization for chirps, Reels, profiles and search; bookmarks and collections; mentions; reposts and pinning; comment sorting (newest/top-liked/oldest) with persisted preference; local Chirp/Reel-detail comment search by text or author; the 72 supplied Sparrow emotes in Chirp and Reel comment composition/rendering; contextual search suggestions and realtime typing indicators. | Verify the applied migrations, notification creation, duplicate prevention, permissions, realtime delivery and collection operations against deployed RLS. Test share links and deep links across platforms. |
| 08 | Direct messaging | Partial; verification required | One-to-one text/image conversations; realtime updates; read receipts; reactions; reply/edit/delete; configurable typing indicators; emote picker/rendering; conversation search/filter/history. Pending `20261218000005_conversation_write_api.sql` adds atomic direct get-or-create and group creation RPCs, replacing invalid `joined_at` writes and silent group-creation failure. | The new RPCs are not applied or hosted-verified. Verify the applied custom typing/reaction schema, realtime/RLS, direct-pair concurrency, group authorization and rollback on the hosted project. Add group roles, voice/video notes, forwarding, disappearing messages, online controls, message requests, pinned chats and jump-to-result navigation. Verify message-search RLS and block/report behavior. |
| 09 | Explore and search | Partial | Explore tabs and responsive grid; search for users, posts and reels; follow actions in results; suggested accounts, trending content and recent-search history; hashtag/location/audio query surfaces. | Verify result correctness, authorization and ranking. Complete result-to-content deep links and dedicated location/audio destinations; document how trending signals are calculated and prevent private content leakage. |
| 10 | Notifications | Partial; verification required | In-app activity notifications; category filters (All, Unread, Follows, Likes, Comments, Stories, Mentions, Reviews); text search; unread counts; individual and bulk read controls; paginated history; refresh without implicit read marking; deep links and category preference controls backed by local Hive persistence. | Device push permissions/token lifecycle and delivery; message/live events; retention and pagination under concurrent inserts; server-side notification generation and deduplication. Verify category preferences persist as intended and deep links handle deleted/private content safely. |
| 11 | Following and audience lists | Partial; verification required | Follow/unfollow; private follow requests and accept/reject/cancel; follower removal; Close Friends and Favorites management; follower/following counts; Favorites feed. | Verify all transitions and privacy boundaries on deployed schema. Add mutual-follower surfacing and activity-status controls; test concurrent requests, blocked users and stale counts. |
| 12 | Audio and music | Partial | Reel title and artist-credit fields store creator-entered metadata only; they do not select or play audio. | Audio search/catalog, trending sounds, audio pages, save/use-audio flow, attribution, rights/licensing, synchronization and moderation. Do not imply licensed music availability until rights are secured. |
| 13 | Live streaming | Not implemented | No live streaming product identified. | Live session lifecycle, low-latency video provider, host/guest controls, moderation, comments/reactions, audience, replay, notifications, abuse handling and operational support. |
| 14 | Shopping and monetization | Not implemented | No commerce or monetization product identified. | Product catalog/tagging, transactions, creator subscriptions/partnerships/gifts, payouts, tax and refund operations, fraud controls and jurisdictional/legal review. |
| 15 | Privacy and safety | Partial; verification required | Private accounts, block/restrict screens, hidden words/comment filters, report/appeal surfaces, story hiding, guest/auth guards and related schema/service work. | Audit and deploy RLS; implement enforceable message/mention/tag controls, sensitive-content controls, account security and privacy export/deletion. Define escalation, abuse response and policy/legal requirements. A screen or migration alone is not enforcement. |
| 16 | Settings and preferences | Partial | Theme preferences; notification category preferences persisted locally through Hive (not synced to the account); profile/settings flows; privacy and legal screens; real appeal submission/history; logout. Unsupported data-export, account-deactivation/deletion, scheduling, and multi-account surfaces were removed rather than simulated. | Verify every remaining control persists and changes actual behavior. Add backend preference sync, localization, data-use controls, accessible settings audit, and separately authorized secure export/account-lifecycle workflows. |
| 17 | Content moderation | Partial; verification required | Moderator-RPC-gated queue and Settings entry; real PostgREST status filters; verified report review decisions and flag resolution; reachable owner appeal submission/history with persistent Supabase rows and error/retry states. | Review decisions do not perform content removal, warnings, suspension, or termination; those require separate authorized workflows. Assign moderator rows only with trusted SQL/service-role access and repeat authorization-negative tests. Build audit trail, spam/abuse detection, appeal SLAs, and user communication. |
| 18 | Creator and professional tools | Partial; verification required | Creator dashboard/insights query the signed-in user's Supabase content, comments, current interaction rows, story views, and follows, with real period/content filters and loading/empty/error/retry states. Unsupported scheduled-content and account-switching screens were removed. Pending migration `20261218000004_owner_story_analytics.sql` adds owner access to expired stories for complete history. | The new migration is not applied or hosted-verified. Mutable interaction/follow rows are not a complete historical event ledger; direct Data API paging stops at 10,000 rows rather than truncating silently. Reach, impressions, demographics, and best-time values are not collected or inferred. Verify queries/RLS on devices and add authorized server-side aggregates for scale. Scheduling or multi-account support requires a new authorized backend design. |
| 19 | Video and media infrastructure | Partial; verification required | Supabase Storage uploads and URL construction; cached network images; upload failures now stop the parent operation instead of being skipped. Unsupported Cloudflare/Cloudinary URL-only provider options were removed. Reel creation displays operation stages. | Hosted warnings still report missing media buckets. Verify bucket existence/policies, private/audience delivery, cleanup and real devices. A stage indicator is not byte-level progress. Implement retries, resumable upload, transforms, transcoding, adaptive streaming and CDN only with real backends. |
| 20 | Backend and database | Partial; verification required | Versioned SQL migrations for core social features, privacy, moderation, reactions, follow requests, stories, reviews, favorites and profile pins; Supabase Auth/realtime services. The authorized 28-file recovery history through `20261218000003` was applied and publicly smoke-tested; `20261218000004` and `20261218000005` are new pending files. | The two new migrations are not applied or hosted-verified. A grammar parse/PGlite fixture does not validate hosted dependencies, grants, RLS, PostgREST or query plans. Run a fresh reviewed dry run; then audit RLS, grants, Storage, indexes, backups/restore, rollback, realtime and search. Never treat a checked-in migration or previous hosted run as deployment of new work. |
| 21 | Performance and resilience | Partial | Paginated feed/search/reel surfaces; image caching; connectivity monitoring; local database/queue foundations; loading/error states. | Prove offline queue replay is wired to real user actions; add retry/backoff, cancellation, rate limits, query/index profiling, load tests, memory/media lifecycle tests and production observability. |
| 22 | Interface, accessibility and localization | Partial | Theme modes, responsive scroll surfaces, loading/empty/error states, and accessibility improvements on selected surfaces. | Complete semantic-label, screen-reader, contrast, text scaling, keyboard/focus, reduced-motion and localization audits. Validate narrow/wide layouts and platform conventions with real devices. |
| 23 | Web and PWA | Partial; verification required | Flutter web shell, manifest/icons and service-worker app-shell/offline fallback. | Verify installability, cache invalidation and offline/error behavior on supported browsers. Add/test public shareable routes, universal links, push where supported, browser history, keyboard access and desktop layouts. |
| 24 | Administration and operations | Not implemented | No production admin/operations console identified. | Admin access controls, user/content/report management, audit logs, system-health/incident tooling, feature flags, retention, backups, monitoring and least-privilege procedures. |
| 25 | Testing and release QA | Partial; verification required | Flutter tests and CI analysis/test workflows; targeted tests for selected filters, preferences, sorting and services; release configuration checks. | Expand widget/integration tests for critical journeys, migrations/RLS and media; test Android/iOS/web on devices; establish reliable CI and release smoke tests. A green CI run proves only the checks in that workflow, not production readiness. |

## Current gate and completion criteria

**Current gate: verify the application against the intended Supabase project and actual devices.** The repository alone cannot establish that migrations, RLS, storage buckets, secrets, push configuration or platform behavior are live. CI analysis/tests are useful evidence but are not a substitute for those checks.

Immediate backend/frontend integration gate: do not reapply the completed 28-file recovery history. Pending files `20261218000004_owner_story_analytics.sql` and `20261218000005_conversation_write_api.sql` require a new explicit reviewed dry run before any separately authorized apply. Verify the For You RPC, feed pagination/visibility/retry, creator/moderation queries, owner-only expired Story history, direct-pair concurrency, group atomicity/authorization, and anonymous/non-participant denial against intended roles. Do not count a SQL parse, PGlite fixture, checked-in migration, or previous hosted run as verification of these new changes.

For each feature marked functionally complete, record the following evidence in its PR or release checklist:

1. User journey and acceptance criteria, including loading, empty, error, cancellation and retry paths.
2. Required migration(s), successful deployment, RLS/grant/storage-policy review and authorization-negative tests.
3. Automated unit/widget/integration coverage appropriate to the risk.
4. Android, iOS and web results for supported platforms, including accessibility and deep links where relevant.
5. Operational requirements: monitoring, retention, moderation, third-party credentials/licensing and rollback, as applicable.

A source-level UI, service, or migration does not by itself satisfy these criteria.

## Prioritized roadmap

### P0 — Security and production foundations

- Reconcile checked-in migrations with the active project; deploy in order and test RLS as both authorized and unauthorized users.
- Complete authentication, password-reset deep-link, session expiry, guest restrictions, logout and account lifecycle verification.
- Audit storage buckets, file ownership/path policies, URL visibility and cleanup; test uploads against real device constraints.
- Keep CI green; add critical-path integration tests and a reproducible Android/iOS/web smoke-test checklist.

### P1 — Close core social journeys

- Complete post editing/audience controls, people tagging, structured locations and profile sharing/deep links.
- Verify follow requests, Close Friends, Favorites, block/restrict and private-content visibility end-to-end.
- Verify comments/replies/reactions, collections, notification generation and deep-link behavior on deployed RLS/realtime.
- Finish message requests and group conversations; verify privacy and abuse controls.

### P2 — Complete media creation and delivery

- Implement real reel trimming/export and audio selection/attribution where licensing permits; distinguish UI controls from processed output.
- Add resumable/retryable uploads with truthful byte progress, media validation, cover handling, cleanup and CDN/transcoding plan.
- Finish story stickers/highlights and verify audience/response privacy.
- Validate upload, playback, offline and cache behavior on low-memory and low-bandwidth devices.

### P3 — Discovery, creators and resilience

- Define transparent, privacy-safe trending/recommendation signals and test ranking quality.
- Verify the real-row creator analytics on deployed data; add authorized server-side aggregates for scale and design scheduling only with real backend jobs.
- Wire offline actions to durable replay with conflict handling; add performance baselines and observability.

### P4 — Platform expansion (separately scoped)

- Evaluate live video, commerce, monetization and administration only with provider, safety, legal, operational and product requirements agreed first.
- Finish PWA/browser support, accessibility, localization and cross-platform release QA.

## Migration and operations checklist

Before enabling a database-backed feature in production:

- Confirm migrations are ordered, idempotent where practical, reviewed, deployed and tested against the correct project. Relevant feature migrations include comment replies/likes/pinning, reposts/reactions, privacy/hidden words, message reactions/typing, moderation, follow requests, Close Friends, story reactions/sticker responses, profile reviews, Favorites, pinned Chirps, Reel accessibility descriptions (`20260806000006_reel_accessibility_descriptions.sql`), moderator-only moderation access (`20261215000001_harden_moderation_access.sql`), private-account content visibility (`20261215000002_enforce_private_account_content.sql`), owner-only contact/demographic profile fields (`20261215000003_secure_profile_private_fields.sql`), and the server-ranked For You feed (`20261215000004_for_you_feed_rpc.sql`).
- Verify profile pin migration `20261218000000_profile_pinned_chirps.sql` and enforce the three-pin limit in the database, not only in UI.
- Verify collection create/list/add/remove flows and ensure the default saved-post behavior remains intact.
- Confirm every storage bucket exists with appropriate size/type constraints, ownership/path policies and public-versus-signed URL behavior. Test unauthorized reads and writes.
- Audit indexes and query plans for feed, search, stories, messages and unread notifications; test pagination under concurrent updates.
- Document backup/restore, migration rollback strategy, monitoring, secrets rotation and incident ownership.

## Explicit exclusions and cautions

- This tracker does not claim legal compliance, teen-safety compliance, or compliance with any jurisdiction's platform obligations. Obtain qualified review before launch in relevant markets.
- App-store distribution and monetization are not implied by repository build/release workflows.
- Third-party music licensing, live-video delivery and payment processing require explicit provider and rights arrangements.
- **Do not change the app version or create a release tag** as part of parity tracking unless specifically requested.

## Bottom line

Parity is incomplete. The repository contains substantial social UI and service work, but core functional and platform-level gaps remain. The next meaningful milestone is not to label more rows complete: it is to deploy and security-test the schema, verify critical journeys on real platforms, and record reproducible evidence for each claimed capability.
