import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/services/media_service.dart';

void main() {
  test('throws instead of fabricating a URL before Supabase initialization', () {
    expect(
      () => MediaService.getPublicUrl(
        bucket: 'posts',
        path: 'media/abc.png',
      ),
      throwsStateError,
    );
  });
}
