import 'dart:math' as math;

import 'package:flutter/foundation.dart';

enum AudioChannelMode {
  stereo('stereo', 'Stereo'),
  monoLeft('mono_left', 'Mono Left'),
  monoRight('mono_right', 'Mono Right'),
  leftMinusRight('left_minus_right', 'Left Minus Right'),
  mono('mono', 'Mono');

  const AudioChannelMode(this.wireName, this.label);
  final String wireName;
  final String label;

  static AudioChannelMode fromWire(String? value) {
    for (final mode in values) {
      if (mode.wireName == value) return mode;
    }
    return AudioChannelMode.stereo;
  }
}

@immutable
class AudioMarker {
  final String id;
  final int positionMs;
  final String label;

  const AudioMarker({
    required this.id,
    required this.positionMs,
    this.label = '',
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'positionMs': positionMs,
    'label': label,
  };

  factory AudioMarker.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final position = json['positionMs'] ?? json['position_ms'];
    final label = json['label'];
    if (id is! String || id.isEmpty || position is! num || !position.isFinite) {
      throw const FormatException('Invalid audio marker.');
    }
    return AudioMarker(
      id: id,
      positionMs: position.toInt(),
      label: label is String ? label : '',
    );
  }

  AudioMarker copyWith({int? positionMs, String? label}) => AudioMarker(
    id: id,
    positionMs: positionMs ?? this.positionMs,
    label: label ?? this.label,
  );
}

@immutable
class AudioStudioPreferences {
  final bool recallPosition;
  final bool recallSpeed;
  final bool recallPitch;
  final bool recallLoop;
  final bool recallMarkers;
  final bool reloadLastSong;
  final bool exportAsWav;
  final bool tapWaveformToPlayPause;
  final bool limitJumpTo15Seconds;
  final bool autoEnableLoopOnAb;
  final bool showKeyboardAndSpectrum;
  final bool highPrecisionTime;
  final bool disableScreenAutoLock;
  final AudioChannelMode channelMode;

  const AudioStudioPreferences({
    this.recallPosition = true,
    this.recallSpeed = true,
    this.recallPitch = true,
    this.recallLoop = true,
    this.recallMarkers = true,
    this.reloadLastSong = true,
    this.exportAsWav = true,
    this.tapWaveformToPlayPause = true,
    this.limitJumpTo15Seconds = false,
    this.autoEnableLoopOnAb = false,
    this.showKeyboardAndSpectrum = true,
    this.highPrecisionTime = true,
    this.disableScreenAutoLock = false,
    this.channelMode = AudioChannelMode.stereo,
  });

  Map<String, dynamic> toJson() => {
    'recallPosition': recallPosition,
    'recallSpeed': recallSpeed,
    'recallPitch': recallPitch,
    'recallLoop': recallLoop,
    'recallMarkers': recallMarkers,
    'reloadLastSong': reloadLastSong,
    'exportAsWav': exportAsWav,
    'tapWaveformToPlayPause': tapWaveformToPlayPause,
    'limitJumpTo15Seconds': limitJumpTo15Seconds,
    'autoEnableLoopOnAb': autoEnableLoopOnAb,
    'showKeyboardAndSpectrum': showKeyboardAndSpectrum,
    'highPrecisionTime': highPrecisionTime,
    'disableScreenAutoLock': disableScreenAutoLock,
    'channelMode': channelMode.wireName,
  };

  factory AudioStudioPreferences.fromJson(Map<String, dynamic> json) {
    bool read(String key, bool fallback) => json[key] is bool ? json[key] as bool : fallback;
    return AudioStudioPreferences(
      recallPosition: read('recallPosition', true),
      recallSpeed: read('recallSpeed', true),
      recallPitch: read('recallPitch', true),
      recallLoop: read('recallLoop', true),
      recallMarkers: read('recallMarkers', true),
      reloadLastSong: read('reloadLastSong', true),
      exportAsWav: read('exportAsWav', true),
      tapWaveformToPlayPause: read('tapWaveformToPlayPause', true),
      limitJumpTo15Seconds: read('limitJumpTo15Seconds', false),
      autoEnableLoopOnAb: read('autoEnableLoopOnAb', false),
      showKeyboardAndSpectrum: read('showKeyboardAndSpectrum', true),
      highPrecisionTime: read('highPrecisionTime', true),
      disableScreenAutoLock: read('disableScreenAutoLock', false),
      channelMode: AudioChannelMode.fromWire(json['channelMode'] as String?),
    );
  }

