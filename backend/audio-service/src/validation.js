import { HttpError } from './http.js';

export const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
export const channelModes = Object.freeze(['stereo', 'mono_left', 'mono_right', 'left_minus_right', 'mono']);
export const parentTypes = Object.freeze(['post', 'reel', 'story', 'message']);

const mimeExtensions = Object.freeze({
  'audio/mpeg': 'mp3',
  'audio/mp3': 'mp3',
  'audio/wav': 'wav',
  'audio/x-wav': 'wav',
  'audio/wave': 'wav',
  'audio/ogg': 'ogg',
  'application/ogg': 'ogg',
  'audio/flac': 'flac',
  'audio/x-flac': 'flac',
  'audio/mp4': 'm4a',
  'audio/m4a': 'm4a',
  'audio/x-m4a': 'm4a',
  'audio/aac': 'aac',
});

export const canonicalMime = Object.freeze({
  mp3: 'audio/mpeg',
  wav: 'audio/wav',
  ogg: 'audio/ogg',
  flac: 'audio/flac',
  m4a: 'audio/mp4',
  aac: 'audio/aac',
});

const invalid = (message, code = 'invalid_request') => new HttpError(400, code, message);

export function assertUuid(value, label = 'id') {
  if (typeof value !== 'string' || !uuidPattern.test(value)) {
    throw invalid(`A valid ${label} is required.`);
  }
  return value.toLowerCase();
}

export function cleanFileName(value) {
  if (typeof value !== 'string') throw invalid('A file name is required.');
  // Strip path components and controls; the name is metadata, never a path.
  const name = value.split(/[\\/]/).pop().replace(/[\u0000-\u001f\u007f]/g, '').trim();
  if (!name || name.length > 255 || name === '.' || name === '..') {
    throw invalid('The file name must contain 1 to 255 safe characters.');
  }
  return name;
}

export function validateUpload(body, config) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw invalid('A JSON body is required.');
  const originalName = cleanFileName(body.fileName);
  const extension = originalName.includes('.') ? originalName.split('.').pop().toLowerCase() : '';
  const declaredMime = typeof body.contentType === 'string' ? body.contentType.split(';')[0].trim().toLowerCase() : '';
  const mimeExtension = mimeExtensions[declaredMime];
  if (!mimeExtension || mimeExtension !== extension) {
    throw new HttpError(415, 'unsupported_audio_format', 'Use an MP3, WAV, OGG, FLAC, M4A, or AAC audio file.');
  }
  const byteSize = body.byteSize;
  if (!Number.isSafeInteger(byteSize) || byteSize < 1 || byteSize > config.maxUploadBytes) {
    throw invalid(`Audio size must be from 1 byte to ${config.maxUploadBytes} bytes.`, 'audio_too_large');
  }
  const title = typeof body.title === 'string' && body.title.trim() ? body.title.trim() : originalName.replace(/\.[^.]+$/, '');
  if (title.length > 255) throw invalid('The title must not exceed 255 characters.');
  return {
    originalName,
    title,
    byteSize,
    mimeType: canonicalMime[extension],
  };
}

export function validateSha256(value) {
  if (typeof value !== 'string' || !/^[0-9a-f]{64}$/.test(value)) {
    throw invalid('A lowercase SHA-256 hex digest is required.', 'invalid_checksum');
  }
  return value;
}

export function validateRenderSettings(value, durationMs) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw invalid('Render settings are required.');
  const speed = value.speed;
  const pitchSemitones = value.pitchSemitones;
  if (typeof speed !== 'number' || !Number.isFinite(speed) || speed < 0.5 || speed > 2) {
    throw invalid('Speed must be from 0.50x to 2.00x.', 'invalid_speed');
  }
  if (typeof pitchSemitones !== 'number' || !Number.isFinite(pitchSemitones) || pitchSemitones < -12 || pitchSemitones > 12) {
    throw invalid('Pitch must be from -12 to +12 semitones.', 'invalid_pitch');
  }
  if (!channelModes.includes(value.channelMode)) throw invalid('Unknown channel mode.', 'invalid_channel_mode');
  if (value.format !== 'wav') throw invalid('Only WAV export is supported.', 'invalid_format');
  if (!Number.isSafeInteger(durationMs) || durationMs <= 0) throw invalid('The source duration is unavailable.', 'invalid_source');

  const range = value.range ?? 'full';
  if (!['full', 'loop'].includes(range)) throw invalid('Unknown export range.');
  let startMs = 0;
  let endMs = durationMs;
  if (range === 'loop') {
    startMs = value.startMs;
    endMs = value.endMs;
    if (!Number.isSafeInteger(startMs) || !Number.isSafeInteger(endMs) ||
        startMs < 0 || endMs > durationMs || endMs - startMs < 100) {
      throw invalid('The A/B export range must be at least 100 ms inside the source.', 'invalid_range');
    }
  }
  return Object.freeze({
    speed: Math.round(speed * 10000) / 10000,
    pitchSemitones: Math.round(pitchSemitones * 100) / 100,
    channelMode: value.channelMode,
    format: 'wav',
    range,
    startMs,
    endMs,
  });
}

