import 'package:http/http.dart' as http;

import '../../core/models/audio/audio_asset.dart';

Future<Uri?> saveVerifiedWavWithStream({
  required AudioPlayback playback,
  required String fileName,
  required int maxBytes,
  required http.Client client,
}) {
  throw UnsupportedError('Streamed WAV save is not supported on this platform.');
}
