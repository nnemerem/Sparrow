import 'package:flutter/material.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/story_highlights.dart';
import 'package:sparrow/presentation/components/story_ring.dart';
import 'package:sparrow/services/supabase_service.dart';

/// Open a highlight in the existing fullscreen story viewer.
///
/// The highlight's stories are loaded in highlight order and shown as a single
/// group, so highlights reuse the same playback, progress and tap handling as
/// live stories.
Future<void> openHighlightViewer(
  BuildContext context, {
  required Map<String, dynamic> highlight,
  required String ownerId,
  Map<String, dynamic>? profile,
}) async {
  final highlightId = highlight['id']?.toString() ?? '';
  if (highlightId.isEmpty) return;

  List<Map<String, dynamic>> stories;
  try {
    final rows = await SupabaseService().fetchHighlightStories(highlightId);
    stories = orderedHighlightStories(rows);
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Could not load this highlight.'),
        backgroundColor: SparrowColors.error,
        behavior: SnackBarBehavior.floating,
      ),
    );
    return;
  }

  if (!context.mounted) return;
  if (stories.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('This highlight has no stories yet.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    return;
  }

  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => StoryViewer(
        groups: [
          StoryUserGroup(userId: ownerId, profile: profile, stories: stories),
        ],
        currentUserId: SupabaseService().currentUser?.id,
        onClose: () => Navigator.of(context).pop(),
      ),
    ),
  );
}