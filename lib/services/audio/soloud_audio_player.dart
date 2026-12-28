import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:http/http.dart' as http;

import '../../core/models/audio/audio_asset.dart';
import '../../core/models/audio/audio_project.dart';
import 'audio_playback_downloader.dart';

const int maxNativePreviewBytes = 200 * 1024 * 1024;
const int maxWebPreviewBytes = 64 * 1024 * 1024;

/// Owns one loaded sound. The engine itself is shared and remains initialized
/// for the app lifetime; signed URLs are never passed to SoLoud or persisted.
class SoLoudAudioPlayer {
  static int _visualizationOwners = 0;
  static Future<void>? _engineInitialization;

  final SoLoud _engine = SoLoud.instance;
  final http.Client _httpClient = http.Client();

  AudioSource? _source;
  SoundHandle? _handle;
  DownloadedAudio? _downloaded;
  Duration _duration = Duration.zero;
  int _generation = 0;
  int _positionMs = 0;
  double _speed = 1;
  double _pitchSemitones = 0;
  bool _loopEnabled = false;
  int? _loopStartMs;
  int? _loopEndMs;
  AudioChannelMode _channelMode = AudioChannelMode.stereo;
  Timer? _positionTimer;
  bool _visualizationOwner = false;
  bool _disposed = false;

  Stream<AudioVisualizationData> get visualizationEvents =>
      _engine.audioVisualizationEvents;

  bool get supportsIndependentLivePitch => !kIsWeb;
  bool get hasSource => _source != null;
  int get positionMs {
    _updatePosition();
    return _positionMs;
  }
  Duration get duration => _duration;
  AudioChannelMode get channelMode => _channelMode;

  String get channelPreviewExplanation {
    if (kIsWeb) {
      return 'Web preview stays stereo. Channel modes are applied exactly by the WAV renderer.';
    }
    switch (_channelMode) {
      case AudioChannelMode.stereo:
        return 'Stereo live preview.';
      case AudioChannelMode.monoLeft:
        return 'Left-biased monitor only; WAV export renders exact Mono Left.';
      case AudioChannelMode.monoRight:
        return 'Right-biased monitor only; WAV export renders exact Mono Right.';
      case AudioChannelMode.leftMinusRight:
        return 'Live preview stays stereo; WAV export renders Left Minus Right exactly.';
      case AudioChannelMode.mono:
        return 'Live preview stays stereo; WAV export renders the exact mono blend.';
    }
  }

  bool get isPlaying {
    _updatePosition();
    final handle = _handle;
    if (handle == null || !_engine.isInitialized) return false;
    try {
      return _engine.getIsValidVoiceHandle(handle) && !_engine.getPause(handle);
    } catch (_) {
      return false;
    }
  }

  void _updatePosition() {
    final handle = _handle;
    if (handle == null || !_engine.isInitialized) return;
    try {
      if (!_engine.getIsValidVoiceHandle(handle)) {
        // An invalid handle after a successful load represents a natural end
        // (or a voice stopped by the engine), not a paused position to resume.
        _positionMs = _duration.inMilliseconds;
        return;
      }
      _positionMs = _engine.getPosition(handle).inMilliseconds
          .clamp(0, _duration.inMilliseconds)
          .toInt();
    } catch (_) {
      // A concurrent natural end/disposal must not break a UI frame.
    }
  }

  Future<void> initialize() async {
    if (_disposed) throw StateError('The audio player is disposed.');

    // SoLoud.init() reinitializes an already initialized engine. Serialize the
    // check and init across all player instances so concurrent screens cannot
    // tear down each other's sources.
    final pending = _engineInitialization;
    if (pending != null) await pending;
    if (_disposed) throw StateError('The audio player is disposed.');
    if (!_engine.isInitialized) {
      final initialization = _engine.init(
        sampleRate: 48000,
        bufferSize: 1024,
        channels: Channels.stereo,
        lowLatency: true,
        automaticCleanup: false,
      );
      _engineInitialization = initialization;
      try {
        await initialization;
      } finally {
        if (identical(_engineInitialization, initialization)) {
          _engineInitialization = null;
        }
      }
    }
    // Disposal may have happened while the native engine was starting.
    if (_disposed) throw StateError('The audio player is disposed.');
    if (!_visualizationOwner) {
      _engine.setVisualizationEnabled(
        true,
        windowSize: 1024,
        kind: VisualizationKind.waveAndFft,
        channel: VisualizationChannel.merged,
      );
      _engine.setFftSmoothing(0.65, attack: 0.35);
      _visualizationOwner = true;
      _visualizationOwners++;
    }
    _positionTimer?.cancel();
    _positionTimer = Timer.periodic(
      const Duration(milliseconds: 50),
      (_) => _updatePosition(),
    );
  }

