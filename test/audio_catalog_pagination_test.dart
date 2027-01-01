import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/feed_pagination.dart';
import 'package:sparrow/features/audio/audio_catalog_pagination.dart';

import 'audio_test_fixtures.dart';

Map<String, dynamic> validRow(String id) =>
    makeAudioAssetJson(makeAudioAsset(id: id, title: id));

Map<String, dynamic> malformedRow(String id) => {
      'id': id,
      'created_at': DateTime.utc(2026, 1, 2, 3, 4, 5).toIso8601String(),
    };

bool isAfterCursor(Map<String, dynamic> row, FeedPageCursor cursor) {
  final createdAt = DateTime.parse(row['created_at'] as String).toUtc();
  if (createdAt.isBefore(cursor.createdAt)) return true;
  return createdAt.isAtSameMomentAs(cursor.createdAt) &&
      (row['id'] as String).compareTo(cursor.id) < 0;
}

List<Map<String, dynamic>> rawPage(
  List<Map<String, dynamic>> rows,
  FeedPageRequest request,
) {
  final after = request.after;
  final visible = rows.where((row) {
    return after == null || isAfterCursor(row, after);
  }).toList()
    ..sort((a, b) {
      final aDate = DateTime.parse(a['created_at'] as String);
      final bDate = DateTime.parse(b['created_at'] as String);
      final byDate = bDate.compareTo(aDate);
      return byDate != 0
          ? byDate
          : (b['id'] as String).compareTo(a['id'] as String);
    });
  return visible.take(request.limit).toList();
}

List<String> assetIds(AudioCatalogAssetPage page) =>
    page.assets.map((asset) => asset.id).toList();

void main() {
  test('look-ahead is not consumed and the next cursor resumes after it', () async {
    final rows = [validRow('d'), validRow('c'), validRow('b'), validRow('a')];
    final requests = <FeedPageRequest>[];
    Future<List<Map<String, dynamic>>> loader(FeedPageRequest request) async {
      requests.add(request);
      return rawPage(rows, request);
    }

    final first = await paginateAudioCatalog(limit: 2, loader: loader);
    expect(assetIds(first), ['d', 'c']);
    expect(first.nextCursor, FeedPageCursor.fromRow(validRow('c')));
    expect(first.hasMore, isTrue);

    final second = await paginateAudioCatalog(
      limit: 2,
      after: first.nextCursor,
      loader: loader,
    );
    expect(assetIds(second), ['b', 'a']);
    expect(second.hasMore, isFalse);
    expect([...assetIds(first), ...assetIds(second)], ['d', 'c', 'b', 'a']);
    expect(requests.map((request) => request.limit), [3, 3]);
    expect(requests[0].after, isNull);
    expect(requests[1].after, first.nextCursor);
    expect(requests.every((request) => request.useKeyset), isTrue);
  });

  test('malformed raw rows advance the cursor and backfill valid assets', () async {
    final rows = [
      malformedRow('d'),
      malformedRow('c'),
      validRow('b'),
      validRow('a'),
    ];
    final requests = <FeedPageRequest>[];
    var malformedCount = 0;

    final result = await paginateAudioCatalog(
      limit: 2,
      onMalformedRow: (_) => malformedCount++,
      loader: (request) async {
        requests.add(request);
        return rawPage(rows, request);
      },
    );

    expect(assetIds(result), ['b', 'a']);
    expect(result.nextCursor, FeedPageCursor.fromRow(validRow('a')));
    expect(result.hasMore, isFalse);
    expect(malformedCount, 2);
    expect(requests, hasLength(2));
    expect(requests[0].limit, 3);
    expect(requests[1].limit, 2);
    expect(requests[1].after, FeedPageCursor.fromRow(validRow('b')));
  });

  test('insertions and deletions around a cursor do not duplicate or skip rows', () async {
    final rows = [validRow('d'), validRow('c'), validRow('b'), validRow('a')];
    Future<List<Map<String, dynamic>>> loader(FeedPageRequest request) async =>
        rawPage(rows, request);

    final first = await paginateAudioCatalog(limit: 2, loader: loader);
    rows.add(validRow('x'));
    rows.removeWhere((row) => row['id'] == 'd');
    final second = await paginateAudioCatalog(
      limit: 2,
      after: first.nextCursor,
      loader: loader,
    );

    expect([...assetIds(first), ...assetIds(second)], ['d', 'c', 'b', 'a']);
    expect(second.hasMore, isFalse);

    final refreshed = await paginateAudioCatalog(limit: 2, loader: loader);
    expect(assetIds(refreshed), ['x', 'c']);
    expect(refreshed.hasMore, isTrue);
  });

  test('the raw-page bound prevents unbounded malformed-row backfill', () async {
    final rows = [
      malformedRow('d'),
      malformedRow('c'),
      malformedRow('b'),
      malformedRow('a'),
    ];
    var requests = 0;

    final result = await paginateAudioCatalog(
      limit: 1,
      maxRawPages: 2,
      loader: (request) async {
        requests++;
        return rawPage(rows, request);
      },
    );

    expect(requests, 2);
    expect(result.assets, isEmpty);
    expect(result.hasMore, isTrue);
    expect(result.nextCursor, FeedPageCursor.fromRow(malformedRow('a')));
  });

  test('a non-advancing backend cursor stops automatic backfill', () async {
    final repeated = validRow('c');
    final after = FeedPageCursor.fromRow(repeated);
    var requests = 0;

    final result = await paginateAudioCatalog(
      limit: 2,
      after: after,
      loader: (request) async {
        requests++;
        return [repeated, repeated, repeated];
      },
    );

    expect(requests, 1);
    expect(result.hasMore, isFalse);
    expect(result.nextCursor, after);
    expect(assetIds(result), ['c']);
  });

  test('invalid limits and raw-page bounds fail before loading', () async {
    var requests = 0;
    Future<List<Map<String, dynamic>>> loader(FeedPageRequest request) async {
      requests++;
      return const [];
    }

    await expectLater(
      paginateAudioCatalog(limit: 0, loader: loader),
      throwsArgumentError,
    );
    await expectLater(
      paginateAudioCatalog(limit: 2, maxRawPages: 0, loader: loader),
      throwsArgumentError,
    );
    expect(requests, 0);
  });
}
