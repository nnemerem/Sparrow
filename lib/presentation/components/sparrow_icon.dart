import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sparrow/config/theme.dart';

/// Single entry point for Sparrow's 24px stroke icon set.
///
/// Every SVG in `assets/icons/` is drawn with `stroke="currentColor"` and
/// `fill="none"`, which Flutter renders as **black**: an untinted icon is
/// invisible on Sparrow's dark surfaces. [SparrowIcon] makes the tint explicit
/// so icons can never silently disappear again.
///
/// ```dart
/// SparrowIcon('heart', size: 24, color: SparrowColors.textPrimary);
/// SparrowIcon('heart_filled', size: 24, color: SparrowColors.primary);
/// ```
class SparrowIcon extends StatelessWidget {
  const SparrowIcon(
    this.name, {
    super.key,
    this.size = 24,
    this.color,
    this.semanticsLabel,
    this.tint = true,
  });

  /// Icon name inside `assets/icons/`, with or without the `.svg` suffix.
  final String name;

  /// Rendered square size in logical pixels.
  final double size;

  /// Tint applied to the icon. Defaults to the ambient [IconTheme] colour, then
  /// to [SparrowColors.textPrimary], so a dark theme never yields a black icon.
  final Color? color;

  /// Announced by screen readers instead of exposing the raw asset path.
  final String? semanticsLabel;

  /// Set to false for multicolour artwork (logos, emoji), where a flat tint
  /// would destroy the artwork.
  final bool tint;

  /// Directory holding the icon set.
  static const String assetPrefix = 'assets/icons/';

  /// Full asset path for [name]. Accepts a bare icon name (`heart`), a bare
  /// file (`heart.svg`) or a full asset path, so nesting the call is safe.
  static String asset(String name) {
    final base = name.startsWith('assets/') ? name : '$assetPrefix$name';
    return base.endsWith('.svg') ? base : '$base.svg';
  }

  /// Normalises an asset path (`assets/icons/heart.svg` or `heart`).
  static String nameFromAsset(String pathOrName) =>
      pathOrName.startsWith(assetPrefix)
          ? pathOrName.substring(assetPrefix.length)
          : pathOrName;

  @override
  Widget build(BuildContext context) {
    final resolvedColor =
        color ?? IconTheme.of(context).color ?? SparrowColors.textPrimary;
    return Semantics(
      label: semanticsLabel,
      image: true,
      child: SvgPicture.asset(
        asset(name),
        width: size,
        height: size,
        colorFilter:
            tint ? ColorFilter.mode(resolvedColor, BlendMode.srcIn) : null,
      ),
    );
  }
}