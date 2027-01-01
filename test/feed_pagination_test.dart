import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/feed_pagination.dart';

List<Map<String, dynamic>> rowsBetween(int start, int count) =>
    List.generate(count, (index) => {'id': '${start + index}'});

Map<String, dynamic> keysetRow(int index) => {
      'id': 'id-$index',
      'created_at': DateTime.utc(2026)
          .subtract(Duration(minutes: index))
          .toIso8601String(),
    };

List<Map<String, dynamic>> keysetRows(int start, int count) =>
    List.generate(count, (index) => keysetRow(start + index));

bool isAfterCursor(Map<String, dynamic> row, FeedPageCursor cursor) {
  final createdAt = DateTime.parse(row['created_at'] as String).toUtc();
  if (createdAt.isBefore(cursor.createdAt)) return true;
  return createdAt.isAtSameMomentAs(cursor.createdAt) &&
      (row['id'] as String).compareTo(cursor.id) < 0;
}

void main() {
  group('feedPageRequest', () {
    test('uses an inclusive Supabase range with one look-ahead row', () {
      final first = feedPageRequest(page: 0, pageSize: 10);
      expect(first.offset, 0);
      expect(first.limit, 11);
      expect(first.rangeEnd, 10);

      final second = feedPageRequest(page: 1, pageSize: 10);
      expect(second.offset, 10);
      expect(second.limit, 11);
      expect(second.rangeEnd, 20);
    });

    test('shortens the final capped request instead of crossing 10,000 rows', () {
      final penultimate = feedPageRequest(
        page: 998,
        pageSize: 10,
        maxRows: 10000,
      );
      expect(penultimate.offset, 9980);
      expect(penultimate.limit, 11);

      final last = feedPageRequest(page: 999, pageSize: 10, maxRows: 10000);
      expect(last.offset, 9990);
      expect(last.limit, 10);
      expect(last.rangeEnd, 9999);

      final beyond = feedPageRequest(page: 1000, pageSize: 10, maxRows: 10000);
      expect(beyond.offset, 10000);
      expect(beyond.limit, 0);
      expect(() => beyond.rangeEnd, throwsStateError);
    });

    test('also caps Explore twenty-row pages at the same boundary', () {
      final last = feedPageRequest(page: 499, pageSize: 20, maxRows: 10000);
      expect(last.offset, 9980);
      expect(last.limit, 20);
      expect(last.rangeEnd, 9999);
      expect(
        feedPageRequest(page: 500, pageSize: 20, maxRows: 10000).limit,
        0,
      );
    });

    test('rejects invalid pagination inputs', () {
      expect(() => feedPageRequest(page: -1, pageSize: 10), throwsArgumentError);
      expect(() => feedPageRequest(page: 0, pageSize: 0), throwsArgumentError);
      expect(
        () => feedPageRequest(page: 0, pageSize: 10, maxRows: 0),
        throwsArgumentError,
      );
    });
  });

  group('evaluateFeedPage', () {
    test('accepts a full page and reports look-ahead availability', () {
      final request = feedPageRequest(page: 0, pageSize: 10);
      final result = evaluateFeedPage(
        currentRows: const [],
        fetchedRows: rowsBetween(0, 11),
        request: request,
        refresh: true,
      );
      expect(result.rows.map((row) => row['id']), rowsBetween(0, 10).map((row) => row['id']));
      expect(result.addedRows, hasLength(10));
      expect(result.hasMore, isTrue);
      expect(result.nextPage, 1);
      expect(result.shouldFetchNext, isFalse);
    });

    test('deduplicates within the response and against existing rows', () {
      final request = feedPageRequest(page: 1, pageSize: 3);
      final result = evaluateFeedPage(
        currentRows: rowsBetween(0, 3),
        fetchedRows: [
          {'id': '2'},
          {'id': '3'},
          {'id': '3'},
          {'id': '4'},
          {'id': '5'},
        ],
        request: request,
        refresh: false,
      );
      expect(result.addedRows.map((row) => row['id']), ['3', '4', '5']);
      expect(result.rows.map((row) => row['id']), ['0', '1', '2', '3', '4', '5']);
    });

    test('uses look-ahead rows to backfill filtered duplicates', () {
      final request = feedPageRequest(page: 0, pageSize: 2);
      final result = evaluateFeedPage(
        currentRows: rowsBetween(0, 2),
        fetchedRows: [
          {'id': '0'},
          {'id': '1'},
          {'id': '2'},
        ],
        request: request,
        refresh: false,
      );
      expect(result.addedRows.map((row) => row['id']), ['2']);
      expect(result.shouldFetchNext, isFalse);
    });

    test('requests another page when filtering consumes a nonfinal page', () {
      final request = feedPageRequest(page: 0, pageSize: 2);
      final result = evaluateFeedPage(
        currentRows: rowsBetween(0, 2),
        fetchedRows: [
          {'id': '0'},
          {'id': '1'},
          {'id': '0'},
        ],
        request: request,
        refresh: false,
        hiddenIds: const {'1'},
      );
      expect(result.addedRows, isEmpty);
      expect(result.rows, hasLength(2));
      expect(result.hasMore, isTrue);
      expect(result.shouldFetchNext, isTrue);
      expect(result.nextPage, 1);
    });

    test('refresh replaces rather than appends old state', () {
      final request = feedPageRequest(page: 0, pageSize: 2);
      final result = evaluateFeedPage(
        currentRows: rowsBetween(50, 2),
        fetchedRows: rowsBetween(0, 2),
        request: request,
        refresh: true,
      );
      expect(result.rows.map((row) => row['id']), ['0', '1']);
    });

    test('an empty capped request neither advances nor fetches recursively', () {
      final request = feedPageRequest(page: 1000, pageSize: 10, maxRows: 10000);
      final result = evaluateFeedPage(
        currentRows: rowsBetween(9990, 10),
        fetchedRows: const [],
        request: request,
        refresh: false,
        maxRows: 10000,
      );
      expect(result.hasMore, isFalse);
      expect(result.shouldFetchNext, isFalse);
      expect(result.nextPage, 1000);
      expect(result.rows, hasLength(10));
    });
  });

  group('feedKeysetPageRequest', () {
    test('uses a cursor and look-ahead limit instead of an offset range', () {
      final request = feedKeysetPageRequest(page: 0, pageSize: 20);
      expect(request.useKeyset, isTrue);
      expect(request.offset, 0);
      expect(request.limit, 21);
      expect(request.after, isNull);
      expect(() => request.rangeEnd, throwsStateError);
      expect(
        () => feedKeysetPageRequest(page: -1, pageSize: 20),
        throwsArgumentError,
      );
      expect(
        () => feedKeysetPageRequest(page: 0, pageSize: 0),
        throwsArgumentError,
      );
    });

    test('builds a strict timestamp and ID tie-breaker filter', () {
      final cursor = FeedPageCursor(
        createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
        id: 'abc-123',
      );
      expect(
        feedKeysetFilter(cursor),
        'created_at.lt.2026-01-02T03:04:05.000Z,'
        'and(created_at.eq.2026-01-02T03:04:05.000Z,id.lt.abc-123)',
      );
    });
  });

  group('keyset evaluateFeedPage', () {
    test('does not consume or skip the look-ahead row', () {
      final firstRequest = feedKeysetPageRequest(page: 0, pageSize: 2);
      final first = evaluateFeedPage(
        currentRows: const [],
        fetchedRows: keysetRows(0, 3),
        request: firstRequest,
        refresh: true,
      );
      expect(first.addedRows.map((row) => row['id']), ['id-0', 'id-1']);
      expect(first.nextCursor, FeedPageCursor.fromRow(keysetRow(1)));
      expect(first.hasMore, isTrue);

      final second = evaluateFeedPage(
        currentRows: first.rows,
        fetchedRows: keysetRows(2, 3),
        request: feedKeysetPageRequest(
          page: first.nextPage,
          pageSize: 2,
          after: first.nextCursor,
        ),
        refresh: false,
      );
      expect(second.addedRows.map((row) => row['id']), ['id-2', 'id-3']);
      expect(
        second.rows.map((row) => row['id']),
        ['id-0', 'id-1', 'id-2', 'id-3'],
      );
      expect(second.nextCursor, FeedPageCursor.fromRow(keysetRow(3)));
    });

    test('insertions above the cursor do not duplicate later rows', () {
      final original = keysetRows(0, 6);
      final first = evaluateFeedPage(
        currentRows: const [],
        fetchedRows: original.take(3).toList(),
        request: feedKeysetPageRequest(page: 0, pageSize: 2),
        refresh: true,
      );
      final inserted = keysetRow(0)
        ..['id'] = 'id-new'
        ..['created_at'] = DateTime.utc(2027).toIso8601String();
      final mutated = [inserted, ...original];
      final fetched = mutated
          .where((row) => isAfterCursor(row, first.nextCursor!))
          .take(3)
          .toList();

      final second = evaluateFeedPage(
        currentRows: first.rows,
        fetchedRows: fetched,
        request: feedKeysetPageRequest(
          page: 1,
          pageSize: 2,
          after: first.nextCursor,
        ),
        refresh: false,
      );
      expect(second.addedRows.map((row) => row['id']), ['id-2', 'id-3']);
      expect(second.rows.map((row) => row['id']).toSet(), hasLength(4));
    });

    test('deletions before the cursor do not skip later rows', () {
      final original = keysetRows(0, 6);
      final first = evaluateFeedPage(
        currentRows: const [],
        fetchedRows: original.take(3).toList(),
        request: feedKeysetPageRequest(page: 0, pageSize: 2),
        refresh: true,
      );
      final mutated = original.where((row) => row['id'] != 'id-0').toList();
      final fetched = mutated
          .where((row) => isAfterCursor(row, first.nextCursor!))
          .take(3)
          .toList();

      final second = evaluateFeedPage(
        currentRows: first.rows,
        fetchedRows: fetched,
        request: feedKeysetPageRequest(
          page: 1,
          pageSize: 2,
          after: first.nextCursor,
        ),
        refresh: false,
      );
      expect(second.addedRows.map((row) => row['id']), ['id-2', 'id-3']);
      expect(second.rows.map((row) => row['id']), [
        'id-0',
        'id-1',
        'id-2',
        'id-3',
      ]);
    });

    test('filtered raw rows still advance the cursor and request more', () {
      final after = FeedPageCursor.fromRow(keysetRow(1));
      final result = evaluateFeedPage(
        currentRows: keysetRows(0, 2),
        fetchedRows: keysetRows(2, 3),
        request: feedKeysetPageRequest(
          page: 1,
          pageSize: 2,
          after: after,
        ),
        refresh: false,
        hiddenIds: const {'id-2', 'id-3', 'id-4'},
      );
      expect(result.addedRows, isEmpty);
      expect(result.nextCursor, FeedPageCursor.fromRow(keysetRow(4)));
      expect(result.nextCursor, isNot(after));
      expect(result.hasMore, isTrue);
      expect(result.shouldFetchNext, isTrue);
    });

    test('visibility filtering consumes raw rows without losing later rows', () {
      final first = evaluateFeedPage(
        currentRows: const [],
        fetchedRows: keysetRows(0, 3),
        request: feedKeysetPageRequest(page: 0, pageSize: 2),
        refresh: true,
        isVisible: (row) => row['id'] != 'id-1',
      );
      expect(first.addedRows.map((row) => row['id']), ['id-0', 'id-2']);
      expect(first.nextCursor, FeedPageCursor.fromRow(keysetRow(2)));
      expect(first.hasMore, isTrue);

      final second = evaluateFeedPage(
        currentRows: first.rows,
        fetchedRows: keysetRows(3, 2),
        request: feedKeysetPageRequest(
          page: first.nextPage,
          pageSize: 2,
          after: first.nextCursor,
        ),
        refresh: false,
        isVisible: (row) => row['id'] != 'id-1',
      );
      expect(second.addedRows.map((row) => row['id']), ['id-3', 'id-4']);
      expect(second.rows.map((row) => row['id']), [
        'id-0',
        'id-2',
        'id-3',
        'id-4',
      ]);
      expect(second.hasMore, isFalse);
    });

    test('an empty final page retains its cursor without fetching again', () {
      final after = FeedPageCursor.fromRow(keysetRow(4));
      final result = evaluateFeedPage(
        currentRows: keysetRows(0, 4),
        fetchedRows: const [],
        request: feedKeysetPageRequest(
          page: 2,
          pageSize: 2,
          after: after,
        ),
        refresh: false,
      );
      expect(result.nextCursor, after);
      expect(result.hasMore, isFalse);
      expect(result.shouldFetchNext, isFalse);
    });

    test('a non-advancing cursor cannot cause recursive backfill', () {
      final after = FeedPageCursor.fromRow(keysetRow(1));
      final repeatedRow = keysetRow(1);
      final result = evaluateFeedPage(
        currentRows: keysetRows(0, 2),
        fetchedRows: [repeatedRow, repeatedRow, repeatedRow],
        request: feedKeysetPageRequest(
          page: 1,
          pageSize: 2,
          after: after,
        ),
        refresh: false,
      );
      expect(result.nextCursor, after);
      expect(result.hasMore, isFalse);
      expect(result.shouldFetchNext, isFalse);
    });

    test('malformed cursor rows fail closed', () {
      expect(
        () => evaluateFeedPage(
          currentRows: const [],
          fetchedRows: [
            {'id': 'not a valid filter id', 'created_at': 'invalid'},
          ],
          request: feedKeysetPageRequest(page: 0, pageSize: 2),
          refresh: true,
        ),
        throwsFormatException,
      );
    });
  });

  test('Home pagination stops at exactly 10,000 unique rows', () {
    var page = 0;
    var requestCount = 0;
    var current = <Map<String, dynamic>>[];
    var hasMore = true;

    while (hasMore) {
      final request = feedPageRequest(page: page, pageSize: 10, maxRows: 10000);
      expect(request.limit, greaterThan(0));
      requestCount++;
      final result = evaluateFeedPage(
        currentRows: current,
        fetchedRows: rowsBetween(request.offset, request.limit),
        request: request,
        refresh: false,
        maxRows: 10000,
      );
      current = result.rows;
      hasMore = result.hasMore;
      page = result.nextPage;
      expect(requestCount, lessThanOrEqualTo(1000));
    }

    expect(requestCount, 1000);
    expect(current, hasLength(10000));
    expect(current.first['id'], '0');
    expect(current.last['id'], '9999');
    expect(page, 1000);
  });
}
