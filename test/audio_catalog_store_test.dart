import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/models/audio/audio_asset.dart';
import 'package:sparrow/core/utils/feed_pagination.dart';
import 'package:sparrow/features/audio/audio_catalog_page.dart';
import 'package:sparrow/features/audio/audio_catalog_store.dart';

import 'audio_test_fixtures.dart';

void main() {
  AudioLibraryEntry entry(String id) => AudioLibraryEntry.fromAsset(
        makeAudioAsset(id: id, title: id),
        const {'username': 'creator', 'display_name': 'Creator'},
      );

  FeedPageCursor cursorFor(AudioLibraryEntry entry) => FeedPageCursor(
        createdAt: entry.asset.createdAt,
        id: entry.asset.id,
      );

  AudioCatalogPage page(
    List<AudioLibraryEntry> entries, {
    bool hasMore = false,
    FeedPageCursor? nextCursor,
  }) =>
      AudioCatalogPage(
        entries: entries,
        hasMore: hasMore,
        nextCursor: nextCursor ??
            (entries.isEmpty ? null : cursorFor(entries.last)),
      );

  List<String> ids(AudioCatalogStore store) =>
      store.entries.map((entry) => entry.asset.id).toList();

  test('stale responses cannot replace a newer query', () async {
    final requests = <String, Completer<AudioCatalogPage>>{};
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit, FeedPageCursor? after}) {
        final completer = Completer<AudioCatalogPage>();
        requests[query] = completer;
        return completer.future;
      },
    );
    addTearDown(store.dispose);

    final first = store.refresh(query: 'first');
    final second = store.refresh(query: 'second');
    requests['second']!.complete(page([entry('new')]));
    await second;
    requests['first']!.complete(page([entry('old')]));
    await first;

    expect(store.query, 'second');
    expect(ids(store), ['new']);
    expect(store.isLoading, isFalse);
    expect(store.error, isNull);
  });

  test('disposal invalidates an in-flight response and later refreshes', () async {
    final completer = Completer<AudioCatalogPage>();
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit, FeedPageCursor? after}) =>
          completer.future,
    );
    final refresh = store.refresh(query: '  hook  ');
    expect(store.query, 'hook');
    expect(store.isLoading, isTrue);

    store.dispose();
    completer.complete(page([entry('late')]));
    await refresh;
    await store.refresh(query: 'ignored');

    expect(store.entries, isEmpty);
    expect(store.query, 'hook');
  });

  test('load failures expose a retryable error and clear loading', () async {
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit, FeedPageCursor? after}) async {
        throw StateError('offline');
      },
    );
    addTearDown(store.dispose);

    await store.refresh();
    expect(store.isLoading, isFalse);
    expect(store.error, contains('Could not load community sounds'));
    expect(store.entries, isEmpty);
  });

  test('load more passes the cursor and deduplicates appended entries', () async {
    final cursors = <FeedPageCursor?>[];
    var requests = 0;
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit, FeedPageCursor? after}) async {
        requests++;
        cursors.add(after);
        if (after == null) {
          return page([entry('c'), entry('b')], hasMore: true);
        }
        return page([entry('b'), entry('a')]);
      },
      pageSize: 2,
    );
    addTearDown(store.dispose);

    await store.refresh();
    expect(store.hasMore, isTrue);
    await store.loadMore();
    await store.loadMore();

    expect(requests, 2);
    expect(cursors[0], isNull);
    expect(cursors[1], cursorFor(entry('b')));
    expect(ids(store), ['c', 'b', 'a']);
    expect(store.hasMore, isFalse);
    expect(store.isLoadingMore, isFalse);
  });

  test('insertions and deletions around the cursor do not duplicate or skip rows', () async {
    final rows = <AudioLibraryEntry>[
      entry('d'),
      entry('c'),
      entry('b'),
      entry('a'),
    ];
    final requestedCursors = <FeedPageCursor?>[];

    bool isAfter(AudioLibraryEntry candidate, FeedPageCursor cursor) {
      final createdAt = candidate.asset.createdAt;
      if (createdAt.isBefore(cursor.createdAt)) return true;
      return createdAt.isAtSameMomentAs(cursor.createdAt) &&
          candidate.asset.id.compareTo(cursor.id) < 0;
    }

    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit, FeedPageCursor? after}) async {
        requestedCursors.add(after);
        rows.sort((a, b) {
          final byDate = b.asset.createdAt.compareTo(a.asset.createdAt);
          return byDate != 0 ? byDate : b.asset.id.compareTo(a.asset.id);
        });
        final visible = rows.where((entry) {
          final cursor = after;
          return cursor == null || isAfter(entry, cursor);
        }).toList();
        final fetched = visible.take(limit + 1).toList();
        final visiblePage = fetched.take(limit).toList();
        return page(
          visiblePage,
          hasMore: fetched.length > limit,
          nextCursor: visiblePage.isEmpty ? after : cursorFor(visiblePage.last),
        );
      },
      pageSize: 2,
    );
    addTearDown(store.dispose);

    await store.refresh();
    expect(ids(store), ['d', 'c']);
    final cursor = cursorFor(entry('c'));

    rows.add(entry('x'));
    rows.removeWhere((entry) => entry.asset.id == 'd');
    await store.loadMore();

    expect(ids(store), ['d', 'c', 'b', 'a']);
    expect(ids(store).toSet(), hasLength(4));
    expect(store.hasMore, isFalse);

    await store.refresh();
    expect(ids(store), ['x', 'c']);
    expect(store.hasMore, isTrue);
    expect(requestedCursors[1], cursor);
  });

  test('a stale load-more response cannot overwrite a newer refresh', () async {
    final pendingPage = Completer<AudioCatalogPage>();
    var refreshCount = 0;
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit, FeedPageCursor? after}) {
        if (after != null) return pendingPage.future;
        refreshCount++;
        if (refreshCount == 1) {
          return Future.value(page([entry('old')], hasMore: true));
        }
        return Future.value(page([entry('new')]));
      },
    );
    addTearDown(store.dispose);

    await store.refresh(query: 'old');
    final loading = store.loadMore();
    await store.refresh(query: 'new');
    pendingPage.complete(page([entry('old-later')]));
    await loading;

    expect(store.query, 'new');
    expect(ids(store), ['new']);
    expect(store.isLoadingMore, isFalse);
    expect(store.loadMoreError, isNull);
  });

  test('a non-advancing cursor stops further load-more requests', () async {
    var requests = 0;
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit, FeedPageCursor? after}) async {
        requests++;
        if (after == null) return page([entry('b')], hasMore: true);
        return page([entry('a')], hasMore: true, nextCursor: after);
      },
      pageSize: 1,
    );
    addTearDown(store.dispose);

    await store.refresh();
    await store.loadMore();
    await store.loadMore();

    expect(requests, 2);
    expect(ids(store), ['b', 'a']);
    expect(store.hasMore, isFalse);
  });

  test('load-more failure retains rows and can be retried', () async {
    var attempts = 0;
    final store = AudioCatalogStore.withLoader(
      ({required String query, required int limit, FeedPageCursor? after}) async {
        if (after == null) return page([entry('b')], hasMore: true);
        attempts++;
        if (attempts == 1) throw StateError('offline');
        return page([entry('a')]);
      },
      pageSize: 1,
    );
    addTearDown(store.dispose);

    await store.refresh();
    await store.loadMore();
    expect(ids(store), ['b']);
    expect(store.hasMore, isTrue);
    expect(store.isLoadingMore, isFalse);
    expect(store.loadMoreError, contains('Could not load more sounds'));

    await store.loadMore();
    expect(ids(store), ['b', 'a']);
    expect(store.loadMoreError, isNull);
    expect(store.hasMore, isFalse);
  });
}
