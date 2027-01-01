import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/models/audio/audio_asset.dart';
import '../../core/models/audio/audio_project.dart';
import '../../core/utils/reel_playback_state.dart';
import '../audio_api_service.dart';
import 'soloud_audio_player.dart';

const int reelAudioDriftToleranceMs = 400;
const Duration reelAudioOpenTimeout = Duration(seconds: 30);

/// Owns the optional soundtrack for one Reel card. The native engine is shared,
/// but this controller owns exactly one source and one requested parent grant.
class ReelAudioPlaybackController {
  ReelAudioPlaybackController({
    AudioApiService? api,
    SoLoudAudioPlayer? player,
    Duration? openTimeout,
  })  : _api = api ?? AudioApiService(),
        _player = player ?? SoLoudAudioPlayer(),
        _openTimeout = openTimeout ?? reelAudioOpenTimeout {
    if (_openTimeout <= Duration.zero) {
      throw ArgumentError.value(
        _openTimeout,
        'openTimeout',
        'Must be greater than zero.',
      );
    }
  }

  final AudioApiService _api;
  final SoLoudAudioPlayer _player;
  final Duration _openTimeout;

  int _generation = 0;
  bool _disposed = false;
  bool _ready = false;
  bool _loading = false;
  Object? _error;
  String? _reelId;
  String? _assetId;
  double _speed = 1;

  bool _syncRunning = false;
  _ReelAudioSync? _pendingSync;
  Completer<void>? _syncDone;

  bool get isReady => _ready;
  bool get isLoading => _loading;
  bool get hasError => _error != null;
  bool get isPlaying => _ready && _player.isPlaying;
  String? get reelId => _reelId;
  String? get assetId => _assetId;

  Future<void> open({
    required String reelId,
    required String assetId,
    required int videoPositionMs,
    required double speed,
  }) async {
    if (_disposed) return;
    if (reelId.isEmpty || assetId.isEmpty) {
      throw ArgumentError('A Reel and audio asset ID are required.');
    }
    final generation = ++_generation;
    _ready = false;
    _loading = true;
    _error = null;
    _reelId = reelId;
    _assetId = assetId;

    final stopwatch = Stopwatch()..start();
    Future<T> beforeDeadline<T>(Future<T> Function() operation) {
      final remaining = _openTimeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        return Future<T>.error(
          TimeoutException('Reel soundtrack opening timed out.', _openTimeout),
        );
      }
      return operation().timeout(remaining);
    }

