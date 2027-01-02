import 'package:flutter/material.dart';
import 'package:sparrow/config/animated_emoji.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// Searchable picker backed by the Microsoft animated-emoji registry.
/// The selected Unicode glyph is stored in messages, so it remains portable
/// across clients even when an animated asset is not available.
Future<String?> showAnimatedEmojiPicker(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _AnimatedEmojiPickerSheet(),
  );
}

Future<bool> insertAnimatedEmojiIntoController(
  BuildContext context,
  TextEditingController controller,
) async {
  final glyph = await showAnimatedEmojiPicker(context);
  if (glyph == null || !context.mounted) return false;
  final value = controller.value;
  final text = value.text;
  final start = value.selection.start < 0 ? text.length : value.selection.start;
  final end = value.selection.end < 0 ? start : value.selection.end;
  final updated = text.replaceRange(start, end, glyph);
  controller.value = TextEditingValue(
    text: updated,
    selection: TextSelection.collapsed(offset: start + glyph.length),
  );
  return true;
}

class _AnimatedEmojiPickerSheet extends StatefulWidget {
  const _AnimatedEmojiPickerSheet();

  @override
  State<_AnimatedEmojiPickerSheet> createState() =>
      _AnimatedEmojiPickerSheetState();
}

class _AnimatedEmojiPickerSheetState extends State<_AnimatedEmojiPickerSheet> {
  final _searchController = TextEditingController();
  String _query = '';
  String? _selectedGroup;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final allEmojis = AnimatedEmojiRegistry.all.toList(growable: false);
    final groups = allEmojis.map((emoji) => emoji.group).toSet().toList()..sort();
    final query = _query.toLowerCase();
    final emojis = allEmojis.where((emoji) {
      if (_selectedGroup != null && emoji.group != _selectedGroup) return false;
      if (query.isEmpty) return true;
      return emoji.glyph.contains(query) ||
          emoji.label.toLowerCase().contains(query) ||
          emoji.group.toLowerCase().contains(query) ||
          emoji.keywords.any((keyword) => keyword.toLowerCase().contains(query));
    }).toList(growable: false);

    return SafeArea(
      child: Container(
        height: MediaQuery.sizeOf(context).height * 0.58,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        decoration: BoxDecoration(
          color: SparrowColors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: Column(
          children: [
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: SparrowColors.textTertiary.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Microsoft animated emoji',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: 'Close emoji picker',
                  onPressed: () => Navigator.pop(context),
                  icon: const SparrowIcon('close'),
                ),
              ],
            ),
            TextField(
              controller: _searchController,
              onChanged: (value) => setState(() => _query = value.trim()),
              decoration: InputDecoration(
                prefixIcon: const SparrowIcon('search'),
                hintText: 'Search emoji',
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                        icon: const Icon(Icons.clear),
                      ),
                filled: true,
                fillColor: SparrowColors.surfaceVariant,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  ChoiceChip(
                    label: const Text('All'),
                    selected: _selectedGroup == null,
                    onSelected: (_) => setState(() => _selectedGroup = null),
                  ),
                  const SizedBox(width: 6),
                  for (final group in groups)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(group),
                        selected: _selectedGroup == group,
                        onSelected: (_) => setState(() =>
                            _selectedGroup = _selectedGroup == group ? null : group),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: emojis.isEmpty
                  ? const Center(child: Text('No matching emoji'))
                  : GridView.builder(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 7,
                        mainAxisSpacing: 4,
                        crossAxisSpacing: 4,
                      ),
                      itemCount: emojis.length,
                      itemBuilder: (context, index) {
                        final emoji = emojis[index];
                        return Tooltip(
                          message: '${emoji.label} · ${emoji.group}',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => Navigator.pop(context, emoji.glyph),
                            child: Center(
                              child: AnimatedEmojiInline(
                                glyph: emoji.glyph,
                                size: 30,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
