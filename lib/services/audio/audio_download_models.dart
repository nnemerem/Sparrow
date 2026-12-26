import 'dart:typed_data';

class AudioDownloadException implements Exception {
  final int? statusCode;
  final String message;

  const AudioDownloadException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class DownloadedAudio {
  final String assetId;
  final String? filePath;
  final Uint8List? bytes;
  final int byteSize;
  final String sha256;

  const DownloadedAudio({
    required this.assetId,
    required this.filePath,
    required this.bytes,
    required this.byteSize,
    required this.sha256,
  });
}
