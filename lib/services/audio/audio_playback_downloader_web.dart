import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'audio_download_models.dart';

Future<DownloadedAudio> downloadAudioForPlayback({
  required String url,
  required String assetId,
  required int expectedByteSize,
  required String? expectedSha256,
  required int maxBytes,
  required http.Client client,
}) async {
  if (expectedByteSize < 1 || expectedByteSize > maxBytes) {
    throw AudioDownloadException(
      'Web preview is limited to ${maxBytes ~/ (1024 * 1024)} MB per file. '
      'Use the native app or WAV export for larger audio.',
      statusCode: 413,
    );
  }
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
      uri.userInfo.isNotEmpty || uri.hasFragment) {
    throw const AudioDownloadException('The playback URL is invalid.', statusCode: 400);
  }
  try {
    final response = await client.send(http.Request('GET', uri))
        .timeout(const Duration(seconds: 60));
    if (response.statusCode != 200) {
      throw AudioDownloadException(
        'The private audio download was denied or expired.',
        statusCode: response.statusCode,
      );
    }
    final declared = response.contentLength ?? -1;
    if (declared > maxBytes || (declared >= 0 && declared != expectedByteSize)) {
      throw const AudioDownloadException('The audio size did not match its metadata.', statusCode: 409);
    }
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final List<int> chunk in response.stream) {
      total += chunk.length;
      if (total > maxBytes || total > expectedByteSize) {
        throw const AudioDownloadException('The audio exceeded its verified size limit.', statusCode: 413);
      }
      builder.add(chunk);
    }
    if (total != expectedByteSize) {
      throw const AudioDownloadException('The audio download was incomplete.', statusCode: 409);
    }
    final bytes = builder.takeBytes();
    final digest = sha256.convert(bytes).toString();
    if (expectedSha256 != null && digest != expectedSha256.toLowerCase()) {
      throw const AudioDownloadException('The audio checksum did not match.', statusCode: 409);
    }
    return DownloadedAudio(
      assetId: assetId,
      filePath: null,
      bytes: bytes,
      byteSize: total,
      sha256: digest,
    );
  } on AudioDownloadException {
    rethrow;
  } on TimeoutException {
    throw const AudioDownloadException('The audio download timed out.', statusCode: 408);
  } catch (_) {
    throw const AudioDownloadException('The private audio could not be downloaded.');
  }
}

Future<void> deleteDownloadedAudio(DownloadedAudio audio) async {
  // Web bytes are released when the player drops this object and its source.
}
