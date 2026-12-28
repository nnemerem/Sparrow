import test from 'node:test';
import assert from 'node:assert/strict';
import { loadConfig } from '../src/config.js';
import { buildAudioFilter, buildVideoFilter } from '../src/media.js';
import {
  assertRenderBudget,
  cleanFileName,
  parseSupabaseMediaReference,
  validateReelTrim,
  validateRenderSettings,
  validateSha256,
  validateUpload,
} from '../src/validation.js';

const env = {
  NODE_ENV: 'test',
  SUPABASE_URL: 'https://example.supabase.co',
  SUPABASE_ANON_KEY: 'anon',
  SUPABASE_SERVICE_ROLE_KEY: 'service',
  R2_ACCOUNT_ID: '0123456789abcdef0123456789abcdef',
  R2_ACCESS_KEY_ID: 'access',
  R2_SECRET_ACCESS_KEY: 'secret',
  R2_BUCKET: 'private-audio',
  APP_ORIGINS: 'https://app.example',
};
const config = loadConfig(env);
const userId = '123e4567-e89b-42d3-a456-426614174000';
const parentId = '123e4567-e89b-42d3-a456-426614174001';
const objectId = '123e4567-e89b-42d3-a456-426614174002';

const settings = (overrides = {}) => ({
  speed: 1.5,
  pitchSemitones: 3,
  channelMode: 'stereo',
  format: 'wav',
  range: 'full',
  ...overrides,
});

test('configuration names missing variables without revealing values', () => {
  assert.throws(() => loadConfig({ R2_SECRET_ACCESS_KEY: 'do-not-print' }), (error) => {
    assert.match(error.message, /SUPABASE_URL/);
    assert.doesNotMatch(error.message, /do-not-print/);
    return true;
  });
  assert.throws(() => loadConfig({ ...env, R2_ACCOUNT_ID: 'bad' }), /R2_ACCOUNT_ID/);
  assert.throws(
    () => loadConfig({ ...env, MAX_REEL_BYTES: String(101 * 1024 * 1024) }),
    /MAX_REEL_BYTES|integer from/,
  );
  assert.throws(
    () => loadConfig({ ...env, MAX_REEL_DURATION_SECONDS: '91' }),
    /integer from/,
  );
});

test('upload validation matches extension and canonical MIME', () => {
  const result = validateUpload({ fileName: 'Voice Note.MP3', contentType: 'audio/mpeg', byteSize: 1000 }, config);
  assert.equal(result.mimeType, 'audio/mpeg');
  assert.equal(result.originalName, 'Voice Note.MP3');
  assert.throws(() => validateUpload({ fileName: 'voice.exe', contentType: 'audio/mpeg', byteSize: 1000 }, config), /Use an MP3/);
  assert.throws(() => validateUpload({ fileName: 'voice.mp3', contentType: 'video/mp4', byteSize: 1000 }, config), /Use an MP3/);
  assert.throws(() => validateUpload({ fileName: 'voice.mp3', contentType: 'audio/mpeg', byteSize: config.maxUploadBytes + 1 }, config), /size/);
});

test('file names cannot become storage paths', () => {
  assert.equal(cleanFileName('../../voice.mp3'), 'voice.mp3');
  assert.equal(cleanFileName('..\\voice.mp3'), 'voice.mp3');
  assert.throws(() => cleanFileName('..'), /file name/);
  assert.equal(cleanFileName('bad\u0000name.mp3'), 'badname.mp3');
});

test('render settings enforce independent speed/pitch and exact A/B bounds', () => {
  const result = validateRenderSettings(settings({ range: 'loop', startMs: 1000, endMs: 2500 }), 10000);
  assert.equal(result.speed, 1.5);
  assert.equal(result.pitchSemitones, 3);
  assert.equal(result.startMs, 1000);
  assert.equal(result.endMs, 2500);
  assert.throws(() => validateRenderSettings(settings({ speed: 0.49 }), 10000), /Speed/);
  assert.throws(() => validateRenderSettings(settings({ pitchSemitones: 13 }), 10000), /Pitch/);
  assert.throws(() => validateRenderSettings(settings({ range: 'loop', startMs: 9000, endMs: 9050 }), 10000), /100 ms/);
  assert.throws(() => validateRenderSettings(settings({ range: 'loop', startMs: 0, endMs: 10001 }), 10000), /100 ms/);
  assert.throws(() => validateRenderSettings(settings({ channelMode: 'unknown' }), 10000), /channel mode/);
});

