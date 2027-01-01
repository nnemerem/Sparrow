import { randomUUID } from 'node:crypto';
import { mkdtemp, rm, stat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import express from 'express';
import { ConcurrencyLimiter } from './concurrency.js';
import { hashFile } from './file.js';
import { HttpError, asyncRoute, bearerToken, cors, errorHandler, requestContext } from './http.js';
import { createMediaTools, MediaProcessError } from './media.js';
import { createR2Storage } from './storage.js';
import {
  downloadSupabaseSource,
  uploadSupabaseTrim,
  verifyExtractionSource,
} from './source.js';
import {
  authenticate,
  canReadAudio,
  createServiceClient,
  createUserClient,
  getAsset,
  markAssetFailed,
  requireOwner,
} from './supabase.js';
import {
  assertProbeMatchesMime,
  assertRenderBudget,
  assertUuid,
  cleanFileName,
  parentTypes,
  parseSupabaseMediaReference,
  publicAsset,
  publicJob,
  validateReelTrim,
  validateRenderSettings,
  validateSha256,
  validateUpload,
} from './validation.js';

async function temporaryDirectory(task) {
  const directory = await mkdtemp(join(tmpdir(), 'sparrow-audio-'));
  try {
    return await task(directory);
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}

async function probeReelVideo(media, file, maxDurationSeconds, output = false) {
  try {
    return await media.probeVideo(file, maxDurationSeconds);
  } catch (error) {
    if (error instanceof MediaProcessError) {
      throw new HttpError(
        output ? 409 : 415,
        output ? 'invalid_trim_output' : 'invalid_video',
        output
          ? 'The processed video did not match the MP4 output contract.'
          : 'Choose a valid MP4/QuickTime video inside the source duration limit.',
      );
    }
    throw error;
  }
}

async function trimReelVideo(media, source, output, startMs, endMs) {
  try {
    await media.trimVideo(source, output, startMs, endMs);
  } catch (error) {
    if (error instanceof MediaProcessError) {
      throw new HttpError(422, 'trim_failed', 'The selected video range could not be exported. Try another range or format.');
    }
    throw error;
  }
}

async function updateAsset(service, assetId, ownerId, values) {
  const { data, error } = await service.from('audio_assets').update(values)
    .eq('id', assetId).eq('owner_id', ownerId).select('*').maybeSingle();
  if (error) throw error;
  if (!data) throw new HttpError(409, 'audio_state_changed', 'The audio asset changed; retry the request.');
  return data;
}

export function createAudioApp({
  config,
  storage = createR2Storage(config),
  media = createMediaTools(config),
  service = createServiceClient(config),
  userClientFactory = createUserClient,
  limiter = new ConcurrencyLimiter(config.renderConcurrency),
  sourceDownloader = downloadSupabaseSource,
  logger = console,
}) {
  const app = express();
  app.disable('x-powered-by');
  app.use(requestContext());
  app.use(cors(config));
  app.use(express.json({ limit: '32kb', strict: true }));
  app.use('/v1', (_req, res, next) => {
    res.setHeader('Cache-Control', 'private, no-store');
    next();
  });

  app.get('/health/live', (_req, res) => res.json({ status: 'ok' }));
  app.get('/health/ready', asyncRoute(async (_req, res) => {
    await storage.headBucket();
    const { error } = await service.from('profiles').select('id').limit(1);
    if (error) throw error;
    res.json({ status: 'ready', rubberband: true });
  }));

  app.use('/v1', asyncRoute(async (req, _res, next) => {
    const token = bearerToken(req);
    const auth = await authenticate(config, userClientFactory, token);
    req.audioUser = auth.user;
    req.audioClient = auth.client;
    req.audioToken = token;
    next();
  }));

  app.post('/v1/audio/uploads', asyncRoute(async (req, res) => {
    const input = validateUpload(req.body, config);
    const userId = req.audioUser.id;
    const assetId = randomUUID();
    const storageKey = `${userId}/${assetId}/original`;
    const { error } = await service.from('audio_assets').insert({
      id: assetId,
      owner_id: userId,
      kind: 'original',
      storage_key: storageKey,
      original_name: input.originalName,
      title: input.title,
      mime_type: input.mimeType,
      byte_size: input.byteSize,
      status: 'uploading',
    });
    if (error) throw error;
    try {
      const uploadUrl = await storage.presignUpload(storageKey, input.mimeType, config.signedUrlTtlSeconds);
      res.status(201).json({
        assetId,
        uploadUrl,
        expiresIn: config.signedUrlTtlSeconds,
        requiredHeaders: { 'Content-Type': input.mimeType },
      });
    } catch (error) {
      await service.from('audio_assets').delete().eq('id', assetId).eq('owner_id', userId);
      throw error;
    }
  }));

  app.post('/v1/audio/uploads/:assetId/complete', asyncRoute(async (req, res) => {
    const assetId = assertUuid(req.params.assetId, 'asset id');
    const expectedSha256 = validateSha256(req.body?.sha256);
    const declaredSize = req.body?.byteSize;
    if (!Number.isSafeInteger(declaredSize) || declaredSize < 1) {
      throw new HttpError(400, 'invalid_request', 'A positive byteSize is required.');
    }
    const result = await limiter.run(() => temporaryDirectory(async (directory) => {
      const userId = req.audioUser.id;
      const asset = await getAsset(service, assetId);
      requireOwner(asset, userId);
      if (asset.status === 'ready') return publicAsset(asset, true);
      if (asset.status !== 'uploading' || asset.kind !== 'original') {
        throw new HttpError(409, 'audio_state_changed', 'This upload is not awaiting completion.');
      }
      const file = join(directory, 'upload.audio');
      try {
        const downloaded = await storage.downloadToFile(asset.storage_key, file, config.maxUploadBytes);
        if (downloaded.byteSize !== declaredSize || downloaded.byteSize !== Number(asset.byte_size) ||
            downloaded.sha256 !== expectedSha256) {
          throw new HttpError(409, 'checksum_mismatch', 'The uploaded bytes, size, or SHA-256 did not match.');
        }
        const probe = await media.probe(file);
        assertProbeMatchesMime(probe, asset.mime_type);
        const waveform = await media.waveform(file, probe.durationMs);
        const ready = await updateAsset(service, assetId, userId, {
          status: 'ready',
          byte_size: downloaded.byteSize,
          sha256: downloaded.sha256,
          duration_ms: probe.durationMs,
          sample_rate: probe.sampleRate,
          channels: probe.channels,
          waveform,
          updated_at: new Date().toISOString(),
        });
        return publicAsset(ready, true);
      } catch (error) {
        await markAssetFailed(service, assetId, userId);
        throw error;
      }
    }));
    res.json({ asset: result });
  }));

  app.post('/v1/audio/assets/:assetId/playback', asyncRoute(async (req, res) => {
    const assetId = assertUuid(req.params.assetId, 'asset id');
    let parent = null;
    if (req.body?.parentType !== undefined || req.body?.parentId !== undefined) {
      if (!parentTypes.includes(req.body?.parentType)) {
        throw new HttpError(400, 'invalid_parent', 'Unknown audio parent type.');
      }
      parent = {
        type: req.body.parentType,
        id: assertUuid(req.body.parentId, 'parent id'),
      };
    }
    if (!await canReadAudio(req.audioClient, assetId, parent)) {
      throw new HttpError(403, 'audio_access_denied', 'You do not have access to this audio.');
    }
    const asset = await getAsset(service, assetId);
    if (asset.status !== 'ready') {
      throw new HttpError(409, 'audio_not_ready', 'Audio is not ready for playback.');
    }
    const purpose = req.body?.purpose ?? 'preview';
    if (!['preview', 'download'].includes(purpose)) {
      throw new HttpError(400, 'invalid_purpose', 'Unknown playback purpose.');
    }
    const downloadName = purpose === 'download' ? cleanFileName(asset.original_name) : null;
    const url = await storage.presignDownload(asset.storage_key, config.signedUrlTtlSeconds, downloadName);
    res.json({
      url,
      expiresIn: config.signedUrlTtlSeconds,
      asset: publicAsset(asset, true),
    });
  }));

  app.post('/v1/audio/assets/:assetId/render', asyncRoute(async (req, res) => {
    const assetId = assertUuid(req.params.assetId, 'asset id');
    const asset = await getAsset(service, assetId);
    requireOwner(asset, req.audioUser.id);
    if (asset.status !== 'ready' || !asset.duration_ms) {
      throw new HttpError(409, 'audio_not_ready', 'The source audio is not available for rendering.');
    }
    const settings = validateRenderSettings(req.body?.settings, asset.duration_ms);
    assertRenderBudget(settings, config);
    const { data, error } = await service.from('audio_render_jobs').insert({
      asset_id: assetId,
      owner_id: req.audioUser.id,
      settings,
      status: 'queued',
    }).select('*').single();
    if (error) throw error;
    res.status(202).json({ job: publicJob(data) });
  }));

  app.get('/v1/audio/render-jobs/:jobId', asyncRoute(async (req, res) => {
    const jobId = assertUuid(req.params.jobId, 'job id');
    const { data, error } = await service.from('audio_render_jobs').select('*')
      .eq('id', jobId).eq('owner_id', req.audioUser.id).maybeSingle();
    if (error) throw error;
    if (!data) throw new HttpError(404, 'render_job_not_found', 'Render job not found.');
    res.json({ job: publicJob(data) });
  }));

  app.post('/v1/audio/extractions', asyncRoute(async (req, res) => {
    const userId = req.audioUser.id;
    const reference = await verifyExtractionSource(req.audioClient, userId, req.body);
    const assetId = randomUUID();
    const storageKey = `${userId}/${assetId}/extracted`;
    const originalName = `${reference.bucket}-audio.wav`;
    const { error } = await service.from('audio_assets').insert({
      id: assetId,
      owner_id: userId,
      kind: 'extracted',
      storage_key: storageKey,
      original_name: originalName,
      title: 'Extracted audio',
      mime_type: 'audio/wav',
      status: 'processing',
      edit_settings: { source: 'supabase-private-media' },
    });
    if (error) throw error;

    const result = await limiter.run(() => temporaryDirectory(async (directory) => {
      try {
        const source = join(directory, 'source.media');
        const output = join(directory, 'extracted.wav');
        await downloadSupabaseSource(req.audioClient, config, reference, source);
        await media.extract(source, output);
        const probe = await media.probe(output);
        assertProbeMatchesMime(probe, 'audio/wav');
        const waveform = await media.waveform(output, probe.durationMs);
        const outputStat = await stat(output);
        if (outputStat.size > config.maxRenderBytes) {
          throw new HttpError(413, 'render_too_large', 'The extracted WAV exceeds the size limit.');
        }
        const byteSize = await storage.uploadFile(storageKey, output, 'audio/wav');
        const hash = await hashFile(output);
        const ready = await updateAsset(service, assetId, userId, {
          status: 'ready',
          byte_size: byteSize,
          sha256: hash,
          duration_ms: probe.durationMs,
          sample_rate: probe.sampleRate,
          channels: probe.channels,
          waveform,
          updated_at: new Date().toISOString(),
        });
        return publicAsset(ready, true);
      } catch (error) {
        await markAssetFailed(service, assetId, userId);
        throw error;
      }
    }));
    res.status(201).json({ asset: result });
  }));

  app.post('/v1/reels/trims', asyncRoute(async (req, res) => {
    const userId = req.audioUser.id;
    const reference = parseSupabaseMediaReference(req.body?.mediaReference, userId, 'trim videos');
    if (reference.bucket !== 'reels') {
      throw new HttpError(400, 'invalid_source', 'Only a private Reel video can be trimmed.');
    }
    const range = validateReelTrim(req.body, config);
    if (range.outputObjectId === reference.objectId.toLowerCase()) {
      throw new HttpError(400, 'invalid_output', 'The trimmed object must have a new path.');
    }
    const outputReference = Object.freeze({
      bucket: 'reels',
      path: `${reference.ownerId}/${reference.parentId}/${range.outputObjectId}`,
    });

    const mediaResult = await limiter.run(() => temporaryDirectory(async (directory) => {
      const source = join(directory, 'source.video');
      const output = join(directory, 'trimmed.mp4');
      await sourceDownloader(req.audioClient, config, reference, source, {
        maxBytes: config.maxReelBytes,
        sizeErrorCode: 'reel_too_large',
      });
      const sourceProbe = await probeReelVideo(media, source, config.maxReelSourceDurationSeconds);
      // Player and container clocks can differ by a few milliseconds. Clamp
      // only that small tail difference; larger ranges are rejected outright.
      if (range.startMs >= sourceProbe.durationMs || range.endMs > sourceProbe.durationMs + 100) {
        throw new HttpError(400, 'invalid_range', 'The trim range must be inside the source video.');
      }
      const endMs = Math.min(range.endMs, sourceProbe.durationMs);
      const expectedDurationMs = endMs - range.startMs;
      if (expectedDurationMs < 100) {
        throw new HttpError(400, 'invalid_range', 'The trim range must be at least 100 ms.');
      }

      await trimReelVideo(media, source, output, range.startMs, endMs);
      const outputProbe = await probeReelVideo(media, output, config.maxReelSourceDurationSeconds, true);
      const maxOutputMs = config.maxReelDurationSeconds * 1000 + 250;
      if (outputProbe.codecName !== 'h264' || outputProbe.pixelFormat !== 'yuv420p' ||
          !outputProbe.formatName.includes('mp4') ||
          (outputProbe.audioCodecName && outputProbe.audioCodecName !== 'aac') ||
          outputProbe.width % 2 !== 0 || outputProbe.height % 2 !== 0 ||
          outputProbe.width > 1080 || outputProbe.height > 1920) {
        throw new HttpError(409, 'invalid_trim_output', 'The processed video did not match the MP4 output contract.');
      }
      if (outputProbe.durationMs > maxOutputMs ||
          Math.abs(outputProbe.durationMs - expectedDurationMs) > 500) {
        throw new HttpError(409, 'trim_duration_mismatch', 'The processed video duration did not match the selected range.');
      }
      const outputStat = await stat(output);
      if (outputStat.size < 1 || outputStat.size > config.maxReelBytes) {
        throw new HttpError(413, 'reel_too_large', 'The trimmed video exceeds the configured Reel size limit.');
      }
      const sha256 = await hashFile(output);
      const byteSize = await uploadSupabaseTrim(req.audioClient, outputReference, output);
      if (byteSize !== outputStat.size) {
        throw new HttpError(409, 'size_mismatch', 'The uploaded video size did not match the processed file.');
      }
      return {
        bucket: outputReference.bucket,
        path: outputReference.path,
        reference: `supabase://${outputReference.bucket}/${outputReference.path}`,
        mimeType: 'video/mp4',
        byteSize,
        sha256,
        durationMs: outputProbe.durationMs,
      };
    }));
    res.status(201).json({ media: mediaResult });
  }));

  app.delete('/v1/audio/assets/:assetId', asyncRoute(async (req, res) => {
    const assetId = assertUuid(req.params.assetId, 'asset id');
    const asset = await getAsset(service, assetId);
    requireOwner(asset, req.audioUser.id);
    const { count, error } = await service.from('audio_asset_links')
      .select('*', { count: 'exact', head: true }).eq('asset_id', assetId);
    if (error) throw error;
    if ((count ?? 0) > 0) {
      throw new HttpError(409, 'audio_in_use', 'Detach this audio from its posts, reels, stories, or messages first.');
    }
    if (asset.status !== 'deleted') {
      await updateAsset(service, assetId, req.audioUser.id, {
        status: 'deleted', visibility: 'private', updated_at: new Date().toISOString(),
      });
    }
    // Tombstone first: a failed R2 delete therefore fails closed. Retrying the
    // same request still attempts physical deletion after the metadata update.
    await storage.delete(asset.storage_key);
    res.sendStatus(204);
  }));

  app.post('/v1/audio/assets/:assetId/sharing', asyncRoute(async (req, res) => {
    const assetId = assertUuid(req.params.assetId, 'asset id');
    const reusable = req.body?.reusable;
    const rightsConfirmed = req.body?.rightsConfirmed;
    if (typeof reusable !== 'boolean' || typeof rightsConfirmed !== 'boolean') {
      throw new HttpError(400, 'invalid_sharing', 'reusable and rightsConfirmed booleans are required.');
    }
    if (reusable && !rightsConfirmed) {
      throw new HttpError(
        400,
        'rights_confirmation_required',
        'Confirm that you own this audio or have permission to share it.',
      );
    }
    const asset = await getAsset(service, assetId);
    requireOwner(asset, req.audioUser.id);
    if (asset.status !== 'ready') {
      throw new HttpError(409, 'audio_not_ready', 'Only ready audio can be shared.');
    }
    // The user-scoped RPC rechecks ownership, ready state, and attestation in
    // the database. The service role never directly publishes on a client's behalf.
    const { error } = await req.audioClient.rpc('sparrow_set_audio_reusable', {
      p_asset_id: assetId,
      p_reusable: reusable,
      p_rights_confirmed: rightsConfirmed,
    });
    if (error) {
      throw new HttpError(403, 'sharing_denied', 'The audio sharing change was not authorized.');
    }
    const updated = await getAsset(service, assetId);
    res.json({ asset: publicAsset(updated, true) });
  }));

  app.use((_req, _res, next) => next(new HttpError(404, 'not_found', 'Audio endpoint not found.')));
  app.use(errorHandler(logger));
  return app;
}
