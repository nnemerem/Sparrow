import 'package:sparrow/config/constants.dart';

enum MediaUploadKind { image, video }

// ISO-BMFF is a container family, not proof that a file is an MP4 video.
// In particular, HEIC/HEIF and AVIF also have an `ftyp` box and must not be
// relabeled as video/mp4. Keep the accepted brands explicit and fail closed.
const Set<String> _acceptedVideoBrands = {
  'isom',
  'iso2',
  'mp41',
  'mp42',
  'avc1',
  'M4V ',
  'qt  ',
};

class MediaValidationException implements Exception {
  final String message;
  const MediaValidationException(this.message);

  @override
  String toString() => message;
}

class UploadedMedia {
  final String bucket;
  final String path;
  final String reference;
  final MediaUploadSpec spec;

  const UploadedMedia({
    required this.bucket,
    required this.path,
    required this.reference,
    required this.spec,
  });
}

class MediaUploadSpec {
  final MediaUploadKind kind;
  final String mimeType;
  final int sizeBytes;

  const MediaUploadSpec({
    required this.kind,
    required this.mimeType,
    required this.sizeBytes,
  });

  String get typeName => kind == MediaUploadKind.video ? 'video' : 'image';
}

/// Validates bytes rather than trusting a picker's filename or declared MIME.
/// Unsupported formats are rejected instead of being mislabeled as JPEG/MP4.
MediaUploadSpec inspectMediaUpload({
  required String bucket,
  required List<int> bytes,
}) {
  if (bytes.isEmpty) {
    throw const MediaValidationException('Cannot upload an empty file.');
  }

  final limit = mediaBucketSizeLimit(bucket);
  if (limit == null) {
    throw MediaValidationException('Unsupported media bucket: $bucket');
  }
  if (bytes.length > limit) {
    throw MediaValidationException(
      'Media exceeds the ${(limit / (1024 * 1024)).round()} MB limit for $bucket.',
    );
  }

  String? mimeType;
  MediaUploadKind? kind;
  if (_startsWith(bytes, [0xff, 0xd8, 0xff])) {
    mimeType = 'image/jpeg';
    kind = MediaUploadKind.image;
  } else if (_startsWith(bytes, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    mimeType = 'image/png';
    kind = MediaUploadKind.image;
  } else if (bytes.length >= 12 &&
      _ascii(bytes, 0, 4) == 'RIFF' &&
      _ascii(bytes, 8, 4) == 'WEBP') {
    mimeType = 'image/webp';
    kind = MediaUploadKind.image;
  } else if (bytes.length >= 12 && _ascii(bytes, 4, 4) == 'ftyp') {
    final brand = _ascii(bytes, 8, 4);
    if (_acceptedVideoBrands.contains(brand)) {
      mimeType = brand == 'qt  ' ? 'video/quicktime' : 'video/mp4';
      kind = MediaUploadKind.video;
    }
  }

  if (mimeType == null || kind == null) {
    throw const MediaValidationException(
      'Use a JPEG, PNG, WebP, MP4, or QuickTime file. Other formats must be converted before upload.',
    );
  }
  if (!_bucketAllows(bucket, kind)) {
    throw MediaValidationException('This media type is not allowed in $bucket.');
  }
  return MediaUploadSpec(
    kind: kind,
    mimeType: mimeType,
    sizeBytes: bytes.length,
  );
}

int? mediaBucketSizeLimit(String bucket) {
  const limits = <String, int>{
    SparrowConstants.bucketAvatars: 5 * 1024 * 1024,
    SparrowConstants.bucketChirps: 50 * 1024 * 1024,
    SparrowConstants.bucketReels: 100 * 1024 * 1024,
    SparrowConstants.bucketStories: 50 * 1024 * 1024,
    SparrowConstants.bucketChat: 25 * 1024 * 1024,
  };
  return limits[bucket];
}

bool _bucketAllows(String bucket, MediaUploadKind kind) {
  if (bucket == SparrowConstants.bucketAvatars) {
    return kind == MediaUploadKind.image;
  }
  return bucket == SparrowConstants.bucketChirps ||
      bucket == SparrowConstants.bucketReels ||
      bucket == SparrowConstants.bucketStories ||
      bucket == SparrowConstants.bucketChat;
}

bool _startsWith(List<int> bytes, List<int> signature) {
  if (bytes.length < signature.length) return false;
  for (var index = 0; index < signature.length; index++) {
    if (bytes[index] != signature[index]) return false;
  }
  return true;
}

String _ascii(List<int> bytes, int offset, int length) =>
    String.fromCharCodes(bytes.sublist(offset, offset + length));
