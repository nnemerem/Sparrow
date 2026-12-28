import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player/video_player.dart';
import 'package:sparrow/services/audio/reel_audio_playback_controller.dart';
import 'package:sparrow/services/reel_playback_controller.dart';

class FakeVideoPlayer implements ReelVideoPlayer {
  FakeVideoPlayer({this.name = 'video', this.sharedOperations});

  final String name;
  final List<String>? sharedOperations;
  bool initialized = false;
  bool playing = false;
  bool disposed = false;
  Duration position = Duration.zero;
  Duration duration = const Duration(seconds: 10);
  double speed = 1;
  double volume = 1;
  int disposeCount = 0;
  final List<double> volumes = [];
  final List<String> operations = [];
  final List<VoidCallback> listeners = [];
  Completer<void>? initializeGate;
  Completer<void>? playGate;
  Completer<void>? pauseGate;

  @override
  VideoPlayerController? get platformController => null;

  @override
  ReelVideoSnapshot get snapshot => ReelVideoSnapshot(
        isInitialized: initialized,
        isPlaying: playing,
        position: position,
        duration: duration,
        aspectRatio: 9 / 16,
        playbackSpeed: speed,
      );

  @override
  Future<void> initialize() async {
    _record('initialize:start');
    final gate = initializeGate;
    initializeGate = null;
    if (gate != null) await gate.future;
    initialized = true;
    _record('initialize:end');
  }

  @override
  Future<void> setLooping(bool looping) async {}

  @override
  Future<void> play() async {
    _record('play:start');
    final gate = playGate;
    playGate = null;
    if (gate != null) await gate.future;
    playing = true;
    _record('play:end');
    _notify();
  }

  @override
  Future<void> pause() async {
    _record('pause:start');
    final gate = pauseGate;
    pauseGate = null;
    if (gate != null) await gate.future;
    playing = false;
    _record('pause:end');
    _notify();
  }

  @override
  Future<void> setVolume(double volume) async {
    this.volume = volume;
    volumes.add(volume);
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    this.speed = speed;
  }

  @override
  void addListener(VoidCallback listener) => listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => listeners.remove(listener);

  @override
  Future<void> dispose() async {
    disposeCount++;
    disposed = true;
    playing = false;
    initialized = false;
    _record('dispose');
  }

  void _record(String operation) {
    operations.add(operation);
    sharedOperations?.add('$name:$operation');
  }

  void emitPosition(int milliseconds) {
    position = Duration(milliseconds: milliseconds);
    _notify();
  }

  void _notify() {
    for (final listener in List<VoidCallback>.from(listeners)) {
      listener();
    }
  }
}

class FakeAudioSync {
  const FakeAudioSync(this.positionMs, this.isPlaying, this.speed);
  final int positionMs;
  final bool isPlaying;
  final double speed;
}

class FakeReelAudio extends ReelAudioPlaybackController {
  String? _reelId;
  String? _assetId;
  bool _ready = false;
  bool _loading = false;
  bool _error = false;
  bool _playing = false;
  bool closed = false;
  bool failOpen = false;
  bool failSync = false;
  int positionMs = 0;
  double speed = 1;
  Completer<void>? openGate;
  final List<FakeAudioSync> syncs = [];

  @override
  bool get isReady => _ready;
  @override
  bool get isLoading => _loading;
  @override
  bool get hasError => _error;
  @override
  bool get isPlaying => _playing;
  @override
  String? get reelId => _reelId;
  @override
  String? get assetId => _assetId;

  @override
  Future<void> open({
    required String reelId,
    required String assetId,
    required int videoPositionMs,
    required double speed,
  }) async {
    _reelId = reelId;
    _assetId = assetId;
    _loading = true;
    _error = false;
    positionMs = videoPositionMs;
    this.speed = speed;
    final gate = openGate;
    openGate = null;
    if (gate != null) await gate.future;
    if (closed) return;
    _loading = false;
    _ready = !failOpen;
    _error = failOpen;
  }

