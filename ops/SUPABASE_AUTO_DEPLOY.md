# Sparrow Supabase + Android test build

## What this automates

`.github/workflows/build-android.yml` can run the reusable
`.github/workflows/supabase-deploy.yml` workflow and then produce a downloadable
Android APK. It uses only GitHub Actions secrets; it does **not** use the old
BookNest endpoints, keys, project references, signing files, or branch names
that remain in historical parts of this template repository.

The workflow pins Supabase CLI **3.7.0**, Flutter **3.50.3**, and Java **17**.
The build runs `flutter pub get` and rejects any change to the committed
`pubspec.lock`, so dependency resolution must be reviewed and committed with the
same Flutter SDK before the build can pass.

## Actions secrets

Confirm that every value belongs to the **same existing Sparrow project**:

| Secret | Use in these workflows |
| --- | --- |
| `SUPABASE_ACCESS_TOKEN` | Management API/CLI authentication in the migration job only. The CLI can initialize a temporary database login role; a separate database password is not normally required. |
| `SUPABASE_ID` | Explicit `--remote="$SUPABASE_ID"` project target in the migration job only. Expected format: 20 lowercase letters. |
| `SUPABASE_URL` | Project matching, read-only health checks, and the Flutter `--dart-define`. |
| `SUPABASE_ANON_KEY` | Public anon JWT or `sb_publishable_…` key for read-only smoke checks and the Flutter `--dart-define`. Privileged JWT roles and `sb_secret_…` keys are rejected. |
| `SUPABASE_SECRET_KEY` | **Intentionally unused.** It is never sent to the Flutter build and is never embedded in the APK. |

The access token you described as full-access and non-expiring must be treated as
a long-lived, highly privileged credential. Supabase legacy full-access tokens
can have account-wide scope, not just access to Sparrow. A future token scoped to
this project and only the required database/project permissions reduces that
risk. No secret values are printed by the workflow validation steps.

## Run once to review, then build

1. Back up the configured Supabase project and confirm that its URL, project
   reference, and public key are the Sparrow values listed above. Review the
   pending SQL in `supabase/migrations/`.
2. On GitHub open **Actions → Build Android → Run workflow**.
3. Select the branch containing these workflow files. Leave
   **`apply_migrations` off (`false`)** and **`dispose_auth_account` off
   (`false`)** for an ordinary review/build run. The disposal input is a separate,
   explicit single-account operation, not part of migration apply.
4. Select **Run workflow**. This performs a migration-history read and
   `supabase db push --dry-run`; it does not apply schema migrations. It then
   checks Storage bucket status, Auth/Data API connectivity, analyzes and tests
   the Flutter source, and builds the APK if all required checks pass.
5. Read the dry-run and any warning in the run logs/summary. If history drift or
   a connection/permission error appears, stop and reconcile it rather than
   repeatedly applying migrations.

For a brand-new project whose schema is absent, the Data API smoke check can fail
after the dry run because the tables do not exist yet. The retained-project
history/allowlist gates will also reject an unrelated empty history; do not bypass
them. A different project needs its own reviewed baseline and explicit approval.

## Apply migrations and build

Only after reviewing the dry run and confirming that the configured project is
the intended Sparrow target:

1. Review the exact pending files and obtain separate approval for that mutation.
   Open **Actions → Build Android → Run workflow** again.
2. Keep **`dispose_auth_account` off (`false`)**, enable **`apply_migrations`
   (`true`)**, and run it. Account disposal and migration apply are independent
   authorizations; one never implies the other.
3. The workflow re-reads history/statement hashes and exact table counts, compares
   the structured dry-run with the reviewed allowlist, and stops on any data,
   Storage-configuration, or history drift. It then creates non-empty public/data
   and Storage backups and must upload that artifact successfully **before** the
   apply step can start.
4. After the upload, it repeats the history/count/plan gate. Only then does it run
   `supabase db push --skip-vault --remote="$SUPABASE_ID" --yes`. It reads history
   again, re-audits RLS/grants and Storage, runs the hosted private-media
   authorization/cleanup acceptance test, and performs the public Auth/Data API
   checks before building. A completed hosted history also activates the exact
   reviewed table/RLS/SELECT matrix in
   `ops/ci/reviewed-production-select-grants.json`.

Automatic pushes and pull requests **never** apply migrations. Pushes to `main`
and `arena/*`, plus same-repository pull requests, can still produce an APK after
public-configuration and connection checks. Fork pull requests run source checks
with placeholder public configuration but cannot access repository secrets and
do not produce an APK. When `.github/workflows/supabase-deploy.yml` is present
on the default branch, its separate **Actions → Supabase Migrations** manual
workflow offers the same dry-run/apply choice without an APK build.

Even a dry run connects to the selected project and can initialize the CLI's
temporary database login role. “Dry run” means no schema migrations are applied;
it is not an offline or completely side-effect-free operation.

### Migration safety limits

- Applying is forward-only and can change data as well as schema. Current
  migrations include saved-row deduplication/splitting, RLS changes, profile
  field migration, pin/count changes, and recommendation functions. They are not
  a one-click rollback.
