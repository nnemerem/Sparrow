import 'dart:async';
import 'dart:convert';

import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sparrow/core/models/audio/audio_asset.dart';
import 'package:sparrow/core/models/audio/audio_project.dart';
import 'package:sparrow/features/editor/audio_player_controller.dart';
import 'package:sparrow/services/audio/soloud_audio_player.dart';
import 'package:sparrow/services/audio_api_service.dart';

import 'audio_test_fixtures.dart';

class FakeAudioPlayer extends SoLoudAudioPlayer {
  Duration _duration = Duration.zero;
  int _position = 0;
  double _speed = 1;
  bool _playing = false;
  final _events = Stream<AudioVisualizationData>.empty();
  Completer<void>? loadGate;
  Completer<void>? unloadGate;
  Completer<void>? speedGate;
  Completer<void>? toggleGate;
  Object? toggleError;

  @override
  Duration get duration => _duration;

  @override
  int get positionMs => _position;

  @override
  bool get isPlaying => _playing;

  double get speed => _speed;

  @override
  bool get supportsIndependentLivePitch => true;

  @override
  String get channelPreviewExplanation => 'Fake player';

  @override
  Stream<AudioVisualizationData> get visualizationEvents => _events;

  @override
  Future<Duration> load(
    AudioPlayback playback,
    AudioProject project,
  ) async {
    final gate = loadGate;
    loadGate = null;
    if (gate != null) await gate.future;
    _duration = Duration(milliseconds: playback.asset.durationMs ?? 0);
    _position = project.positionMs;
    _speed = project.speed;
    _playing = false;
    return _duration;
  }

