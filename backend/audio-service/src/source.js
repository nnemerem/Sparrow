import { createWriteStream } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { Readable, Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { HttpError } from './http.js';
import { assertUuid, parseSupabaseMediaReference, parentTypes } from './validation.js';

const parentConfig = Object.freeze({
  post: { table: 'posts', bucket: 'posts', columns: 'id,user_id,media' },
  reel: { table: 'reels', bucket: 'reels', columns: 'id,user_id,video_url' },
  story: { table: 'stories', bucket: 'stories', columns: 'id,user_id,media_url' },
});

export async function verifyExtractionSource(client, userId, body) {
  const reference = parseSupabaseMediaReference(body?.mediaReference, userId);
  const hasParentType = body?.parentType !== undefined;
  const hasParentId = body?.parentId !== undefined;
  if (hasParentType !== hasParentId) {
    throw new HttpError(400, 'invalid_request', 'parentType and parentId must be supplied together.');
  }
  if (!hasParentType) return reference; // Owner-staged upload; Storage RLS is checked below.
  if (!['post', 'reel', 'story'].includes(body.parentType) || !parentTypes.includes(body.parentType)) {
    throw new HttpError(400, 'invalid_parent', 'Audio can be extracted from a post, reel, or story.');
  }
  const parentId = assertUuid(body.parentId, 'parent id');
  const expected = parentConfig[body.parentType];
  if (reference.bucket !== expected.bucket || reference.parentId !== parentId) {
    throw new HttpError(403, 'media_parent_mismatch', 'The media reference does not belong to that parent.');
  }

  const { data: parent, error } = await client.from(expected.table)
    .select(expected.columns).eq('id', parentId).eq('user_id', userId).maybeSingle();
  if (error) throw error;
  if (!parent) throw new HttpError(403, 'not_media_owner', 'Parent media was not found or is not owned by you.');
  const matches = body.parentType === 'post'
    ? Array.isArray(parent.media) && parent.media.some((item) =>
        item && typeof item === 'object' && item.url === body.mediaReference && item.type === 'video')
    : body.parentType === 'reel'
      ? parent.video_url === body.mediaReference
      : parent.media_url === body.mediaReference;
  if (!matches) throw new HttpError(403, 'media_parent_mismatch', 'The exact parent does not reference this media.');
  return reference;
}

export async function downloadSupabaseSource(client, config, reference, destination, options = {}) {
  const maxBytes = options.maxBytes ?? config.maxUploadBytes;
  const sizeErrorCode = options.sizeErrorCode ?? 'audio_too_large';
  const { data, error } = await client.storage.from(reference.bucket).createSignedUrl(reference.path, 300);
  if (error || !data?.signedUrl) {
    throw new HttpError(403, 'source_not_authorized', 'The source media is not available to this account.');
  }
  let url;
  try {
    url = new URL(data.signedUrl);
  } catch {
    throw new HttpError(502, 'invalid_source_url', 'Storage returned an invalid source URL.');
  }
  // The URL comes from our configured Supabase project, never directly from
  // the request. This prevents arbitrary-url SSRF through the extraction API.
  if (url.origin !== config.supabaseUrl || !url.pathname.startsWith('/storage/v1/object/sign/')) {
    throw new HttpError(502, 'invalid_source_url', 'Storage returned an unexpected source URL.');
  }

  let response;
  try {
    response = await fetch(url, {
      redirect: 'error',
      signal: AbortSignal.timeout(60000),
      headers: { Accept: 'video/*,audio/*,application/octet-stream' },
    });
  } catch {
    throw new HttpError(502, 'source_download_failed', 'The source media could not be downloaded.');
  }
  if (!response.ok || !response.body) {
    throw new HttpError(502, 'source_download_failed', 'The source media could not be downloaded.');
  }
  const declared = Number(response.headers.get('content-length') ?? 0);
  if (declared > maxBytes) {
    throw new HttpError(413, sizeErrorCode, 'The source media exceeds the size limit.');
  }
  let total = 0;
  const meter = new Transform({
    transform(chunk, _encoding, callback) {
      total += chunk.length;
      if (total > maxBytes) {
        callback(new HttpError(413, sizeErrorCode, 'The source media exceeds the size limit.'));
        return;
      }
      callback(null, chunk);
    },
  });
  try {
    await pipeline(Readable.fromWeb(response.body), meter, createWriteStream(destination, { flags: 'wx' }));
  } catch (error) {
    if (error instanceof HttpError) throw error;
    throw new HttpError(502, 'source_download_failed', 'The source media download was interrupted.');
  }
  if (total === 0 || (declared > 0 && total !== declared)) {
    throw new HttpError(502, 'source_download_failed', 'The source media size did not match.');
  }
  return total;
}

/// Uploads through the bearer user's Storage client so bucket RLS remains the
/// final authorization boundary. The bounded MP4 is buffered only after its
/// size has been checked; service-role Storage credentials are never used.
export async function uploadSupabaseTrim(client, reference, file) {
  const bytes = await readFile(file);
  if (bytes.length === 0) {
    throw new HttpError(409, 'empty_trim', 'FFmpeg produced an empty video.');
  }
  const { data, error } = await client.storage.from(reference.bucket).upload(
    reference.path,
    bytes,
    { contentType: 'video/mp4', upsert: false },
  );
  if (error) {
    throw new HttpError(403, 'trim_upload_denied', 'The trimmed video upload was not authorized.');
  }
  if (data?.path !== reference.path) {
    throw new HttpError(502, 'trim_upload_unconfirmed', 'Storage did not confirm the trimmed video path.');
  }
  return bytes.length;
}
