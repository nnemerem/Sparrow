import 'package:flutter/foundation.dart';

import '../../core/models/audio/audio_asset.dart';
import '../../core/utils/feed_pagination.dart';

/// One stable chronological page of reusable community audio.
@immutable
class AudioCatalogPage {
  const AudioCatalogPage({
    required this.entries,
    required this.hasMore,
    this.nextCursor,
  });

  final List<AudioLibraryEntry> entries;
  final bool hasMore;
  final FeedPageCursor? nextCursor;
}