  Future<Duration> load(
    AudioPlayback playback,
    AudioProject project,
  ) async {
    if (_disposed) throw StateError('The audio player is disposed.');
    final generation = ++_generation;
    await _releaseSource();
    await initialize();
    if (generation != _generation || _disposed) {
      throw const AudioDownloadException('The audio load was cancelled.', statusCode: 499);
    }
    final maxBytes = kIsWeb ? maxWebPreviewBytes : maxNativePreviewBytes;
    final downloaded = await downloadAudioForPlayback(
      url: playback.url,
      assetId: playback.asset.id,
      expectedByteSize: playback.asset.byteSize,
      expectedSha256: playback.asset.sha256,
      maxBytes: maxBytes,
      client: _httpClient,
    );
    if (generation != _generation) {
      await deleteDownloadedAudio(downloaded);
      throw const AudioDownloadException('The audio load was cancelled.', statusCode: 499);
    }

    AudioSource? loaded;
    try {
      final filePath = downloaded.filePath;
      final bytes = downloaded.bytes;
      if (filePath != null) {
        loaded = await _engine.loadFile(filePath, mode: LoadMode.disk);
      } else if (bytes != null) {
        loaded = await _engine.loadMem(
          'sparrow-audio://${downloaded.assetId}',
          bytes,
          mode: LoadMode.disk,
        );
      } else {
        throw const AudioDownloadException('The audio download was empty.', statusCode: 409);
      }
      if (generation != _generation) {
        await _engine.disposeSource(loaded);
        await deleteDownloadedAudio(downloaded);
        throw const AudioDownloadException('The audio load was cancelled.', statusCode: 499);
      }
      final length = _engine.getLength(loaded);
      if (length <= Duration.zero) {
        throw const AudioDownloadException('The decoded audio has no playable duration.', statusCode: 409);
      }

      _source = loaded;
      _downloaded = downloaded;
      _duration = length;
      _positionMs = project.positionMs.clamp(0, length.inMilliseconds).toInt();
      _speed = normalizeSpeed(project.speed);
      _pitchSemitones = normalizePitch(project.pitchSemitones);
      _loopEnabled = project.loopEnabled;
      _loopStartMs = project.loopStartMs;
      _loopEndMs = project.loopEndMs;
      _channelMode = project.channelMode;
      _handle = _startVoice(paused: true);
      await setPitch(_pitchSemitones);
      if (generation != _generation || _disposed) {
        throw const AudioDownloadException('The audio load was cancelled.', statusCode: 499);
      }
      _applyChannelMode();
      await seekTo(_initialPosition());
      if (generation != _generation || _disposed) {
        throw const AudioDownloadException('The audio load was cancelled.', statusCode: 499);
      }
      return length;
    } catch (error) {
      final sourceToDispose = loaded;
      if (sourceToDispose != null && _engine.isInitialized &&
          _engine.isValidAudioSource(sourceToDispose)) {
        try {
          await _engine.disposeSource(sourceToDispose);
        } catch (_) {
          // Preserve the original load error.
        }
      }
      if (!identical(_source, loaded)) await deleteDownloadedAudio(downloaded);
      if (identical(_source, loaded)) await _releaseSource();
      rethrow;
    }
  }

  int _initialPosition() {
    final start = _loopStartMs;
    final end = _loopEndMs;
    if (_loopEnabled && _validLoop(start, end) &&
        (_positionMs < start! || _positionMs >= end!)) {
      return start;
    }
    return _positionMs;
  }

  SoundHandle _startVoice({required bool paused}) {
    final source = _source;
    if (source == null) throw StateError('Load audio before starting playback.');
    final start = _loopStartMs;
    final end = _loopEndMs;
    final validLoop = _validLoop(start, end);
    final handle = _engine.play(
      source,
      paused: paused,
      looping: _loopEnabled && validLoop,
      loopingStartAt: Duration(milliseconds: validLoop ? start! : 0),
      loopingEndAt: validLoop ? Duration(milliseconds: end!) : null,
      scale: _speed,
      preservePitch: PreservePitchMode.music,
      fadeIn: const Duration(milliseconds: 5),
    );
    if (handle.isError || !_engine.getIsValidVoiceHandle(handle)) {
      throw StateError('The audio output could not start this sound.');
    }
    _engine.setLoopFadeTime(handle, const Duration(milliseconds: 5));
    return handle;
  }

  Future<void> play() async {
    if (_source == null) throw StateError('Load audio before pressing play.');
    _updatePosition();
    var handle = _handle;
    if (handle == null || !_engine.getIsValidVoiceHandle(handle)) {
      // Invalid handles are ended/stopped voices. Restart rather than seeking
      // a stale position on a newly created voice.
      _positionMs = _restartPosition();
      handle = _startVoice(paused: false);
      _handle = handle;
      await seekTo(_positionMs);
      return;
    }
    if (_positionMs >= _duration.inMilliseconds) {
      _positionMs = _restartPosition();
      await seekTo(_positionMs);
    }
    _engine.setPause(handle, false, fade: const Duration(milliseconds: 10));
  }

  int _restartPosition() {
    final start = _loopStartMs;
    final end = _loopEndMs;
    return _loopEnabled && _validLoop(start, end) ? start! : 0;
  }

