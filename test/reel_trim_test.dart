import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/models/reel_trim.dart';
import 'package:sparrow/core/utils/media_upload.dart';
import 'package:sparrow/services/audio_api_service.dart';

const userId = '123e4567-e89b-42d3-a456-426614174000';
const reelId = '123e4567-e89b-42d3-a456-426614174001';
const sourceObjectId = '123e4567-e89b-42d3-a456-426614174002';
const outputObjectId = '123e4567-e89b-42d3-a456-426614174003';
const sourcePath = '$userId/$reelId/$sourceObjectId';
const outputPath = '$userId/$reelId/$outputObjectId';
const sourceReference = 'supabase://reels/$sourcePath';

Map<String, dynamic> trimPayload({String path = outputPath}) => {
      'media': {
        'bucket': 'reels',
        'path': path,
        'reference': 'supabase://reels/$path',
        'mimeType': 'video/mp4',
        'byteSize': 123456,
        'sha256': List.filled(64, 'a').join(),
        'durationMs': 4000,
      },
    };

AudioApiService apiFor(http.Client client, {String baseUrl = 'https://media.example.com'}) =>
    AudioApiService.withDependencies(
      baseUrl: baseUrl,
      accessToken: () async => 'test-token',
      currentUserId: () => userId,
      client: client,
    );

