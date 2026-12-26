import 'dart:async';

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

  const owner = '00000000-0000-0000-0000-000000000001';
  const parent = '00000000-0000-0000-0000-000000000010';
  const object = '00000000-0000-0000-0000-000000000020';
  const avatarPath = '$owner/$object';
  const postPath = '$owner/$parent/$object';
  const postReference = 'supabase://posts/$postPath';

  setUpAll(() async {
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'sb_publishable_test',
      authOptions: FlutterAuthClientOptions(
        autoRefreshToken: false,
        localStorage: const EmptyLocalStorage(),
        pkceAsyncStorage: _MemoryPkceStorage(),
        detectSessionInUri: false,
      ),
    );
  });

  tearDownAll(() => Supabase.instance.dispose());

  group('MediaService references', () {
    test('constructs public URLs only for avatars', () {
      final url = MediaService.getPublicUrl(
        bucket: 'avatars',
        path: avatarPath,
      );
      expect(
        url,
        'https://example.supabase.co/storage/v1/object/public/avatars/$avatarPath',
      );
      expect(
        () => MediaService.getPublicUrl(bucket: 'posts', path: postPath),
        throwsArgumentError,
      );
    });

    test('stores private references instead of public URLs', () {
      expect(
        MediaService.getMediaReference(bucket: 'posts', path: postPath),
        postReference,
      );
      expect(
        MediaService.getMediaReference(bucket: 'avatars', path: avatarPath),
        contains('/object/public/avatars/'),
      );
    });

    test('validates owner and UUID upload paths', () {
      expect(
        () => MediaService.validateUploadPath(
          bucket: 'posts',
          path: postPath,
          ownerId: owner,
        ),
        returnsNormally,
      );
      expect(
        () => MediaService.validateUploadPath(
          bucket: 'posts',
          path: postPath,
          ownerId: '00000000-0000-0000-0000-000000000002',
        ),
        throwsArgumentError,
      );
      expect(
        () => MediaService.validateUploadPath(
          bucket: 'posts',
          path: 'chat/$owner/time.jpg',
          ownerId: owner,
        ),
        throwsStateError,
      );
    });

    test('parses new and unambiguous legacy private references', () {
      final current = MediaService.parseObjectReference(postReference);
      final legacy = MediaService.parseObjectReference(
        'https://example.supabase.co/storage/v1/object/public/posts/$postPath',
      );
      expect(current?.value, postReference);
      expect(legacy, current);
      expect(
        MediaService.parseObjectReference('https://cdn.example.com/image.png'),
        isNull,
      );
      expect(
        MediaService.parseObjectReference(
          'https://example.supabase.co/storage/v1/object/public/avatars/$avatarPath',
        ),
        isNull,
      );
    });

    test('fails closed for ambiguous legacy private paths', () {
      expect(
        () => MediaService.parseObjectReference(
          'https://example.supabase.co/storage/v1/object/public/posts/chat/$owner/1.jpg',
        ),
        throwsStateError,
      );
      expect(
        () => MediaService.parseObjectReference('supabase://posts/not-a-path'),
        throwsStateError,
      );
    });
  });

  group('MediaService signed URL resolution', () {
    test('caches until refresh skew and partitions by user', () async {
      var now = DateTime.utc(2026, 1, 1);
      var user = owner;
      var calls = 0;
      final service = MediaService.withDependencies(
        currentUserId: () => user,
        clock: () => now,
        fetcher: (bucket, path, expiresIn) async {
          calls++;
          return 'https://example.supabase.co/signed/$calls?expires=$expiresIn';
        },
      );

      final first = await service.resolveUrl(postReference);
      expect(first, contains('/signed/1?'));
      expect(first, contains('expires=300'));
      expect(await service.resolveUrl(postReference), first);
      expect(calls, 1);

      now = now.add(const Duration(minutes: 4, seconds: 31));
      expect(await service.resolveUrl(postReference), contains('/signed/2?'));
      expect(calls, 2);

      user = '00000000-0000-0000-0000-000000000002';
      expect(await service.resolveUrl(postReference), contains('/signed/3?'));
      expect(calls, 3);

      service.clearCache();
      expect(await service.resolveUrl(postReference), contains('/signed/4?'));
      expect(calls, 4);
    });

    test('caps story URLs by expiry and never reuses a longer deadline', () async {
      final now = DateTime.utc(2026, 1, 1);
      var calls = 0;
      final service = MediaService.withDependencies(
        currentUserId: () => owner,
        clock: () => now,
        fetcher: (bucket, path, expiresIn) async {
          calls++;
          return 'https://example.supabase.co/signed/$calls?expires=$expiresIn';
        },
      );
      const story = 'supabase://stories/$postPath';

      final short = await service.resolveUrl(
        story,
        notAfter: now.add(const Duration(seconds: 60)),
      );
      expect(short, contains('expires=60'));
      final longer = await service.resolveUrl(
        story,
        notAfter: now.add(const Duration(seconds: 120)),
      );
      expect(longer, contains('expires=120'));
      expect(calls, 2);
      await expectLater(
        service.resolveUrl(
          story,
          notAfter: now.subtract(const Duration(seconds: 1)),
        ),
        throwsStateError,
      );
      expect(calls, 2);
    });

    test('clearing during signing rejects and does not cache the stale result', () async {
      final pendingSigner = Completer<String>();
      var calls = 0;
      final service = MediaService.withDependencies(
        currentUserId: () => owner,
        fetcher: (bucket, path, expiresIn) {
          calls++;
          if (calls == 1) return pendingSigner.future;
          return Future.value('https://example.supabase.co/signed/new');
        },
      );

      final pending = service.resolveUrl(postReference);
      await Future<void>.delayed(Duration.zero);
      service.clearCache();
      pendingSigner.complete('https://example.supabase.co/signed/stale');
      await expectLater(pending, throwsStateError);

      expect(
        await service.resolveUrl(postReference),
        'https://example.supabase.co/signed/new',
      );
      expect(calls, 2);
    });

    test('passes unrelated external URLs through without signing', () async {
      var calls = 0;
      final service = MediaService.withDependencies(
        currentUserId: () => null,
        fetcher: (bucket, path, expiresIn) async {
          calls++;
          return 'https://example.supabase.co/signed';
        },
      );
      const external = 'https://cdn.example.com/image.png';
      expect(await service.resolveUrl(external), external);
      expect(calls, 0);
    });

    test('rejects an insecure or malformed signer response', () async {
      final service = MediaService.withDependencies(
        currentUserId: () => owner,
        fetcher: (bucket, path, expiresIn) async => 'http://insecure.example/signed',
      );
      await expectLater(service.resolveUrl(postReference), throwsStateError);
    });
  });
}
