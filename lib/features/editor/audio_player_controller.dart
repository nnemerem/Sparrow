import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/audio/audio_asset.dart';
import '../../core/models/audio/audio_project.dart';
import '../../core/models/audio/audio_render.dart';
import '../../core/services/audio_project_store.dart';
import '../../services/audio/audio_playback_downloader.dart';
import '../../services/audio/soloud_audio_player.dart';
import '../../services/audio_api_service.dart';

class AudioPlayerController extends ChangeNotifier {
  final AudioApiService _api;
  final SoLoudAudioPlayer _player;
  final AudioProjectStore? _projectStore;
  final String? _userId;

  AudioPlayerController({
    AudioApiService? api,
    SoLoudAudioPlayer? player,
    AudioProjectStore? projectStore,
    String? userId,
  })  : _api = api ?? AudioApiService(),
        _player = player ?? SoLoudAudioPlayer(),
        _projectStore = projectStore,
        _userId = userId;

  AudioAsset? _asset;
  AudioProject? _project;
  AudioStudioPreferences _preferences = const AudioStudioPreferences();
  AudioRenderJob? _renderJob;
  Timer? _ticker;
  Stream<AudioVisualizationData>? _visualizationEvents;
  int _generation = 0;
  int _renderGeneration = 0;
  int _positionMs = 0;
  int _durationMs = 0;
  bool _loading = false;
  bool _playing = false;
  bool _rendering = false;
  bool _saving = false;
  bool _closed = false;
  String? _error;

  AudioAsset? get asset => _asset;
  AudioProject? get project => _project;
  AudioStudioPreferences get preferences => _preferences;
  AudioRenderJob? get renderJob => _renderJob;
  Stream<AudioVisualizationData>? get visualizationEvents => _visualizationEvents;
  String? get currentAssetId => _asset?.id;
  int get positionMs => _positionMs;
  int get durationMs => _durationMs;
  double get speed => _project?.speed ?? 1;
  double get pitchSemitones => _project?.pitchSemitones ?? 0;
  bool get loopEnabled => _project?.loopEnabled ?? false;
  int? get loopStartMs => _project?.loopStartMs;
  int? get loopEndMs => _project?.loopEndMs;
  List<AudioMarker> get markers => _project?.markers ?? const [];
  AudioChannelMode get channelMode => _project?.channelMode ?? _preferences.channelMode;
  bool get isLoading => _loading;
  bool get isPlaying => _playing;
  bool get isRendering => _rendering;
  bool get isSaving => _saving;
  bool get hasAudio => _asset != null && _durationMs > 0;
  bool get _canControlPlayback => !_closed && !_loading && hasAudio;
  String? get error => _error;
  bool get supportsIndependentLivePitch => _player.supportsIndependentLivePitch;
  bool get canEdit {
    final userId = _userId;
    final ownerId = _asset?.ownerId;
    return userId != null && ownerId != null && ownerId == userId;
  }
  String get channelPreviewExplanation => !canEdit
      ? 'Community preview only. Exact channel conversion is available when editing your own uploads.'
      : _player.channelPreviewExplanation;

  Future<void> preview(AudioAsset asset) async {
    if (_closed) return;
    if (currentAssetId == asset.id && hasAudio) {
      await togglePlayPause();
      return;
    }
    await openAsset(asset, autoplay: true, persist: false);
  }

  Future<void> openAsset(
    AudioAsset asset, {
    AudioParentType? parentType,
    String? parentId,
    bool autoplay = false,
    bool persist = true,
  }) async {
    if (_closed) return;
    if ((parentType == null) != (parentId == null)) {
      throw ArgumentError('parentType and parentId must be supplied together.');
    }
    final generation = await _beginLoad();
    if (_closed || generation != _generation) return;
    try {
      final playback = await _api.getPlayback(
        asset.id,
        parentType: parentType,
        parentId: parentId,
      );
      if (_closed || generation != _generation) return;
      await openPlayback(
        playback,
        autoplay: autoplay,
        persist: persist,
        generation: generation,
      );
    } catch (error) {
      _failLoad(generation, error);
    }
  }

