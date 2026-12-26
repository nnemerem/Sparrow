import { randomUUID } from 'node:crypto';
import { mkdtemp, rm, stat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { hashFile } from './file.js';
import { HttpError } from './http.js';
import { getAsset, markAssetFailed } from './supabase.js';
import {
  assertProbeMatchesMime,
  assertRenderBudget,
  publicAsset,
  validateRenderSettings,
} from './validation.js';

async function updateRow(service, table, id, ownerId, values) {
  const { data, error } = await service.from(table).update(values)
    .eq('id', id).eq('owner_id', ownerId).select('*').maybeSingle();
  if (error) throw error;
  if (!data) throw new HttpError(409, 'job_state_changed', 'The render job changed while processing.');
  return data;
}

async function processJob(job, { config, storage, media, service }) {
  const source = await getAsset(service, job.asset_id);
  if (source.owner_id !== job.owner_id || source.status !== 'ready') {
    throw new HttpError(409, 'source_not_ready', 'The render source is no longer available.');
  }
  let resultId = null;
  const heartbeat = setInterval(() => {
    service.from('audio_render_jobs').update({ heartbeat_at: new Date().toISOString() })
      .eq('id', job.id).eq('status', 'processing').then(({ error }) => {
        if (error) console.error(JSON.stringify({ level: 'error', jobId: job.id, code: 'heartbeat_failed' }));
      });
  }, 15000);

  try {
    return await (async () => {
      const directory = await mkdtemp(join(tmpdir(), 'sparrow-render-'));
      try {
        // Re-probe the authoritative bytes; client-declared duration is never
        // trusted for filter ranges or output budgeting.
        const input = join(directory, 'source.audio');
        const output = join(directory, 'render.wav');
        await storage.downloadToFile(source.storage_key, input, config.maxRenderBytes);
        const sourceProbe = await media.probe(input);
        const settings = validateRenderSettings(job.settings, sourceProbe.durationMs);
        assertRenderBudget(settings, config);
        await media.render(input, output, settings, sourceProbe.channels);
        const outputProbe = await media.probe(output, config.maxDurationSeconds * 2);
        assertProbeMatchesMime(outputProbe, 'audio/wav');
        const outputStat = await stat(output);
        if (outputStat.size > config.maxRenderBytes) {
          throw new HttpError(413, 'render_too_large', 'The rendered WAV exceeds the size limit.');
        }
        const waveform = await media.waveform(output, outputProbe.durationMs);

        resultId = randomUUID();
        const storageKey = `${job.owner_id}/${resultId}/render`;
        const baseName = source.original_name.replace(/\.[^.]+$/, '').slice(0, 220) || 'audio';
        const { error } = await service.from('audio_assets').insert({
          id: resultId,
          owner_id: job.owner_id,
          source_asset_id: source.id,
          kind: 'render',
          storage_key: storageKey,
          original_name: `${baseName}-edited.wav`,
          title: `${source.title.slice(0, 220)} (edited)`,
          mime_type: 'audio/wav',
          status: 'processing',
          edit_settings: settings,
        });
        if (error) throw error;

        const byteSize = await storage.uploadFile(storageKey, output, 'audio/wav');
        const sha256 = await hashFile(output);
        const ready = await updateRow(service, 'audio_assets', resultId, job.owner_id, {
          status: 'ready',
          byte_size: byteSize,
          sha256,
          duration_ms: outputProbe.durationMs,
          sample_rate: outputProbe.sampleRate,
          channels: outputProbe.channels,
          waveform,
          updated_at: new Date().toISOString(),
        });
        await updateRow(service, 'audio_render_jobs', job.id, job.owner_id, {
          status: 'ready',
          result_asset_id: resultId,
          heartbeat_at: new Date().toISOString(),
          finished_at: new Date().toISOString(),
          error_code: null,
        });
        return publicAsset(ready, true);
      } finally {
        await rm(directory, { recursive: true, force: true });
      }
    })();
  } catch (error) {
    if (resultId) await markAssetFailed(service, resultId, job.owner_id);
    const allowedCodes = new Set([
      'invalid_audio', 'invalid_range', 'media_timeout', 'audio_too_large',
      'render_too_large', 'rubberband_unavailable', 'source_not_ready',
    ]);
    const code = allowedCodes.has(error.code) ? error.code : 'render_failed';
    await service.from('audio_render_jobs').update({
      status: 'failed', error_code: code,
      heartbeat_at: new Date().toISOString(), finished_at: new Date().toISOString(),
    }).eq('id', job.id).eq('owner_id', job.owner_id);
    throw error;
  } finally {
    clearInterval(heartbeat);
  }
}

export function startAudioWorker({ config, storage, media, service, limiter, logger = console }) {
  let stopped = false;
  let polling = false;
  let active = 0;

  const poll = async () => {
    if (stopped || polling) return;
    polling = true;
    try {
      while (!stopped && active < config.renderConcurrency && limiter.active < config.renderConcurrency) {
        const { data, error } = await service.rpc('sparrow_claim_audio_render_job');
        if (error) {
          logger.error(JSON.stringify({ level: 'error', code: 'worker_claim_failed', error: error.message }));
          break;
        }
        const jobs = Array.isArray(data) ? data : data ? [data] : [];
        if (jobs.length === 0) break;
        for (const job of jobs) {
          active++;
          limiter.run(() => processJob(job, { config, storage, media, service }))
            .catch((error) => {
              logger.error(JSON.stringify({
                level: 'error', jobId: job.id,
                code: error.code ?? 'render_failed', error: error.message,
              }));
            })
            .finally(() => { active--; });
        }
      }
    } finally {
      polling = false;
    }
  };

  const timer = setInterval(poll, config.workerPollMs);
  void poll();
  return Object.freeze({
    poll,
    stop() {
      stopped = true;
      clearInterval(timer);
    },
    get active() { return active; },
  });
}
