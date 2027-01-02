import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/story_highlights.dart';

/// Create or edit a story highlight: pick a title and the stories inside it.
///
/// [highlight] is null when creating. [onSave] receives the final title and the
/// ordered story ids; [onDelete] is offered only when editing.
class HighlightEditorSheet extends StatefulWidget {
  const HighlightEditorSheet({
    super.key,
    this.highlight,
    this.initialStoryIds = const [],
    required this.stories,
    required this.onSave,
    this.onDelete,
  });

  final Map<String, dynamic>? highlight;
  final List<String> initialStoryIds;
  final List<Map<String, dynamic>> stories;
  final Future<void> Function(String title, List<String> storyIds) onSave;
  final Future<void> Function()? onDelete;

  @override
  State<HighlightEditorSheet> createState() => _HighlightEditorSheetState();
}

class _HighlightEditorSheetState extends State<HighlightEditorSheet> {
  late final TextEditingController _titleController = TextEditingController(
    text: highlightTitle(widget.highlight ?? const {}) ?? '',
  );
  late final List<String> _selected = List<String>.from(widget.initialStoryIds);
  bool _isSaving = false;
  String? _error;

  bool get _isEditing => widget.highlight != null;

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  void _toggle(String storyId) {
    setState(() {
      if (_selected.contains(storyId)) {
        _selected.remove(storyId);
      } else if (_selected.length < maxHighlightStories) {
        _selected.add(storyId);
      }
    });
  }

  Future<void> _save() async {
    final title = _titleController.text.trim();
    if (title.isEmpty || title.length > maxHighlightTitleLength) {
      setState(() => _error = 'A highlight title needs 1 to $maxHighlightTitleLength characters.');
      return;
    }
    setState(() {
      _isSaving = true;
      _error = null;
    });
    try {
      await widget.onSave(title, List<String>.from(_selected));
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _error = 'Could not save the highlight. Try again.';
      });
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        title: const Text('Delete highlight?'),
        content: const Text('The stories inside stay on your profile archive.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete', style: TextStyle(color: SparrowColors.error)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      _isSaving = true;
      _error = null;
    });
    try {
      await widget.onDelete!();
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _error = 'Could not delete the highlight. Try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SparrowColors.surface,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(SparrowConstants.borderRadiusXLarge),
      ),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: SparrowColors.divider,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _isEditing ? 'Edit highlight' : 'New highlight',
                style: const TextStyle(
                  color: SparrowColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _titleController,
                maxLength: maxHighlightTitleLength,
                style: const TextStyle(color: SparrowColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Title',
                  hintText: 'Name this highlight',
                  counterText: '',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${highlightStoryCountLabel(_selected.length)} selected',
                  style: const TextStyle(
                    color: SparrowColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  _error!,
                  style: const TextStyle(color: SparrowColors.error, fontSize: 13),
                ),
              ),
            Flexible(
              child: widget.stories.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'You have no stories to highlight yet',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: SparrowColors.textSecondary),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: widget.stories.length,
                      itemBuilder: (context, index) {
                        final story = widget.stories[index];
                        final storyId = story['id']?.toString() ?? '';
                        final url = (story['thumbnail_url'] ?? story['media_url']) as String?;
                        return CheckboxListTile(
                          value: _selected.contains(storyId),
                          onChanged: _isSaving ? null : (_) => _toggle(storyId),
                          secondary: SizedBox(
                            width: 40,
                            height: 40,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: url == null || url.isEmpty
                                  ? Container(color: SparrowColors.surfaceVariant)
                                  : CachedNetworkImage(imageUrl: url, fit: BoxFit.cover),
                            ),
                          ),
                          title: Text(
                            (story['caption'] as String?)?.trim().isNotEmpty == true
                                ? (story['caption'] as String).trim()
                                : 'Story',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: SparrowColors.textPrimary),
                          ),
                          controlAffinity: ListTileControlAffinity.trailing,
                          activeColor: SparrowColors.primary,
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                children: [
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _isSaving ? null : _save,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: SparrowColors.primary,
                        foregroundColor: SparrowColors.textOnPrimary,
                      ),
                      child: _isSaving
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: SparrowColors.textOnPrimary,
                              ),
                            )
                          : Text(_isEditing ? 'Save changes' : 'Create highlight'),
                    ),
                  ),
                  if (_isEditing && widget.onDelete != null)
                    TextButton(
                      onPressed: _isSaving ? null : _delete,
                      child: const Text(
                        'Delete highlight',
                        style: TextStyle(color: SparrowColors.error),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}