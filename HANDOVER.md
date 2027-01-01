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

Notification preferences now persist locally using the existing Hive-backed `AppPreferencesService`. The screen loads stored values, saves category settings including the master push toggle, and clarifies that device permission and server-side push delivery are separate. `NotificationPreferences.isEnabled` now treats mentions independently from tags. Unit coverage includes a Hive close/reopen round-trip test, though it could not be executed without Flutter.

Feed post menus now have working Copy link, Share, Report, and Not interested actions. Hiding a post persists locally, removes it from subsequent feed pages, offers Undo, and syncs a post-feedback row when the backend migration is present; the For You RPC excludes that user's flagged posts. Report opens the existing report form instead of showing a fake success message. Sparrow custom-scheme links now normalize chirp, Reel, user, search and write links to app routes, with the scheme registered for iOS and Android. Deep-link launches still require device verification.

Feed now starts on a basic For You page served by `get_for_you_posts` RPC. Its proposed-algorithm MVP gathers at most 700 candidates across recent discovery, followed creators, saved-caption topics and session-search topics, then scores the top 500 using freshness and weighted likes/comments/reposts (comments and reposts count more than likes) before creator-diversity reranking. Engagement/freshness is combined with a 70% long-term proxy combining followed-creator affinity with capped counts of saved-caption term matches and 30% session intent (caption matches against at most the ten latest search/watch/save/share signals, exponentially decayed over 24 hours and limited to 48 hours). Debounced query terms, successful saves, share-sheet opens and crossing 70% Reel playback are best-effort written as owner-scoped weighted intent signals; expired rows are pruned on subsequent signals. This remains a SQL/text heuristic—not embeddings, actual saved-topic vectors, continuous dwell-time modeling, a streaming event system or a trained recommender. A pure unit test for the 70% completion threshold was added but could not be run without Flutter. Migration `20261215000004_for_you_feed_rpc.sql` remains unapplied. Following and Favorites retain their own paginated queries. This is a starter popularity/freshness sort, not an Instagram-grade personalized recommender. Migration `20261215000004_for_you_feed_rpc.sql` must be deployed before the For You feed can load. Feed and detail surfaces decode PostgREST relation counts whether the API returns a map or list (and accept the source alias `flutters`), fixing missing/zero like counts. Chirp/Reel detail and Reel-feed queries no longer use `!inner` on likes, which previously could hide posts/Reels with no likes; they now filter embedded like rows to the current viewer using `filterLikesForUser`. Count and like-filter helpers have unit tests (not executable here without Flutter).

Four unapplied SQL migrations address repository-level authorization gaps and For You: `20261215000001_harden_moderation_access.sql` restricts moderation to a trusted allowlist; `20261215000002_enforce_private_account_content.sql` adds audience-aware RLS for private content and related activity; `20261215000003_secure_profile_private_fields.sql` moves sensitive contact/demographic fields into an owner-only table; `20261215000004_for_you_feed_rpc.sql` implements server-ranked, paginated feed retrieval. All four SQL files parse with PostgreSQL grammar, but still require review, deployment and authorization/end-to-end tests. Moderator assignment is privileged and must never be self-service. Public Storage URLs remain a separate privacy gap.

The stale Ripple-era README, setup guide, and handover were replaced with Sparrow-accurate project guidance that retains Ripple as the former name. The local run helper now uses compile-time Supabase defines without writing secrets to source. Android/iOS build workflows were aligned with the app's current config: removed a pinned DNS override and generated credential source file, used env-scoped dart-defines, updated Android Flutter to meet the declared minimum, and renamed artifacts to Sparrow. The static-audit false positives for natural “Dashboard” copy and multiline `CachedNetworkImage` calls were fixed in the audit tool.

Current working branch: `arena/8bc32ebf-sparrow`. Changes are uncommitted; keep working on this branch.

## Validation notes

- `git diff --check` and `bash -n scripts/local_dev.sh` pass. The local helper was smoke-tested with a fake Flutter executable and forwards credentials/arguments as `--dart-define` values without writing config files.
- `python3 tools/dart_static_audit.py` passes with zero violations after correcting two audit-rule false positives.
- Flutter and Dart executables are not present in this environment, so Flutter tests/analyzer/build and actual GitHub Actions builds have not been run. Treat workflow configuration as source-reviewed, not build-verified.

## Working principles

1. Continue building Sparrow (formerly Ripple), not an imagined clean-room clone or the obsolete separate Ripple handover.
2. Prefer a concrete user-visible improvement with tests over broad completion claims.
3. Check the parity tracker and the source before claiming a feature works. UI presence is not proof of backend, RLS, device, or end-to-end correctness.
4. Do not claim push notifications, scheduling, video editing, or other integration-heavy features work merely because a screen/control exists.
5. Do not change app version or create release tags unless explicitly requested.
