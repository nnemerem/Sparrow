import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A validated Supabase Storage object reference stored in application rows.
class MediaObjectReference {
  final String bucket;
  final String path;

  const MediaObjectReference({required this.bucket, required this.path});

  String get value => 'supabase://$bucket/$path';

  @override
  bool operator ==(Object other) =>
      other is MediaObjectReference && other.bucket == bucket && other.path == path;

  @override
  int get hashCode => Object.hash(bucket, path);
}

typedef SignedUrlFetcher = Future<String> Function(
  String bucket,
  String path,
  int expiresIn,
);

/// Resolves stored media references without turning private objects public.
///
/// Avatars and unrelated external HTTPS URLs retain their existing public
/// behavior. Posts, reels, stories, and chat objects require a short-lived
/// signed URL; ambiguous legacy Supabase URLs fail closed.
class MediaService {
  static const Set<String> privateBuckets = {
    'posts',
    'reels',
    'stories',
    'chat',
  };
  static const Set<String> supportedBuckets = {
    'avatars',
    ...privateBuckets,
  };
  static const Duration signedUrlLifetime = Duration(minutes: 5);
  static const Duration refreshSkew = Duration(seconds: 30);
  static final MediaService _instance = MediaService._internal();

  final SignedUrlFetcher? _fetcher;
  final String? Function()? _userIdOverride;
  final DateTime Function()? _clock;
  final Map<String, _SignedUrlCacheEntry> _cache = {};
  int _cacheGeneration = 0;

  factory MediaService() => _instance;
  MediaService._internal()
      : _fetcher = null,
        _userIdOverride = null,
        _clock = null;

  @visibleForTesting
  MediaService.withDependencies({
    required SignedUrlFetcher fetcher,
    required String? Function() currentUserId,
    DateTime Function()? clock,
  })  : _fetcher = fetcher,
        _userIdOverride = currentUserId,
        _clock = clock;

  DateTime get _now => _clock?.call() ?? DateTime.now().toUtc();
  String get _userId {
    final override = _userIdOverride;
    if (override != null) return override() ?? 'anon';
    try {
      final supabase = Supabase.instance;
      if (supabase.isInitialized) {
        return supabase.client.auth.currentUser?.id ?? 'anon';
      }
    } on AssertionError {
      // The signer below reports the uninitialized client consistently.
    }
    return 'anon';
  }

  static void _validateBucketAndPath(String bucket, String path) {
    if (!supportedBuckets.contains(bucket)) {
      throw ArgumentError('Unsupported Sparrow media bucket: $bucket');
    }
    if (path.isEmpty ||
        path.startsWith('/') ||
        path.endsWith('/') ||
        path.contains('//') ||
        path.contains('\\') ||
        path.split('/').any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw ArgumentError('A safe, relative Storage object path is required.');
    }
  }

  static void validateUploadPath({
    required String bucket,
    required String path,
    required String ownerId,
  }) {
    _validateBucketAndPath(bucket, path);
    _validateReferenceShape(bucket, path);
    if (path.split('/').first != ownerId) {
      throw ArgumentError('Media must be uploaded inside the signed-in user folder.');
    }
  }

  /// Public URLs are deliberately restricted to the public avatars bucket.
  static String getPublicUrl({
    required String bucket,
    required String path,
  }) {
    if (bucket != 'avatars') {
      throw ArgumentError('Only avatars may use a public Storage URL.');
    }
    _validateBucketAndPath(bucket, path);
    try {
      final supabase = Supabase.instance;
      if (supabase.isInitialized) {
        return supabase.client.storage.from(bucket).getPublicUrl(path);
      }
    } on AssertionError {
      // Debug builds assert in Supabase.instance before the check above.
    }
    throw StateError(
      'Supabase must be initialized before constructing a Storage URL.',
    );
  }

  /// Returns the value to save in a post/reel/story/message/profile row.
  static String getMediaReference({
    required String bucket,
    required String path,
  }) {
    _validateBucketAndPath(bucket, path);
    if (bucket == 'avatars') {
      return getPublicUrl(bucket: bucket, path: path);
    }
    return 'supabase://$bucket/$path';
  }

