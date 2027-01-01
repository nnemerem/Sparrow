const integer = (value, fallback, min, max) => {
  if (value === undefined || value === '') return fallback;
  const parsed = Number(value);
  if (!Number.isInteger(parsed) || parsed < min || parsed > max) {
    throw new Error(`Configuration value must be an integer from ${min} to ${max}.`);
  }
  return parsed;
}

/** Loads configuration without ever including secret values in errors/logs. */
export function loadConfig(env = process.env) {
  const required = [
    'SUPABASE_URL',
    'SUPABASE_ANON_KEY',
    'SUPABASE_SERVICE_ROLE_KEY',
    'R2_ACCOUNT_ID',
    'R2_ACCESS_KEY_ID',
    'R2_SECRET_ACCESS_KEY',
    'R2_BUCKET',
  ];
  const missing = required.filter((name) => !env[name]?.trim());
  if (missing.length > 0) {
    throw new Error(`Missing required configuration: ${missing.join(', ')}`);
  }

  let supabaseUrl;
  try {
    supabaseUrl = new URL(env.SUPABASE_URL);
    if (supabaseUrl.protocol !== 'https:' && env.NODE_ENV === 'production') {
      throw new Error('HTTPS required');
    }
  } catch {
    throw new Error('SUPABASE_URL must be a valid HTTPS URL.');
  }

  const accountId = env.R2_ACCOUNT_ID.trim();
  if (!/^[a-f0-9]{32}$/i.test(accountId)) {
    throw new Error('R2_ACCOUNT_ID has an invalid format.');
  }
  const origins = (env.APP_ORIGINS ?? '')
    .split(',')
    .map((origin) => origin.trim())
    .filter(Boolean);
  for (const origin of origins) {
    const parsed = new URL(origin);
    if (parsed.origin !== origin || !['https:', 'http:'].includes(parsed.protocol)) {
      throw new Error('APP_ORIGINS must contain exact HTTP(S) origins, not paths.');
    }
  }

  return Object.freeze({
    nodeEnv: env.NODE_ENV ?? 'development',
    port: integer(env.PORT, 8080, 1, 65535),
    supabaseUrl: supabaseUrl.origin,
    supabaseAnonKey: env.SUPABASE_ANON_KEY,
    supabaseServiceRoleKey: env.SUPABASE_SERVICE_ROLE_KEY,
    r2AccountId: accountId,
    r2AccessKeyId: env.R2_ACCESS_KEY_ID,
    r2SecretAccessKey: env.R2_SECRET_ACCESS_KEY,
    r2Bucket: env.R2_BUCKET,
    r2Endpoint: env.R2_ENDPOINT ?? `https://${accountId}.r2.cloudflarestorage.com`,
    appOrigins: Object.freeze(origins),
    maxUploadBytes: integer(env.MAX_UPLOAD_BYTES, 200 * 1024 * 1024, 1024, 500 * 1024 * 1024),
    maxDurationSeconds: integer(env.MAX_DURATION_SECONDS, 600, 1, 7200),
    maxReelBytes: integer(env.MAX_REEL_BYTES, 100 * 1024 * 1024, 1024, 100 * 1024 * 1024),
    maxReelSourceDurationSeconds: integer(env.MAX_REEL_SOURCE_DURATION_SECONDS, 600, 1, 600),
    maxReelDurationSeconds: integer(env.MAX_REEL_DURATION_SECONDS, 90, 1, 90),
    maxRenderBytes: integer(env.MAX_RENDER_BYTES, 1024 * 1024 * 1024, 1024, 2 * 1024 * 1024 * 1024),
    signedUrlTtlSeconds: integer(env.SIGNED_URL_TTL_SECONDS, 300, 30, 900),
    renderConcurrency: integer(env.RENDER_CONCURRENCY, 2, 1, 8),
    workerPollMs: integer(env.WORKER_POLL_MS, 2000, 250, 60000),
    processTimeoutMs: integer(env.PROCESS_TIMEOUT_MS, 600000, 1000, 1800000),
    ffmpegPath: env.FFMPEG_PATH ?? 'ffmpeg',
    ffprobePath: env.FFPROBE_PATH ?? 'ffprobe',
  });
}
