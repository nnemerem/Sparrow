import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:sparrow/core/models/audio/audio_project.dart';
import 'package:sparrow/core/services/audio_project_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temporaryDirectory;
  late AudioProjectStore store;

  setUp(() async {
    store = AudioProjectStore();
    await store.close();
    await Hive.close();
    temporaryDirectory = await Directory.systemTemp.createTemp('sparrow-audio-test-');
    Hive.init(temporaryDirectory.path);
  });

  tearDown(() async {
    await store.close();
    await Hive.close();
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  AudioProject makeProject(String ownerId, {String assetId = 'asset-1'}) =>
      AudioProject.create(
        id: 'project:$ownerId:$assetId',
        ownerId: ownerId,
        assetId: assetId,
        title: 'Persistent sound',
        preferences: const AudioStudioPreferences(),
        now: DateTime.utc(2026),
      ).copyWith(
        positionMs: 250,
        speed: 1.25,
        markers: const [AudioMarker(id: 'marker-1', positionMs: 200, label: 'hook')],
        updatedAt: DateTime.utc(2026),
      );

  test('concurrent initialization and saves share one usable box', () async {
    const preferences = AudioStudioPreferences(
      recallSpeed: false,
      disableScreenAutoLock: true,
      channelMode: AudioChannelMode.monoRight,
    );
    await Future.wait([
      store.init(),
      store.init(),
      store.savePreferences('alice', preferences),
    ]);

    expect(
      (await store.getPreferences('alice')).toJson(),
      preferences.toJson(),
    );
    expect(
      (await store.getPreferences('bob')).toJson(),
      const AudioStudioPreferences().toJson(),
    );
  });

  test('projects round-trip and delete only their owner last-song marker', () async {
    final project = makeProject('alice');
    await store.saveProject('alice', project);
    await store.setLastAssetId('alice', project.assetId);
    await store.setLastAssetId('bob', project.assetId);

    final loaded = await store.getProject(
      userId: 'alice',
      assetId: project.assetId,
      durationMs: 1000,
      preferences: const AudioStudioPreferences(),
    );
    expect(loaded?.positionMs, 250);
    expect(loaded?.speed, 1.25);
    expect(loaded?.markers.single.label, 'hook');

    await store.deleteProject('alice', project.assetId);
    expect(await store.getLastAssetId('alice'), isNull);
    expect(await store.getLastAssetId('bob'), project.assetId);
    expect(
      await store.getProject(
        userId: 'alice',
        assetId: project.assetId,
        durationMs: 1000,
        preferences: const AudioStudioPreferences(),
      ),
      isNull,
    );
  });

  test('copied box entries cannot cross account or asset boundaries', () async {
    final project = makeProject('alice');
    await store.saveProject('alice', project);
    final box = Hive.box('audio_studio');
    final raw = box.get(AudioProjectStore.projectKey('alice', project.assetId));

    await box.put(
      AudioProjectStore.projectKey('bob', project.assetId),
      raw,
    );
    await box.put(
      AudioProjectStore.projectKey('alice', 'another-asset'),
      raw,
    );

    expect(
      await store.getProject(
        userId: 'bob',
        assetId: project.assetId,
        durationMs: 1000,
        preferences: const AudioStudioPreferences(),
      ),
      isNull,
    );
    expect(
      await store.getProject(
        userId: 'alice',
        assetId: 'another-asset',
        durationMs: 1000,
        preferences: const AudioStudioPreferences(),
      ),
      isNull,
    );
    expect(() => store.saveProject('bob', project), throwsArgumentError);
  });

  test('nested dynamic Hive maps are converted before project decoding', () async {
    await store.init();
    final project = makeProject('alice');
    final json = project.toJson();
    json['markers'] = [
      <dynamic, dynamic>{
        'id': 'marker-1',
        'positionMs': 200,
        'label': 'hook',
      },
    ];
    final raw = <dynamic, dynamic>{};
    json.forEach((key, value) => raw[key] = value);
    await Hive.box('audio_studio').put(
      AudioProjectStore.projectKey('alice', project.assetId),
      raw,
    );

    final loaded = await store.getProject(
      userId: 'alice',
      assetId: project.assetId,
      durationMs: 1000,
      preferences: const AudioStudioPreferences(),
    );
    expect(loaded?.markers.single.id, 'marker-1');
    expect(loaded?.markers.single.positionMs, 200);
  });

  test('malformed local values fail closed without credentials or URLs', () async {
    await store.init();
    final box = Hive.box('audio_studio');
    await box.put('preferences:alice', 'not-a-map');
    await box.put(AudioProjectStore.projectKey('alice', 'asset-1'), {
      'id': 'broken',
    });
    expect(
      (await store.getPreferences('alice')).toJson(),
      const AudioStudioPreferences().toJson(),
    );
    expect(
      await store.getProject(
        userId: 'alice',
        assetId: 'asset-1',
        durationMs: 1000,
        preferences: const AudioStudioPreferences(),
      ),
      isNull,
    );

    await store.saveProject('alice', makeProject('alice'));
    await store.savePreferences('alice', const AudioStudioPreferences());
    final persisted = jsonEncode(box.toMap());
    expect(persisted, isNot(contains('accessToken')));
    expect(persisted, isNot(contains('https://')));
    expect(persisted, isNot(contains('signature=')));
  });
}
