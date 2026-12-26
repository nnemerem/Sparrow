import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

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
      'This audio exceeds the ${maxBytes ~/ (1024 * 1024)} MB preview limit.',
      statusCode: 413,
    );
  }
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
    throw const AudioDownloadException('The playback URL is invalid.', statusCode: 400);
  }

  final temporary = await getTemporaryDirectory();
  final directory = Directory('${temporary.path}/sparrow-audio');
  await directory.create(recursive: true);
  final safeId = assetId.replaceAll(RegExp(r'[^a-zA-Z0-9-]'), '');
  final file = File('${directory.path}/${safeId.isEmpty ? 'audio' : safeId}-${const Uuid().v4()}.audio');
  final sink = file.openWrite(mode: FileMode.writeOnly);
  var hashClosed = false;
  final digestCompleter = Completer<String>();
  final hash = sha256.startChunkedConversion((digest) {
    if (!digestCompleter.isCompleted) digestCompleter.complete(digest.toString());
  });
  var total = 0;
  try {
    final request = http.Request('GET', uri)
      ..headers['Accept'] = 'audio/*,application/octet-stream';
    final response = await client.send(request).timeout(const Duration(seconds: 60));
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
    await for (final chunk in response.content) {
      total += chunk.length;
      if (total > maxBytes || total > expectedByteSize) {
        throw const AudioDownloadException('The audio exceeded its verified size limit.', statusCode: 413);
      }
      hash.add(chunk);
      sink.add(chunk);
    }
    if (total != expectedByteSize) {
      throw const AudioDownloadException('The audio download was incomplete.', statusCode: 409);
    }
    hash.close();
    hashClosed = true;
    await sink.flush();
    await sink.close();
    final digest = await digestCompleter.future;
    if (expectedSha256 != null && digest != expectedSha256.toLowerCase()) {
      throw const AudioDownloadException('The audio checksum did not match.', statusCode: 409);
    }
    return DownloadedAudio(
      assetId: assetId,
      filePath: file.path,
      bytes: null,
      byteSize: total,
      sha256: digest,
    );
  } catch (error) {
    if (!hashClosed) {
      hash.close();
      hashClosed = true;
    }
    try {
      await sink.close();
    } catch (_) {
      // Preserve the original download error.
    }
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // A later temporary-directory cleanup can remove an orphaned file.
    }
    if (error is AudioDownloadException) rethrow;
    if (error is TimeoutException) {
      throw const AudioDownloadException('The audio download timed out.', statusCode: 408);
    }
    throw const AudioDownloadException('The private audio could not be downloaded.');
  }
}

Future<void> deleteDownloadedAudio(DownloadedAudio audio) async {
  final path = audio.filePath;
  if (path == null) return;
  try {
    final file = File(path);
    if (await file.exists()) await file.delete();
  } on FileSystemException {
    // Playback disposal must continue even if temporary cleanup fails.
  }
}
