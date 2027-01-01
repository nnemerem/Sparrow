import 'package:flutter/foundation.dart';

import '../../core/models/audio/audio_asset.dart';
import '../../core/utils/feed_pagination.dart';
import '../../services/audio_api_service.dart';
import 'audio_catalog_page.dart';

typedef AudioCatalogLoader = Future<AudioCatalogPage> Function({
  required String query,
  required int limit,
  FeedPageCursor? after,
});

List<AudioLibraryEntry> _uniqueEntries(Iterable<AudioLibraryEntry> entries) {
  final seenIds = <String>{};
  final unique = <AudioLibraryEntry>[];
  for (final entry in entries) {
    if (seenIds.add(entry.asset.id)) unique.add(entry);
  }
  return List<AudioLibraryEntry>.unmodifiable(unique);
}

bool _canContinue(FeedPageCursor? after, AudioCatalogPage page) {
  if (!page.hasMore || page.nextCursor == null) return false;
  return after == null || page.nextCursor != after;
}

class AudioCatalogStore extends ChangeNotifier {
  static const int defaultPageSize = 50;

  final AudioCatalogLoader _loader;
  final int _pageSize;

  AudioCatalogStore(AudioApiService api)
      : _pageSize = defaultPageSize,
        _loader = (({required String query, required int limit, after}) =>
            api.browseCommunityAudio(
              query: query,
              limit: limit,
              after: after,
            ));

  @visibleForTesting
  AudioCatalogStore.withLoader(this._loader, {int pageSize = defaultPageSize})
      : _pageSize = pageSize {
    if (pageSize < 1 || pageSize > 50) {
      throw ArgumentError('Invalid audio catalog page size.');
    }
  }

  List<AudioLibraryEntry> _entries = const [];
  String _query = '';
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  String? _loadMoreError;
  FeedPageCursor? _cursor;
  bool _hasMore = false;
  int _generation = 0;
  bool _disposed = false;

  List<AudioLibraryEntry> get entries => List.unmodifiable(_entries);
  String get query => _query;
  bool get isLoading => _loading;
  bool get isLoadingMore => _loadingMore;
  bool get hasMore => _hasMore;
  String? get error => _error;
  String? get loadMoreError => _loadMoreError;

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }

  Future<void> refresh({String? query}) async {
    if (_disposed) return;
    final normalizedQuery = query?.trim();
    final queryChanged = normalizedQuery != null && normalizedQuery != _query;
    if (normalizedQuery != null) _query = normalizedQuery;
    final requestQuery = _query;
    final generation = ++_generation;
    if (queryChanged) {
      _entries = const [];
      _cursor = null;
      _hasMore = false;
    }
    _loading = true;
    _loadingMore = false;
    _error = null;
    _loadMoreError = null;
    notifyListeners();
    try {
      final page = await _loader(
        query: requestQuery,
        limit: _pageSize,
      );
      if (_disposed || generation != _generation) return;
      _entries = _uniqueEntries(page.entries);
      _cursor = page.nextCursor;
      _hasMore = _canContinue(null, page);
    } catch (error) {
      if (_disposed || generation != _generation) return;
      _error = 'Could not load community sounds. Check your connection and try again.';
      debugPrint('Audio catalog refresh failed: $error');
    } finally {
      if (!_disposed && generation == _generation) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMore() async {
    if (_disposed || _loading || _loadingMore || !_hasMore) return;
    final after = _cursor;
    if (after == null) {
      _hasMore = false;
      notifyListeners();
      return;
    }
    final requestQuery = _query;
    final generation = ++_generation;
    _loadingMore = true;
    _loadMoreError = null;
    notifyListeners();
    try {
      final page = await _loader(
        query: requestQuery,
        limit: _pageSize,
        after: after,
      );
      if (_disposed || generation != _generation) return;
      _entries = _uniqueEntries([..._entries, ...page.entries]);
      _cursor = page.nextCursor;
      _hasMore = _canContinue(after, page);
    } catch (error) {
      if (_disposed || generation != _generation) return;
      _loadMoreError = 'Could not load more sounds. Check your connection and try again.';
      debugPrint('Audio catalog load-more failed: $error');
    } finally {
      if (!_disposed && generation == _generation) {
        _loadingMore = false;
        notifyListeners();
      }
    }
  }
}