void main() {
  group('ReelTrimRange', () {
    test('uses the same exact millisecond bounds as export', () {
      final range = ReelTrimRange.fromFractions(
        const Duration(minutes: 10),
        0.1,
        0.2,
      );
      expect(range.startMs, 60000);
      expect(range.endMs, 120000);
      expect(range.duration, const Duration(minutes: 1));
      expect(range.covers(const Duration(minutes: 10)), isFalse);
      expect(
        ReelTrimRange.fromFractions(const Duration(seconds: 10), 0, 1)
            .covers(const Duration(seconds: 10)),
        isTrue,
      );
    });

    test('rejects empty, negative, fractional-naN, and over-90-second ranges', () {
      expect(
        () => ReelTrimRange.fromFractions(const Duration(seconds: 10), 0.5, 0.5),
        throwsArgumentError,
      );
      expect(
        () => ReelTrimRange.fromFractions(const Duration(seconds: 10), double.nan, 1),
        throwsArgumentError,
      );
      expect(
        () => ReelTrimRange.fromFractions(const Duration(minutes: 10), 0, 1),
        throwsArgumentError,
      );
      expect(() => ReelTrimRange.milliseconds(1000, 1050), throwsArgumentError);
      expect(
        () => ReelTrimRange.milliseconds(0, SparrowConstants.maxReelDurationSeconds * 1000 + 1),
        throwsArgumentError,
      );
    });
  });

  group('ReelTrimmedMedia', () {
    test('creates a private video upload only from exact metadata', () {
      final trimmed = ReelTrimmedMedia.fromJson(trimPayload(), expectedPath: outputPath);
      expect(trimmed.media.bucket, SparrowConstants.bucketReels);
      expect(trimmed.media.path, outputPath);
      expect(trimmed.media.reference, 'supabase://reels/$outputPath');
      expect(trimmed.media.spec.kind, MediaUploadKind.video);
      expect(trimmed.media.spec.mimeType, 'video/mp4');
      expect(trimmed.media.spec.sizeBytes, 123456);
      expect(trimmed.durationMs, 4000);
    });

    test('rejects a different path, public URL, bad checksum, or excess duration', () {
      expect(
        () => ReelTrimmedMedia.fromJson(trimPayload(), expectedPath: sourcePath),
        throwsFormatException,
      );
      final publicUrl = trimPayload();
      publicUrl['media']!['reference'] = 'https://example.com/public.mp4';
      expect(
        () => ReelTrimmedMedia.fromJson(publicUrl, expectedPath: outputPath),
        throwsFormatException,
      );
      final badHash = trimPayload();
      badHash['media']!['sha256'] = 'not-a-sha';
      expect(
        () => ReelTrimmedMedia.fromJson(badHash, expectedPath: outputPath),
        throwsFormatException,
      );
      final tooLong = trimPayload();
      tooLong['media']!['durationMs'] = SparrowConstants.maxReelDurationSeconds * 1000 + 251;
      expect(
        () => ReelTrimmedMedia.fromJson(tooLong, expectedPath: outputPath),
        throwsFormatException,
      );
    });
  });

  group('AudioApiService.trimReelVideo', () {
    test('posts exact range and output ID with bearer auth', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(jsonEncode(trimPayload()), 201);
      });
      addTearDown(client.close);

      final trimmed = await apiFor(client).trimReelVideo(
        sourceReference: sourceReference,
        outputPath: outputPath,
        startMs: 1000,
        endMs: 5000,
      );

      expect(captured.method, 'POST');
      expect(captured.url, Uri.parse('https://media.example.com/v1/reels/trims'));
      expect(captured.headers['authorization'], 'Bearer test-token');
      expect(jsonDecode(captured.body), {
        'mediaReference': sourceReference,
        'outputObjectId': outputObjectId,
        'startMs': 1000,
        'endMs': 5000,
      });
      expect(trimmed.media.reference, 'supabase://reels/$outputPath');
    });

    test('marks the exact request attempt when its response is lost', () async {
      var attempts = 0;
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        throw http.ClientException('Connection lost after the request');
      });
      addTearDown(client.close);

      await expectLater(
        apiFor(client).trimReelVideo(
          sourceReference: sourceReference,
          outputPath: outputPath,
          startMs: 1000,
          endMs: 5000,
          onRequestAttempt: () => attempts++,
        ),
        throwsA(isA<http.ClientException>()),
      );

      expect(attempts, 1);
      expect(requests, 1);
    });

    test('rejects cross-Reel paths and invalid ranges before HTTP', () async {
      var requests = 0;
      var attempts = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response(jsonEncode(trimPayload()), 201);
      });
      addTearDown(client.close);
      final api = apiFor(client);
      const otherReelPath = '$userId/123e4567-e89b-42d3-a456-426614174999/$outputObjectId';

      await expectLater(
        api.trimReelVideo(
          sourceReference: sourceReference,
          outputPath: otherReelPath,
          startMs: 1000,
          endMs: 5000,
          onRequestAttempt: () => attempts++,
        ),
        throwsArgumentError,
      );
      await expectLater(
        api.trimReelVideo(
          sourceReference: sourceReference,
          outputPath: outputPath,
          startMs: 0,
          endMs: 91000,
          onRequestAttempt: () => attempts++,
        ),
        throwsArgumentError,
      );
      expect(requests, 0);
      expect(attempts, 0);
    });

    test('rejects mismatched success metadata and preserves safe API errors', () async {
      final mismatchClient = MockClient((_) async => http.Response(
            jsonEncode(trimPayload(path: sourcePath)),
            201,
          ));
      addTearDown(mismatchClient.close);
      await expectLater(
        apiFor(mismatchClient).trimReelVideo(
          sourceReference: sourceReference,
          outputPath: outputPath,
          startMs: 1000,
          endMs: 5000,
        ),
        throwsFormatException,
      );

      final deniedClient = MockClient((_) async => http.Response(
            jsonEncode({
              'error': {'code': 'trim_upload_denied', 'message': 'Upload was not authorized.'},
            }),
            403,
          ));
      addTearDown(deniedClient.close);
      await expectLater(
        apiFor(deniedClient).trimReelVideo(
          sourceReference: sourceReference,
          outputPath: outputPath,
          startMs: 1000,
          endMs: 5000,
        ),
        throwsA(
          isA<AudioApiException>()
              .having((error) => error.code, 'code', 'trim_upload_denied')
              .having((error) => error.message, 'message', 'Upload was not authorized.'),
        ),
      );
    });

    test('reports missing media-service configuration without a request', () async {
      var requests = 0;
      var attempts = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('{}', 500);
      });
      addTearDown(client.close);
      await expectLater(
        apiFor(client, baseUrl: '').trimReelVideo(
          sourceReference: sourceReference,
          outputPath: outputPath,
          startMs: 1000,
          endMs: 5000,
          onRequestAttempt: () => attempts++,
        ),
        throwsA(
          isA<AudioApiException>().having(
            (error) => error.code,
            'code',
            'media_not_configured',
          ),
        ),
      );
      expect(requests, 0);
      expect(attempts, 0);
    });
  });
}