    try {
      final syncDone = _syncDone;
      if (syncDone != null) await beforeDeadline(() => syncDone.future);
      if (!_isCurrentOpen(generation)) return;
      await beforeDeadline(() => _player.unload());
      if (!_isCurrentOpen(generation)) return;
      final playback = await beforeDeadline(
        () => _api.getPlayback(
          assetId,
          parentType: AudioParentType.reel,
          parentId: reelId,
        ),
      );
      if (!_isCurrentOpen(generation)) return;
      final assetDurationMs = playback.asset.durationMs;
      if (assetDurationMs == null || assetDurationMs <= 0) {
        throw const FormatException('The Reel soundtrack has no valid duration.');
      }
      final normalizedSpeed = normalizeSpeed(speed);
      final project = AudioProject.create(
        id: 'reel:$reelId:$assetId',
        ownerId: playback.asset.ownerId,
        assetId: assetId,
        title: playback.asset.title,
        preferences: const AudioStudioPreferences(),
      ).copyWith(
        positionMs: reelAudioPositionForVideo(
          videoPositionMs,
          assetDurationMs,
        ),
        speed: normalizedSpeed,
      );
      final loadedDuration = await beforeDeadline(
        () => _player.load(playback, project),
      );
      if (!_isCurrentOpen(generation)) return;
      final durationMs = loadedDuration.inMilliseconds;
      if (durationMs <= 0) {
        throw const FormatException('The decoded Reel soundtrack is empty.');
      }
      // Use decoded duration rather than trusting possibly stale metadata for
      // the native loop endpoints. Short sounds are restarted by sync instead.
      await beforeDeadline(
        () => _player.setLoop(
          enabled: true,
          startMs: 0,
          endMs: durationMs,
        ),
      );
      if (!_isCurrentOpen(generation)) return;
      await beforeDeadline(
        () => _player.seekTo(
          reelAudioPositionForVideo(videoPositionMs, durationMs),
        ),
      );
      if (!_isCurrentOpen(generation)) return;
      _speed = normalizedSpeed;
      _ready = true;
      _loading = false;
      _error = null;
    } catch (error) {
      if (!_isCurrentOpen(generation)) return;
      // Invalidate every continuation of this open before cleanup. In
      // particular, a timed-out authorization/download must never finish late
      // and mark the source ready after the UI restored the original track.
      _generation++;
      _ready = false;
      _loading = false;
      _error = error;
      _cleanupFailedSource();
      debugPrint('Reel soundtrack could not be loaded: $error');
    }
  }

  /// Coalesces high-frequency VideoPlayer notifications to the latest state.
  /// Every caller shares the current drain future, so pause/resume cannot be
  /// reordered by a slower older synchronization operation.
  Future<void> sync({
    required int videoPositionMs,
    required bool isPlaying,
    required double speed,
  }) {
    if (_disposed) return Future<void>.value();
    _pendingSync = _ReelAudioSync(
      videoPositionMs: videoPositionMs,
      isPlaying: isPlaying,
      speed: speed,
    );
    final done = _syncDone ??= Completer<void>();
    if (!_syncRunning) unawaited(_drainSync());
    return done.future;
  }

  Future<void> _drainSync() async {
    _syncRunning = true;
    try {
      while (!_disposed) {
        final next = _pendingSync;
        if (next == null) break;
        _pendingSync = null;
        await _syncNow(next);
      }
    } catch (error) {
      debugPrint('Reel soundtrack synchronization failed: $error');
    } finally {
      _syncRunning = false;
      final done = _syncDone;
      _syncDone = null;
      if (done != null && !done.isCompleted) done.complete();
    }
  }

  Future<void> _syncNow(_ReelAudioSync sync) async {
    final generation = _generation;
    if (!_canSync(generation)) return;
    final durationMs = _player.duration.inMilliseconds;
    if (durationMs <= 0) {
      _failSync(generation, const FormatException('Invalid Reel audio duration.'));
      return;
    }
    try {
      final normalizedSpeed = normalizeSpeed(sync.speed);
      if (normalizedSpeed != _speed) {
        await _player.setSpeed(normalizedSpeed);
        if (!_canSync(generation)) return;
        _speed = normalizedSpeed;
      }
      if (!sync.isPlaying) {
        await _player.pause();
        return;
      }
      if (!_player.isPlaying) await _player.play();
      if (!_canSync(generation)) return;
      final expected = reelAudioPositionForVideo(
        sync.videoPositionMs,
        durationMs,
      );
      if ((_player.positionMs - expected).abs() > reelAudioDriftToleranceMs) {
        await _player.seekTo(expected);
      }
    } catch (error) {
      if (generation == _generation && !_disposed) {
        _failSync(generation, error);
      }
    }
  }

  bool _canSync(int generation) =>
      !_disposed && _ready && generation == _generation;

  bool _isCurrentOpen(int generation) =>
      !_disposed && generation == _generation;

  void _failSync(int generation, Object error) {
    if (!_canSync(generation)) return;
    _ready = false;
    _error = error;
    _cleanupFailedSource();
    debugPrint('Reel soundtrack playback failed: $error');
  }

  void _cleanupFailedSource() {
    // Start invalidation/release now, but never make the caller's fallback wait
    // for a native stop, source disposal, or temporary-file deletion. The
    // generation checks above prevent late work from becoming ready again.
    final cleanup = _player.unload();
    unawaited(() async {
      try {
        await cleanup;
      } catch (error) {
        debugPrint('Reel soundtrack cleanup failed: $error');
      }
    }());
  }

  Future<void> close() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _ready = false;
    _loading = false;
    _pendingSync = null;
    final done = _syncDone;
    if (done != null) await done.future;
    await _player.dispose();
  }
}

class _ReelAudioSync {
  const _ReelAudioSync({
    required this.videoPositionMs,
    required this.isPlaying,
    required this.speed,
  });

  final int videoPositionMs;
  final bool isPlaying;
  final double speed;
}
