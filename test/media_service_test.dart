import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/services/media_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _MemoryPkceStorage extends GotrueAsyncStorage {
  final _values = <String, String>{};

  @override
  Future<String?> getItem({required String key}) => Future.value(_values[key]);

  @override
  Future<void> setItem({required String key, required String value}) {
    _values[key] = value;
    return Future.value();
  }

  @override
  Future<void> removeItem({required String key}) {
    _values.remove(key);
    return Future.value();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'sb_publishable_test',
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        localStorage: const EmptyLocalStorage(),
        pkceAsyncStorage: _MemoryPkceStorage(),
        detectSessionInUri: false,
      ),
    );
  });

  tearDownAll(() => Supabase.instance.dispose());

  group('MediaService.getPublicUrl', () {
    test('constructs a Supabase Storage URL for a relative object path', () {
      final url = MediaService.getPublicUrl(
        bucket: 'posts',
        path: 'media/abc.png',
      );
      expect(
        url,
        'https://example.supabase.co/storage/v1/object/public/posts/media/abc.png',
      );
    });

    test('returns an existing absolute URL unchanged', () {
      const existing = 'https://cdn.example.com/media/abc.png';
      final url = MediaService.getPublicUrl(bucket: 'posts', path: existing);
      expect(url, existing);
    });

    test('rejects empty bucket and path values', () {
      expect(
        () => MediaService.getPublicUrl(bucket: 'posts', path: ''),
        throwsArgumentError,
      );
      expect(
        () => MediaService.getPublicUrl(bucket: '', path: 'media/abc.png'),
        throwsArgumentError,
      );
    });
  });
}