  AudioStudioPreferences copyWith({
    bool? recallPosition,
    bool? recallSpeed,
    bool? recallPitch,
    bool? recallLoop,
    bool? recallMarkers,
    bool? reloadLastSong,
    bool? exportAsWav,
    bool? tapWaveformToPlayPause,
    bool? limitJumpTo15Seconds,
    bool? autoEnableLoopOnAb,
    bool? showKeyboardAndSpectrum,
    bool? highPrecisionTime,
    bool? disableScreenAutoLock,
    AudioChannelMode? channelMode,
  }) => AudioStudioPreferences(
    recallPosition: recallPosition ?? this.recallPosition,
    recallSpeed: recallSpeed ?? this.recallSpeed,
    recallPitch: recallPitch ?? this.recallPitch,
    recallLoop: recallLoop ?? this.recallLoop,
    recallMarkers: recallMarkers ?? this.recallMarkers,
    reloadLastSong: reloadLastSong ?? this.reloadLastSong,
    exportAsWav: exportAsWav ?? this.exportAsWav,
    tapWaveformToPlayPause: tapWaveformToPlayPause ?? this.tapWaveformToPlayPause,
    limitJumpTo15Seconds: limitJumpTo15Seconds ?? this.limitJumpTo15Seconds,
    autoEnableLoopOnAb: autoEnableLoopOnAb ?? this.autoEnableLoopOnAb,
    showKeyboardAndSpectrum: showKeyboardAndSpectrum ?? this.showKeyboardAndSpectrum,
    highPrecisionTime: highPrecisionTime ?? this.highPrecisionTime,
    disableScreenAutoLock: disableScreenAutoLock ?? this.disableScreenAutoLock,
    channelMode: channelMode ?? this.channelMode,
  );
}

@immutable
class AudioProject {
  final String id;
  final String ownerId;
  final String assetId;
  final String title;
  final int positionMs;
  final double speed;
  final double pitchSemitones;
  final AudioChannelMode channelMode;
  final bool loopEnabled;
  final int? loopStartMs;
  final int? loopEndMs;
  final List<AudioMarker> markers;
  final DateTime updatedAt;

  const AudioProject({
    required this.id,
    required this.ownerId,
    required this.assetId,
    required this.title,
    required this.positionMs,
    required this.speed,
    required this.pitchSemitones,
    required this.channelMode,
    required this.loopEnabled,
    required this.loopStartMs,
    required this.loopEndMs,
    required this.markers,
    required this.updatedAt,
  });

