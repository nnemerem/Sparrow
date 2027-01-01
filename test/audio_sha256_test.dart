import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/services/audio/audio_sha256.dart';

import 'audio_test_fixtures.dart';

void main() {
  test('chunked SHA-256 matches the whole-buffer digest', () async {
    final hash = AudioSha256();
    hash.add(utf8.encode('te'));
    hash.add(utf8.encode('st'));

    expect(await hash.close(), testAudioSha256);
    expect(await hash.close(), testAudioSha256);
    expect(() => hash.add([1]), throwsStateError);
  });

  test('empty input has the standard SHA-256 digest', () async {
    final hash = AudioSha256();
    expect(
      await hash.close(),
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    );
  });
}
