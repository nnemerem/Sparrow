import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sparrow/core/models/audio/audio_asset.dart';
import 'package:sparrow/core/models/audio/audio_project.dart';
import 'package:sparrow/core/utils/reel_playback_state.dart';
import 'package:sparrow/services/audio/audio_playback_downloader.dart';
import 'package:sparrow/services/audio/reel_audio_playback_controller.dart';
import 'package:sparrow/services/audio/soloud_audio_player.dart';
import 'package:sparrow/services/audio_api_service.dart';

import 'audio_test_fixtures.dart';

class FakeReelAudioPlayer extends SoLoudAudioPlayer {
  Duration _duration = Duration.zero;
  int _position = 0;
  bool _playing = false;
  double _speed = 1;
  int _loadGeneration = 0;

  int loadCount = 0;
  int seekCount = 0;
  int playCount = 0;
  int pauseCount = 0;
  int unloadCount = 0;
  bool disposed = false;
  bool loopEnabled = false;
  int? loopStartMs;
  int? loopEndMs;
  AudioPlayback? loadedPlayback;
  AudioProject? loadedProject;
  Completer<void>? loadGate;
  Completer<void>? unloadGate;
  Object? playError;
  Object? unloadError;

  @override
  Duration get duration => _duration;

  @override
  int get positionMs => _position;

  @override
  bool get isPlaying => _playing;

  double get speed => _speed;

  void emitEnded() {
    _position = _duration.inMilliseconds;
    _playing = false;
  }

  @override
  Future<Duration> load(
    AudioPlayback playback,
    AudioProject project,
  ) async {
    loadCount++;
    final generation = ++_loadGeneration;
    final gate = loadGate;
    loadGate = null;
    if (gate != null) await gate.future;
    if (generation != _loadGeneration) {
      throw const AudioDownloadException('Cancelled', statusCode: 499);
    }
    loadedPlayback = playback;
    loadedProject = project;
    _duration = Duration(milliseconds: playback.asset.durationMs ?? 0);
    _position = project.positionMs;
    _speed = project.speed;
    _playing = false;
    return _duration;
  }

  @override
  Future<void> setLoop({
    required bool enabled,
    required int? startMs,
    required int? endMs,
  }) async {
    loopEnabled = enabled;
    loopStartMs = startMs;
    loopEndMs = endMs;
  }

  @override
  Future<void> seekTo(int positionMs) async {
    seekCount++;
    final maximum = _duration.inMilliseconds;
    _position = positionMs.clamp(0, maximum).toInt();
  }

  @override
  Future<void> play() async {
    playCount++;
    final error = playError;
    playError = null;
    if (error != null) throw error;
    if (_duration > Duration.zero && _position >= _duration.inMilliseconds) {
      _position = 0;
    }
    _playing = true;
  }

  @override
  Future<void> pause() async {
    pauseCount++;
    _playing = false;
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = normalizeSpeed(speed);
  }

  @override
  Future<void> unload() async {
    unloadCount++;
    final error = unloadError;
    unloadError = null;
    if (error != null) throw error;
    _loadGeneration++;
    _duration = Duration.zero;
    _position = 0;
    _playing = false;
    loopEnabled = false;
    loopStartMs = null;
    loopEndMs = null;
    final gate = unloadGate;
    unloadGate = null;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    _playing = false;
  }
}

