import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;

import '../../core/models/audio/audio_asset.dart';
import 'audio_download_models.dart';
import 'audio_playback_downloader.dart';

/// Downloads and verifies the complete WAV before creating a destination
/// stream. This prevents a late checksum failure from leaving unverified bytes
/// in the user's chosen file while retaining Android's low-memory save path.
Future<Uri?> saveVerifiedWavWithStream({
  required AudioPlayback playback,
  required String fileName,
  required int maxBytes,
  required http.Client client,
}) async {
  final downloaded = await downloadAudioForPlayback(
    url: playback.url,
    assetId: playback.asset.id,
    expectedByteSize: playback.asset.byteSize,
    expectedSha256: playback.asset.sha256,
    maxBytes: maxBytes,
    client: client,
  );
  try {
    final path = downloaded.filePath;
    if (path == null) {
      throw const AudioDownloadException(
        'Verified WAV temporary storage is unavailable.',
        statusCode: 507,
      );
    }
    return await FilePicker.saveFileFromStream(
      fileName: fileName,
      mimeType: 'audio/wav',
      dialogTitle: 'Save rendered WAV',
      data: File(path).openRead().map(
        (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
      ),
    );
  } finally {
    await deleteDownloadedAudio(downloaded);
  }
}
