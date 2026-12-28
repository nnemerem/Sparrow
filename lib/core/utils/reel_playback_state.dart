bool shouldPlayReel({
  required bool isCurrent,
  required bool isRouteActive,
  required bool isAppActive,
}) =>
    isCurrent && isRouteActive && isAppActive;

/// Attached audio replaces the video's original track while it is active.
/// During loading the video is muted to avoid playing the wrong soundtrack;
/// a failure restores the original track instead of leaving a silent Reel.
double reelVideoVolume({
  required bool shouldPlay,
  required bool hasAttachedAudio,
  required bool audioFailed,
}) =>
    shouldPlay && hasAttachedAudio && !audioFailed ? 0 : 1;

/// Maps a position within the current video loop onto a looping soundtrack.
/// VideoPlayer resets its position near zero on each loop, which also reseeds
/// the attached audio instead of letting the two loop clocks drift apart.
int reelAudioPositionForVideo(int videoPositionMs, int audioDurationMs) {
  if (videoPositionMs <= 0 || audioDurationMs <= 0) return 0;
  return videoPositionMs % audioDurationMs;
}
