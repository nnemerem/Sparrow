import 'package:flutter/foundation.dart';

enum AudioAssetKind {
  original('original'),
  extracted('extracted'),
  render('render');

  const AudioAssetKind(this.wireName);
  final String wireName;

  static AudioAssetKind fromWire(String? value) {
    for (final kind in values) {
      if (kind.wireName == value) return kind;
    }
    throw const FormatException('Unknown audio asset kind.');
  }
}

enum AudioAssetStatus {
  uploading('uploading'),
  processing('processing'),
  ready('ready'),
  failed('failed'),
  deleted('deleted');

  const AudioAssetStatus(this.wireName);
  final String wireName;

  static AudioAssetStatus fromWire(String? value) {
    for (final status in values) {
      if (status.wireName == value) return status;
    }
    throw const FormatException('Unknown audio asset status.');
  }
}

enum AudioParentType {
  post('post'),
  reel('reel'),
  story('story'),
  message('message');

  const AudioParentType(this.wireName);
  final String wireName;

  static AudioParentType fromWire(String? value) {
    for (final type in values) {
      if (type.wireName == value) return type;
    }
    throw const FormatException('Unknown audio parent type.');
  }
}

@immutable
class AudioWaveformChannel {
  final List<double> min;
  final List<double> max;
  final List<double> rms;

  const AudioWaveformChannel({
    required this.min,
    required this.max,
    required this.rms,
  });

  factory AudioWaveformChannel.fromJson(Map<String, dynamic> json, int buckets) {
    List<double> read(String key) {
      final raw = json[key];
      if (raw is! List || raw.length != buckets) {
        throw const FormatException('Invalid waveform channel data.');
      }
      return List<double>.unmodifiable(raw.map((value) {
        if (value is! num || !value.isFinite) {
          throw const FormatException('Invalid waveform sample.');
        }
        return value.toDouble();
      }));
    }

    return AudioWaveformChannel(
      min: read('min'),
      max: read('max'),
      rms: read('rms'),
    );
  }
}

@immutable
class AudioWaveform {
  final int bucketCount;
  final int sampleRate;
  final int durationMs;
  final List<AudioWaveformChannel> channels;

  const AudioWaveform({
    required this.bucketCount,
    required this.sampleRate,
    required this.durationMs,
    required this.channels,
  });

  factory AudioWaveform.fromJson(Map<String, dynamic> json) {
    final buckets = json['bucketCount'] ?? json['bucket_count'];
    final sampleRate = json['sampleRate'] ?? json['sample_rate'];
    final durationMs = json['durationMs'] ?? json['duration_ms'];
    final rawChannels = json['channels'];
    if (buckets is! int || buckets < 1 || buckets > 10000 ||
        sampleRate is! int || sampleRate < 1 ||
        durationMs is! int || durationMs < 1 ||
        rawChannels is! List || rawChannels.isEmpty || rawChannels.length > 8) {
      throw const FormatException('Invalid waveform metadata.');
    }
    return AudioWaveform(
      bucketCount: buckets,
      sampleRate: sampleRate,
      durationMs: durationMs,
      channels: List<AudioWaveformChannel>.unmodifiable(rawChannels.map((channel) {
        if (channel is! Map<String, dynamic>) {
          throw const FormatException('Invalid waveform channel.');
        }
        return AudioWaveformChannel.fromJson(channel, buckets);
      })),
    );
  }
}

@immutable
class AudioAsset {
  final String id;
  final String ownerId;
  final String? sourceAssetId;
  final AudioAssetKind kind;
  final String originalName;
  final String title;
  final String mimeType;
  final int byteSize;
  final String? sha256;
  final int? durationMs;
  final int? sampleRate;
  final int? channels;
  final AudioWaveform? waveform;
  final Map<String, dynamic> editSettings;
  final AudioAssetStatus status;
  final String visibility;
  final DateTime createdAt;
  final DateTime updatedAt;

