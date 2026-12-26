import 'package:flutter/foundation.dart';

import 'audio_asset.dart';

enum AudioRenderStatus {
  queued('queued'),
  processing('processing'),
  ready('ready'),
  failed('failed');

  const AudioRenderStatus(this.wireName);
  final String wireName;

  static AudioRenderStatus fromWire(String? value) {
    for (final status in values) {
      if (status.wireName == value) return status;
    }
    throw const FormatException('Unknown render job status.');
  }
}

@immutable
class AudioRenderJob {
  final String id;
  final String assetId;
  final String? resultAssetId;
  final Map<String, dynamic> settings;
  final AudioRenderStatus status;
  final String? errorCode;
  final int attempts;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  const AudioRenderJob({
    required this.id,
    required this.assetId,
    required this.resultAssetId,
    required this.settings,
    required this.status,
    required this.errorCode,
    required this.attempts,
    required this.createdAt,
    required this.startedAt,
    required this.finishedAt,
  });

  factory AudioRenderJob.fromJson(Map<String, dynamic> json) {
    DateTime? date(String camel, String snake) {
      final value = json[camel] ?? json[snake];
      if (value == null) return null;
      if (value is! String) throw const FormatException('Invalid render timestamp.');
      final parsed = DateTime.tryParse(value);
      if (parsed == null) throw const FormatException('Invalid render timestamp.');
      return parsed.toUtc();
    }

    final id = json['id'];
    final assetId = json['assetId'] ?? json['asset_id'];
    final resultAssetId = json['resultAssetId'] ?? json['result_asset_id'];
    final settings = json['settings'];
    final attempts = json['attempts'];
    final createdAt = date('createdAt', 'created_at');
    if (id is! String || assetId is! String ||
        (resultAssetId != null && resultAssetId is! String) ||
        settings is! Map<String, dynamic> ||
        attempts is! num || createdAt == null) {
      throw const FormatException('Invalid render job.');
    }
    return AudioRenderJob(
      id: id,
      assetId: assetId,
      resultAssetId: resultAssetId as String?,
      settings: Map<String, dynamic>.unmodifiable(settings),
      status: AudioRenderStatus.fromWire(json['status'] as String?),
      errorCode: (json['errorCode'] ?? json['error_code']) as String?,
      attempts: attempts.toInt(),
      createdAt: createdAt,
      startedAt: date('startedAt', 'started_at'),
      finishedAt: date('finishedAt', 'finished_at'),
    );
  }
}

@immutable
class AudioRenderResult {
  final AudioRenderJob job;
  final AudioAsset? asset;

  const AudioRenderResult({required this.job, required this.asset});
}
