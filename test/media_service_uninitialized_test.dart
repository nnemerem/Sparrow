import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/services/media_service.dart';

void main() {
  test('throws instead of fabricating a URL before Supabase initialization', () {
    expect(
      () => MediaService.getPublicUrl(
        bucket: 'avatars',
        path:
            '00000000-0000-0000-0000-000000000001/00000000-0000-0000-0000-000000000020',
      ),
      throwsStateError,
    );
  });

  test('private references never require or fabricate a public URL', () {
    expect(
      MediaService.getMediaReference(
        bucket: 'posts',
        path:
            '00000000-0000-0000-0000-000000000001/00000000-0000-0000-0000-000000000010/00000000-0000-0000-0000-000000000020',
      ),
      startsWith('supabase://posts/'),
    );
  });
}
