import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:characters/characters.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sparrow/config/animated_emoji_model.dart';
import 'package:sparrow/config/microsoft_emoji_catalog.dart';

export 'package:sparrow/config/animated_emoji_model.dart';

/// Registry of animated emojis, using the supplied Microsoft animated pack.
class AnimatedEmojiRegistry {
  /// Public bucket/CDN root, supplied at build time. Keep binary URLs out of
  /// source control so dev, staging and production can use different stores.
  static const cdnBaseUrl = String.fromEnvironment(
    'MICROSOFT_EMOJI_CDN_BASE_URL',
  );
  static final _source = cdnBaseUrl.isEmpty
      ? AnimatedEmojiSource.local
      : AnimatedEmojiSource.cdn;

  // Entire Microsoft CLDR emoji set. Animated entries use the matching
  // supplied animation when available; all entries have a static Color SVG.
  static final Map<String, AnimatedEmoji> _byGlyph = {
    for (final emoji in microsoftEmojiCatalog) emoji.glyph: emoji,
  };

  /// Look up an animated emoji by its raw Unicode glyph.
  static AnimatedEmoji? byGlyph(String glyph) => _byGlyph[glyph];

  /// All registered emojis.
  static Iterable<AnimatedEmoji> get all => _byGlyph.values;

  /// Whether the complete grapheme exists in the Microsoft emoji catalog.
  static bool has(String glyph) => _byGlyph.containsKey(glyph);

  /// Current asset source (local vs cdn).
  static AnimatedEmojiSource get source => _source;
}

/// A single animated emoji rendered inline.
///
/// Uses Flutter's `Image` widget which natively plays animated WebP and GIF.
/// Falls back to the raw Unicode `Text` glyph when no animated asset is
/// available (graceful degradation).
class AnimatedEmojiInline extends StatefulWidget {
  /// The Unicode emoji grapheme sequence.
  final String glyph;

  /// Rendered size (height/width).
  final double size;

  /// Whether the motion loops.
  final bool loop;

  const AnimatedEmojiInline({
    super.key,
    required this.glyph,
    this.size = 24,
    this.loop = true,
  }) : assert(size > 0);

  @override
  State<AnimatedEmojiInline> createState() => _AnimatedEmojiInlineState();
}

class _AnimatedEmojiInlineState extends State<AnimatedEmojiInline>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    final glyphSeed = widget.glyph.runes.fold<int>(0, (sum, rune) => sum + rune);
    _controller = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: 650 + glyphSeed % 700),
    );
    _startMotion();
  }

  void _startMotion() {
    if (widget.loop) {
      _controller.repeat(reverse: true);
    } else {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(covariant AnimatedEmojiInline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loop != widget.loop) {
      _controller
        ..stop()
        ..value = 0;
      _startMotion();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _fallback(AnimatedEmoji? emoji) {
    final path = emoji?.staticAssetPath;
    if (path != null) {
      return SvgPicture.asset(
        path,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.contain,
        semanticsLabel: emoji?.label.isNotEmpty == true ? emoji!.label : widget.glyph,
      );
    }
    return Text(widget.glyph, style: TextStyle(fontSize: widget.size));
  }

  Widget _withMotion(Widget child, AnimatedEmoji? emoji) {
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduceMotion) return child;
    final group = emoji?.group ?? '';
    final isExpressive = group == 'Smileys & Emotion';
    final isPerson = group == 'People & Body';
    return AnimatedBuilder(
      animation: _controller,
      child: child,
      builder: (context, child) {
        final pulse = math.sin(_controller.value * math.pi);
        final scale = isExpressive
            ? 0.83 + pulse * 0.30
            : isPerson
                ? 0.94 + pulse * 0.14
                : 0.91 + pulse * 0.18;
        final tilt = isPerson
            ? math.sin(_controller.value * math.pi * 2) * 0.018
            : math.sin(_controller.value * math.pi * 2) * 0.055;
        final lift = isPerson ? 4.0 : 2.5;
        return Transform.translate(
          offset: Offset(0, -lift * pulse),
          child: Transform.rotate(
            angle: tilt,
            child: Transform.scale(scale: scale, child: child),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final emoji = AnimatedEmojiRegistry.byGlyph(widget.glyph);
    final resolved = emoji?.resolve(
      source: AnimatedEmojiRegistry.source,
      cdnBaseUrl: AnimatedEmojiRegistry.cdnBaseUrl,
    );
    final Widget child;
    if (resolved == null || resolved.isEmpty) {
      child = _fallback(emoji);
    } else if (resolved.startsWith('https://') || resolved.startsWith('http://')) {
      child = Image(
        image: CachedNetworkImageProvider(resolved),
        width: widget.size,
        height: widget.size,
        fit: BoxFit.contain,
        // Cached image streams still animate supported GIF/WebP codecs.
        errorBuilder: (_, __, ___) => _fallback(emoji),
      );
    } else {
      child = Image.asset(
        resolved,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => _fallback(emoji),
      );
    }
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: Center(child: _withMotion(child, emoji)),
    );
  }
}

/// Build inline spans that replace supported Unicode grapheme clusters with
/// Microsoft animations while preserving unsupported/system text verbatim.
List<InlineSpan> buildAnimatedEmojiSpans(
  String data, {
  required TextStyle? style,
  double emojiSize = 20,
  bool loop = true,
}) {
  final spans = <InlineSpan>[];
  final plain = StringBuffer();
  void flushPlain() {
    if (plain.isEmpty) return;
    spans.add(TextSpan(text: plain.toString(), style: style));
    plain.clear();
  }

  for (final cluster in data.characters) {
    if (AnimatedEmojiRegistry.has(cluster)) {
      flushPlain();
      spans.add(WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: AnimatedEmojiInline(
          glyph: cluster,
          size: emojiSize,
          loop: loop,
        ),
      ));
    } else {
      plain.write(cluster);
    }
  }
  flushPlain();
  return spans;
}

/// Replaces supported Unicode emojis in text with Microsoft animated versions.
/// Use across comments, DMs, captions and profile text.
class AnimatedEmojiText extends StatelessWidget {
  final String data;
  final TextStyle style;
  final double emojiSize;
  final bool loop;
  final int? maxLines;
  final TextOverflow overflow;

  const AnimatedEmojiText({
    super.key,
    required this.data,
    required this.style,
    this.emojiSize = 20,
    this.loop = true,
    this.maxLines,
    this.overflow = TextOverflow.clip,
  });

  @override
  Widget build(BuildContext context) {
    final spans = buildAnimatedEmojiSpans(
      data,
      style: style,
      emojiSize: emojiSize,
      loop: loop,
    );
    if (spans.isEmpty) return Text(data, style: style);
    return RichText(
      maxLines: maxLines,
      overflow: overflow,
      text: TextSpan(children: spans),
    );
  }
}
