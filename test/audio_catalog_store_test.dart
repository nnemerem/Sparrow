import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/models/audio/audio_asset.dart';
import 'package:sparrow/features/audio/audio_catalog_store.dart';

import 'audio_test_fixtures.dart';

void main() {
  AudioLibraryEntry entry(String id) => AudioLibraryEntry.fromAsset(
        makeAudioAsset(id: id, title: id),
        const {'username': 'creator', 'display_name': 'Creator'},
      );

  test('stale responses cannot replace a newer query', () async {
    final requests = <String, Completer<List<AudioLibraryEntry>>>{};
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit}) {
        final completer = Completer<List<AudioLibraryEntry>>();
        requests[query] = completer;
        return completer.future;
      },
    );
    addTearDown(store.dispose);

    final first = store.refresh(query: 'first');
    final second = store.refresh(query: 'second');
    requests['second']!.complete([entry('new')]);
    await second;
    requests['first']!.complete([entry('old')]);
    await first;

    expect(store.query, 'second');
    expect(store.entries.single.asset.id, 'new');
    expect(store.isLoading, isFalse);
    expect(store.error, isNull);
  });

  test('disposal invalidates an in-flight response and later refreshes', () async {
    final completer = Completer<List<AudioLibraryEntry>>();
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit}) => completer.future,
    );
    final refresh = store.refresh(query: '  hook  ');
    expect(store.query, 'hook');
    expect(store.isLoading, isTrue);

    store.dispose();
    completer.complete([entry('late')]);
    await refresh;
    await store.refresh(query: 'ignored');

    expect(store.entries, isEmpty);
    expect(store.query, 'hook');
  });

  test('load failures expose a retryable error and clear loading', () async {
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit}) async {
        throw StateError('offline');
      },
    );
    addTearDown(store.dispose);

    await store.refresh();
    expect(store.isLoading, isFalse);
    expect(store.error, contains('Could not load community sounds'));
    expect(store.entries, isEmpty);
  });
}