void main() {
  AudioAsset asset(String id, int durationMs) => makeAudioAsset(
        id: id,
        durationMs: durationMs,
      );

  http.Response playbackResponse(AudioAsset audioAsset) => http.Response(
        jsonEncode({
          'url': 'https://cdn.example.com/${audioAsset.id}',
          'expiresIn': 3600,
          'asset': makeAudioAssetJson(audioAsset),
        }),
        200,
        headers: {'content-type': 'application/json'},
      );

  AudioApiService apiFor(http.Client client) => AudioApiService.withDependencies(
        baseUrl: 'https://audio.example.com',
        accessToken: () async => 'test-token',
        currentUserId: () => 'user-1',
        client: client,
        clock: () => DateTime.utc(2026),
      );

  ReelAudioPlaybackController controllerFor(
    http.Client client,
    FakeReelAudioPlayer player, {
    Duration? openTimeout,
  }) {
    final controller = ReelAudioPlaybackController(
      api: apiFor(client),
      player: player,
      openTimeout: openTimeout,
    );
    addTearDown(controller.close);
    addTearDown(client.close);
    return controller;
  }

  test('open uses exact Reel authorization and decoded-duration looping', () async {
    Map<String, dynamic>? body;
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/v1/audio/assets/asset-1/playback');
      body = jsonDecode(request.body) as Map<String, dynamic>;
      return playbackResponse(asset('asset-1', 4000));
    });
    final player = FakeReelAudioPlayer();
    final controller = controllerFor(client, player);

    await controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 5000,
      speed: 1.25,
    );

    expect(body, {
      'parentType': 'reel',
      'parentId': 'reel-1',
      'purpose': 'preview',
    });
    expect(controller.isReady, isTrue);
    expect(controller.hasError, isFalse);
    expect(controller.isPlaying, isFalse);
    expect(player.loadedProject?.positionMs, 1000);
    expect(player.loadedProject?.speed, 1.25);
    expect(player.loopEnabled, isTrue);
    expect(player.loopStartMs, 0);
    expect(player.loopEndMs, 4000);
    expect(player.positionMs, 1000);
  });

  test('sync follows play pause speed and corrects only meaningful drift', () async {
    final client = MockClient(
      (_) async => playbackResponse(asset('asset-1', 10000)),
    );
    final player = FakeReelAudioPlayer();
    final controller = controllerFor(client, player);
    await controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 0,
      speed: 1,
    );

    await controller.sync(videoPositionMs: 1000, isPlaying: true, speed: 1.25);
    expect(player.playCount, 1);
    expect(player.positionMs, 1000);
    expect(player.speed, 1.25);

    final seeks = player.seekCount;
    await controller.sync(videoPositionMs: 1100, isPlaying: true, speed: 1.25);
    expect(player.seekCount, seeks);
    expect(player.playCount, 1);

    await controller.sync(videoPositionMs: 2000, isPlaying: true, speed: 1.25);
    expect(player.positionMs, 2000);
    await controller.sync(videoPositionMs: 2500, isPlaying: false, speed: 1.25);
    expect(player.pauseCount, 1);
    expect(controller.isPlaying, isFalse);

    await controller.sync(videoPositionMs: 2600, isPlaying: true, speed: 1.25);
    expect(player.playCount, 2);
    expect(player.positionMs, 2600);
  });

  test('a video loop reseeds the soundtrack from the new video position', () async {
    final client = MockClient(
      (_) async => playbackResponse(asset('asset-1', 4000)),
    );
    final player = FakeReelAudioPlayer();
    final controller = controllerFor(client, player);
    await controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 0,
      speed: 1,
    );

    await controller.sync(videoPositionMs: 3900, isPlaying: true, speed: 1);
    expect(player.positionMs, 3900);
    await controller.sync(videoPositionMs: 100, isPlaying: true, speed: 1);
    expect(player.positionMs, 100);
  });

  test('playback failure stops the source and restores original-audio fallback', () async {
    final client = MockClient(
      (_) async => playbackResponse(asset('asset-1', 4000)),
    );
    final player = FakeReelAudioPlayer();
    final controller = controllerFor(client, player);
    await controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 0,
      speed: 1,
    );
    player.playError = StateError('native failure');

    await controller.sync(videoPositionMs: 0, isPlaying: true, speed: 1);

    expect(controller.hasError, isTrue);
    expect(controller.isReady, isFalse);
    expect(controller.isPlaying, isFalse);
    expect(
      reelVideoVolume(
        shouldPlay: true,
        hasAttachedAudio: true,
        audioFailed: controller.hasError,
      ),
      1,
    );
  });

  test('a stale authorization response cannot replace a newer Reel', () async {
    final firstStarted = Completer<void>();
    final secondStarted = Completer<void>();
    final firstResponse = Completer<http.Response>();
    final secondResponse = Completer<http.Response>();
    final client = MockClient((request) {
      if (request.url.path.contains('asset-1')) {
        firstStarted.complete();
        return firstResponse.future;
      }
      secondStarted.complete();
      return secondResponse.future;
    });
    final player = FakeReelAudioPlayer();
    final controller = controllerFor(client, player);

    final first = controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 0,
      speed: 1,
    );
    await firstStarted.future;
    final second = controller.open(
      reelId: 'reel-2',
      assetId: 'asset-2',
      videoPositionMs: 0,
      speed: 1,
    );
    await secondStarted.future;
    secondResponse.complete(playbackResponse(asset('asset-2', 4000)));
    await second;
    firstResponse.complete(playbackResponse(asset('asset-1', 4000)));
    await first;

    expect(controller.reelId, 'reel-2');
    expect(controller.assetId, 'asset-2');
    expect(controller.isReady, isTrue);
    expect(player.loadedPlayback?.asset.id, 'asset-2');
  });

  test('close during authorization prevents a late native load', () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final client = MockClient((request) {
      started.complete();
      return response.future;
    });
    final player = FakeReelAudioPlayer();
    final controller = controllerFor(client, player);

    final opening = controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 0,
      speed: 1,
    );
    await started.future;
    await controller.close();
    response.complete(playbackResponse(asset('asset-1', 4000)));
    await opening;

    expect(player.disposed, isTrue);
    expect(player.loadCount, 0);
    expect(controller.isReady, isFalse);
  });

  test('an unload failure is exposed instead of leaving a permanent load', () async {
    final client = MockClient(
      (_) async => playbackResponse(asset('asset-1', 4000)),
    );
    final player = FakeReelAudioPlayer();
    final controller = controllerFor(client, player);
    player.unloadError = StateError('native unload failure');

    await controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 0,
      speed: 1,
    );

    expect(controller.hasError, isTrue);
    expect(controller.isLoading, isFalse);
    expect(controller.isReady, isFalse);
    expect(player.loadCount, 0);
  });

  test('authorization timeout restores fallback and ignores a late response', () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final client = MockClient((request) {
      started.complete();
      return response.future;
    });
    final player = FakeReelAudioPlayer();
    final controller = controllerFor(
      client,
      player,
      openTimeout: const Duration(milliseconds: 50),
    );

    final opening = controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 0,
      speed: 1,
    );
    await started.future;
    await opening;

    expect(controller.hasError, isTrue);
    expect(controller.isLoading, isFalse);
    expect(controller.isReady, isFalse);
    expect(player.loadCount, 0);
    expect(
      reelVideoVolume(
        shouldPlay: true,
        hasAttachedAudio: true,
        audioFailed: controller.hasError,
      ),
      1,
    );

    response.complete(playbackResponse(asset('asset-1', 4000)));
    await Future<void>.delayed(Duration.zero);
    expect(player.loadCount, 0);
    expect(controller.isReady, isFalse);
  });

  test('decode timeout falls back without waiting for cleanup or late work', () async {
    final client = MockClient(
      (_) async => playbackResponse(asset('asset-1', 4000)),
    );
    final player = FakeReelAudioPlayer();
    final loadGate = Completer<void>();
    final cleanupGate = Completer<void>();
    player.loadGate = loadGate;
    final controller = controllerFor(
      client,
      player,
      openTimeout: const Duration(milliseconds: 50),
    );

    final opening = controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 0,
      speed: 1,
    );
    for (var index = 0; index < 10 && player.loadCount == 0; index++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(player.loadCount, 1);
    player.unloadGate = cleanupGate;
    await opening.timeout(const Duration(milliseconds: 500));

    expect(controller.hasError, isTrue);
    expect(controller.isLoading, isFalse);
    expect(controller.isReady, isFalse);
    expect(controller.isPlaying, isFalse);
    expect(player.unloadCount, 2);
    expect(cleanupGate.isCompleted, isFalse);
    expect(
      reelVideoVolume(
        shouldPlay: true,
        hasAttachedAudio: true,
        audioFailed: controller.hasError,
      ),
      1,
    );

    loadGate.complete();
    cleanupGate.complete();
    for (var index = 0; index < 5; index++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(controller.hasError, isTrue);
    expect(controller.isReady, isFalse);
    expect(controller.isPlaying, isFalse);
  });

  test('an ended short sound is restarted by synchronization', () async {
    final client = MockClient(
      (_) async => playbackResponse(asset('asset-1', 50)),
    );
    final player = FakeReelAudioPlayer();
    final controller = controllerFor(client, player);
    await controller.open(
      reelId: 'reel-1',
      assetId: 'asset-1',
      videoPositionMs: 0,
      speed: 1,
    );
    await controller.sync(videoPositionMs: 50, isPlaying: true, speed: 1);
    player.emitEnded();
    await controller.sync(videoPositionMs: 75, isPlaying: true, speed: 1);

    expect(player.playCount, 2);
    expect(controller.isPlaying, isTrue);
  });
}
