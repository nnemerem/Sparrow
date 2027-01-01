# GitHub Actions workflows

Active Sparrow workflows live in `.github/workflows/`; do not copy the retired
BookNest templates into that directory.

- **Build Android** (`.github/workflows/build-android.yml`) analyzes, tests, and
  builds a downloadable test APK. A manual run can also call the reusable
  Supabase migration workflow. Automatic pushes and pull requests never apply
  database migrations.
- **Supabase Migrations**
  (`.github/workflows/supabase-deploy.yml`) can be run alone for a migration
  dry run, or with `apply_migrations=true` after reviewing the target and
  pending changes. It uses Supabase CLI migration history, not raw SQL as a
  migration substitute.
- **CI**, **Build iOS**, and **Release** retain their respective source-check
  and release roles. Review release signing and tag inputs before using them.

See `ops/SUPABASE_AUTO_DEPLOY.md` for the secret mapping, exact manual steps,
safety limits, and APK download instructions. Legacy BookNest library, Edge
Function, desktop-release, probe, and auto-commit workflows were removed because
the current Sparrow app does not use them and they targeted a different project.
