import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';

import '../core/models/audio/audio_project.dart';
import '../core/utils/reel_playback_state.dart';
import 'audio/reel_audio_playback_controller.dart';
import 'media_video_service.dart';

/// The subset of VideoPlayerValue needed by Reel viewers and tests.
class ReelVideoSnapshot {
  const ReelVideoSnapshot({
    this.isInitialized = false,
    this.isPlaying = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.aspectRatio = 1,
    this.playbackSpeed = 1,
  });

  final bool isInitialized;
  final bool isPlaying;
  final Duration position;
  final Duration duration;
  final double aspectRatio;
  final double playbackSpeed;
}

/// A small adapter keeps platform video ownership out of the synchronization
/// logic. The production adapter still creates players only through
/// MediaVideoService, so Storage authorization is not bypassed.
abstract interface class ReelVideoPlayer {
  VideoPlayerController? get platformController;
  ReelVideoSnapshot get snapshot;
  Future<void> initialize();
  Future<void> setLooping(bool looping);
  Future<void> play();
  Future<void> pause();
  Future<void> setVolume(double volume);
  Future<void> setPlaybackSpeed(double speed);
  void addListener(VoidCallback listener);
  void removeListener(VoidCallback listener);
  Future<void> dispose();
}

class PlatformReelVideoPlayer implements ReelVideoPlayer {
  PlatformReelVideoPlayer(this.controller);

  final VideoPlayerController controller;

  @override
  VideoPlayerController get platformController => controller;

  @override
  ReelVideoSnapshot get snapshot {
    final value = controller.value;
    return ReelVideoSnapshot(
      isInitialized: value.isInitialized,
      isPlaying: value.isPlaying,
      position: value.position,
      duration: value.duration,
      aspectRatio: value.isInitialized ? value.aspectRatio : 1,
      playbackSpeed: value.playbackSpeed,
    );
  }

  @override
  Future<void> initialize() => controller.initialize();

  @override
  Future<void> setLooping(bool looping) => controller.setLooping(looping);

  @override
  Future<void> play() => controller.play();

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> setVolume(double volume) => controller.setVolume(volume);

  @override
  Future<void> setPlaybackSpeed(double speed) =>
      controller.setPlaybackSpeed(speed);

  @override
  void addListener(VoidCallback listener) => controller.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      controller.removeListener(listener);

  @override
  Future<void> dispose() => MediaVideoService.disposeController(controller);
}

typedef ReelVideoPlayerFactory = Future<ReelVideoPlayer> Function(String url);
typedef ReelAudioPlayerFactory = ReelAudioPlaybackController Function();

Future<ReelVideoPlayer> _createPlatformVideoPlayer(String url) async {
  return PlatformReelVideoPlayer(await MediaVideoService.createController(url));
}

Future<void> _disposeVideoPlayer(ReelVideoPlayer video) async {
  try {
    await video.dispose();
  } catch (error) {
    debugPrint('Reel video disposal failed: $error');
  }
}

Future<void> _disposeAudioPlayer(ReelAudioPlaybackController audio) async {
  try {
    await audio.close();
  } catch (error) {
    debugPrint('Reel soundtrack disposal failed: $error');
  }
}

/// Owns one Reel's video and optional attached soundtrack.
///
/// Video commands are serialized and coalesced. Audio loading runs separately
/// so a slow authorization/download cannot delay a route or app-background
/// pause. Every asynchronous completion checks both the load generation and
/// player identity before changing state or starting another native operation.
class ReelPlaybackController {
  ReelPlaybackController({
    ReelVideoPlayerFactory? videoFactory,
    ReelAudioPlayerFactory? audioFactory,
    VoidCallback? onStateChanged,
    VoidCallback? onVideoChanged,
  })  : _videoFactory = videoFactory ?? _createPlatformVideoPlayer,
        _audioFactory = audioFactory ?? ReelAudioPlaybackController.new,
        _onStateChanged = onStateChanged,
        _onVideoChanged = onVideoChanged;