  factory AudioProject.create({
    required String id,
    required String ownerId,
    required String assetId,
    required String title,
    required AudioStudioPreferences preferences,
    DateTime? now,
  }) => AudioProject(
    id: id,
    ownerId: ownerId,
    assetId: assetId,
    title: title,
    positionMs: 0,
    speed: 1,
    pitchSemitones: 0,
    channelMode: preferences.channelMode,
    loopEnabled: false,
    loopStartMs: null,
    loopEndMs: null,
    markers: const [],
    updatedAt: now ?? DateTime.now().toUtc(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'ownerId': ownerId,
    'assetId': assetId,
    'title': title,
    'positionMs': positionMs,
    'speed': speed,
    'pitchSemitones': pitchSemitones,
    'channelMode': channelMode.wireName,
    'loopEnabled': loopEnabled,
    'loopStartMs': loopStartMs,
    'loopEndMs': loopEndMs,
    'markers': markers.map((marker) => marker.toJson()).toList(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory AudioProject.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final ownerId = json['ownerId'] ?? json['owner_id'];
    final assetId = json['assetId'] ?? json['asset_id'];
    final title = json['title'];
    final updatedAt = json['updatedAt'] ?? json['updated_at'];
    final rawMarkers = json['markers'];
    if (id is! String || ownerId is! String || assetId is! String ||
        title is! String || updatedAt is! String || rawMarkers is! List) {
      throw const FormatException('Invalid audio project.');
    }
    final parsedDate = DateTime.tryParse(updatedAt);
    if (parsedDate == null) throw const FormatException('Invalid project timestamp.');
    return AudioProject(
      id: id,
      ownerId: ownerId,
      assetId: assetId,
      title: title,
      positionMs: _int(json['positionMs'] ?? json['position_ms']),
      speed: _double(json['speed'], 1),
      pitchSemitones: _double(json['pitchSemitones'] ?? json['pitch_semitones'], 0),
      channelMode: AudioChannelMode.fromWire(json['channelMode'] ?? json['channel_mode'] as String?),
      loopEnabled: json['loopEnabled'] == true || json['loop_enabled'] == true,
      loopStartMs: _nullableInt(json['loopStartMs'] ?? json['loop_start_ms']),
      loopEndMs: _nullableInt(json['loopEndMs'] ?? json['loop_end_ms']),
      markers: List<AudioMarker>.unmodifiable(rawMarkers.map((marker) {
        if (marker is! Map<String, dynamic>) throw const FormatException('Invalid marker.');
        return AudioMarker.fromJson(marker);
      })),
      updatedAt: parsedDate.toUtc(),
    );
  }

  AudioProject copyWith({
    String? title,
    int? positionMs,
    double? speed,
    double? pitchSemitones,
    AudioChannelMode? channelMode,
    bool? loopEnabled,
    int? loopStartMs,
    int? loopEndMs,
    bool clearLoopStart = false,
    bool clearLoopEnd = false,
    List<AudioMarker>? markers,
    DateTime? updatedAt,
  }) => AudioProject(
    id: id,
    ownerId: ownerId,
    assetId: assetId,
    title: title ?? this.title,
    positionMs: positionMs ?? this.positionMs,
    speed: speed ?? this.speed,
    pitchSemitones: pitchSemitones ?? this.pitchSemitones,
    channelMode: channelMode ?? this.channelMode,
    loopEnabled: loopEnabled ?? this.loopEnabled,
    loopStartMs: clearLoopStart ? null : loopStartMs ?? this.loopStartMs,
    loopEndMs: clearLoopEnd ? null : loopEndMs ?? this.loopEndMs,
    markers: markers == null ? this.markers : List<AudioMarker>.unmodifiable(markers),
    updatedAt: updatedAt ?? DateTime.now().toUtc(),
  );

  /// Applies duration bounds and the user's recall choices at load time.
  AudioProject normalized({
    required int durationMs,
    required AudioStudioPreferences preferences,
  }) {
    if (durationMs <= 0) throw ArgumentError.value(durationMs, 'durationMs');
    final start = loopStartMs;
    final end = loopEndMs;
    final validLoop = preferences.recallLoop && start != null && end != null &&
        start >= 0 && end <= durationMs && end - start >= 100;
    final normalizedMarkers = (preferences.recallMarkers ? markers : const <AudioMarker>[])
        .take(100)
        .map((marker) => marker.copyWith(
          positionMs: _clampInt(marker.positionMs, 0, durationMs),
          label: marker.label.length > 80 ? marker.label.substring(0, 80) : marker.label,
        ))
        .toList()
      ..sort((a, b) => a.positionMs.compareTo(b.positionMs));
    return copyWith(
      positionMs: preferences.recallPosition ? _clampInt(positionMs, 0, durationMs) : 0,
      speed: preferences.recallSpeed ? normalizeSpeed(speed) : 1,
      pitchSemitones: preferences.recallPitch ? normalizePitch(pitchSemitones) : 0,
      channelMode: preferences.channelMode,
      loopEnabled: preferences.recallLoop && validLoop && loopEnabled,
      loopStartMs: validLoop ? start : null,
      loopEndMs: validLoop ? end : null,
      clearLoopStart: !validLoop,
      clearLoopEnd: !validLoop,
      markers: normalizedMarkers,
    );
  }

  Map<String, dynamic> renderSettings({required bool useLoopRange}) {
    final start = loopStartMs;
    final end = loopEndMs;
    final validLoop = start != null && end != null &&
        start >= 0 && end > start && end - start >= 100;
    if (useLoopRange && !validLoop) {
      throw StateError('Set valid A/B points before exporting the loop range.');
    }
    return {
      'speed': normalizeSpeed(speed),
      'pitchSemitones': normalizePitch(pitchSemitones),
      'channelMode': channelMode.wireName,
      'format': 'wav',
      'range': useLoopRange ? 'loop' : 'full',
      'startMs': useLoopRange ? start : 0,
      'endMs': useLoopRange ? end : null,
    };
  }
}

double normalizeSpeed(double value) {
  if (!value.isFinite) return 1;
  final clamped = value.clamp(0.5, 2.0).toDouble();
  return (clamped * 100).round() / 100;
}

double normalizePitch(double value) {
  if (!value.isFinite) return 0;
  final clamped = value.clamp(-12.0, 12.0).toDouble();
  return (clamped * 100).round() / 100;
}

int jumpDeltaMs(bool limitTo15Seconds, {int customMs = 15000}) {
  return limitTo15Seconds ? math.min(15000, customMs) : customMs;
}

String formatAudioTime(int positionMs, {required bool highPrecision}) {
  final safe = math.max(0, positionMs);
  final hours = safe ~/ 3600000;
  final minutes = (safe ~/ 60000) % 60;
  final seconds = (safe ~/ 1000) % 60;
  final millis = safe % 1000;
  final base = hours > 0
      ? '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}'
      : '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  return highPrecision ? '$base.${millis.toString().padLeft(3, '0')}' : base;
}

int _clampInt(int value, int min, int max) => value < min ? min : value > max ? max : value;
int _int(dynamic value) => value is num && value.isFinite ? value.toInt() : 0;
int? _nullableInt(dynamic value) => value is num && value.isFinite ? value.toInt() : null;
double _double(dynamic value, double fallback) => value is num && value.isFinite ? value.toDouble() : fallback;