- The workflow deliberately does **not** use `--include-all`, seeds, custom
  roles, vault updates, Edge Function deployment, or raw query execution as a
  replacement for Supabase migration-history tracking.
- If local files and `supabase_migrations.schema_migrations` disagree, the run
  fails for review. Do not blindly use `migration repair`, delete history rows,
  or replay old SQL to make the error disappear.
- The CLI target is explicit; there is no dependency on the old `booknest`
  `project_id` or a saved `supabase link` selection.
- Auth provider settings, email confirmation, redirect URLs, and other dashboard
  configuration are not reset by `db push`. Test registration/sign-in may still
  require those project settings to be configured separately.

The reviewed state files are explicit audit evidence, not suggestions to replay
SQL. `reviewed-initial-*` preserves the original 19-version/nine-file plan;
`reviewed-partial-*` preserves the audited 25-version/three-file recovery plan.
The last verified hosted baseline contains the 31 versions through
`20261218000006`, established by run `51600672716`. Local review-candidate edits
to `reviewed-remote-baseline.txt` and `reviewed-pending-migrations.txt` name only
`20261218000007_private_media_storage.sql` as pending; they are deliberately not
part of the source/CI checkpoint and are not hosted proof or apply approval.
The media migration has not been hosted-applied. Before any hosted dry run or
apply, intentionally review and separately commit the exact baseline/pending
allowlist, then obtain separate apply approval. Do not edit a migration whose
hosted statement hash is already present.

## Private Storage and signed media delivery

`20261218000007_private_media_storage.sql` is the local review candidate for
five buckets: public `avatars` and private `posts`, `reels`, `stories`, and
`chat`; it is not yet an approved or hosted-applied migration. New private rows store `supabase://` object references; the Flutter
client resolves them with short-lived signed URLs and audience-aware Storage
RLS. It does not construct public URLs for private media. Owner staging access
is limited to unreferenced objects and does not bypass Story expiry or chat
participation after publication.

The migration workflow reports exact bucket visibility, size/MIME limits,
Storage policies, RLS, and object counts before backup, again immediately before
apply, and after migration. Apply mode requires the reviewed configuration after
migration and runs the empty-project hosted media acceptance test; dry-run mode
reports differences without applying them. Before apply it uploads both
public/data and Storage configuration recovery dumps. Existing buckets/objects
and any application/Auth data stop the data-moving apply gate for explicit
review. Hosted cleanup uses exact-object Storage API deletes and reuses a
pre-delete signed URL to verify that the old serving path is denied; it never
deletes only `storage.objects` metadata. See `docs/MEDIA_PIPELINE.md` for authorization,
cleanup, cache, and device-verification limits.

## Download and install the APK

When the **Build Android** run is green:

1. Open the run and download the **`sparrow-test-apk`** artifact.
2. Extract the ZIP. Install **`sparrow-test.apk`** on an Android test device and
   allow installation from that source when Android asks.
3. Optionally compare the APK with the included **`SHA256SUMS`** file.
4. Test sign-in/guest behavior, navigation/back stacks, feed boundaries, Reels
   playback, reporting, and media behavior on the device.

This is a **debug-signed test APK**, not a Play Store release. A different
signature on an already installed app can prevent an in-place update; use a
separate test installation and preserve any data you need before uninstalling.
The artifact is retained for 30 days. Failure diagnostics are retained for 14
days when available.

## Hosted repair record — 2026-12-18

The retained Sparrow project was repaired without reset or recreation:

