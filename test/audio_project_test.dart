import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/models/audio/audio_asset.dart';
import 'package:sparrow/core/models/audio/audio_project.dart';

import 'audio_test_fixtures.dart';

void main() {
  group('AudioStudioPreferences', () {
    test('round-trips every persisted choice', () {
      const preferences = AudioStudioPreferences(
        recallPosition: false,
        recallSpeed: false,
        recallPitch: false,
        recallLoop: false,
        recallMarkers: false,
        reloadLastSong: false,
        exportAsWav: false,
        tapWaveformToPlayPause: false,
        limitJumpTo15Seconds: true,
        autoEnableLoopOnAb: true,
        showKeyboardAndSpectrum: false,
        highPrecisionTime: false,
        disableScreenAutoLock: true,
        channelMode: AudioChannelMode.monoRight,
      );

      final decoded = AudioStudioPreferences.fromJson(preferences.toJson());
      expect(decoded.toJson(), preferences.toJson());
    });

    test('uses safe defaults for malformed values', () {
      final decoded = AudioStudioPreferences.fromJson({
        'recallSpeed': 'yes',
        'limitJumpTo15Seconds': 1,
        'channelMode': 'not-a-channel',
      });
      expect(decoded.recallSpeed, isTrue);
      expect(decoded.limitJumpTo15Seconds, isFalse);
      expect(decoded.channelMode, AudioChannelMode.stereo);
    });
  });

  group('AudioProject', () {
    AudioProject project(AudioStudioPreferences preferences) =>
        AudioProject.create(
          id: 'project-1',
          ownerId: 'owner-1',
          assetId: 'asset-1',
          title: 'Test sound',
          preferences: preferences,
          now: DateTime.utc(2026),
        );

    test('normalization applies duration bounds and recall choices', () {
      const preferences = AudioStudioPreferences(
        channelMode: AudioChannelMode.monoLeft,
      );
      final original = project(preferences).copyWith(
        positionMs: 5000,
        speed: 20,
        pitchSemitones: -20,
        loopEnabled: true,
        loopStartMs: 800,
        loopEndMs: 200,
        markers: [
          const AudioMarker(id: 'b', positionMs: 2000, label: 'later'),
          const AudioMarker(id: 'a', positionMs: -5, label: 'first'),
        ],
      );

      final normalized = original.normalized(
        durationMs: 1000,
        preferences: preferences,
      );
      expect(normalized.positionMs, 1000);
      expect(normalized.speed, 2);
      expect(normalized.pitchSemitones, -12);
      expect(normalized.channelMode, AudioChannelMode.monoLeft);
      expect(normalized.loopEnabled, isFalse);
      expect(normalized.loopStartMs, isNull);
      expect(normalized.loopEndMs, isNull);
      expect(normalized.markers.map((marker) => marker.id), ['a', 'b']);
      expect(normalized.markers.map((marker) => marker.positionMs), [0, 1000]);
    });

    test('disabled recall does not restore editable state', () {
      const preferences = AudioStudioPreferences(
        recallPosition: false,
        recallSpeed: false,
        recallPitch: false,
        recallLoop: false,
        recallMarkers: false,
      );
      final original = project(preferences).copyWith(
        positionMs: 400,
        speed: 1.5,
        pitchSemitones: 3,
        loopEnabled: true,
        loopStartMs: 100,
        loopEndMs: 500,
        markers: const [AudioMarker(id: 'm', positionMs: 200)],
      );

      final normalized = original.normalized(
        durationMs: 1000,
        preferences: preferences,
      );
      expect(normalized.positionMs, 0);
      expect(normalized.speed, 1);
      expect(normalized.pitchSemitones, 0);
      expect(normalized.loopEnabled, isFalse);
      expect(normalized.loopStartMs, isNull);
      expect(normalized.loopEndMs, isNull);
      expect(normalized.markers, isEmpty);
    });

    test('render settings reject negative or short A/B ranges', () {
      const preferences = AudioStudioPreferences();
      final negative = project(preferences).copyWith(
        loopStartMs: -50,
        loopEndMs: 100,
      );
      expect(
        () => negative.renderSettings(useLoopRange: true),
        throwsStateError,
      );

      final short = project(preferences).copyWith(
        loopStartMs: 100,
        loopEndMs: 199,
      );
      expect(() => short.renderSettings(useLoopRange: true), throwsStateError);

      // A full render does not require or accidentally use an invalid loop.
      expect(
        negative.renderSettings(useLoopRange: false)['range'],
        'full',
      );
    });

    test('render settings include independent DSP and exact valid bounds', () {
      final original = project(const AudioStudioPreferences()).copyWith(
        speed: 1.25,
        pitchSemitones: -2,
        channelMode: AudioChannelMode.leftMinusRight,
        loopStartMs: 100,
        loopEndMs: 500,
      );
      final settings = original.renderSettings(useLoopRange: true);
      expect(settings, containsPair('speed', 1.25));
      expect(settings, containsPair('pitchSemitones', -2.0));
      expect(settings, containsPair('channelMode', 'left_minus_right'));
      expect(settings, containsPair('format', 'wav'));
      expect(settings, containsPair('range', 'loop'));
      expect(settings, containsPair('startMs', 100));
      expect(settings, containsPair('endMs', 500));
    });
  });

  test('transport helpers clamp and format deterministically', () {
    expect(normalizeSpeed(double.nan), 1);
    expect(normalizeSpeed(0.01), 0.5);
    expect(normalizeSpeed(1.234), 1.23);
    expect(normalizePitch(double.infinity), 0);
    expect(normalizePitch(20), 12);
    expect(jumpDeltaMs(true, customMs: 30000), 15000);
    expect(jumpDeltaMs(false, customMs: 30000), 30000);
    expect(formatAudioTime(3723004, highPrecision: true), '01:02:03.004');
    expect(formatAudioTime(-5, highPrecision: false), '00:00');
  });

  group('audio wire models', () {
    test('asset and waveform parsing accepts snake_case metadata', () {
      final asset = makeAudioAsset();
      final json = makeAudioAssetJson(asset);
      json['waveform'] = {
        'bucket_count': 2,
        'sample_rate': 48000,
        'duration_ms': 1000,
        'channels': [
          {
            'min': [-0.5, -0.25],
            'max': [0.5, 0.75],
            'rms': [0.2, 0.3],
          },
        ],
      };

      final decoded = AudioAsset.fromJson(json);
      expect(decoded.id, asset.id);
      expect(decoded.ownerId, asset.ownerId);
      expect(decoded.isReady, isTrue);
      expect(decoded.waveform?.bucketCount, 2);
      expect(decoded.waveform?.channels.single.max, [0.5, 0.75]);
    });

    test('malformed waveform buckets and unknown states are rejected', () {
      final json = makeAudioAssetJson(makeAudioAsset());
      json['waveform'] = {
        'bucketCount': 2,
        'sampleRate': 48000,
        'durationMs': 1000,
        'channels': [
          {'min': [0], 'max': [0, 0], 'rms': [0, 0]},
        ],
      };
      expect(() => AudioAsset.fromJson(json), throwsFormatException);

      final invalidStatus = makeAudioAssetJson(makeAudioAsset());
      invalidStatus['status'] = 'approved';
      expect(() => AudioAsset.fromJson(invalidStatus), throwsFormatException);
    });

    test('upload tickets require HTTPS and a finite integral expiry', () {
      final now = DateTime.utc(2026);
      Map<String, dynamic> ticket({num expiresIn = 3600, String url = 'https://r2.example.com/upload'}) => {
            'assetId': 'asset-1',
            'uploadUrl': url,
            'expiresIn': expiresIn,
            'requiredHeaders': {'Content-Type': 'audio/wav'},
          };

      final valid = AudioUploadTicket.fromJson(ticket(), now);
      expect(valid.expiresAt, now.add(const Duration(hours: 1)));
      expect(valid.contentType, 'audio/wav');

      for (final expiry in <num>[
        0,
        -1,
        1.5,
        double.nan,
        double.infinity,
        604801,
      ]) {
        expect(
          () => AudioUploadTicket.fromJson(ticket(expiresIn: expiry), now),
          throwsFormatException,
          reason: 'expiry=$expiry',
        );
      }
      expect(
        () => AudioUploadTicket.fromJson(ticket(url: 'http://example.com/a'), now),
        throwsFormatException,
      );
      expect(
        () => AudioUploadTicket.fromJson(
          ticket(url: 'https://user@example.com/a'),
          now,
        ),
        throwsFormatException,
      );
    });
  });
}