  final ReelVideoPlayerFactory _videoFactory;
  final ReelAudioPlayerFactory _audioFactory;
  VoidCallback? _onStateChanged;
  VoidCallback? _onVideoChanged;

  ReelVideoPlayer? _video;
  ReelAudioPlaybackController? _audio;
  String? _reelId;
  String? _audioAssetId;
  int _loadGeneration = 0;
  bool _disposed = false;
  bool _isInitialized = false;
  bool _isPlaying = false;
  bool _hasVideoError = false;
  bool _hasAudioError = false;
  bool _userPaused = false;
  bool _isCurrent = true;
  bool _isRouteActive = true;
  bool _isAppActive = true;
  int _overlayDepth = 0;
  double _playbackSpeed = 1;
  double? _appliedVideoVolume;
  Future<void>? _playerTransition;
  Future<void>? _disposal;

  // A single app-wide handoff queue prevents two Reel routes/cards from
  // starting their native players before the outgoing player has paused.
  static ReelPlaybackController? _activeOwner;
  static final Set<ReelPlaybackController> _pendingUpdates =
      <ReelPlaybackController>{};
  static bool _globalDrainRunning = false;
  static int _nextActivation = 0;
  int _activation = 0;

  VideoPlayerController? get videoController => _video?.platformController;
  bool get isInitialized => _isInitialized;
  bool get isPlaying => _isPlaying;
  bool get hasVideoError => _hasVideoError;
  bool get hasAudioError => _hasAudioError;
  bool get hasAttachedAudio =>
      _reelId != null && _audioAssetId != null;
  bool get _personalShouldPlay =>
      !_userPaused &&
      _overlayDepth == 0 &&
      shouldPlayReel(
        isCurrent: _isCurrent,
        isRouteActive: _isRouteActive,
        isAppActive: _isAppActive,
      );
  bool get shouldPlay =>
      _personalShouldPlay && identical(_activeOwner, this);
  double get playbackSpeed => _playbackSpeed;
  double get aspectRatio => _video?.snapshot.aspectRatio ?? 1;
  Duration get videoPosition => _video?.snapshot.position ?? Duration.zero;
  Duration get videoDuration => _video?.snapshot.duration ?? Duration.zero;
  bool get isVideoPlaying => _video?.snapshot.isPlaying ?? false;

  set onStateChanged(VoidCallback? callback) => _onStateChanged = callback;
  set onVideoChanged(VoidCallback? callback) => _onVideoChanged = callback;

  Future<void> load({
    required String reelId,
    required String? videoUrl,
    String? audioAssetId,
  }) async {
    if (_disposed) return;
    final generation = ++_loadGeneration;
    _reelId = reelId.isNotEmpty ? reelId : null;
    _audioAssetId = audioAssetId?.isNotEmpty == true ? audioAssetId : null;
    _isInitialized = false;
    _isPlaying = false;
    _hasVideoError = false;
    _hasAudioError = false;
    _userPaused = false;
    _appliedVideoVolume = null;
    final audioTransition = _resetAudio();
    final previous = _video;
    final priorTransition = _playerTransition;
    final transition = Future.wait([
      if (priorTransition != null) priorTransition,
      audioTransition,
      if (previous != null) _disposeVideoPlayer(previous),
    ]);
    _playerTransition = transition;
    _video = null;
    if (previous != null) previous.removeListener(_handleVideoChanged);
    _activateIfNeeded();
    _requestUpdate();
    _notifyState();
    await transition;
    if (identical(_playerTransition, transition)) _playerTransition = null;
    if (!_isCurrentLoad(generation)) return;

    if (videoUrl == null || videoUrl.isEmpty) {
      _hasVideoError = true;
      _notifyState();
      return;
    }

    try {
      final video = await _videoFactory(videoUrl);
      if (!_isCurrentLoad(generation)) {
        await _disposeVideoPlayer(video);
        return;
      }
      _video = video;
      await video.initialize();
      if (!_isCurrentVideo(generation, video)) return;
      await video.setLooping(true);
      if (!_isCurrentVideo(generation, video)) return;
      if (!video.snapshot.isInitialized) {
        throw StateError('The Reel video initialized without a playable value.');
      }
      video.addListener(_handleVideoChanged);
      _isInitialized = true;
      _hasVideoError = false;
      _notifyState();
      _requestUpdate();
    } catch (error) {
      debugPrint('Reel video could not be initialized: $error');
      await _failVideo(generation, _video);
    }
  }

