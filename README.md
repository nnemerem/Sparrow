# Sparrow

> **Your Visual Social World** — an Instagram-inspired social app built with Flutter and Supabase.
>
> **Sparrow was previously named Ripple.** Older Ripple references describe the earlier name for this project, not another app.

Sparrow is built from a BookNest codebase/template and is being developed toward a detailed, polished social experience. Its repository contains substantial feature work, but repository presence is not proof of production readiness or Instagram parity. See [`docs/INSTAGRAM_PARITY.md`](docs/INSTAGRAM_PARITY.md) for the current source-reviewed feature inventory, limitations, and verification roadmap.

## Product parity guardrails

Sparrow targets Instagram's layout, navigation, gestures, visual hierarchy, and interaction behavior **except for four intentional product differences**:

1. Limited, owner-approved Sparrow terminology, including the existing Chirp/Flutter vocabulary.
2. Sparrow's recommendation system. Do not describe the current heuristic as YouTube's algorithm; any future YouTube-style integration must be implemented and verified separately.
3. Sparrow's customized color scheme and gradients. Do not replace them with Instagram's palette in the name of parity.
4. Owner-requested custom features. Preserve them rather than deleting them to make a screen look more generic.

Everything outside those exceptions should look and feel like Instagram. Custom controls may be exposed through option sheets so the default layout can remain faithful to Instagram.

## What is in the app

The source includes authentication and guest-mode flows; a home feed; Chirps (posts), stories and Reels; Explore and search; profiles and follow flows; comments, reactions and saved collections; direct messages; notifications; privacy and safety surfaces; creator-tool screens; offline support; and local preferences.

Many of these areas remain partial or require active Supabase migrations, RLS/storage policy checks, device testing, or backend work. For example, Reel metadata does not imply licensed audio playback, UI trim controls do not imply exported video edits, and a scheduling screen does not imply automatic publishing. Check the parity tracker before relying on individual features.

## Stack

- Flutter / Dart
- Supabase Auth, PostgreSQL, Realtime and Storage
- `go_router` navigation
- Hive-backed local preferences and offline-related services
- `image_picker`, `video_player`, `cached_network_image` and `flutter_svg`

## Repository layout

```text
lib/
  config/                 App configuration, routes, theme and preference models
  core/                   Shared utilities and local services
  presentation/
    components/           Feed, story, Reel, navigation and interaction widgets
    screens/              Auth, feed, explore, profile, messaging and other screens
  services/               Supabase-facing app services
supabase/
  migrations/             Database schema and feature migrations
assets/                   Icons, fonts, emotes and media assets
test/                     Dart and Flutter tests
docs/                     Product parity, setup, operations and release notes
```

## Local development

Prerequisites: Flutter **3.44.0 or newer** with Dart **3.14.0 or newer** (CI pins Flutter **3.50.3**), and access to a configured Supabase project. Both minimums must be satisfied; older SDKs are not compatible with the resolved dependency graph.

```bash
flutter pub get
```

Configure the Supabase URL and anon key using the `--dart-define` settings shown below and defined in `lib/config/constants.dart`, or run `./scripts/local_dev.sh` to enter them interactively without writing them into source. Never put service-role keys in the client app. Some older setup guides still reference a removed config-file workflow; check the current constants before following legacy instructions.

```bash
flutter run \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-public-anon-key
```

Before testing backend-backed features, review and apply the relevant migrations in order and verify RLS, grants, storage policies, and realtime configuration against the intended project. The application source alone cannot establish that deployment is correct.

For a manual Supabase dry run/apply followed by a downloadable Android test APK, use **Actions → Build Android**. The workflow reads only the repository’s Actions secrets, keeps privileged credentials out of the Flutter build, and defaults to a migration dry run. See [`ops/SUPABASE_AUTO_DEPLOY.md`](ops/SUPABASE_AUTO_DEPLOY.md) for the exact secret mapping, safety checks, run steps, and remaining Auth/Storage/device-test requirements.

## Quality checks

```bash
flutter analyze
flutter test
npm ci --prefix supabase/tests
npm test --prefix supabase/tests
python3 tools/dart_static_audit.py
```

Run platform-specific smoke tests for Android, iOS, and web as applicable. A passing static audit or test suite does not replace device checks or backend authorization tests.

## Product status and safety

Sparrow is an evolving project. Refer to [`docs/INSTAGRAM_PARITY.md`](docs/INSTAGRAM_PARITY.md) for current status and acceptance criteria. Do not describe it as a complete Instagram clone or production-ready without evidence from deployed backend, RLS, device, accessibility, and operational testing.
