import 'dart:math' as math;

/// The last consumed row in a stable descending `(created_at, id)` ordering.
/// New rows inserted above this cursor do not shift subsequent pages.
class FeedPageCursor {
  const FeedPageCursor({required this.createdAt, required this.id});

  final DateTime createdAt;
  final String id;

  factory FeedPageCursor.fromRow(Map<String, dynamic> row) {
    final rawCreatedAt = row['created_at'];
    final id = row['id'];
    if (rawCreatedAt is! String || id is! String || id.isEmpty ||
        !RegExp(r'^[a-zA-Z0-9-]+$').hasMatch(id)) {
      throw const FormatException('A keyset page row has no valid cursor.');
    }
    final createdAt = DateTime.tryParse(rawCreatedAt);
    if (createdAt == null) {
      throw const FormatException('A keyset page row has an invalid timestamp.');
    }
    return FeedPageCursor(createdAt: createdAt.toUtc(), id: id);
  }

  @override
  bool operator ==(Object other) =>
      other is FeedPageCursor && other.createdAt == createdAt && other.id == id;

  @override
  int get hashCode => Object.hash(createdAt, id);

  @override
  String toString() => 'FeedPageCursor(${createdAt.toIso8601String()}, $id)';
}

/// PostgREST `or` value for rows strictly after [cursor] in descending order.
/// Cursor values are normalized/validated before entering the filter string.
String feedKeysetFilter(FeedPageCursor cursor) {
  final timestamp = cursor.createdAt.toUtc().toIso8601String();
  return 'created_at.lt.$timestamp,'
      'and(created_at.eq.$timestamp,id.lt.${cursor.id})';
}

/// A single-based-page request translated to Supabase's zero-based offset and
/// inclusive range. `limit` includes one look-ahead row when the row cap allows
/// it, which lets the caller distinguish a full page from the final page.
///
/// Ranked feeds still use offsets. Stable chronological feeds use
/// [feedKeysetPageRequest], for which [rangeEnd] deliberately throws.
class FeedPageRequest {
  const FeedPageRequest._({
    required this.page,
    required this.pageSize,
    required this.offset,
    required this.limit,
    this.after,
    this.useKeyset = false,
  });

  final int page;
  final int pageSize;
  final int offset;
  final int limit;
  final FeedPageCursor? after;
  final bool useKeyset;

  /// Inclusive Supabase `.range()` end. Never call this for an empty or
  /// keyset request.
  int get rangeEnd {
    if (useKeyset) {
      throw StateError('A keyset request uses limit and a cursor, not range.');
    }
    if (limit <= 0) {
      throw StateError('An empty page request has no Supabase range.');
    }
    return offset + limit - 1;
  }
}

FeedPageRequest feedPageRequest({
  required int page,
  required int pageSize,
  int? maxRows,
}) {
  if (page < 0) throw ArgumentError.value(page, 'page', 'Must be non-negative');
  if (pageSize <= 0) {
    throw ArgumentError.value(pageSize, 'pageSize', 'Must be positive');
  }
  if (maxRows != null && maxRows <= 0) {
    throw ArgumentError.value(maxRows, 'maxRows', 'Must be positive');
  }

  final offset = page * pageSize;
  final remaining = maxRows == null ? null : maxRows - offset;
  final limit = remaining == null
      ? pageSize + 1
      : math.max(0, math.min(pageSize + 1, remaining));
  return FeedPageRequest._(
    page: page,
    pageSize: pageSize,
    offset: offset,
    limit: limit,
  );
}

FeedPageRequest feedKeysetPageRequest({
  required int page,
  required int pageSize,
  FeedPageCursor? after,
}) {
  if (page < 0) throw ArgumentError.value(page, 'page', 'Must be non-negative');
  if (pageSize <= 0) {
    throw ArgumentError.value(pageSize, 'pageSize', 'Must be positive');
  }
  return FeedPageRequest._(
    page: page,
    pageSize: pageSize,
    offset: 0,
    limit: pageSize + 1,
    after: after,
    useKeyset: true,
  );
}

class FeedPageResult {
  const FeedPageResult({
    required this.rows,
    required this.addedRows,
    required this.hasMore,
    required this.nextPage,
    required this.shouldFetchNext,
    this.nextCursor,
  });

  /// The refreshed or accumulated rows to store in screen state.
  final List<Map<String, dynamic>> rows;

