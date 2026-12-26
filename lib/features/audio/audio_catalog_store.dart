import 'package:flutter/foundation.dart';

import '../../core/models/audio/audio_asset.dart';
import '../../services/audio_api_service.dart';

class AudioCatalogStore extends ChangeNotifier {
  final AudioApiService _api;

  AudioCatalogStore(this._api);

  List<AudioLibraryEntry> _entries = const [];
  String _query = '';
  bool _loading = false;
  String? _error;
  int _generation = 0;

  List<AudioLibraryEntry> get entries => List.unmodifiable(_entries);
  String get query => _query;
  bool get isLoading => _loading;
  String? get error => _error;

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  Future<void> refresh({String? query}) async {
    if (query != null) _query = query.trim();
    final generation = ++_generation;
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final entries = await _api.browseCommunityAudio(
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
