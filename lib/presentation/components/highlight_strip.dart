import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/story_highlights.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// Horizontal row of story highlights shown on a profile.
///
/// Tapping a highlight opens it; long-pressing calls [onEdit] when the viewer
/// may manage it; [onCreate] adds a leading "+" tile for the profile owner.
class HighlightStrip extends StatelessWidget {
  const HighlightStrip({
    super.key,
    required this.highlights,
    required this.onOpen,
    this.onEdit,
    this.onCreate,
    this.currentUserId,
  });

  final List<Map<String, dynamic>> highlights;
  final ValueChanged<Map<String, dynamic>> onOpen;
  final void Function(Map<String, dynamic> highlight)? onEdit;
  final VoidCallback? onCreate;
  final String? currentUserId;

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[];
    if (onCreate != null) {
      tiles.add(_HighlightTile(
        label: 'New',
        onTap: onCreate!,
        child: const SparrowIcon('plus', color: Colors.white, size: 26),
      ));
    }
    for (final highlight in highlights) {
      final coverUrl = highlightCoverUrl(highlight);
      final manageable =
          onEdit != null && canManageHighlight(highlight, currentUserId);
      tiles.add(
        _HighlightTile(
          label: highlightTitle(highlight) ?? 'Highlight',
          onTap: () => onOpen(highlight),
          onLongPress: manageable ? () => onEdit!(highlight) : null,
          child: coverUrl == null
              ? const Icon(Icons.auto_awesome_motion, color: Colors.white, size: 24)
              : CachedNetworkImage(
                  imageUrl: coverUrl,
                  fit: BoxFit.cover,
                  placeholder: (_, __) => const Icon(
                    Icons.auto_awesome_motion,
                    color: Colors.white,
                    size: 24,
                  ),
                  errorWidget: (_, __, ___) => const Icon(
                    Icons.auto_awesome_motion,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
        ),
      );
    }
    if (tiles.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 104,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: tiles.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, index) => tiles[index],
      ),
    );
  }
}

class _HighlightTile extends StatelessWidget {
  const _HighlightTile({
    required this.label,
    required this.child,
    required this.onTap,
    this.onLongPress,
  });

  final String label;
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: SizedBox(
        width: 72,
        child: Column(
          children: [
            Container(
              width: 64,
              height: 64,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: SparrowColors.border, width: 1.5),
              ),
              child: ClipOval(
                child: Container(
                  color: SparrowColors.surfaceVariant,
                  alignment: Alignment.center,
                  child: child,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: SparrowColors.textPrimary,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}