  @override
  Future<void> unload() async {
    final gate = unloadGate;
    unloadGate = null;
    _duration = Duration.zero;
    _position = 0;
    _speed = 1;
    _playing = false;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = normalizeSpeed(speed);
    final gate = speedGate;
    speedGate = null;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> togglePlayPause() async {
    final gate = toggleGate;
    toggleGate = null;
    if (gate != null) await gate.future;
    final error = toggleError;
    toggleError = null;
    if (error != null) throw error;
    _playing = !_playing;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  AudioPlayerController controllerFor(
    String? userId, {
    FakeAudioPlayer? player,
    http.Client? client,
  }) {
    final httpClient = client ?? MockClient((_) async => http.Response('', 500));
    addTearDown(httpClient.close);
    final api = AudioApiService.withDependencies(
      baseUrl: 'https://audio.example.com',
      accessToken: () async => 'test-token',
      currentUserId: () => userId,
      client: httpClient,
      clock: () => DateTime.utc(2026),
    );
    final controller = AudioPlayerController(
      api: api,
      player: player ?? FakeAudioPlayer(),
      userId: userId,
    );
    addTearDown(controller.close);
    return controller;
  }

  Future<AudioPlayerController> openController(
    String? userId,
    String ownerId, {
    FakeAudioPlayer? player,
    http.Client? client,
    String assetId = 'asset-1',
  }) async {
    final controller = controllerFor(userId, player: player, client: client);
    await controller.openPlayback(
      makeAudioPlayback(makeAudioAsset(id: assetId, ownerId: ownerId)),
      persist: false,
    );
    expect(controller.hasAudio, isTrue);
    return controller;
  }

  test('a null user never receives edit ownership', () async {
    final controller = await openController(null, 'owner-1');
    expect(controller.canEdit, isFalse);
  });

  test('another creator asset is preview-only', () async {
    final controller = await openController('user-1', 'owner-1');
    expect(controller.canEdit, isFalse);
    await expectLater(
      controller.exportWav(useLoopRange: false),
      throwsA(isA<UnsupportedError>()),
    );
  });

  test('the signed-in owner can edit their own asset', () async {
    final controller = await openController('owner-1', 'owner-1');
    expect(controller.canEdit, isTrue);
  });

  test('saving requires an authenticated user before any request', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('', 500);
    });
    final controller = await openController(null, 'owner-1', client: client);

    await expectLater(
      controller.saveRenderResult(makeRenderJob()),
      throwsA(
        isA<AudioApiException>()
            .having((error) => error.statusCode, 'status', 401)
            .having((error) => error.code, 'code', 'authentication_required'),
      ),
    );
    expect(requests, 0);
  });

  test('saving rejects a render owned by another account', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      final asset = makeAudioAsset(id: 'render-1', ownerId: 'other-owner');
      return http.Response(
        jsonEncode({
          'url': 'https://cdn.example.com/render-1?signature=test',
          'expiresIn': 3600,
          'asset': makeAudioAssetJson(asset),
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final controller = await openController('user-1', 'owner-1', client: client);

    await expectLater(
      controller.saveRenderResult(makeRenderJob(resultAssetId: 'render-1')),
      throwsA(
        isA<AudioApiException>()
            .having((error) => error.statusCode, 'status', 403)
            .having((error) => error.code, 'code', 'not_audio_owner'),
      ),
    );
    expect(requests, 1);
  });

  test('saving fails closed when playback metadata names another asset', () async {
    final client = MockClient((_) async => http.Response(
          jsonEncode({
            'url': 'https://cdn.example.com/other-render?signature=test',
            'expiresIn': 3600,
            'asset': makeAudioAssetJson(
              makeAudioAsset(id: 'other-render', ownerId: 'user-1'),
            ),
          }),
          200,
        ));
    final controller = await openController('user-1', 'owner-1', client: client);

    await expectLater(
      controller.saveRenderResult(makeRenderJob(resultAssetId: 'render-1')),
      throwsFormatException,
    );
  });

  test('an older play failure cannot set an error on a newer asset', () async {
    final player = FakeAudioPlayer();
    final controller = await openController(
      'owner-1',
      'owner-1',
      player: player,
      assetId: 'old-asset',
    );
    final toggleGate = Completer<void>();
    player.toggleGate = toggleGate;
    player.toggleError = StateError('stale playback failure');

    final toggling = controller.togglePlayPause();
    await Future<void>.delayed(Duration.zero);
    await controller.openPlayback(
      makeAudioPlayback(makeAudioAsset(id: 'new-asset', ownerId: 'owner-1')),
      persist: false,
    );
    toggleGate.complete();
    await toggling;

    expect(controller.currentAssetId, 'new-asset');
    expect(controller.error, isNull);
    expect(controller.isPlaying, isFalse);
  });

  test('an older speed completion cannot modify a newer project', () async {
    final player = FakeAudioPlayer();
    final controller = await openController(
      'owner-1',
      'owner-1',
      player: player,
      assetId: 'old-asset',
    );
    final speedGate = Completer<void>();
    player.speedGate = speedGate;

    final setting = controller.setSpeed(2, persist: false);
    await Future<void>.delayed(Duration.zero);
    expect(player.speed, 2);
    await controller.openPlayback(
      makeAudioPlayback(makeAudioAsset(id: 'new-asset', ownerId: 'owner-1')),
      persist: false,
    );
    expect(controller.speed, 1);
    expect(player.speed, 1);

    speedGate.complete();
    await setting;
    expect(controller.currentAssetId, 'new-asset');
    expect(controller.speed, 1);
    expect(player.speed, 1);
  });

  test('an older stop cannot clear a newer loaded asset', () async {
    final player = FakeAudioPlayer();
    final controller = await openController(
      'owner-1',
      'owner-1',
      player: player,
      assetId: 'old-asset',
    );
    final unloadGate = Completer<void>();
    player.unloadGate = unloadGate;

    final oldStop = controller.stop();
    await controller.openPlayback(
      makeAudioPlayback(makeAudioAsset(id: 'new-asset', ownerId: 'owner-1')),
      persist: false,
    );
    expect(controller.currentAssetId, 'new-asset');

    unloadGate.complete();
    await oldStop;
    expect(controller.currentAssetId, 'new-asset');
    expect(controller.hasAudio, isTrue);
  });

  test('a load completing after close cannot resurrect controller state', () async {
    final player = FakeAudioPlayer();
    final controller = controllerFor('owner-1', player: player);
    final loadGate = Completer<void>();
    player.loadGate = loadGate;

    final opening = controller.openPlayback(
      makeAudioPlayback(makeAudioAsset()),
      persist: false,
    );
    await Future<void>.delayed(Duration.zero);
    await controller.close();
    loadGate.complete();
    await opening;

    expect(controller.hasAudio, isFalse);
    expect(controller.currentAssetId, isNull);
  });
}