  /// Unique, visible rows accepted from this response.
  final List<Map<String, dynamic>> addedRows;
  final bool hasMore;
  final int nextPage;
  final FeedPageCursor? nextCursor;

  /// True when filtering consumed the whole page but another raw page exists.
  final bool shouldFetchNext;
}

/// Applies look-ahead, row caps, hidden IDs, and cross/within-page
/// deduplication in one pure operation shared by feed-like screens.
FeedPageResult evaluateFeedPage({
  required List<Map<String, dynamic>> currentRows,
  required List<Map<String, dynamic>> fetchedRows,
  required FeedPageRequest request,
  required bool refresh,
  Set<String> hiddenIds = const {},
  bool Function(Map<String, dynamic> row)? isVisible,
  int? maxRows,
}) {
  if (request.useKeyset) {
    if (maxRows != null) {
      throw ArgumentError('Keyset pages do not use an offset row cap.');
    }
    return _evaluateKeysetPage(
      currentRows: currentRows,
      fetchedRows: fetchedRows,
      request: request,
      refresh: refresh,
      hiddenIds: hiddenIds,
      isVisible: isVisible,
    );
  }

  final seenIds = refresh
      ? <String>{}
      : currentRows
          .map((row) => row['id'] as String?)
          .whereType<String>()
          .toSet();
  final addedRows = <Map<String, dynamic>>[];

  for (final row in fetchedRows) {
    if (addedRows.length >= request.pageSize) break;
    final id = row['id'] as String?;
    if (hiddenIds.contains(id)) continue;
    if (isVisible != null && !isVisible(row)) continue;
    if (id != null && !seenIds.add(id)) continue;
    addedRows.add(row);
  }

  final nextOffset = request.offset + request.pageSize;
  final hasMore = request.limit > 0 &&
      fetchedRows.length > request.pageSize &&
      (maxRows == null || nextOffset < maxRows);
  final rows = refresh
      ? List<Map<String, dynamic>>.from(addedRows)
      : (List<Map<String, dynamic>>.from(currentRows)..addAll(addedRows));

  return FeedPageResult(
    rows: rows,
    addedRows: addedRows,
    hasMore: hasMore,
    nextPage: request.limit == 0 ? request.page : request.page + 1,
    shouldFetchNext: addedRows.isEmpty && hasMore,
  );
}

FeedPageResult _evaluateKeysetPage({
  required List<Map<String, dynamic>> currentRows,
  required List<Map<String, dynamic>> fetchedRows,
  required FeedPageRequest request,
  required bool refresh,
  required Set<String> hiddenIds,
  required bool Function(Map<String, dynamic> row)? isVisible,
}) {
  final seenIds = refresh
      ? <String>{}
      : currentRows
          .map((row) => row['id'] as String?)
          .whereType<String>()
          .toSet();
  final addedRows = <Map<String, dynamic>>[];
  var consumed = 0;

  for (final row in fetchedRows) {
    if (addedRows.length >= request.pageSize) break;
    consumed++;
    final id = row['id'] as String?;
    if (hiddenIds.contains(id)) continue;
    // Visibility is deliberately checked after consuming the raw row. Client-
    // side filtering must never move the cursor backwards or repeat raw rows.
    if (isVisible != null && !isVisible(row)) continue;
    if (id != null && !seenIds.add(id)) continue;
    addedRows.add(row);
  }

  // The cursor belongs to the last raw row consumed, not the last visible row
  // and not the unused look-ahead row. The next response therefore repeats no
  // consumed row and never skips an unconsumed look-ahead row.
  final nextCursor = consumed == 0
      ? request.after
      : FeedPageCursor.fromRow(fetchedRows[consumed - 1]);
  final cursorAdvanced = consumed > 0 &&
      (request.after == null || nextCursor != request.after);
  final hasMore = cursorAdvanced &&
      (consumed < fetchedRows.length || fetchedRows.length >= request.limit);
  final rows = refresh
      ? List<Map<String, dynamic>>.from(addedRows)
      : (List<Map<String, dynamic>>.from(currentRows)..addAll(addedRows));

  return FeedPageResult(
    rows: rows,
    addedRows: addedRows,
    hasMore: hasMore,
    nextPage: request.page + 1,
    nextCursor: nextCursor,
    shouldFetchNext: addedRows.isEmpty && hasMore,
  );
}