  void setCurrent(bool value) {
    if (_isCurrent == value) return;
    _isCurrent = value;
    _activateIfNeeded();
    _requestUpdate();
  }

  void setRouteActive(bool value) {
    if (_isRouteActive == value) return;
    _isRouteActive = value;
    _activateIfNeeded();
    _requestUpdate();
  }

  void setAppActive(bool value) {
    if (_isAppActive == value) return;
    _isAppActive = value;
    _activateIfNeeded();
    _requestUpdate();
  }

  /// Pauses for a modal overlay until it closes. Depth is required because
  /// Detail can open a collection sheet or dialog directly from its options
  /// sheet. A finally block releases the gate even when presenting fails.
  Future<T> runOverlay<T>(Future<T> Function() show) async {
    if (_disposed) throw StateError('The Reel playback controller is disposed.');
    _overlayDepth++;
    _requestUpdate();
    try {
      return await show();
    } finally {
      _overlayDepth--;
      if (!_disposed) {
        _activateIfNeeded();
        _requestUpdate();
      }
    }
  }

  void togglePlayPause() {
    if (!_isInitialized || _disposed) return;
    _userPaused = _video?.snapshot.isPlaying ?? _isPlaying;
    _activateIfNeeded();
    _requestUpdate();
  }

  void setPlaybackSpeed(double speed) {
    final normalized = normalizeSpeed(speed);
    if (_playbackSpeed == normalized) return;
    _playbackSpeed = normalized;
    _notifyState();
    _requestUpdate();
  }

  void _activateIfNeeded() {
    if (_disposed || !_personalShouldPlay) return;
    final previous = _activeOwner;
    _activeOwner = this;
    _activation = ++_nextActivation;
    if (previous != null && !identical(previous, this)) {
      previous._requestUpdate();
    }
  }

  void _requestUpdate() {
    _pendingUpdates.add(this);
    _scheduleGlobalDrain();
  }

  static void _scheduleGlobalDrain() {
    if (_globalDrainRunning) return;
    _globalDrainRunning = true;
    unawaited(_drainGlobalUpdates());
  }

  static Future<void> _drainGlobalUpdates() async {
    try {
      while (_pendingUpdates.isNotEmpty) {
        final batch = List<ReelPlaybackController>.from(_pendingUpdates);
        _pendingUpdates.clear();
        var owner = _activeOwner;
        if (owner == null || owner._disposed) {
          final candidates = batch
              .where((controller) =>
                  !controller._disposed && controller._personalShouldPlay)
              .toList()
            ..sort((a, b) => b._activation.compareTo(a._activation));
          owner = candidates.isEmpty ? null : candidates.first;
          _activeOwner = owner;
        }

        ReelPlaybackController? playOwner;
        if (owner != null &&
            !owner._disposed &&
            owner._personalShouldPlay &&
            batch.any((controller) => identical(controller, owner))) {
          playOwner = owner;
        }
        // Pause and clean up every outgoing player before the incoming owner.
        for (final controller in batch) {
          if (!identical(controller, playOwner)) {
            await controller._applyScheduledUpdate();
          }
        }
        if (playOwner != null) await playOwner._applyScheduledUpdate();
      }
    } finally {
      _globalDrainRunning = false;
      if (_pendingUpdates.isNotEmpty) _scheduleGlobalDrain();
    }
  }

