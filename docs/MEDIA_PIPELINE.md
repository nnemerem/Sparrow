# Media pipeline

## Hosted design

Sparrow uses the configured Supabase project for Auth, Data API, and Storage. It does not emulate another storage provider or rewrite URLs without uploading bytes.

| Bucket | Visibility | Per-object limit | Allowed content |
| --- | --- | ---: | --- |
| `avatars` | public | 5 MiB | JPEG, PNG, WebP |
| `posts` | private | 50 MiB | JPEG, PNG, WebP, MP4, QuickTime |
| `reels` | private | 100 MiB | JPEG, PNG, WebP, MP4, QuickTime |
| `stories` | private | 50 MiB | JPEG, PNG, WebP, MP4, QuickTime |
| `chat` | private | 25 MiB | JPEG, PNG, WebP, MP4, QuickTime |

`supabase/migrations/20261218000007_private_media_storage.sql` creates or corrects these buckets and installs Storage RLS policies. Public avatar URLs are used only for `avatars`. New post, reel, story, and message rows store references such as `supabase://posts/<owner-uuid>/<post-uuid>/<object-uuid>` instead of public URLs.

The app validates file signatures rather than trusting a filename or picker MIME value. Unsupported input is rejected instead of being relabeled as JPEG or MP4. This is validation, not transcoding: AVI, MKV, HEIC, GIF, and other formats must be converted before upload. Reel trim controls still do not export a trimmed video, and reel covers remain creator-selected images rather than generated thumbnails.

## Authorization and playback

- Upload paths contain the authenticated owner ID, parent row ID, and a random object ID. Clients use immutable paths with `upsert=false`; there is no Storage UPDATE policy.
- An owner can upload and read a valid unreferenced staged object before inserting its parent row. Once a parent references the object, the owner must pass the same published-media checks as other viewers; staging never bypasses Story expiry or chat participation.
- A different user or anonymous request requires the saved parent row to reference the exact object. Posts/reels also require the existing account-audience predicate. Stories independently require a valid audience and an unexpired row. Chat requires the exact message and conversation participation.
- Private-account follower and block changes therefore affect subsequent signed-url requests. Close Friends and chat media are never made public.
- `MediaService` requests signed URLs valid for at most five minutes. Its memory cache refreshes 30 seconds before expiry, is partitioned by user and optional deadline, and is cleared on sign-out. Clearing also invalidates in-flight signing completions so they cannot repopulate the old user's cache. Story requests cap the lifetime to `expires_at`.
- Private images use Flutter's in-memory network image path, not `cached_network_image`'s disk cache. Video controllers are created only after signed-url resolution. Public avatars and unrelated external HTTP(S) images retain their previous behavior.
- Unambiguous legacy Supabase URLs with the new UUID path shape are normalized by the migration and can also be parsed by the client. Ambiguous legacy private paths fail closed rather than being guessed into an authorized object.

A signed URL is a bearer credential until it expires. Revoking a follow, friendship, block state, account audience, or story can take up to the signed URL's remaining lifetime to affect an already-issued URL. Already downloaded bytes and operating-system/player caches cannot be recalled. New signed-url requests are denied immediately by Storage RLS. Expiry during continuous playback and platform cache behavior still require real-device verification.

## Failure handling and cleanup

Upload or parent-insert failure stops publication and shows an error. Composers attempt to delete objects already staged only when failure happened before the parent write was attempted, and report cleanup failure instead of claiming it succeeded. Once a parent write has been attempted, an error retains the objects because a lost response cannot prove whether the row committed; a later local-draft or timestamp error likewise never deletes attached media. Profile replacement removes the previous owner-scoped avatar only after the profile update succeeds, and retains a newly uploaded avatar after an ambiguous update attempt.

Cleanup is best effort and deliberately favors retaining a possible orphan over deleting referenced content. Process death, network loss, a rejected parent write, or a crashed device can still leave staged orphans; an automatic lifecycle/janitor, resumable upload, byte-level transfer progress, transcoding, adaptive streaming, and monitoring are not implemented. Reel creation's stage indicator is operation progress, not byte-level progress.

## Verification

`supabase/tests/private_media_storage_test.mjs` executes the migration with PostgreSQL RLS and covers owner/other/anonymous boundaries, actual staging-policy reads, exact parent references, private accounts, blocks, expired stories (including the owner), Close Friends, chat participation/removal, immutable updates, and deletion.

`ops/ci/supabase-hosted-media-test.py` is an **empty-project acceptance test**. It refuses to run when Auth users, application data, Storage objects, or unexpected buckets already exist. For an approved empty project it:

1. Creates random temporary users through real Auth signup and confirms only those users.
2. Exercises real Storage upload/sign/download/delete and Data API insert endpoints as owner, another user, an outsider, and anonymous.
3. Checks public avatars, posts, private-account/follow/block changes, reels, public/expired/Close Friends stories, chat participants, MIME denial, immutable overwrites, and owner deletion.
4. Removes temporary parent references, downloads each object, deletes it through the owner-authorized Storage API, and requires an exact-name delete response, absent API listing/metadata, denied signing, and denial of the same pre-delete signed URL. It then deletes temporary users and requires the original inventory counts to match exactly. Failed object cleanup retains the temporary Auth identities for manual review rather than stranding bytes; direct SQL deletion of `storage.objects` is forbidden.

The migration workflow gates exact bucket visibility, size/MIME limits, Storage RLS, object counts, and the reviewed policy set before backup, again immediately before apply, and after migration. Before apply it uploads both public/data and Storage configuration recovery dumps. Auth disposal has a separate `--allow-empty` Storage gate: it accepts the historical zero-bucket/zero-policy pre-media state or the exact post-media configuration, always requiring zero objects and enabled RLS; it never deletes the reviewed buckets as part of account disposal. Disposal also hashes and transactionally rechecks the reviewed bucket/policy/RLS state.

The hosted deletion checks are Storage API/serving-path evidence, not direct inspection of a provider's physical disk or a guarantee about every external cache. They must actually run against the hosted project before being claimed as evidence.

These checks do not prove physical-device installation, image decoding, video playback, playback after URL expiry, low-bandwidth behavior, or platform cache behavior. Those checks and a downloadable APK remain separate release gates; a successful build or policy test is not device proof and is not by itself a production-readiness claim.

## Other providers

Cloudflare R2/CDN, Cloudinary, transformations, and adaptive streaming are not implemented. They would require a separately reviewed backend design, credentials, migration/synchronization plan, authorization tests, and device verification before being exposed in the app.
