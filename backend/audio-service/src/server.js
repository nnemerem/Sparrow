import { createAudioApp } from './app.js';
import { ConcurrencyLimiter } from './concurrency.js';
import { loadConfig } from './config.js';
import { createMediaTools } from './media.js';
import { createR2Storage } from './storage.js';
import { createServiceClient } from './supabase.js';
import { startAudioWorker } from './worker.js';

const config = loadConfig();
const storage = createR2Storage(config);
const media = createMediaTools(config);
const service = createServiceClient(config);
const limiter = new ConcurrencyLimiter(config.renderConcurrency);

// Fail startup rather than silently falling back to lower-quality atempo or
// asetrate processing. The Docker build performs the same filter assertion.
await media.verify();
await storage.headBucket();

const app = createAudioApp({ config, storage, media, service, limiter });
const server = app.listen(config.port, '0.0.0.0', () => {
  console.log(JSON.stringify({ level: 'info', message: 'Sparrow audio service listening', port: config.port }));
});
const worker = startAudioWorker({ config, storage, media, service, limiter });

let shuttingDown = false;
async function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  console.log(JSON.stringify({ level: 'info', message: 'Shutdown started', signal }));
  worker.stop();
  server.close();
  // Active FFmpeg processes are allowed to finish during the orchestrator's
  // grace period. If the process is killed, job heartbeats make the work
  // eligible for bounded recovery by another worker.
}
process.on('SIGTERM', () => void shutdown('SIGTERM'));
process.on('SIGINT', () => void shutdown('SIGINT'));