| Run | Result and significance |
| --- | --- |
| [50244136853](https://github.com/nnemerem/Sparrow/actions/runs/50244136853) | **Success.** Disposed exactly one reviewed Auth account after backup upload and exact-ID/inventory rechecks. Verified zero Auth users, identities, sessions, and refresh tokens. Migration and APK jobs were skipped. |
| [50245739843](https://github.com/nnemerem/Sparrow/actions/runs/50245739843) | **Stopped on a real apply error.** Six of the original nine migrations committed before `20261218000001` failed because unqualified `uuid_generate_v4()` was not on the migration role's search path. The backup uploaded before mutation. Read-only audits established exactly 25 history rows and three pending files; no history repair was performed. |
| [50247385078](https://github.com/nnemerem/Sparrow/actions/runs/50247385078) | **Success.** Applied only the revised three-file recovery plan after fresh gates and another pre-apply backup upload. Hosted history reached 28/28; public Auth/Data API smoke, Flutter pub get, analysis, tests, release APK build, and artifact upload all passed. |

The UUID correction was limited to the still-pending saved-media migration:
`pg_catalog.gen_random_uuid()` is now explicit. Hosted metadata showed
`extensions.uuid_generate_v4()` and `pg_catalog.gen_random_uuid()`; the six
already-committed migration files were not edited. Fresh 28-version, original
19→28, hosted-like 25→28, production RLS/Data API, and restricted-search-path
insert tests passed locally.

Immediately after run `50247385078`, the hosted inventory was:

- 28 migration-history rows and no pending reviewed migration;
- 46 public tables, with RLS enabled on 46/46;
- every public application table empty except `public.monetization_catalog=22`;
- `auth.users=0`, Storage buckets=0, and Storage objects=0;
- no `avatars`, `posts`, `reels`, or `stories` Storage bucket.

The current completed-state re-audit additionally compares the exact reviewed
table set, RLS state, and `PUBLIC`/`anon`/`authenticated`/`service_role` SELECT
matrix in `ops/ci/reviewed-production-select-grants.json`. The reviewed local
matrix is 46 tables/46 RLS, with SELECT counts PUBLIC=0, anon=21,
authenticated=44, and service_role=46. Future tables or grant changes require
explicit review rather than silently broadening this allowlist.

The automatic push run
[50247385966](https://github.com/nnemerem/Sparrow/actions/runs/50247385966)
failed its public smoke at 07:21 before the authorized manual apply had run.
Its 401/`42501` was therefore a pre-apply result, not a regression from the
later successful run at the same commit.

### Hosted artifacts and verification limits

- `supabase-account-disposal-backup-50244136853` (artifact `17202179457`),
  expires **2026-12-19 06:59:29 UTC**. It contains sensitive Auth data, a public
  backup, and the exact disposal target. Download it securely before expiry if
  account recovery may be needed.
- `supabase-public-backup-50245739843` (artifact `17203676971`), expires
  **2026-12-25 07:12:08 UTC**: public schema/data before the initial apply.
- `supabase-public-backup-50247385078` (artifact `17204881599`), expires
  **2026-12-25 07:23:02 UTC**: public schema/data at the audited 25-version
  state before the final three migrations.
- `sparrow-test-apk` (artifact `17204873788`), 33,005,712 bytes, expires
  **2027-01-17 07:29:48 UTC**. GitHub reports artifact-ZIP digest
  `sha256:a5b38a26c346855058538d8282c6144d6916122f589b12d35d1bfd5d2b5c43c4`.
  This is not a substitute for checking the inner APK against `SHA256SUMS`.

The sandbox's raw-log and Azure artifact downloads repeatedly failed with EOF.
Consequently, hosted step results, artifact metadata, and GitHub-reported
digests were verified, but backup contents and APK bytes could not be
independently downloaded and inspected here. **No APK installation, emulator,
or physical-device test is claimed.** Local Flutter/Dart execution also remained
unavailable; the successful analyzer/test/build evidence is from the hosted
Flutter 3.50.3 job.

## Single Auth account disposal and recovery

`dispose_auth_account=true` in a manual **Build Android** dispatch is a separate
mutation and must be accompanied by `apply_migrations=false`. The reusable
workflow refuses to run unless all of these conditions hold:

1. Hosted history/statement hashes match the current reviewed baseline or the
   complete local migration set.
2. Exactly one Auth user exists; every public application table is empty except
   the exact 22-row fixed catalog; Storage objects are zero. Before the media
   migration, buckets must also be zero. After `20261218000007`, the exact five
   reviewed buckets, MIME/size limits, policies, and RLS must remain configured.
3. Auth, public, and Storage recovery dumps are non-empty and their artifact
   upload has succeeded. The exact UUID, inventory, and Storage configuration
   hash are then read again; any drift stops the run.
4. A guarded transaction through the CLI database role deletes only that UUID,
   rechecks the applicable Storage state, and verifies Auth users, identities,
   sessions, and refresh tokens are empty. This is not a Studio/Management API
   endpoint and does not require a service-role key in Flutter or Actions.

The hosted account has already been disposed, so the current zero-user state
will intentionally fail the exactly-one-user guard. This workflow is **not** a
project reset, public-data truncation, Storage deletion, or migration-apply
switch.

### Recovery procedure (not execution-tested)

1. Download the required artifact from its hosted run before the listed expiry;
   verify the actual retention date in GitHub. Store it encrypted/access-controlled,
   never in Git or Flutter, and delete it securely when recovery is no longer needed.
2. Preserve the current project and take a fresh backup before any restore work.
   Inspect the dump and `disposal-target.json` in an isolated staging project; do
   not blindly execute a data-only Auth dump against the retained production project.
3. Recreate identity/access through Supabase's supported server-side Admin API or a
   reviewed staging restore, then verify provider settings, identities, sessions,
   and application ownership. A service-role key, if used, must remain server-side
   and is not currently wired into these workflows.
4. Review and separately authorize any public-schema/data restore. Test sign-in,
   refresh, RLS ownership, and Storage behavior before considering recovery complete.

Hard deletion prevents the deleted account from refreshing sessions, but
already-issued stateless access JWTs cannot be retroactively invalidated and may
remain usable until their `exp`. No restore or JWT-revocation test has been run.

## Retired BookNest automation

The legacy Android probes/releases, library import/CDN jobs, desktop auto-release,
indiscriminate Actions-storage cleanup, and BookNest Edge Function deploy
templates were removed from the active workflow set. They targeted another project and could commit/push diagnostics or
mutate remote data. `supabase/config.toml` now names `sparrow`, and the current
Flutter app has no call sites for the legacy `booknest-api` Edge Function.

Those retired templates have no hosted success claim. The current Sparrow
hosted evidence and its limits are recorded above; none of it validates the old
BookNest project, credentials, or signing assets.