test('render budget rejects excess WAV output', () => {
  const small = { ...config, maxRenderBytes: 10000 };
  assert.throws(() => assertRenderBudget(validateRenderSettings(settings(), 10000), small), /size limit/);
  assert.doesNotThrow(() => assertRenderBudget(validateRenderSettings(settings(), 10000), config));
});

test('Rubber Band filter preserves stereo and implements every channel mode', () => {
  const stereo = buildAudioFilter(validateRenderSettings(settings(), 10000), 2);
  assert.match(stereo, /rubberband=tempo=1.5:pitch=1.18920712/);
  assert.match(stereo, /pitchq=quality/);
  assert.match(stereo, /formant=preserved:channels=together/);
  assert.match(stereo, /aformat=channel_layouts=stereo/);
  assert.match(buildAudioFilter(validateRenderSettings(settings({ channelMode: 'mono_left' }), 10000), 2), /pan=mono\|c0=c0/);
  assert.match(buildAudioFilter(validateRenderSettings(settings({ channelMode: 'mono_right' }), 10000), 2), /pan=mono\|c0=c1/);
  assert.match(buildAudioFilter(validateRenderSettings(settings({ channelMode: 'left_minus_right' }), 10000), 2), /pan=mono\|c0=c0-c1/);
  assert.match(buildAudioFilter(validateRenderSettings(settings({ channelMode: 'mono' }), 10000), 2), /0.5\*c0\+0.5\*c1/);
  assert.match(buildAudioFilter(validateRenderSettings(settings({ channelMode: 'left_minus_right' }), 10000), 1), /volume=0/);
  assert.match(buildAudioFilter(validateRenderSettings(settings({ channelMode: 'stereo' }), 10000), 1), /pan=stereo\|c0=c0\|c1=c0/);
});

test('media references are exact, private, and owner-scoped', () => {
  const reference = `supabase://reels/${userId}/${parentId}/${objectId}`;
  assert.deepEqual(parseSupabaseMediaReference(reference, userId), {
    bucket: 'reels', ownerId: userId, parentId, objectId,
    path: `${userId}/${parentId}/${objectId}`,
  });
  assert.throws(() => parseSupabaseMediaReference(reference, '123e4567-e89b-42d3-a456-426614174999'), /own media/);
  assert.throws(() => parseSupabaseMediaReference('https://example.com/video.mp4', userId), /private Sparrow/);
  assert.throws(() => parseSupabaseMediaReference(`supabase://reels/${userId}/${parentId}/../${objectId}`, userId), /private Sparrow/);
});

test('Reel trim ranges are bounded and output paths are independent UUIDs', () => {
  const body = {
    mediaReference: `supabase://reels/${userId}/${parentId}/${objectId}`,
    outputObjectId: '123e4567-e89b-42d3-a456-426614174003',
    startMs: 1000,
    endMs: 5000,
  };
  assert.deepEqual(validateReelTrim(body, config), {
    outputObjectId: body.outputObjectId,
    startMs: 1000,
    endMs: 5000,
  });
  assert.throws(() => validateReelTrim({ ...body, startMs: -1 }, config), /trim range/);
  assert.throws(() => validateReelTrim({ ...body, endMs: 1050 }, config), /100 ms/);
  assert.throws(() => validateReelTrim({ ...body, endMs: 92000 }, config), /90 seconds/);
  assert.throws(() => validateReelTrim({ ...body, outputObjectId: '../escape' }, config), /valid output object id/);
});

test('video filter resets timestamps, bounds dimensions, and uses compatible pixels', () => {
  const filter = buildVideoFilter();
  assert.match(filter, /setpts=PTS-STARTPTS/);
  assert.match(filter, /min\(1080,iw\)/);
  assert.match(filter, /min\(1920,ih\)/);
  assert.match(filter, /force_divisible_by=2/);
  assert.match(filter, /format=yuv420p/);
});

test('SHA-256 must be lowercase hex', () => {
  assert.equal(validateSha256('a'.repeat(64)), 'a'.repeat(64));
  assert.throws(() => validateSha256('A'.repeat(64)), /lowercase/);
  assert.throws(() => validateSha256('xyz'), /lowercase/);
});
