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
}
