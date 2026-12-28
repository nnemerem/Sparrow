import '../../core/models/audio/audio_asset.dart';
import '../../core/utils/feed_pagination.dart';

const int defaultAudioCatalogMaxRawPages = 20;

typedef AudioCatalogRawPageLoader = Future<List<Map<String, dynamic>>> Function(
  FeedPageRequest request,
);

class AudioCatalogAssetPage {
  const AudioCatalogAssetPage({
    required this.assets,
    required this.hasMore,
    this.nextCursor,
  });

  final List<AudioAsset> assets;
  final bool hasMore;
  final FeedPageCursor? nextCursor;
}

/// Loads valid assets while consuming every raw row used for cursor advancement.
/// At most [maxRawPages] requests are made; a caller may explicitly continue
/// from the returned cursor when that bound is reached with [hasMore] true.
Future<AudioCatalogAssetPage> paginateAudioCatalog({
  required int limit,
  required AudioCatalogRawPageLoader loader,
  FeedPageCursor? after,
  int maxRawPages = defaultAudioCatalogMaxRawPages,
  void Function(Object error)? onMalformedRow,
}) async {
  if (limit < 1 || limit > 50) {
    throw ArgumentError('Invalid community audio page.');
  }
  if (maxRawPages < 1 || maxRawPages > 100) {
    throw ArgumentError('Invalid audio catalog raw-page bound.');
  }

  final assetsById = <String, AudioAsset>{};
  var accumulatedRows = <Map<String, dynamic>>[];
  var cursor = after;
  var hasMore = false;
  var page = 0;
  var rawPageCount = 0;

  bool isVisible(Map<String, dynamic> row) {
    try {
      final asset = AudioAsset.fromJson(row);
      assetsById[asset.id] = asset;
      return true;
    } on FormatException catch (error) {
      onMalformedRow?.call(error);
    } on TypeError catch (error) {
      onMalformedRow?.call(error);
    }
    return false;
  }

  while (accumulatedRows.length < limit && rawPageCount < maxRawPages) {
    final remaining = limit - accumulatedRows.length;
    final request = feedKeysetPageRequest(
      page: page,
      pageSize: remaining,
      after: cursor,
    );
    final result = evaluateFeedPage(
      currentRows: accumulatedRows,
      fetchedRows: await loader(request),
      request: request,
      refresh: false,
      isVisible: isVisible,
    );
    accumulatedRows = result.rows;
    cursor = result.nextCursor;
    hasMore = result.hasMore;
    page = result.nextPage;
    rawPageCount++;
    if (!hasMore) break;
  }

  final assets = accumulatedRows.map((row) {
    final id = row['id'];
    return id is String ? assetsById[id] : null;
  }).whereType<AudioAsset>().toList();
  return AudioCatalogAssetPage(
    assets: List<AudioAsset>.unmodifiable(assets),
    hasMore: hasMore,
    nextCursor: cursor,
  );
}