  Future<void> openPlayback(
    AudioPlayback playback, {
    bool autoplay = false,
    bool persist = true,
    int? generation,
  }) async {
    final loadGeneration = generation ?? await _beginLoad();
    if (_closed || loadGeneration != _generation) return;
    final asset = playback.asset;
    final duration = asset.durationMs ?? 0;
    if (duration <= 0) {
      _failLoad(loadGeneration, const FormatException('Audio duration is unavailable.'));
      return;
    }
    try {
      final store = _projectStore;
      final userId = _userId;
      if (persist && store != null && userId != null) {
        _preferences = await store.getPreferences(userId);
      }
      AudioProject project;
      if (persist && store != null && userId != null) {
        project = await store.getProject(
              userId: userId,
              assetId: asset.id,
              durationMs: duration,
              preferences: _preferences,
            ) ??
            AudioProject.create(
              id: 'project:$userId:${asset.id}',
              ownerId: userId,
              assetId: asset.id,
              title: asset.title,
              preferences: _preferences,
            );
      } else {
        project = AudioProject.create(
          id: 'preview:${asset.id}',
          ownerId: asset.ownerId,
          assetId: asset.id,
          title: asset.title,
          preferences: _preferences,
        );
      }
      project = project.normalized(
        durationMs: duration,
        preferences: _preferences,
      );
      if (_closed || loadGeneration != _generation) return;
      final loadedDuration = await _player.load(playback, project);
      if (loadGeneration != _generation || _closed) return;
      _asset = asset;
      _project = project;
      _durationMs = loadedDuration.inMilliseconds;
      _positionMs = _player.positionMs;
      _visualizationEvents = _player.visualizationEvents;
      _loading = false;
      _error = null;
      _renderJob = null;
      _startTicker();
      _notify();
      if (persist && store != null && userId != null) {
        await _persistProject();
        if (!_closed && loadGeneration == _generation &&
            _preferences.reloadLastSong) {
          await store.setLastAssetId(userId, asset.id);
        }
      }
      if (autoplay && loadGeneration == _generation && !_closed) {
        await _player.play();
        if (loadGeneration != _generation || _closed) return;
        _playing = _player.isPlaying;
        _notify();
      }
    } catch (error) {
      _failLoad(loadGeneration, error);
    }
  }

  Future<int> _beginLoad() async {
    if (_closed) return _generation;
    final generation = ++_generation;
    _renderGeneration++;
    _ticker?.cancel();
    _loading = true;
    _playing = false;
    _rendering = false;
    _error = null;
    _notify();
    // Cancel an older native download before starting the new authorization
    // request. SoLoudAudioPlayer also checks its own generation after loading.
    await _player.unload();
    return generation;
  }

