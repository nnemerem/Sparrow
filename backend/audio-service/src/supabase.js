import { createClient } from '@supabase/supabase-js';
import { HttpError } from './http.js';

const clientOptions = {
  auth: {
    persistSession: false,
    autoRefreshToken: false,
    detectSessionInUrl: false,
  },
};

export function createServiceClient(config) {
  return createClient(config.supabaseUrl, config.supabaseServiceRoleKey, clientOptions);
}

export function createUserClient(config, token) {
  return createClient(config.supabaseUrl, config.supabaseAnonKey, {
    ...clientOptions,
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
}

export async function authenticate(config, userClientFactory, token) {
  const client = userClientFactory(config, token);
  const { data, error } = await client.auth.getUser(token);
  if (error || !data.user) {
    throw new HttpError(401, 'invalid_session', 'Your session is invalid or has expired.');
  }
  return { user: data.user, client };
}

export async function canReadAudio(client, assetId, parent = null) {
  const rpc = parent
    ? client.rpc('sparrow_can_read_audio_parent', {
        p_asset_id: assetId,
        p_parent_type: parent.type,
        p_parent_id: parent.id,
      })
    : client.rpc('sparrow_can_read_audio', { p_asset_id: assetId });
  const { data, error } = await rpc;
  if (error) throw new HttpError(403, 'audio_authorization_failed', 'Audio access could not be verified.');
  return data === true;
}

export async function getAsset(service, assetId) {
  const { data, error } = await service.from('audio_assets').select('*').eq('id', assetId).maybeSingle();
  if (error) throw error;
  if (!data) throw new HttpError(404, 'audio_not_found', 'Audio asset not found.');
  return data;
}

export function requireOwner(asset, userId) {
  if (asset.owner_id !== userId) {
    throw new HttpError(403, 'not_audio_owner', 'Only the audio owner can perform this action.');
  }
}

export async function markAssetFailed(service, assetId, ownerId) {
  // Best-effort fail-closed metadata update. Never include FFmpeg stderr,
  // presigned URLs, tokens, or storage keys in the client-visible error.
  await service.from('audio_assets').update({ status: 'failed', updated_at: new Date().toISOString() })
    .eq('id', assetId).eq('owner_id', ownerId);
}
