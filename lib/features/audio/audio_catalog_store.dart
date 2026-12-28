import 'package:flutter/foundation.dart';

import '../../core/models/audio/audio_asset.dart';
import '../../services/audio_api_service.dart';

typedef AudioCatalogLoader = Future<List<AudioLibraryEntry>> Function({
  required String query,
  required int limit,
});

class AudioCatalogStore extends ChangeNotifier {
  final AudioCatalogLoader _loader;

  AudioCatalogStore(AudioApiService api)
      : _loader = (({required String query, required int limit}) =>
            api.browseCommunityAudio(query: query, limit: limit));

  @visibleForTesting
  AudioCatalogStore.withLoader(this._loader);

  List<AudioLibraryEntry> _entries = const [];
  String _query = '';
  bool _loading = false;
  String? _error;
  int _generation = 0;
  bool _disposed = false;

  List<AudioLibraryEntry> get entries => List.unmodifiable(_entries);
  String get query => _query;
  bool get isLoading => _loading;
  String? get error => _error;

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }

  Future<void> refresh({String? query}) async {
    if (_disposed) return;
    if (query != null) _query = query.trim();
    final generation = ++_generation;
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final entries = await _loader(
        query: _query,
        limit: 50,
      );
      if (generation != _generation) return;
      _entries = entries;
    } catch (error) {
      if (generation != _generation) return;
      _error = 'Could not load community sounds. Check your connection and try again.';
      debugPrint('Audio catalog refresh failed: $error');
    } finally {
      if (generation == _generation) {
        _loading = false;
        notifyListeners();
      }
    }
  }
}