export function assertRenderBudget(settings, config) {
  const outputMs = (settings.endMs - settings.startMs) / settings.speed;
  const channels = settings.channelMode === 'stereo' ? 2 : 1;
  const estimatedBytes = Math.ceil(outputMs / 1000 * 48000 * channels * 3) + 4096;
  if (estimatedBytes > config.maxRenderBytes) {
    throw new HttpError(413, 'render_too_large', 'This render exceeds the configured WAV size limit.');
  }
}

export function validateReelTrim(body, config) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw invalid('A JSON body is required.');
  const outputObjectId = assertUuid(body.outputObjectId, 'output object id');
  const { startMs, endMs } = body;
  const maxDurationMs = config.maxReelDurationSeconds * 1000;
  if (!Number.isSafeInteger(startMs) || !Number.isSafeInteger(endMs) ||
      startMs < 0 || endMs <= startMs || endMs - startMs < 100 ||
      endMs - startMs > maxDurationMs) {
    throw invalid(`The trim range must be 100 ms to ${config.maxReelDurationSeconds} seconds.`, 'invalid_range');
  }
  return Object.freeze({ outputObjectId, startMs, endMs });
}

export function parseSupabaseMediaReference(value, userId, action = 'extract audio') {
  if (typeof value !== 'string') throw invalid('A Sparrow media reference is required.');
  const match = /^supabase:\/\/(posts|reels|stories)\/([0-9a-f-]+)\/([0-9a-f-]+)\/([0-9a-f-]+)$/i.exec(value);
  if (!match) throw invalid(`Only current private Sparrow video references can be used to ${action}.`);
  const [, bucket, ownerId, parentId, objectId] = match;
  for (const [label, id] of [['owner', ownerId], ['parent', parentId], ['object', objectId]]) {
    assertUuid(id, label);
  }
  if (ownerId.toLowerCase() !== userId.toLowerCase()) {
    throw new HttpError(403, 'not_media_owner', `You can ${action} only from your own media.`);
  }
  return { bucket, ownerId, parentId, objectId, path: `${ownerId}/${parentId}/${objectId}` };
}

export function assertProbeMatchesMime(probe, mimeType) {
  const codec = probe.codecName ?? '';
  const format = probe.formatName ?? '';
  const matches = {
    'audio/mpeg': codec === 'mp3' && format.includes('mp3'),
    'audio/wav': codec.startsWith('pcm_') && format.includes('wav'),
    'audio/ogg': ['vorbis', 'opus'].includes(codec) && format.includes('ogg'),
    'audio/flac': codec === 'flac' && format.includes('flac'),
    'audio/mp4': codec === 'aac' && /mov|mp4|m4a/.test(format),
    'audio/aac': codec === 'aac' && format.includes('aac'),
  };
  if (!matches[mimeType]) {
    throw new HttpError(415, 'audio_content_mismatch', 'The decoded audio does not match its declared format.');
  }
}

export function publicAsset(row, includeWaveform = false) {
  const asset = {
    id: row.id,
    ownerId: row.owner_id,
    sourceAssetId: row.source_asset_id,
    kind: row.kind,
    originalName: row.original_name,
    title: row.title,
    mimeType: row.mime_type,
    byteSize: Number(row.byte_size),
    sha256: row.sha256,
    durationMs: row.duration_ms,
    sampleRate: row.sample_rate,
    channels: row.channels,
    editSettings: row.edit_settings,
    status: row.status,
    visibility: row.visibility,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
  if (includeWaveform) asset.waveform = row.waveform;
  return asset;
}

export function publicJob(row) {
  return {
    id: row.id,
    assetId: row.asset_id,
    resultAssetId: row.result_asset_id,
    settings: row.settings,
    status: row.status,
    errorCode: row.error_code,
    attempts: row.attempts,
    createdAt: row.created_at,
    startedAt: row.started_at,
    finishedAt: row.finished_at,
  };
}
