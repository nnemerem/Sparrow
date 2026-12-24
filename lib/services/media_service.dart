import 'package:supabase_flutter/supabase_flutter.dart';

/// Constructs URLs for objects uploaded to Supabase Storage.
///
/// This class does not emulate CDN providers or transformations. A public URL
/// is usable only when the bucket and its Storage policies actually allow the
/// intended audience to read the object.
class MediaService {
  MediaService();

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
    try {
      final supabase = Supabase.instance;
      if (supabase.isInitialized) {
        return supabase.client.storage.from(bucket).getPublicUrl(path);
      }
    } on AssertionError {
      // Debug builds assert in Supabase.instance before the check above.
      throw StateError(
        'Supabase must be initialized before constructing a Storage URL.',
      );
    }
    throw StateError(
      'Supabase must be initialized before constructing a Storage URL.',
    );
  }
}
