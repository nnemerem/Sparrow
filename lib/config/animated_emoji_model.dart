/// Where animated emoji assets are served from.
enum AnimatedEmojiSource {
  /// Bundled in the app (flutter assets).
  local,
  /// Served from the configured public object-storage/CDN root.
  cdn,
}

/// Lookup key for an animated emoji. Stored in the DB as raw Unicode so
/// system emojis keep working everywhere; this map only affects rendering.
class AnimatedEmoji {
  /// The Unicode character or grapheme sequence.
  final String glyph;

  /// Human-readable Microsoft CLDR/TTS label.
  final String label;

  /// Microsoft emoji category.
  final String group;

  /// Search terms from the supplied Microsoft metadata.
  final List<String> keywords;

  /// Animated Microsoft asset path. Null when no animation is supplied.
  final String? assetPath;

  /// Static Microsoft vector fallback for clients without animation support.
  final String? staticAssetPath;

  /// Null when not served via CDN.
  final String? cdnUrl;

  /// Fallback size when rendered inline at text height.
  final double size;

  const AnimatedEmoji({
    required this.glyph,
    this.label = '',
    this.group = 'Other',
    this.keywords = const [],
    this.assetPath,
    this.staticAssetPath,
    this.cdnUrl,
    this.size = 24,
  });

  /// Resolve the best available provider for this emoji.
  ///
  /// Prefers a per-emoji CDN URL, then a configured CDN root, then the local
  /// animated asset. Returns null if no animated source is configured.
  String? resolve({
    AnimatedEmojiSource source = AnimatedEmojiSource.local,
    String? cdnBaseUrl,
  }) {
    if (source == AnimatedEmojiSource.cdn) {
      if (cdnUrl != null) return cdnUrl;
      final base = cdnBaseUrl?.trim();
      if (base != null && base.isNotEmpty && assetPath != null) {
        const collectionPrefix = 'assets/emotes/animated emoji/';
        final relative = assetPath!.startsWith(collectionPrefix)
            ? assetPath!.substring(collectionPrefix.length)
            : assetPath!;
        final encodedPath = relative.split('/').map(Uri.encodeComponent).join('/');
        return '${base.replaceFirst(RegExp(r'/+$'), '')}/$encodedPath';
      }
    }
    return assetPath;
  }
}
