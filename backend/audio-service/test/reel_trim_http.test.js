import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { writeFile } from 'node:fs/promises';
import { createAudioApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { MediaProcessError } from '../src/media.js';

const config = loadConfig({
  NODE_ENV: 'test',
  SUPABASE_URL: 'https://example.supabase.co',
  SUPABASE_ANON_KEY: 'anon',
  SUPABASE_SERVICE_ROLE_KEY: 'service',
  R2_ACCOUNT_ID: '0123456789abcdef0123456789abcdef',
  R2_ACCESS_KEY_ID: 'access',
  R2_SECRET_ACCESS_KEY: 'secret',
  R2_BUCKET: 'private-audio',
  APP_ORIGINS: 'https://app.example',
});
const userId = '123e4567-e89b-42d3-a456-426614174000';
const parentId = '123e4567-e89b-42d3-a456-426614174001';
const sourceObjectId = '123e4567-e89b-42d3-a456-426614174002';
const outputObjectId = '123e4567-e89b-42d3-a456-426614174003';
const sourceReference = `supabase://reels/${userId}/${parentId}/${sourceObjectId}`;
const outputPath = `${userId}/${parentId}/${outputObjectId}`;

function requestBody(overrides = {}) {
  return {
    mediaReference: sourceReference,
    outputObjectId,
    startMs: 1000,
    endMs: 5000,
    ...overrides,
  };
}

function videoProbe(overrides = {}) {
  return {
    durationMs: 10000,
    width: 1080,
    height: 1920,
    codecName: 'h264',
    pixelFormat: 'yuv420p',
    audioCodecName: 'aac',
    formatName: 'mov,mp4,m4a,3gp,3g2,mj2',
    ...overrides,
  };
}

async function fixture(t, {
  media = {},
  sourceDownloader,
  userOverrides = {},
} = {}) {
  let downloads = 0;
  const app = createAudioApp({
    config,
    storage: {},
    media: {
      probeVideo: async (file) => file.endsWith('source.video')
        ? videoProbe()
        : videoProbe({ durationMs: 4000 }),
      trimVideo: async (_source, output) => writeFile(output, 'trimmed-video'),
      ...media,
    },
    service: {},
    sourceDownloader: async (...args) => {
      downloads++;
      if (sourceDownloader) return sourceDownloader(...args);
      return writeFile(args[3], 'source-video');
    },
    logger: { error() {} },
    userClientFactory: () => ({
      ...userOverrides,
      auth: userOverrides.auth ?? {
        getUser: async (token) => token === 'valid-token'
          ? { data: { user: { id: userId } }, error: null }
          : { data: { user: null }, error: new Error('invalid') },
      },
    }),
  });
  const server = app.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const { port } = server.address();
  return {
    base: `http://127.0.0.1:${port}`,
    get downloads() { return downloads; },
  };
}

async function postTrim(base, body = requestBody(), token = 'valid-token') {
  return fetch(`${base}/v1/reels/trims`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: JSON.stringify(body),
  });
}

test('trim returns the exact user-uploaded MP4 reference and verified metadata', async (t) => {
  const uploads = [];
  const sourceCalls = [];
  const env = await fixture(t, {
    sourceDownloader: async (_client, _config, reference, destination, options) => {
      sourceCalls.push({ reference, options });
      await writeFile(destination, 'source-video');
    },
    userOverrides: {
      storage: {
        from(bucket) {
          assert.equal(bucket, 'reels');
          return {
            async upload(path, bytes, options) {
              uploads.push({ path, bytes, options });
              return { data: { path }, error: null };
            },
          };
        },
      },
    },
  });
  const response = await postTrim(env.base);
  assert.equal(response.status, 201);
  const body = await response.json();
  assert.equal(body.media.bucket, 'reels');
  assert.equal(body.media.path, outputPath);
  assert.equal(body.media.reference, `supabase://reels/${outputPath}`);
  assert.equal(body.media.mimeType, 'video/mp4');
  assert.equal(body.media.byteSize, Buffer.byteLength('trimmed-video'));
  assert.equal(body.media.durationMs, 4000);
  assert.match(body.media.sha256, /^[0-9a-f]{64}$/);
  assert.equal(env.downloads, 1);
  assert.equal(sourceCalls[0].reference.path, `${userId}/${parentId}/${sourceObjectId}`);
  assert.equal(sourceCalls[0].options.sizeErrorCode, 'reel_too_large');
  assert.equal(uploads.length, 1);
  assert.equal(uploads[0].path, outputPath);
  assert.equal(uploads[0].bytes.toString(), 'trimmed-video');
  assert.deepEqual(uploads[0].options, { contentType: 'video/mp4', upsert: false });
});

