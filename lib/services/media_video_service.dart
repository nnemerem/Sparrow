import 'package:video_player/video_player.dart';
import 'package:sparrow/services/media_service.dart';

/// Creates a player only after Storage has authorized the media reference.
class MediaVideoService {
  static Future<VideoPlayerController> createController(
    String url, {
    DateTime? notAfter,
  }) async {
    final resolved = await MediaService().resolveUrl(url, notAfter: notAfter);
    return VideoPlayerController.networkUrl(Uri.parse(resolved));
  }

  /// Disposal is best effort during teardown and stale async initialization.
  /// Platform plugin errors must not prevent a newer controller from starting.
  static Future<void> disposeController(VideoPlayerController controller) async {
    try {
      await controller.dispose();
    } catch (_) {
      // The controller is already abandoned; there is no safe retry here.
    }
  }
}
