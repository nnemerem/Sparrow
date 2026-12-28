import 'package:sparrow/core/models/audio/audio_asset.dart';
import 'package:sparrow/core/models/audio/audio_render.dart';

const testAudioSha256 =
    '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08';

AudioAsset makeAudioAsset({
  String id = 'asset-1',
  String ownerId = 'owner-1',
  String title = 'Test sound',
  String mimeType = 'audio/wav',
  int byteSize = 4,
  String? sha256 = testAudioSha256,
  int? durationMs = 1000,
  AudioAssetKind kind = AudioAssetKind.original,
  AudioAssetStatus status = AudioAssetStatus.ready,
  String visibility = 'everyone',
  AudioWaveform? waveform,
}) {
  final timestamp = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return AudioAsset(
    id: id,
    ownerId: ownerId,
    sourceAssetId: null,
    kind: kind,
    originalName: 'test.wav',
    title: title,
    mimeType: mimeType,
    byteSize: byteSize,
    sha256: sha256,
    durationMs: durationMs,
    sampleRate: 48000,
    channels: 2,
    waveform: waveform,
    editSettings: const {},
    status: status,
    visibility: visibility,
    createdAt: timestamp,
    updatedAt: timestamp,
  );
}

Map<String, dynamic> makeAudioAssetJson(AudioAsset asset) => {
      'id': asset.id,
      'owner_id': asset.ownerId,
      'source_asset_id': asset.sourceAssetId,
      'kind': asset.kind.wireName,
      'original_name': asset.originalName,
      'title': asset.title,
      'mime_type': asset.mimeType,
      'byte_size': asset.byteSize,
      'sha256': asset.sha256,
      'duration_ms': asset.durationMs,
      'sample_rate': asset.sampleRate,
      'channels': asset.channels,
      'waveform': null,
      'edit_settings': asset.editSettings,
      'status': asset.status.wireName,
      'visibility': asset.visibility,
      'created_at': asset.createdAt.toIso8601String(),
      'updated_at': asset.updatedAt.toIso8601String(),
    };

AudioPlayback makeAudioPlayback(AudioAsset asset) => AudioPlayback(
      url: 'https://cdn.example.com/${asset.id}?signature=test',
      expiresAt: DateTime.utc(2026, 1, 2, 4, 4, 5),
      asset: asset,
    );

AudioRenderJob makeRenderJob({
  String id = 'job-1',
  String assetId = 'asset-1',
  String? resultAssetId = 'render-1',
  AudioRenderStatus status = AudioRenderStatus.ready,
}) {
  final timestamp = DateTime.utc(2026, 1, 2, 3, 4, 5);
  return AudioRenderJob(
    id: id,
    assetId: assetId,
    resultAssetId: resultAssetId,
    settings: const {},
    status: status,
    errorCode: null,
    attempts: 1,
    createdAt: timestamp,
    startedAt: timestamp,
    finishedAt: status == AudioRenderStatus.ready ? timestamp : null,
  );
}
