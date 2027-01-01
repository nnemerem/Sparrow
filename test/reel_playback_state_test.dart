import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/reel_playback_state.dart';

void main() {
  test('a Reel plays only when current, route-visible, and app-active', () {
    expect(
      shouldPlayReel(isCurrent: true, isRouteActive: true, isAppActive: true),
      isTrue,
    );
    expect(
      shouldPlayReel(isCurrent: false, isRouteActive: true, isAppActive: true),
      isFalse,
    );
    expect(
      shouldPlayReel(isCurrent: true, isRouteActive: false, isAppActive: true),
      isFalse,
    );
    expect(
      shouldPlayReel(isCurrent: true, isRouteActive: true, isAppActive: false),
      isFalse,
    );
  });

  test('attached audio mutes original video only during active healthy playback', () {
    expect(
      reelVideoVolume(shouldPlay: true, hasAttachedAudio: true, audioFailed: false),
      0,
    );
    expect(
      reelVideoVolume(shouldPlay: true, hasAttachedAudio: true, audioFailed: true),
      1,
    );
    expect(
      reelVideoVolume(shouldPlay: true, hasAttachedAudio: false, audioFailed: false),
      1,
    );
    expect(
      reelVideoVolume(shouldPlay: false, hasAttachedAudio: true, audioFailed: false),
      1,
    );
  });

  test('audio position follows video loops and rejects invalid durations', () {
    expect(reelAudioPositionForVideo(5000, 4000), 1000);
    expect(reelAudioPositionForVideo(3900, 4000), 3900);
    expect(reelAudioPositionForVideo(100, 4000), 100);
    expect(reelAudioPositionForVideo(-1, 4000), 0);
    expect(reelAudioPositionForVideo(1000, 0), 0);
  });
}
