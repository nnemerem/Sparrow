import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sparrow/core/models/audio/audio_asset.dart';
import 'package:sparrow/services/audio_api_service.dart';

import 'audio_test_fixtures.dart';

class StubStreamClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;

  StubStreamClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => handler(request);

  @override
  void close() {}
}

void main() {
  AudioApiService apiFor(
    http.Client client,
    String? Function() userId,
  ) =>
      AudioApiService.withDependencies(
        baseUrl: 'https://audio.example.com',
        accessToken: () async => 'test-token',
        currentUserId: userId,
        client: client,
        clock: () => DateTime.utc(2026),
      );

  Future<Uint8List> collect(Stream<Uint8List> stream) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  test('playback cache is reused only for the same account', () async {
    var userId = 'user-a';
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expect(request.headers['authorization'], 'Bearer test-token');
      final asset = makeAudioAsset(ownerId: userId);
      return http.Response(
        jsonEncode({
          'url': 'https://cdn.example.com/asset-1?signature=$requests',
          'expiresIn': 3600,
          'asset': makeAudioAssetJson(asset),
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(client.close);
    final api = apiFor(client, () => userId);

    final first = await api.getPlayback('asset-1');
    final cached = await api.getPlayback('asset-1');
    expect(requests, 1);
    expect(cached.url, first.url);

    userId = 'user-b';
    final otherAccount = await api.getPlayback('asset-1');
    expect(requests, 2);
    expect(otherAccount.url, isNot(first.url));

    userId = 'user-a';
    final restoredAccount = await api.getPlayback('asset-1');
    expect(requests, 3);
    expect(restoredAccount.url, isNot(first.url));
  });

  test('playback metadata must match the requested asset', () async {
    final client = MockClient((_) async => http.Response(
          jsonEncode({
            'url': 'https://cdn.example.com/other-asset',
            'expiresIn': 3600,
            'asset': makeAudioAssetJson(makeAudioAsset(id: 'other-asset')),
          }),
          200,
        ));
    addTearDown(client.close);
    final api = apiFor(client, () => 'user-a');

    await expectLater(api.getPlayback('asset-1'), throwsFormatException);
  });

  test('download playback is not inserted into the preview cache', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response(
        jsonEncode({
          'url': 'https://cdn.example.com/asset-1?signature=$requests',
          'expiresIn': 3600,
          'asset': makeAudioAssetJson(makeAudioAsset()),
        }),
        200,
      );
    });
    addTearDown(client.close);
    final api = apiFor(client, () => 'user-a');

    await api.getPlayback('asset-1', download: true);
    await api.getPlayback('asset-1', download: true);
    expect(requests, 2);
  });

  test('fractional playback expiry and parent mismatches are rejected', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response(
        jsonEncode({
          'url': 'https://cdn.example.com/asset-1',
          'expiresIn': 1.5,
          'asset': makeAudioAssetJson(makeAudioAsset()),
        }),
        200,
      );
    });
    addTearDown(client.close);
    final api = apiFor(client, () => 'user-a');

    await expectLater(api.getPlayback('asset-1'), throwsFormatException);
    await expectLater(
      api.getPlayback('asset-1', parentType: AudioParentType.reel),
      throwsArgumentError,
    );
    expect(requests, 1);
  });

  test('verified WAV download returns exact bytes without bearer leakage', () async {
    final client = StubStreamClient((request) async {
      expect(request.url.host, 'cdn.example.com');
      expect(request.headers['authorization'], isNull);
      return http.StreamedResponse(
        Stream<List<int>>.fromIterable([
          utf8.encode('te'),
          utf8.encode('st'),
        ]),
        200,
        contentLength: 4,
      );
    });
    addTearDown(client.close);
    final api = apiFor(client, () => 'user-a');

    final bytes = await collect(
      api.verifiedDownloadForTest(
        makeAudioPlayback(makeAudioAsset()),
        maxBytes: 1024,
      ),
    );
    expect(utf8.decode(bytes), 'test');
  });

  test('WAV checksum mismatch fails verification', () async {
    final client = StubStreamClient((_) async => http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode('test')),
          200,
          contentLength: 4,
        ));
    addTearDown(client.close);
    final api = apiFor(client, () => 'user-a');
    final asset = makeAudioAsset(sha256: List.filled(64, '0').join());

    await expectLater(
      collect(api.verifiedDownloadForTest(
        makeAudioPlayback(asset),
        maxBytes: 1024,
      )),
      throwsA(
        isA<AudioApiException>()
            .having((error) => error.statusCode, 'status', 409)
            .having((error) => error.code, 'code', 'checksum_mismatch'),
      ),
    );
  });

  test('WAV stream cannot exceed its declared and verified size', () async {
    final client = StubStreamClient((_) async => http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode('too large')),
          200,
          contentLength: 4,
        ));
    addTearDown(client.close);
    final api = apiFor(client, () => 'user-a');

    await expectLater(
      collect(api.verifiedDownloadForTest(
        makeAudioPlayback(makeAudioAsset()),
        maxBytes: 1024,
      )),
      throwsA(
        isA<AudioApiException>()
            .having((error) => error.statusCode, 'status', 413)
            .having((error) => error.code, 'code', 'size_mismatch'),
      ),
    );
  });

  test('WAV truncated body and invalid signed URL fail closed', () async {
    final client = StubStreamClient((_) async => http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode('abc')),
          200,
          contentLength: 4,
        ));
    addTearDown(client.close);
    final api = apiFor(client, () => 'user-a');

    await expectLater(
      collect(api.verifiedDownloadForTest(
        makeAudioPlayback(makeAudioAsset()),
        maxBytes: 1024,
      )),
      throwsA(
        isA<AudioApiException>().having(
          (error) => error.code,
          'code',
          'incomplete_download',
        ),
      ),
    );

    final invalid = AudioPlayback(
      url: 'https://user@cdn.example.com/asset-1',
      expiresAt: DateTime.utc(2027),
      asset: makeAudioAsset(),
    );
    await expectLater(
      collect(api.verifiedDownloadForTest(invalid, maxBytes: 1024)),
      throwsA(
        isA<AudioApiException>().having(
          (error) => error.code,
          'code',
          'invalid_playback_url',
        ),
      ),
    );
  });
}