  const AudioAsset({
    required this.id,
    required this.ownerId,
    required this.sourceAssetId,
    required this.kind,
    required this.originalName,
    required this.title,
    required this.mimeType,
    required this.byteSize,
    required this.sha256,
    required this.durationMs,
    required this.sampleRate,
    required this.channels,
    required this.waveform,
    required this.editSettings,
    required this.status,
    required this.visibility,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isReady => status == AudioAssetStatus.ready && durationMs != null && durationMs! > 0;

  factory AudioAsset.fromJson(Map<String, dynamic> json) {
    dynamic read(String camel, String snake) => json[camel] ?? json[snake];
    String requiredString(String camel, String snake) {
      final value = read(camel, snake);
      if (value is! String || value.isEmpty) {
        throw const FormatException('Missing audio asset field.');
      }
      return value;
    }

    int? optionalInt(String camel, String snake) {
      final value = read(camel, snake);
      if (value == null) return null;
      if (value is! num || !value.isFinite) {
        throw const FormatException('Invalid audio number.');
      }
      return value.toInt();
    }

    DateTime readDate(String camel, String snake) {
      final value = read(camel, snake);
      if (value is! String) throw const FormatException('Invalid audio timestamp.');
      final parsed = DateTime.tryParse(value);
      if (parsed == null) throw const FormatException('Invalid audio timestamp.');
      return parsed.toUtc();
    }

    final rawWaveform = read('waveform', 'waveform');
    final rawSettings = read('editSettings', 'edit_settings');
    final visibility = read('visibility', 'visibility');
    return AudioAsset(
      id: requiredString('id', 'id'),
      ownerId: requiredString('ownerId', 'owner_id'),
      sourceAssetId: read('sourceAssetId', 'source_asset_id') as String?,
      kind: AudioAssetKind.fromWire(read('kind', 'kind') as String?),
      originalName: requiredString('originalName', 'original_name'),
      title: requiredString('title', 'title'),
      mimeType: requiredString('mimeType', 'mime_type'),
      byteSize: optionalInt('byteSize', 'byte_size') ?? 0,
      sha256: read('sha256', 'sha256') as String?,
      durationMs: optionalInt('durationMs', 'duration_ms'),
      sampleRate: optionalInt('sampleRate', 'sample_rate'),
      channels: optionalInt('channels', 'channels'),
      waveform: rawWaveform is Map<String, dynamic>
          ? AudioWaveform.fromJson(rawWaveform)
          : null,
      editSettings: rawSettings is Map<String, dynamic>
          ? Map<String, dynamic>.unmodifiable(rawSettings)
          : const {},
      status: AudioAssetStatus.fromWire(read('status', 'status') as String?),
      visibility: visibility is String ? visibility : 'private',
      createdAt: readDate('createdAt', 'created_at'),
      updatedAt: readDate('updatedAt', 'updated_at'),
    );
  }

  AudioAsset copyWith({
    String? title,
    String? visibility,
    AudioAssetStatus? status,
  }) {
    return AudioAsset(
      id: id,
      ownerId: ownerId,
      sourceAssetId: sourceAssetId,
      kind: kind,
      originalName: originalName,
      title: title ?? this.title,
      mimeType: mimeType,
      byteSize: byteSize,
      sha256: sha256,
      durationMs: durationMs,
      sampleRate: sampleRate,
      channels: channels,
      waveform: waveform,
      editSettings: editSettings,
      status: status ?? this.status,
      visibility: visibility ?? this.visibility,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

@immutable
class AudioLibraryEntry {
  final AudioAsset asset;
  final String username;
  final String displayName;
  final String? avatarUrl;

  String get creatorDisplayName => displayName;

  const AudioLibraryEntry({
    required this.asset,
    required this.username,
    required this.displayName,
    required this.avatarUrl,
  });

  factory AudioLibraryEntry.fromAsset(
    AudioAsset asset,
    Map<String, dynamic>? profile,
  ) {
    final username = profile?['username'];
    final displayName = profile?['display_name'];
    final avatarUrl = profile?['avatar_url'];
    return AudioLibraryEntry(
      asset: asset,
      username: username is String && username.isNotEmpty ? username : 'creator',
      displayName: displayName is String && displayName.isNotEmpty
          ? displayName
          : (username is String && username.isNotEmpty ? username : 'Sparrow creator'),
      avatarUrl: avatarUrl is String && avatarUrl.isNotEmpty ? avatarUrl : null,
    );
  }
}

@immutable
class AudioPlayback {
  final String url;
  final DateTime expiresAt;
  final AudioAsset asset;

  const AudioPlayback({
    required this.url,
    required this.expiresAt,
    required this.asset,
  });
}

@immutable
class AudioUploadTicket {
  final String assetId;
  final String uploadUrl;
  final DateTime expiresAt;
  final String contentType;

  const AudioUploadTicket({
    required this.assetId,
    required this.uploadUrl,
    required this.expiresAt,
    required this.contentType,
  });

  factory AudioUploadTicket.fromJson(
    Map<String, dynamic> json,
    DateTime now,
  ) {
    final assetId = json['assetId'];
    final uploadUrl = json['uploadUrl'];
    final expiresIn = json['expiresIn'];
    final headers = json['requiredHeaders'];
    final contentType = headers is Map ? headers['Content-Type'] : null;
    if (assetId is! String || assetId.isEmpty ||
        uploadUrl is! String || uploadUrl.isEmpty ||
        expiresIn is! num || !expiresIn.isFinite || expiresIn < 1 ||
        expiresIn > 604800 || expiresIn != expiresIn.truncateToDouble() ||
        contentType is! String || contentType.isEmpty) {
      throw const FormatException('Invalid audio upload ticket.');
    }
    final uri = Uri.tryParse(uploadUrl);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        uri.userInfo.isNotEmpty || uri.hasFragment) {
      throw const FormatException('Invalid audio upload URL.');
    }
    return AudioUploadTicket(
      assetId: assetId,
      uploadUrl: uploadUrl,
      expiresAt: now.add(Duration(seconds: expiresIn.toInt())),
      contentType: contentType,
    );
  }
}