  /// Parses new references and unambiguous legacy public URLs with UUID paths.
  /// Returns null for avatars and unrelated external HTTP(S) URLs.
  static MediaObjectReference? parseObjectReference(String value) {
    if (value.startsWith('supabase://')) {
      final uri = Uri.tryParse(value);
      if (uri == null ||
          uri.scheme != 'supabase' ||
          uri.hasAuthority == false ||
          uri.userInfo.isNotEmpty ||
          uri.hasPort ||
          uri.hasQuery ||
          uri.hasFragment) {
        throw const FormatException('Invalid Sparrow media reference.');
      }
      final bucket = uri.host;
      final path = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
      _validateBucketAndPath(bucket, path);
      _validateReferenceShape(bucket, path);
      return MediaObjectReference(bucket: bucket, path: path);
    }

    final legacy = RegExp(
      r'^https?://[^/]+/storage/v1/object/public/([^/]+)/(.+)$',
    ).firstMatch(value);
    if (legacy == null) return null;

    final bucket = legacy.group(1)!;
    final path = legacy.group(2)!;
    if (bucket == 'avatars') return null;
    if (!privateBuckets.contains(bucket)) {
      throw StateError('Unsupported legacy Supabase media bucket: $bucket');
    }
    _validateBucketAndPath(bucket, path);
    _validateReferenceShape(bucket, path);
    return MediaObjectReference(bucket: bucket, path: path);
  }

  /// Parses an avatar URL for owner-scoped cleanup after a profile update.
  static MediaObjectReference? parseAvatarReference(String value) {
    if (value.startsWith('supabase://')) {
      final reference = parseObjectReference(value);
      return reference?.bucket == 'avatars' ? reference : null;
    }
    final match = RegExp(
      r'^https?://[^/]+/storage/v1/object/public/avatars/(.+)$',
    ).firstMatch(value);
    if (match == null) return null;
    final path = match.group(1)!;
    _validateBucketAndPath('avatars', path);
    _validateReferenceShape('avatars', path);
    return MediaObjectReference(bucket: 'avatars', path: path);
  }

  static void _validateReferenceShape(String bucket, String path) {
    const uuid = r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}';
    final pattern = bucket == 'avatars'
        ? RegExp('^$uuid/$uuid\$')
        : RegExp('^$uuid/$uuid/$uuid\$');
    if (!pattern.hasMatch(path)) {
      throw StateError(
        'Legacy or malformed private media paths are not authorized; upload a new object.',
      );
    }
  }

  /// Resolves a display URL. Private signed URLs are cached only until 30
  /// seconds before expiry and are partitioned by user and optional deadline.
  Future<String> resolveUrl(
    String value, {
    DateTime? notAfter,
  }) async {
    final reference = parseObjectReference(value);
    if (reference == null) {
      final uri = Uri.tryParse(value);
      if (uri == null ||
          (uri.scheme != 'https' && uri.scheme != 'http') ||
          uri.host.isEmpty) {
        throw ArgumentError('A valid HTTP(S) or Sparrow media URL is required.');
      }
      return value;
    }
    if (reference.bucket == 'avatars') {
      return getPublicUrl(bucket: reference.bucket, path: reference.path);
    }

    final now = _now;
    var lifetime = signedUrlLifetime;
    if (notAfter != null) {
      final remaining = notAfter.toUtc().difference(now);
      if (remaining <= Duration.zero) {
        throw StateError('This media has expired.');
      }
      if (remaining < lifetime) lifetime = remaining;
    }
    final ttl = lifetime.inSeconds;
    if (ttl < 1) {
      throw StateError('This media expires too soon to authorize a download.');
    }
    final deadline = notAfter?.toUtc().millisecondsSinceEpoch ?? 0;
    final key = '$_userId|${reference.value}|$deadline';
    final cached = _cache[key];
    if (cached != null &&
        now.add(refreshSkew).isBefore(cached.expiresAt) &&
        (notAfter == null || !cached.expiresAt.isAfter(notAfter.toUtc()))) {
      return cached.url;
    }

    final fetcher = _fetcher ?? _fetchSignedUrl;
    final generation = _cacheGeneration;
    final signedUrl = await fetcher(reference.bucket, reference.path, ttl);
    if (generation != _cacheGeneration) {
      throw StateError('Media authorization changed while signing; retry the request.');
    }
    final parsed = Uri.tryParse(signedUrl);
    if (parsed == null ||
        parsed.scheme != 'https' ||
        parsed.host.isEmpty ||
        parsed.hasFragment) {
      throw StateError('Storage returned an invalid signed URL.');
    }
    final expiresAt = now.add(Duration(seconds: ttl));
    _cache[key] = _SignedUrlCacheEntry(signedUrl, expiresAt);
    return signedUrl;
  }

  Future<String> _fetchSignedUrl(String bucket, String path, int expiresIn) {
    try {
      final supabase = Supabase.instance;
      if (supabase.isInitialized) {
        return supabase.client.storage
            .from(bucket)
            .createSignedUrl(path, expiresIn);
      }
    } on AssertionError {
      // Debug builds assert in Supabase.instance before the check above.
    }
    throw StateError('Supabase must be initialized before signing media URLs.');
  }

  void clearCache() {
    _cacheGeneration++;
    _cache.clear();
  }
}

class _SignedUrlCacheEntry {
  final String url;
  final DateTime expiresAt;

  const _SignedUrlCacheEntry(this.url, this.expiresAt);
}