  Future<void> _applyScheduledUpdate() async {
    final transition = _playerTransition;
    final disposal = _disposal;
    await Future.wait([
      if (transition != null) transition,
      if (disposal != null) disposal,
    ]);
    if (_disposed) return;
    final generation = _loadGeneration;
    final video = _video;
    if (video == null || !_isInitialized) return;
    try {
      await _applyLatestPlayback(generation, video);
    } catch (error) {
      debugPrint('Reel playback command failed: $error');
      await _failVideo(generation, video);
    }
  }

  Future<void> _applyLatestPlayback(
    int generation,
    ReelVideoPlayer video,
  ) async {
    if (!_isCurrentVideo(generation, video)) return;
    if (video.snapshot.playbackSpeed != _playbackSpeed) {
      await video.setPlaybackSpeed(_playbackSpeed);
      if (!_isCurrentVideo(generation, video)) return;
    }

    final play = shouldPlay;
    // On pause, silence/stop both sources before restoring the original track's
    // volume. On play, mute the original before either source can become audible.
    if (!play && (video.snapshot.isPlaying || _isPlaying)) {
      await video.pause();
      if (!_isCurrentVideo(generation, video) || play != shouldPlay) return;
    }
    if (play) {
      await _applyVideoVolume(generation, video);
      if (!_isCurrentVideo(generation, video) || play != shouldPlay) return;
      if (!video.snapshot.isPlaying) {
        await video.play();
        if (!_isCurrentVideo(generation, video) || play != shouldPlay) return;
      }
    }

    if (!_isCurrentVideo(generation, video) || play != shouldPlay) return;
    // Platform listeners fire before play/pause futures complete. Resolve state
    // from the completed command before another source is allowed to start.
    final resolvedPlaying = play && video.snapshot.isPlaying;
    if (_isPlaying != resolvedPlaying) {
      _isPlaying = resolvedPlaying;
      _notifyState();
    }
    if (play) {
      if (!_isPlaying) {
        await _failVideo(generation, video);
        return;
      }
      _startAudio(generation, video);
    } else {
      await _syncAudio(generation, video);
      if (!_isCurrentVideo(generation, video)) return;
      await _applyVideoVolume(generation, video);
    }
  }

  Future<void> _applyVideoVolume(
    int generation,
    ReelVideoPlayer video,
  ) async {
    final volume = reelVideoVolume(
      shouldPlay: shouldPlay,
      hasAttachedAudio: hasAttachedAudio,
      audioFailed: _hasAudioError,
    );
    if (_appliedVideoVolume == volume) return;
    await video.setVolume(volume);
    if (_isCurrentVideo(generation, video)) _appliedVideoVolume = volume;
  }

  void _startAudio(int generation, ReelVideoPlayer video) {
    if (!_isCurrentVideo(generation, video)) return;
    final reelId = _reelId;
    final assetId = _audioAssetId;
    if (reelId == null || assetId == null) return;
    final existing = _audio;
    if (existing != null &&
        existing.reelId == reelId &&
        existing.assetId == assetId) {
      // A failed source stays failed until an explicit reload. This avoids a
      // failure -> volume fallback -> immediate retry loop on every video tick.
      if (existing.isReady) unawaited(_syncAudio(generation, video));
      return; // An in-flight open synchronizes the latest state on completion.
    }
    if (existing != null) {
      final priorTransition = _playerTransition;
      final transition = Future.wait([
        if (priorTransition != null) priorTransition,
        _resetAudio(),
      ]);
      _playerTransition = transition;
      unawaited(() async {
        await transition;
        if (identical(_playerTransition, transition)) {
          _playerTransition = null;
        }
        _requestUpdate();
      }());
      return;
    }

    final audio = _audioFactory();
    _audio = audio;
    _hasAudioError = false;
    _notifyState();
    unawaited(() async {
      try {
        await audio.open(
          reelId: reelId,
          assetId: assetId,
          videoPositionMs: video.snapshot.position.inMilliseconds,
          speed: video.snapshot.playbackSpeed,
        );
      } catch (error) {
        debugPrint('Reel soundtrack open failed: $error');
        if (_isCurrentVideo(generation, video) &&
            identical(_audio, audio)) {
          // Keep the failed identity so the update loop does not retry forever.
          _hasAudioError = true;
          _notifyState();
          _requestUpdate();
        }
        return;
      }
      if (!_isCurrentVideo(generation, video) ||
          !identical(_audio, audio)) {
        return;
      }
      _hasAudioError = audio.hasError;
      _notifyState();
      unawaited(_syncAudio(generation, video));
      // Re-evaluate original-video volume now that loading succeeded/failed.
      _requestUpdate();
    }());
  }

