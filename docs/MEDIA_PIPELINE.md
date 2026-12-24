# Media pipeline status

## Current implementation

Sparrow uploads media to **Supabase Storage** and stores the resulting URL with the relevant post, reel, story, message, or profile row. `lib/services/media_service.dart` only constructs Supabase Storage public URLs (or preserves an existing absolute URL); it does not upload to another provider.

The previous Cloudflare/Cloudinary compile-time provider options were removed. They rewrote URLs without uploading or synchronizing objects to those services, so they did not constitute working CDN integrations.

A generated public URL does not make an object public. The bucket must exist and its Storage policies must permit the intended read/write audience. Private-account media requires private buckets and authorized signed URLs; public URLs must not be used to bypass audience RLS.

## Verification required before media is called production-ready

- Confirm the `avatars`, `posts`, `reels`, and `stories` buckets exist with reviewed size/type limits and ownership/path policies.
- Test successful and denied uploads/downloads as owner, another authenticated user, and anonymous user.
- Verify failed uploads stop the parent create/update operation and show an error; test retry and orphaned-object cleanup.
- Verify playback, image loading, expiry, private-story/close-friends behavior, and low-bandwidth/device behavior.
- Add byte-level progress, resumable uploads, media validation, transcoding, and monitoring only with real implementations and tests.

Reel creation's stage indicator is operation progress, not byte-level transfer progress. Its cover is a creator-selected image, not a generated video thumbnail, and its trim control does not export a trimmed video.

## Future providers

Cloudflare R2/CDN, Cloudinary, signed-url delivery, transformations, and adaptive streaming are not currently implemented. They require a separately reviewed backend design, credentials, migration/synchronization plan, authorization tests, and device verification before being exposed in the app.