  void _failLoad(int generation, Object error) {
    if (generation != _generation || _closed) return;
    _loading = false;
    _playing = false;
    _error = error is AudioApiException || error is AudioDownloadException
        ? error.toString()
        : 'This sound could not be loaded. It may have been removed or made private.';
    debugPrint('Audio load failed: $error');
    _notify();
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (_closed || !hasAudio) return;
      _positionMs = _player.positionMs.clamp(0, _durationMs);
      final playing = _player.isPlaying;
      if (playing != _playing) _playing = playing;
      _notify();
    });
  }

  Future<void> pause() async {
    if (hasAudio && _player.isPlaying) await togglePlayPause();
  }

  Future<void> togglePlayPause() async {
    if (!_canControlPlayback) return;
    final generation = _generation;
    try {
      await _player.togglePlayPause();
      if (!_canControlPlayback || generation != _generation) return;
      _playing = _player.isPlaying;
      _positionMs = _player.positionMs;
      if (!_playing) await _persistProject();
      _notify();
    } catch (error) {
      if (_canControlPlayback && generation == _generation) {
        _setActionError('Playback could not start. Try loading the sound again.', error);
      }
    }
  }

  Future<void> seekTo(int value, {bool persist = true}) async {
    if (!_canControlPlayback) return;
    final generation = _generation;
    await _player.seekTo(value);
    if (!_canControlPlayback || generation != _generation) return;
    _positionMs = _player.positionMs.clamp(0, _durationMs);
    _replaceProject(_project?.copyWith(positionMs: _positionMs));
    _notify();
    if (persist) await _persistProject();
  }

  Future<void> nudge(int deltaMs) => seekTo(_positionMs + deltaMs);

  Future<void> setSpeed(double value, {bool persist = true}) async {
    if (!_canControlPlayback) return;
    final generation = _generation;
    final normalized = normalizeSpeed(value);
    await _player.setSpeed(normalized);
    if (!_canControlPlayback || generation != _generation) return;
    _replaceProject(_project?.copyWith(speed: normalized));
    _notify();
    if (persist) await _persistProject();
  }

  Future<void> setPitch(double value, {bool persist = true}) async {
    if (!_player.supportsIndependentLivePitch) {
      throw UnsupportedError('Independent live pitch is available in the native app; use WAV export on web.');
    }
    if (!_canControlPlayback) return;
    final generation = _generation;
    final normalized = normalizePitch(value);
    await _player.setPitch(normalized);
    if (!_canControlPlayback || generation != _generation) return;
    _replaceProject(_project?.copyWith(pitchSemitones: normalized));
    _notify();
    if (persist) await _persistProject();
  }

  Future<void> setChannelMode(AudioChannelMode mode) async {
    if (!_canControlPlayback) return;
    final generation = _generation;
    await _player.setChannelMode(mode);
    if (!_canControlPlayback || generation != _generation) return;
    _replaceProject(_project?.copyWith(channelMode: mode));
    _notify();
    await _persistProject();
  }

  Future<void> setLoopStart(int value) async {
    if (!_canControlPlayback) return;
    final project = _project;
    if (project == null) return;
    final start = value.clamp(0, _durationMs);
    final end = project.loopEndMs;
    final valid = end != null && end - start >= 100 && end <= _durationMs;
    await _applyLoop(
      start,
      valid ? end : null,
      valid && (project.loopEnabled || _preferences.autoEnableLoopOnAb),
    );
  }

  Future<void> setLoopEnd(int value) async {
    if (!_canControlPlayback) return;
    final project = _project;
    if (project == null) return;
    final end = value.clamp(0, _durationMs);
    final start = project.loopStartMs;
    final valid = start != null && end - start >= 100 && start >= 0;
    await _applyLoop(
      valid ? start : null,
      end,
      valid && (project.loopEnabled || _preferences.autoEnableLoopOnAb),
    );
  }

  Future<void> setLoopEnabled(bool enabled) async {
    if (!_canControlPlayback) return;
    final project = _project;
    if (project == null) return;
    final start = project.loopStartMs;
    final end = project.loopEndMs;
    if (enabled && (start == null || end == null || end - start < 100)) {
      throw StateError('Set A and B at least 100 ms apart before enabling the loop.');
    }
    await _applyLoop(start, end, enabled);
  }

  Future<void> clearLoop() => _applyLoop(null, null, false);

  Future<void> _applyLoop(int? start, int? end, bool enabled) async {
    if (!_canControlPlayback) return;
    final generation = _generation;
    await _player.setLoop(enabled: enabled, startMs: start, endMs: end);
    if (!_canControlPlayback || generation != _generation) return;
    _replaceProject(_project?.copyWith(
      loopEnabled: enabled,
      loopStartMs: start,
      loopEndMs: end,
      clearLoopStart: start == null,
      clearLoopEnd: end == null,
    ));
    _notify();
    await _persistProject();
  }

  Future<void> addMarker(String label, {int? positionMs}) async {
    final project = _project;
    if (project == null || project.markers.length >= 100) return;
    final marker = AudioMarker(
      id: const Uuid().v4(),
      positionMs: (positionMs ?? _positionMs).clamp(0, _durationMs),
      label: label.trim().length > 80 ? label.trim().substring(0, 80) : label.trim(),
    );
    final markers = [...project.markers, marker]
      ..sort((a, b) => a.positionMs.compareTo(b.positionMs));
    _replaceProject(project.copyWith(markers: markers));
    _notify();
    await _persistProject();
  }

  Future<void> updateMarker(AudioMarker marker) async {
    final project = _project;
    if (project == null) return;
    final markers = project.markers.map((current) {
      if (current.id != marker.id) return current;
      final label = marker.label.trim();
      return marker.copyWith(
        positionMs: marker.positionMs.clamp(0, _durationMs),
        label: label.length > 80 ? label.substring(0, 80) : label,
      );
    }).toList()
      ..sort((a, b) => a.positionMs.compareTo(b.positionMs));
    _replaceProject(project.copyWith(markers: markers));
    _notify();
    await _persistProject();
  }

  Future<void> removeMarker(String markerId) async {
    final project = _project;
    if (project == null) return;
    _replaceProject(project.copyWith(
      markers: project.markers.where((marker) => marker.id != markerId).toList(),
    ));
    _notify();
    await _persistProject();
  }

  Future<void> updatePreferences(AudioStudioPreferences preferences) async {
    _preferences = preferences;
    final userId = _userId;
    final store = _projectStore;
    if (store != null && userId != null) await store.savePreferences(userId, preferences);
    if (_project != null && preferences.channelMode != _project!.channelMode) {
      await setChannelMode(preferences.channelMode);
    }
    _notify();
  }

  Future<AudioRenderJob> exportWav({required bool useLoopRange}) async {
    final project = _project;
    if (project == null) throw StateError('Load audio before exporting.');
    if (!canEdit) throw UnsupportedError('You can render WAV files from your own uploads, not another creator’s original.');
    final generation = ++_renderGeneration;
    _rendering = true;
    _renderJob = null;
    _error = null;
    _notify();
    try {
      var job = await _api.render(project, useLoopRange: useLoopRange);
      if (generation != _renderGeneration) throw const _RenderCancelled();
      _renderJob = job;
      _notify();
      job = await _api.waitForRender(
        job.id,
        onUpdate: (updated) {
          if (generation != _renderGeneration) throw const _RenderCancelled();
          _renderJob = updated;
          _notify();
        },
      );
      if (generation != _renderGeneration) throw const _RenderCancelled();
      _renderJob = job;
      return job;
    } catch (error) {
      if (generation == _renderGeneration && error is! _RenderCancelled) {
        _error = error is AudioApiException
            ? error.toString()
            : 'The WAV render failed. Try a shorter range or retry.';
        debugPrint('Audio render failed: $error');
      }
      rethrow;
    } finally {
      if (generation == _renderGeneration) {
        _rendering = false;
        _notify();
      }
    }
  }

  void cancelRender() {
    _renderGeneration++;
    _rendering = false;
    _notify();
  }

  Future<void> playRenderResult(AudioRenderJob job) async {
    final resultAssetId = job.resultAssetId;
    if (job.status != AudioRenderStatus.ready || resultAssetId == null) {
      throw StateError('The render is not ready to play.');
    }
    final playback = await _api.getPlayback(resultAssetId);
    await openPlayback(playback, autoplay: true, persist: false);
  }

  Future<bool> saveRenderResult(AudioRenderJob job) async {
    final resultAssetId = job.resultAssetId;
    if (job.status != AudioRenderStatus.ready || resultAssetId == null) {
      throw StateError('The render is not ready to save.');
    }
    final userId = _userId;
    if (userId == null) {
      throw const AudioApiException(
        401,
        'authentication_required',
        'Sign in to save your rendered WAV files.',
      );
    }
    if (_saving) return false;
    _saving = true;
    _error = null;
    _notify();
    try {
      final playback = await _api.getPlayback(resultAssetId, download: true);
      if (playback.asset.id != resultAssetId) {
        throw const AudioApiException(409, 'render_asset_mismatch', 'The download does not match the completed render.');
      }
      if (playback.asset.ownerId != userId) {
        throw const AudioApiException(403, 'not_audio_owner', 'You can save only your own rendered WAV files.');
      }
      final uri = await _api.savePlaybackToDevice(playback);
      return uri != null;
    } catch (error) {
      _error = error is AudioApiException
          ? error.toString()
          : 'The WAV could not be saved. Check available storage and try again.';
      debugPrint('WAV save failed: $error');
      rethrow;
    } finally {
      _saving = false;
      _notify();
    }
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }

  void _replaceProject(AudioProject? project) {
    if (project != null) _project = project;
  }

  Future<void> _persistProject() async {
    final project = _project;
    final store = _projectStore;
    final userId = _userId;
    if (project == null || store == null || userId == null || project.ownerId != userId) return;
    try {
      await store.saveProject(
        userId,
        project.copyWith(positionMs: _player.positionMs.clamp(0, _durationMs)),
      );
    } catch (error) {
      debugPrint('Could not persist audio project: $error');
    }
  }

  void _setActionError(String message, Object error) {
    _error = message;
    debugPrint('$message $error');
    _notify();
  }

  Future<void> stop() async {
    if (_closed) return;
    final generation = ++_generation;
    _renderGeneration++;
    _ticker?.cancel();
    await _player.unload();
    if (_closed || generation != _generation) return;
    _asset = null;
    _project = null;
    _visualizationEvents = null;
    _positionMs = 0;
    _durationMs = 0;
    _playing = false;
    _loading = false;
    _rendering = false;
    _error = null;
    _renderJob = null;
    _notify();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _generation++;
    cancelRender();
    _ticker?.cancel();
    await _persistProject();
    await _player.dispose();
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}

class _RenderCancelled implements Exception {
  const _RenderCancelled();
}