  Future<void> _syncAudio(int generation, ReelVideoPlayer video) async {
    final audio = _audio;
    if (!_isCurrentVideo(generation, video) ||
        audio == null ||
        !audio.isReady) {
      return;
    }
    // Never start a second audible track if muting the original failed. The
    // attached source remains paused until a later update applies volume zero.
    final originalMuted = !hasAttachedAudio || _appliedVideoVolume == 0;
    final play = shouldPlay &&
        _isPlaying &&
        video.snapshot.isPlaying &&
        originalMuted;
    final hadError = _hasAudioError;
    await audio.sync(
      videoPositionMs: video.snapshot.position.inMilliseconds,
      isPlaying: play,
      speed: video.snapshot.playbackSpeed,
    );
    if (!_isCurrentVideo(generation, video) ||
        !identical(_audio, audio)) {
      return;
    }
    if (hadError != audio.hasError) {
      _hasAudioError = audio.hasError;
      _notifyState();
      _requestUpdate();
    }
  }

  void _handleVideoChanged() {
    if (_disposed) return;
    _onVideoChanged?.call();
    final video = _video;
    if (video == null || !_isInitialized) return;
    if (video.snapshot.isPlaying != _isPlaying) _requestUpdate();
    unawaited(_syncAudio(_loadGeneration, video));
  }

  Future<void> _failVideo(int generation, ReelVideoPlayer? video) async {
    if (!_isCurrentLoad(generation)) return;
    if (video != null && !identical(_video, video)) return;
    _loadGeneration++;
    _isInitialized = false;
    _isPlaying = false;
    _hasVideoError = true;
    _appliedVideoVolume = null;
    final audioTransition = _resetAudio();
    if (video != null) {
      _video = null;
      video.removeListener(_handleVideoChanged);
    }
    await Future.wait([
      audioTransition,
      if (video != null) _disposeVideoPlayer(video),
    ]);
    _notifyState();
  }

  Future<void> _resetAudio() async {
    final audio = _audio;
    _audio = null;
    if (audio != null) await _disposeAudioPlayer(audio);
  }

  bool _isCurrentLoad(int generation) =>
      !_disposed && generation == _loadGeneration;

  bool _isCurrentVideo(int generation, ReelVideoPlayer video) =>
      _isCurrentLoad(generation) && identical(_video, video);

  void _notifyState() {
    if (!_disposed) _onStateChanged?.call();
  }

  Future<void> dispose() {
    final pending = _disposal;
    if (pending != null) return pending;
    _disposed = true;
    _loadGeneration++;
    _isInitialized = false;
    _isPlaying = false;
    _onStateChanged = null;
    _onVideoChanged = null;
    final video = _video;
    final audio = _audio;
    final transition = _playerTransition;
    _video = null;
    _audio = null;
    _playerTransition = null;
    if (video != null) video.removeListener(_handleVideoChanged);
    final disposal = Future.wait([
      if (transition != null) transition,
      if (video != null) _disposeVideoPlayer(video),
      if (audio != null) _disposeAudioPlayer(audio),
    ]).whenComplete(() {
      if (identical(_activeOwner, this)) _activeOwner = null;
      _requestUpdate();
    });
    _disposal = disposal;
    _requestUpdate();
    return disposal;
  }
}