  Future<void> pause() async {
    final handle = _handle;
    if (handle != null && _engine.getIsValidVoiceHandle(handle)) {
      _positionMs = _engine.getPosition(handle).inMilliseconds
          .clamp(0, _duration.inMilliseconds)
          .toInt();
      _engine.setPause(handle, true, fade: const Duration(milliseconds: 10));
    }
  }

  Future<void> togglePlayPause() async {
    if (isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> seekTo(int positionMs) async {
    final maximum = _duration.inMilliseconds;
    final safe = positionMs < 0
        ? 0
        : positionMs > maximum
            ? maximum
            : positionMs;
    _positionMs = safe;
    final handle = _handle;
    if (handle != null && _engine.getIsValidVoiceHandle(handle)) {
      await _engine.seek(handle, Duration(milliseconds: safe));
    }
  }

  Future<void> nudge(int deltaMs) => seekTo(positionMs + deltaMs);

  Future<void> setSpeed(double speed) async {
    _speed = normalizeSpeed(speed);
    final handle = _handle;
    if (handle != null && _engine.getIsValidVoiceHandle(handle)) {
      _engine.setPreservePitch(handle, PreservePitchMode.music);
      _engine.setRelativePlaySpeed(handle, _speed);
    }
  }

  Future<void> setPitch(double semitones) async {
    _pitchSemitones = normalizePitch(semitones);
    final source = _source;
    final handle = _handle;
    if (kIsWeb || source == null || handle == null ||
        !_engine.getIsValidVoiceHandle(handle)) {
      return;
    }
    final filter = source.filters.pitchShiftFilter;
    if (_pitchSemitones == 0) {
      if (filter.isActive) await filter.deactivate();
      return;
    }
    if (!filter.isActive) filter.activate();
    filter.wet(soundHandle: handle).value = 1;
    filter.semitones(soundHandle: handle).value = _pitchSemitones;
  }

  Future<void> setLoop({
    required bool enabled,
    required int? startMs,
    required int? endMs,
  }) async {
    _loopEnabled = enabled;
    _loopStartMs = startMs;
    _loopEndMs = endMs;
    final handle = _handle;
    if (handle == null || !_engine.getIsValidVoiceHandle(handle)) return;

    // Clear the old end first so a new start beyond the previous end never
    // trips SoLoud's region validation while the two bounds are being changed.
    _engine.setLooping(handle, false);
    _engine.setLoopEndPoint(handle, null);
    final valid = _validLoop(startMs, endMs);
    if (valid) {
      _engine.setLoopPoint(handle, Duration(milliseconds: startMs!));
      _engine.setLoopEndPoint(handle, Duration(milliseconds: endMs!));
      _engine.setLoopFadeTime(handle, const Duration(milliseconds: 5));
    } else {
      _engine.setLoopPoint(handle, Duration.zero);
      _loopEnabled = false;
    }
    _engine.setLooping(handle, _loopEnabled && valid);
  }

  Future<void> setChannelMode(AudioChannelMode mode) async {
    _channelMode = mode;
    _applyChannelMode();
  }

  void _applyChannelMode() {
    final handle = _handle;
    if (kIsWeb || handle == null || !_engine.getIsValidVoiceHandle(handle)) return;
    final pan = switch (_channelMode) {
      AudioChannelMode.monoLeft => -1.0,
      AudioChannelMode.monoRight => 1.0,
      // Exact downmix/difference filtering belongs to the offline renderer;
      // center pan is not mislabeled as an exact mono conversion here.
      _ => 0.0,
    };
    _engine.setPan(handle, pan);
  }

  bool _validLoop(int? start, int? end) {
    return start != null && end != null && start >= 0 &&
        end <= _duration.inMilliseconds && end - start >= 100;
  }

  Future<void> unload() async {
    _generation++;
    await _releaseSource();
  }

  Future<void> _releaseSource() async {
    final handle = _handle;
    final source = _source;
    final downloaded = _downloaded;
    _positionTimer?.cancel();
    _positionTimer = null;
    _handle = null;
    _source = null;
    _downloaded = null;
    _duration = Duration.zero;
    _positionMs = 0;
    if (_engine.isInitialized) {
      if (handle != null) {
        try {
          if (_engine.getIsValidVoiceHandle(handle)) await _engine.stop(handle);
        } catch (_) {
          // The voice may have ended naturally.
        }
      }
      if (source != null && _engine.isValidAudioSource(source)) {
        try {
          await _engine.disposeSource(source);
        } catch (_) {
          // Continue with temporary-file cleanup and the next load.
        }
      }
    }
    if (downloaded != null) await deleteDownloadedAudio(downloaded);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    await _releaseSource();
    _httpClient.close();
    if (_visualizationOwner) {
      _visualizationOwner = false;
      _visualizationOwners = (_visualizationOwners - 1).clamp(0, 1 << 30);
      if (_visualizationOwners == 0 && _engine.isInitialized) {
        try {
          _engine.setVisualizationEnabled(false);
        } catch (_) {
          // Another engine owner may already have torn down visualization.
        }
      }
    }
  }
}