  @override
  Future<void> sync({
    required int videoPositionMs,
    required bool isPlaying,
    required double speed,
  }) async {
    syncs.add(FakeAudioSync(videoPositionMs, isPlaying, speed));
    if (!_ready) return;
    positionMs = videoPositionMs;
    this.speed = speed;
    if (failSync) {
      failSync = false;
      _ready = false;
      _error = true;
      _playing = false;
      return;
    }
    _playing = isPlaying;
  }

  @override
  Future<void> close() async {
    closed = true;
    _ready = false;
    _loading = false;
    _playing = false;
    await super.close();
  }
}

class PlaybackHarness {
  PlaybackHarness() {
    controller = ReelPlaybackController(
      videoFactory: (_) async => video,
      audioFactory: () {
        final audio = FakeReelAudio();
        audios.add(audio);
        return audio;
      },
    );
    addTearDown(controller.dispose);
  }

  final FakeVideoPlayer video = FakeVideoPlayer();
  final List<FakeReelAudio> audios = [];
  late final ReelPlaybackController controller;

  Future<void> load({String? audioAssetId = 'asset-1'}) => controller.load(
        reelId: 'reel-1',
        videoUrl: 'private-video',
        audioAssetId: audioAssetId,
      );
}

Future<void> drainTasks() async {
  for (var index = 0; index < 20; index++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test('active Reel plays synchronized audio and mutes the original track', () async {
    final harness = PlaybackHarness();
    await harness.load();
    await drainTasks();

    expect(harness.controller.isInitialized, isTrue);
    expect(harness.controller.isPlaying, isTrue);
    expect(harness.video.playing, isTrue);
    expect(harness.video.volume, 0);
    expect(harness.audios, hasLength(1));
    final audio = harness.audios.single;
    expect(audio.reelId, 'reel-1');
    expect(audio.assetId, 'asset-1');
    expect(audio.isReady, isTrue);
    expect(audio.syncs.last.isPlaying, isTrue);

    harness.controller.setPlaybackSpeed(1.5);
    harness.video.emitPosition(5000);
    await drainTasks();
    expect(harness.video.speed, 1.5);
    expect(audio.syncs.last.speed, 1.5);
    expect(audio.syncs.last.positionMs, 5000);
  });

  test('route app and current gates pause both sources and resume cleanly', () async {
    final harness = PlaybackHarness();
    await harness.load();
    await drainTasks();
    final audio = harness.audios.single;

    harness.controller.setRouteActive(false);
    await drainTasks();
    expect(harness.video.playing, isFalse);
    expect(harness.controller.isPlaying, isFalse);
    expect(audio.isPlaying, isFalse);
    expect(audio.syncs.last.isPlaying, isFalse);

    harness.controller.setRouteActive(true);
    harness.controller.setAppActive(false);
    await drainTasks();
    expect(harness.video.playing, isFalse);
    harness.controller.setAppActive(true);
    harness.controller.setCurrent(false);
    await drainTasks();
    expect(harness.video.playing, isFalse);

    harness.controller.setCurrent(true);
    await drainTasks();
    expect(harness.video.playing, isTrue);
    expect(audio.isPlaying, isTrue);

    harness.controller.togglePlayPause();
    await drainTasks();
    expect(harness.video.playing, isFalse);
    expect(audio.isPlaying, isFalse);
    harness.controller.togglePlayPause();
    await drainTasks();
    expect(harness.video.playing, isTrue);
    expect(audio.isPlaying, isTrue);
  });

  test('nested overlays pause both sources until the last one closes', () async {
    final harness = PlaybackHarness();
    await harness.load();
    await drainTasks();
    final audio = harness.audios.single;
    final firstGate = Completer<void>();
    final secondGate = Completer<void>();
    expect(harness.video.playing, isTrue);
    expect(audio.isPlaying, isTrue);

    final firstOverlay = harness.controller.runOverlay(() => firstGate.future);
    await drainTasks();
    expect(harness.video.playing, isFalse);
    expect(harness.controller.isPlaying, isFalse);
    expect(audio.isPlaying, isFalse);
    expect(audio.syncs.last.isPlaying, isFalse);

    final secondOverlay = harness.controller.runOverlay(() => secondGate.future);
    firstGate.complete();
    await firstOverlay;
    await drainTasks();
    expect(harness.video.playing, isFalse);
    expect(audio.isPlaying, isFalse);

    secondGate.complete();
    await secondOverlay;
    await drainTasks();
    expect(harness.video.playing, isTrue);
    expect(harness.controller.isPlaying, isTrue);
    expect(audio.isPlaying, isTrue);
    expect(audio.syncs.last.isPlaying, isTrue);
  });

  test('an overlay failure releases the playback gate', () async {
    final harness = PlaybackHarness();
    await harness.load();
    await drainTasks();

    await expectLater(
      harness.controller.runOverlay(
        () => Future<void>.error(StateError('presentation failed')),
      ),
      throwsStateError,
    );
    await drainTasks();
    expect(harness.video.playing, isTrue);
    expect(harness.audios.single.isPlaying, isTrue);
  });

  test('an overlay respects a user pause when it closes', () async {
    final harness = PlaybackHarness();
    await harness.load();
    await drainTasks();
    harness.controller.togglePlayPause();
    await drainTasks();
    expect(harness.video.playing, isFalse);

    await harness.controller.runOverlay(() => Future<void>.value());
    await drainTasks();
    expect(harness.video.playing, isFalse);
    expect(harness.controller.isPlaying, isFalse);
    expect(harness.audios.single.isPlaying, isFalse);
  });

  test('a route pause waits for an in-flight play then is the final command', () async {
    final harness = PlaybackHarness();
    final playGate = Completer<void>();
    harness.video.playGate = playGate;
    final loading = harness.load();
    await drainTasks();
    expect(harness.video.operations, contains('play:start'));

    harness.controller.setRouteActive(false);
    await drainTasks();
    expect(harness.video.operations, isNot(contains('pause:start')));
    playGate.complete();
    await loading;
    await drainTasks();

    expect(harness.video.operations.lastWhere(
      (operation) => operation == 'play:end' || operation == 'pause:end',
    ), 'pause:end');
    expect(harness.video.playing, isFalse);
    expect(harness.controller.isPlaying, isFalse);
  });

  test('a resume waits for an in-flight pause then is the final command', () async {
    final harness = PlaybackHarness();
    await harness.load();
    await drainTasks();
    final pauseGate = Completer<void>();
    harness.video.pauseGate = pauseGate;

    harness.controller.setRouteActive(false);
    await drainTasks();
    expect(harness.video.operations, contains('pause:start'));
    harness.controller.setRouteActive(true);
    await drainTasks();
    expect(harness.video.operations.where((op) => op == 'play:start'), hasLength(1));
    pauseGate.complete();
    await drainTasks();

    expect(harness.video.operations.last, 'play:end');
    expect(harness.video.playing, isTrue);
    expect(harness.controller.isPlaying, isTrue);
  });

  test('background pause does not wait for a slow audio authorization', () async {
    final video = FakeVideoPlayer();
    final openGate = Completer<void>();
    final audio = FakeReelAudio()..openGate = openGate;
    final controller = ReelPlaybackController(
      videoFactory: (_) async => video,
      audioFactory: () => audio,
    );
    addTearDown(controller.dispose);
    final loading = controller.load(
      reelId: 'reel-2',
      videoUrl: 'private-video',
      audioAssetId: 'asset-2',
    );
    await drainTasks();
    expect(audio.isLoading, isTrue);
    expect(video.playing, isTrue);

    controller.setAppActive(false);
    await drainTasks();
    expect(video.playing, isFalse);
    expect(audio.isPlaying, isFalse);
    openGate.complete();
    await loading;
    await drainTasks();
    expect(audio.syncs.last.isPlaying, isFalse);
    expect(audio.isPlaying, isFalse);
  });

  test('audio failure restores original volume without a retry loop', () async {
    final video = FakeVideoPlayer();
    final audio = FakeReelAudio()..failOpen = true;
    var factoryCalls = 0;
    final controller = ReelPlaybackController(
      videoFactory: (_) async => video,
      audioFactory: () {
        factoryCalls++;
        return audio;
      },
    );
    addTearDown(controller.dispose);
    await controller.load(
      reelId: 'reel-3',
      videoUrl: 'private-video',
      audioAssetId: 'asset-3',
    );
    await drainTasks();

    expect(controller.hasAudioError, isTrue);
    expect(video.volume, 1);
    expect(audio.isPlaying, isFalse);
    expect(factoryCalls, 1);
    await drainTasks();
    expect(factoryCalls, 1);
  });

  test('disposing during video creation disposes a late player', () async {
    final response = Completer<FakeVideoPlayer>();
    final lateVideo = FakeVideoPlayer();
    final controller = ReelPlaybackController(
      videoFactory: (_) => response.future,
    );
    final loading = controller.load(
      reelId: 'reel-1',
      videoUrl: 'private-video',
    );
    await drainTasks();
    await controller.dispose();
    response.complete(lateVideo);
    await loading;

    expect(lateVideo.disposeCount, 1);
    expect(controller.videoController, isNull);
    expect(controller.isPlaying, isFalse);
  });

  test('an incoming Reel waits for the outgoing video and audio pause', () async {
    final operations = <String>[];
    final firstVideo = FakeVideoPlayer(
      name: 'first',
      sharedOperations: operations,
    );
    final secondVideo = FakeVideoPlayer(
      name: 'second',
      sharedOperations: operations,
    );
    final firstAudio = FakeReelAudio();
    final secondAudio = FakeReelAudio();
    final first = ReelPlaybackController(
      videoFactory: (_) async => firstVideo,
      audioFactory: () => firstAudio,
    );
    final second = ReelPlaybackController(
      videoFactory: (_) async => secondVideo,
      audioFactory: () => secondAudio,
    );
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await first.load(
      reelId: 'reel-1',
      videoUrl: 'private-video-1',
      audioAssetId: 'asset-1',
    );
    await drainTasks();
    expect(firstAudio.isPlaying, isTrue);
    operations.clear();

    await second.load(
      reelId: 'reel-2',
      videoUrl: 'private-video-2',
      audioAssetId: 'asset-2',
    );
    await drainTasks();

    expect(firstVideo.playing, isFalse);
    expect(firstAudio.isPlaying, isFalse);
    expect(secondVideo.playing, isTrue);
    expect(secondAudio.isPlaying, isTrue);
    final outgoingPause = operations.indexOf('first:pause:end');
    final incomingPlay = operations.indexOf('second:play:start');
    expect(outgoingPause, greaterThanOrEqualTo(0));
    expect(incomingPlay, greaterThan(outgoingPause));
  });

  test('a rapid A B A ownership change cannot start the stale B handoff', () async {
    final firstVideo = FakeVideoPlayer(name: 'first');
    final secondVideo = FakeVideoPlayer(name: 'second');
    final first = ReelPlaybackController(videoFactory: (_) async => firstVideo);
    final second = ReelPlaybackController(videoFactory: (_) async => secondVideo);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await first.load(reelId: 'reel-1', videoUrl: 'private-video-1');
    await drainTasks();
    final pauseGate = Completer<void>();
    firstVideo.pauseGate = pauseGate;

    final secondLoading = second.load(
      reelId: 'reel-2',
      videoUrl: 'private-video-2',
    );
    await drainTasks();
    expect(firstVideo.operations, contains('pause:start'));
    expect(secondVideo.playing, isFalse);

    first.setRouteActive(false);
    first.setRouteActive(true);
    pauseGate.complete();
    await secondLoading;
    await drainTasks();

    expect(secondVideo.playing, isFalse);
    expect(secondVideo.operations, isNot(contains('play:start')));
    expect(firstVideo.playing, isTrue);
    expect(first.isPlaying, isTrue);
  });

  test('Reel without attached audio keeps original sound and creates no audio player', () async {
    final harness = PlaybackHarness();
    await harness.load(audioAssetId: null);
    await drainTasks();

    expect(harness.video.playing, isTrue);
    expect(harness.video.volume, 1);
    expect(harness.audios, isEmpty);
  });
}
