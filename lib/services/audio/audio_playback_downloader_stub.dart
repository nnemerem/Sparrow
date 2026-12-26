import 'package:http/http.dart' as http;

import 'audio_download_models.dart';

Future<DownloadedAudio> downloadAudioForPlayback({
  required String url,
  required String assetId,
  required int expectedByteSize,
  required String? expectedSha256,
  required int maxBytes,
  required http.Client client,
}) {
  throw UnsupportedError('Audio download is not supported on this platform.');
}

Future<void> deleteDownloadedAudio(DownloadedAudio audio) async {}
