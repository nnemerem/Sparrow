import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/utils/media_upload.dart';

void main() {
  group('inspectMediaUpload', () {
    test('detects JPEG, PNG, and WebP from bytes', () {
      final jpeg = inspectMediaUpload(
        bucket: SparrowConstants.bucketChirps,
        bytes: [0xff, 0xd8, 0xff, 0x00],
      );
      final png = inspectMediaUpload(
        bucket: SparrowConstants.bucketChirps,
        bytes: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
      );
      final webp = inspectMediaUpload(
        bucket: SparrowConstants.bucketChirps,
        bytes: [
          0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0,
          0x57, 0x45, 0x42, 0x50,
        ],
      );
      expect(jpeg.mimeType, 'image/jpeg');
      expect(jpeg.kind, MediaUploadKind.image);
      expect(png.mimeType, 'image/png');
      expect(webp.mimeType, 'image/webp');
    });

    test('detects MP4 and QuickTime instead of trusting extensions', () {
      final mp4 = inspectMediaUpload(
        bucket: SparrowConstants.bucketReels,
        bytes: [0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d],
      );
      final quickTime = inspectMediaUpload(
        bucket: SparrowConstants.bucketStories,
        bytes: [0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x71, 0x74, 0x20, 0x20],
      );
      expect(mp4.mimeType, 'video/mp4');
      expect(mp4.kind, MediaUploadKind.video);
      expect(quickTime.mimeType, 'video/quicktime');
    });

    test('rejects empty, unknown, and mislabeled formats', () {
      expect(
        () => inspectMediaUpload(bucket: SparrowConstants.bucketChirps, bytes: []),
        throwsA(isA<MediaValidationException>()),
      );
      expect(
        () => inspectMediaUpload(
          bucket: SparrowConstants.bucketChirps,
          bytes: [0x47, 0x49, 0x46, 0x38, 0x39, 0x61],
        ),
        throwsA(isA<MediaValidationException>()),
      );
      expect(
        () => inspectMediaUpload(
          bucket: SparrowConstants.bucketChirps,
          bytes: [
            0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0,
            0x41, 0x56, 0x49, 0x20,
          ],
        ),
        throwsA(isA<MediaValidationException>()),
      );
      expect(
        () => inspectMediaUpload(
          bucket: SparrowConstants.bucketChirps,
          bytes: [0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63],
        ),
        throwsA(isA<MediaValidationException>()),
        reason: 'HEIC must not be relabeled as MP4 merely because it uses ftyp',
      );
    });

    test('enforces avatar type and bucket size limits', () {
      expect(
        () => inspectMediaUpload(
          bucket: SparrowConstants.bucketAvatars,
          bytes: [0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d],
        ),
        throwsA(isA<MediaValidationException>()),
      );
      expect(
        () => inspectMediaUpload(
          bucket: SparrowConstants.bucketAvatars,
          bytes: List.filled(5 * 1024 * 1024 + 1, 0xff),
        ),
        throwsA(isA<MediaValidationException>()),
      );
      expect(mediaBucketSizeLimit(SparrowConstants.bucketChirps), 50 * 1024 * 1024);
      expect(mediaBucketSizeLimit(SparrowConstants.bucketReels), 100 * 1024 * 1024);
      expect(mediaBucketSizeLimit(SparrowConstants.bucketStories), 50 * 1024 * 1024);
      expect(mediaBucketSizeLimit(SparrowConstants.bucketChat), 25 * 1024 * 1024);
      expect(mediaBucketSizeLimit('unknown'), isNull);
    });
  });
}
