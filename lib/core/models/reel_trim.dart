import 'package:flutter/foundation.dart';

import '../../config/constants.dart';
import '../utils/media_upload.dart';

/// A millisecond range shared by the editor preview, API request, and publisher.
@immutable
class ReelTrimRange {
  final int startMs;
  final int endMs;

  const ReelTrimRange._(this.startMs, this.endMs);

  factory ReelTrimRange.milliseconds(int startMs, int endMs) {
    final maxMs = SparrowConstants.maxReelDurationSeconds * 1000;
    if (startMs < 0 || endMs <= startMs || endMs - startMs < 100 ||
        endMs - startMs > maxMs) {
      throw ArgumentError(
        'Choose a trim range from 100 ms to ${SparrowConstants.maxReelDurationSeconds} seconds.',
      );
    }
    return ReelTrimRange._(startMs, endMs);
  }

  factory ReelTrimRange.fromFractions(
    Duration sourceDuration,
    double start,
    double end,
  ) {
    final totalMs = sourceDuration.inMilliseconds;
    if (totalMs <= 0 || start.isNaN || end.isNaN ||
        start.isInfinite || end.isInfinite ||
        start < 0 || end > 1 || start >= end) {
      throw ArgumentError('Choose a valid range inside the source video.');
    }
    return ReelTrimRange.milliseconds(
      (totalMs * start).round(),
      (totalMs * end).round(),
    );
  }

  Duration get duration => Duration(milliseconds: endMs - startMs);

  bool covers(Duration sourceDuration) =>
      startMs == 0 && endMs == sourceDuration.inMilliseconds;
}

/// Server-verified output metadata. No trimmed bytes are downloaded into the
/// Flutter isolate; Storage cleanup still uses the exact private object path.
@immutable
class ReelTrimmedMedia {
  final UploadedMedia media;
  final int durationMs;
  final String sha256;

  const ReelTrimmedMedia._({
    required this.media,
    required this.durationMs,
    required this.sha256,
  });

  factory ReelTrimmedMedia.fromJson(
    Map<String, dynamic> payload, {
    required String expectedPath,
  }) {
    final rawValue = payload['media'];
    if (rawValue is! Map || rawValue.keys.any((key) => key is! String)) {
      throw const FormatException('Missing trimmed media metadata.');
    }
    final value = Map<String, dynamic>.from(rawValue);
    final path = value['path'];
    final reference = value['reference'];
    final mimeType = value['mimeType'];
    final byteSize = value['byteSize'];
    final durationMs = value['durationMs'];
    final sha256 = value['sha256'];
    final maxDurationMs = SparrowConstants.maxReelDurationSeconds * 1000 + 250;
    final maxBytes = mediaBucketSizeLimit(SparrowConstants.bucketReels);
    if (value['bucket'] != SparrowConstants.bucketReels ||
        path != expectedPath ||
        reference != 'supabase://${SparrowConstants.bucketReels}/$expectedPath' ||
        mimeType != 'video/mp4' ||
        byteSize is! int || byteSize < 1 || maxBytes == null || byteSize > maxBytes ||
        durationMs is! int || durationMs < 1 || durationMs > maxDurationMs ||
        sha256 is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw const FormatException('Trimmed media metadata did not match the requested MP4.');
    }
    return ReelTrimmedMedia._(
      media: UploadedMedia(
        bucket: SparrowConstants.bucketReels,
        path: expectedPath,
        reference: reference as String,
        spec: MediaUploadSpec(
          kind: MediaUploadKind.video,
          mimeType: 'video/mp4',
          sizeBytes: byteSize,
        ),
      ),
      durationMs: durationMs,
      sha256: sha256,
    );
  }
}