test('another user’s media is denied before download or upload', async (t) => {
  let uploaded = false;
  const env = await fixture(t, {
    userOverrides: {
      storage: { from: () => ({ upload: async () => { uploaded = true; } }) },
    },
  });
  const otherUser = '123e4567-e89b-42d3-a456-426614174999';
  const response = await postTrim(env.base, requestBody({
    mediaReference: `supabase://reels/${otherUser}/${parentId}/${sourceObjectId}`,
  }));
  assert.equal(response.status, 403);
  assert.equal((await response.json()).error.code, 'not_media_owner');
  assert.equal(env.downloads, 0);
  assert.equal(uploaded, false);
});

test('invalid ranges and source/output path reuse fail before processing', async (t) => {
  const env = await fixture(t);
  const tooLong = await postTrim(env.base, requestBody({ startMs: 0, endMs: 90001 }));
  assert.equal(tooLong.status, 400);
  assert.equal((await tooLong.json()).error.code, 'invalid_range');
  const samePath = await postTrim(env.base, requestBody({ outputObjectId: sourceObjectId }));
  assert.equal(samePath.status, 400);
  assert.equal((await samePath.json()).error.code, 'invalid_output');
  assert.equal(env.downloads, 0);
});

test('a range outside the probed source never reaches FFmpeg or Storage', async (t) => {
  let trimmed = false;
  let uploaded = false;
  const env = await fixture(t, {
    media: {
      probeVideo: async () => videoProbe({ durationMs: 5000 }),
      trimVideo: async () => { trimmed = true; },
    },
    userOverrides: {
      storage: { from: () => ({ upload: async () => { uploaded = true; } }) },
    },
  });
  const response = await postTrim(env.base, requestBody({ startMs: 1000, endMs: 6000 }));
  assert.equal(response.status, 400);
  assert.equal((await response.json()).error.code, 'invalid_range');
  assert.equal(trimmed, false);
  assert.equal(uploaded, false);
});

test('mismatched output duration and codecs fail closed before upload', async (t) => {
  let uploaded = false;
  const userOverrides = {
    storage: { from: () => ({ upload: async () => { uploaded = true; } }) },
  };
  const wrongDuration = await fixture(t, {
    media: { probeVideo: async (file) => file.endsWith('source.video')
      ? videoProbe()
      : videoProbe({ durationMs: 8000 }) },
    userOverrides,
  });
  const durationResponse = await postTrim(wrongDuration.base);
  assert.equal(durationResponse.status, 409);
  assert.equal((await durationResponse.json()).error.code, 'trim_duration_mismatch');

  const wrongCodec = await fixture(t, {
    media: { probeVideo: async (file) => file.endsWith('source.video')
      ? videoProbe()
      : videoProbe({ durationMs: 4000, codecName: 'hevc' }) },
    userOverrides,
  });
  const codecResponse = await postTrim(wrongCodec.base);
  assert.equal(codecResponse.status, 409);
  assert.equal((await codecResponse.json()).error.code, 'invalid_trim_output');
  assert.equal(uploaded, false);
});

test('Storage denial is safe and never returns internal details', async (t) => {
  const env = await fixture(t, {
    userOverrides: {
      storage: {
        from: () => ({
          upload: async () => ({ data: null, error: new Error('private-storage-detail') }),
        }),
      },
    },
  });
  const response = await postTrim(env.base);
  assert.equal(response.status, 403);
  const body = await response.json();
  assert.equal(body.error.code, 'trim_upload_denied');
  assert.doesNotMatch(JSON.stringify(body), /private-storage-detail/);
});

test('media-tool failures are safe 4xx responses and never reach Storage', async (t) => {
  let uploaded = false;
  const userOverrides = {
    storage: { from: () => ({ upload: async () => { uploaded = true; } }) },
  };
  const invalidSource = await fixture(t, {
    media: {
      probeVideo: async () => {
        throw new MediaProcessError('private source path and codec detail', 'invalid_video');
      },
    },
    userOverrides,
  });
  const sourceResponse = await postTrim(invalidSource.base);
  assert.equal(sourceResponse.status, 415);
  const sourceBody = await sourceResponse.json();
  assert.equal(sourceBody.error.code, 'invalid_video');
  assert.doesNotMatch(JSON.stringify(sourceBody), /private source path/);

  const failedTrim = await fixture(t, {
    media: {
      trimVideo: async () => {
        throw new MediaProcessError('ffmpeg stderr with /private/path', 'media_processing_failed');
      },
    },
    userOverrides,
  });
  const trimResponse = await postTrim(failedTrim.base);
  assert.equal(trimResponse.status, 422);
  const trimBody = await trimResponse.json();
  assert.equal(trimBody.error.code, 'trim_failed');
  assert.doesNotMatch(JSON.stringify(trimBody), /private\/path|ffmpeg stderr/);
  assert.equal(uploaded, false);
});

test('trim routes require a bearer user before touching media', async (t) => {
  const env = await fixture(t);
  const response = await postTrim(env.base, requestBody(), null);
  assert.equal(response.status, 401);
  assert.equal(env.downloads, 0);
});
