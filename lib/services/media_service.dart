import 'package:supabase_flutter/supabase_flutter.dart';

/// Media delivery provider selected at compile time with MEDIA_PROVIDER.
enum MediaProvider {
  supabase,
  cloudflare,
  cloudinary;

  static MediaProvider from(String value) {
    switch (value.trim().toLowerCase()) {
      case '':
      case 'supabase':
        return MediaProvider.supabase;
      case 'cloudflare':
        return MediaProvider.cloudflare;
      case 'cloudinary':
        return MediaProvider.cloudinary;
      default:
        throw ArgumentError.value(value, 'MEDIA_PROVIDER');
    }
  }
}

/// Constructs delivery URLs. Uploads remain in Supabase Storage.
///
/// Optional CDN providers require their corresponding compile-time
/// configuration. Missing or invalid configuration throws instead of returning
/// a fabricated URL or silently switching providers.
class MediaService {
  MediaService();

  static MediaProvider get provider => MediaProvider.from(
        const String.fromEnvironment('MEDIA_PROVIDER', defaultValue: 'supabase'),
      );

  static String get cloudinaryCloudName => const String.fromEnvironment(
        'CLOUDINARY_CLOUD_NAME',
        defaultValue: '',
      );

  static String get cloudflareCdnBaseUrl => const String.fromEnvironment(
        'CLOUDFLARE_CDN_BASE_URL',
        defaultValue: '',
      );

  static String getPublicUrl({
    required String bucket,
    required String path,
  }) {
    if (bucket.trim().isEmpty || path.trim().isEmpty) {
      throw ArgumentError('A bucket and media path are required.');
    }
    if (path.startsWith('http://') || path.startsWith('https://')) {
      return path;
    }

    switch (provider) {
      case MediaProvider.cloudflare:
        final base = cloudflareCdnBaseUrl.trim();
        final uri = Uri.tryParse(base);
        if (uri == null ||
            uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.host == 'example.com' ||
            uri.host.endsWith('.example.com')) {
          throw StateError(
            'CLOUDFLARE_CDN_BASE_URL must be a valid HTTPS CDN origin.',
          );
        }
        return '${base.replaceAll(RegExp(r'/+$'), '')}/$path';
      case MediaProvider.cloudinary:
        return _cloudinaryUrl(path, transformation: null);
      case MediaProvider.supabase:
        return _supabaseUrl(bucket, path);
    }
  }

  static String getAvatarUrl({
    required String bucket,
    required String path,
    int size = 128,
  }) {
    if (path.startsWith('http://') || path.startsWith('https://')) {
      return path;
    }
    if (provider == MediaProvider.cloudinary) {
      final safeSize = size.clamp(16, 1024);
      return _cloudinaryUrl(
        path,
        transformation: 'w_$safeSize,h_$safeSize,r_fill,c_thumb',
      );
    }
    return getPublicUrl(bucket: bucket, path: path);
  }

  static String _cloudinaryUrl(
    String path, {
    required String? transformation,
  }) {
    final cloudName = cloudinaryCloudName.trim();
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(cloudName) ||
        cloudName == 'your-cloud-name') {
      throw StateError('CLOUDINARY_CLOUD_NAME is missing or invalid.');
    }
    final prefix = transformation == null ? '' : '$transformation/';
    return 'https://res.cloudinary.com/$cloudName/image/upload/$prefix$path';
  }

  static String _supabaseUrl(String bucket, String path) {
    if (!Supabase.isInitialized) {
      throw StateError(
        'Supabase must be initialized before constructing a Storage URL.',
      );
    }
    return Supabase.instance.client.storage.from(bucket).getPublicUrl(path);
  }
}
