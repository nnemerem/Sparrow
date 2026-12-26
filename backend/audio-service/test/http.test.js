import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { createAudioApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';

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
const assetId = '123e4567-e89b-42d3-a456-426614174002';

function sharingFixture(asset) {
  return {
    from(table) {
      assert.equal(table, 'audio_assets');
      return {
        select() {
          return this;
        },
        eq() {
          return this;
        },
        maybeSingle: async () => ({ data: asset, error: null }),
      };
    },
  };
}

async function fixture(t, service = {}, userOverrides = {}) {
  const app = createAudioApp({
    config,
    storage: {},
    media: {},
    service,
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
  return `http://127.0.0.1:${port}`;
}

test('liveness needs no credentials and browser origins are exact', async (t) => {
  const base = await fixture(t);
  const live = await fetch(`${base}/health/live`);
  assert.equal(live.status, 200);
  const rejected = await fetch(`${base}/health/live`, { headers: { Origin: 'https://evil.example' } });
  assert.equal(rejected.status, 403);
  const preflight = await fetch(`${base}/v1/audio/uploads`, {
    method: 'OPTIONS',
    headers: { Origin: 'https://app.example', 'Access-Control-Request-Method': 'POST' },
  });
  assert.equal(preflight.status, 204);
  assert.equal(preflight.headers.get('access-control-allow-origin'), 'https://app.example');
});

test('all library routes require a valid bearer user', async (t) => {
  const base = await fixture(t);
  const missing = await fetch(`${base}/v1/audio/uploads`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}',
  });
  assert.equal(missing.status, 401);
  const invalid = await fetch(`${base}/v1/audio/uploads`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer wrong' },
    body: '{}',
  });
  assert.equal(invalid.status, 401);
});

test('validation happens before metadata mutation', async (t) => {
  let called = false;
  const base = await fixture(t, { from() { called = true; throw new Error('must not run'); } });
  const response = await fetch(`${base}/v1/audio/uploads`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer valid-token' },
    body: JSON.stringify({ fileName: 'voice.exe', contentType: 'audio/mpeg', byteSize: 1000 }),
  });
  assert.equal(response.status, 415);
  assert.equal(called, false);
});

test('internal errors and secrets are not returned to clients', async (t) => {
  const base = await fixture(t, { from() { throw new Error('service-role-secret'); } });
  const response = await fetch(`${base}/v1/audio/uploads`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer valid-token' },
    body: JSON.stringify({ fileName: 'voice.mp3', contentType: 'audio/mpeg', byteSize: 1000 }),
  });
  assert.equal(response.status, 500);
  const body = await response.json();
  assert.equal(body.error.code, 'internal_error');
  assert.doesNotMatch(JSON.stringify(body), /service-role-secret/);
  assert.equal(response.headers.get('cache-control'), 'private, no-store');
});

function readyAsset(overrides = {}) {
  return {
    id: assetId,
    owner_id: userId,
    source_asset_id: null,
    kind: 'original',
    storage_key: `${userId}/${assetId}/original`,
    original_name: 'voice.wav',
    title: 'Voice',
    mime_type: 'audio/wav',
    byte_size: 1000,
    sha256: 'a'.repeat(64),
    duration_ms: 10000,
    sample_rate: 48000,
    channels: 2,
    waveform: null,
    edit_settings: {},
    status: 'ready',
    visibility: 'private',
    rights_confirmed_at: null,
    created_at: new Date().toISOString(),
    updated_at: new Date().toISOString(),
    ...overrides,
  };
}

test('sharing uses the user-scoped RPC and supports immediate reuse or revocation', async (t) => {
  const asset = readyAsset();
  const calls = [];
  const base = await fixture(t, sharingFixture(asset), {
    rpc: async (name, params) => {
      calls.push({ name, params });
      asset.visibility = params.p_reusable ? 'everyone' : 'private';
      asset.rights_confirmed_at = params.p_reusable ? new Date().toISOString() : null;
      return { error: null };
    },
  });
  const share = await fetch(`${base}/v1/audio/assets/${assetId}/sharing`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer valid-token' },
    body: JSON.stringify({ reusable: true, rightsConfirmed: true }),
  });
  assert.equal(share.status, 200);
  assert.equal((await share.json()).asset.visibility, 'everyone');
  assert.equal(calls[0].name, 'sparrow_set_audio_reusable');
  assert.deepEqual(calls[0].params, {
    p_asset_id: assetId,
    p_reusable: true,
    p_rights_confirmed: true,
  });

  const revoke = await fetch(`${base}/v1/audio/assets/${assetId}/sharing`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer valid-token' },
    body: JSON.stringify({ reusable: false, rightsConfirmed: false }),
  });
  assert.equal(revoke.status, 200);
  assert.equal((await revoke.json()).asset.visibility, 'private');
  assert.equal(calls[1].params.p_reusable, false);
  assert.equal(calls[1].params.p_rights_confirmed, false);
});

test('sharing validates attestation, ownership, and ready state before RPC', async (t) => {
  let rpcCalled = false;
  const userOverrides = { rpc: async () => { rpcCalled = true; return { error: null }; } };
  const base = await fixture(t, sharingFixture(readyAsset()), userOverrides);
  const missingRights = await fetch(`${base}/v1/audio/assets/${assetId}/sharing`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer valid-token' },
    body: JSON.stringify({ reusable: true, rightsConfirmed: false }),
  });
  assert.equal(missingRights.status, 400);
  assert.equal((await missingRights.json()).error.code, 'rights_confirmation_required');
  assert.equal(rpcCalled, false);

  const otherBase = await fixture(t, sharingFixture(readyAsset({ owner_id: '123e4567-e89b-42d3-a456-426614174999' })), userOverrides);
  const notOwner = await fetch(`${otherBase}/v1/audio/assets/${assetId}/sharing`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer valid-token' },
    body: JSON.stringify({ reusable: true, rightsConfirmed: true }),
  });
  assert.equal(notOwner.status, 403);
  assert.equal(rpcCalled, false);

  const pendingBase = await fixture(t, sharingFixture(readyAsset({ status: 'processing' })), userOverrides);
  const notReady = await fetch(`${pendingBase}/v1/audio/assets/${assetId}/sharing`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer valid-token' },
    body: JSON.stringify({ reusable: true, rightsConfirmed: true }),
  });
  assert.equal(notReady.status, 409);
  assert.equal(rpcCalled, false);
});

test('sharing RPC denials are fail-closed and do not leak database details', async (t) => {
  const base = await fixture(t, sharingFixture(readyAsset()), {
    rpc: async () => ({ error: new Error('private database detail') }),
  });
  const response = await fetch(`${base}/v1/audio/assets/${assetId}/sharing`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer valid-token' },
    body: JSON.stringify({ reusable: true, rightsConfirmed: true }),
  });
  assert.equal(response.status, 403);
  const body = await response.json();
  assert.equal(body.error.code, 'sharing_denied');
  assert.doesNotMatch(JSON.stringify(body), /private database detail/);
});
