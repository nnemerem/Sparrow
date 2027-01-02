import 'package:flutter/material.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/post_tags.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// Sheet for adding and removing the people tagged on one post.
///
/// [onSave] receives the final set of tagged user ids; [search] is injectable
/// so widget tests can drive the sheet without a Supabase project.
class ManageTagsSheet extends StatefulWidget {
  const ManageTagsSheet({
    super.key,
    required this.initialTags,
    required this.onSave,
    this.search,
  });

  final List<TaggedPerson> initialTags;
  final Future<void> Function(List<String> userIds) onSave;
  final Future<List<TaggedPerson>> Function(String query)? search;

  @override
  State<ManageTagsSheet> createState() => _ManageTagsSheetState();
}

class _ManageTagsSheetState extends State<ManageTagsSheet> {
  late final List<TaggedPerson> _tags = List<TaggedPerson>.from(widget.initialTags);
  final TextEditingController _queryController = TextEditingController();
  List<TaggedPerson> _results = const [];
  bool _isSearching = false;
  bool _isSaving = false;
  String? _error;

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _search(String query) async {
    final trimmed = query.trim();
    if (trimmed.length < 2) {
      setState(() => _results = const []);
      return;
    }
    setState(() {
      _isSearching = true;
      _error = null;
    });
    try {
      final search = widget.search ?? _searchProfiles;
      final results = await search(trimmed);
      if (!mounted) return;
      setState(() {
        _results = results;
        _isSearching = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSearching = false;
        _error = 'Could not search for people.';
      });
    }
  }

  Future<List<TaggedPerson>> _searchProfiles(String query) async {
    final safe = query.replaceAll(RegExp(r'[,()%]'), ' ').trim();
    if (safe.isEmpty) return const [];
    final response = await SupabaseService()
        .client
        .from(SparrowConstants.tableProfiles)
        .select('id, username, display_name, avatar_url')
        .or('username.ilike.%$safe%,display_name.ilike.%$safe%')
        .order('username', ascending: true)
        .limit(20);
    final people = <TaggedPerson>[];
    for (final row in response) {
      final id = row['id'] as String?;
      final username = (row['username'] as String? ?? '').trim();
      if (id == null || id.isEmpty || username.isEmpty) continue;
      people.add(
        TaggedPerson(
          id: id,
          username: username,
          displayName: row['display_name'] as String?,
          avatarUrl: row['avatar_url'] as String?,
        ),
      );
    }
    return people;
  }

  void _add(TaggedPerson person) {
    if (_tags.any((tag) => tag.id == person.id)) return;
    if (_tags.length >= maxPostTags) {
      setState(() => _error = 'A post can tag at most $maxPostTags people.');
      return;
    }
    setState(() {
      _tags.add(person);
      _error = null;
    });
  }

  void _remove(String id) {
    setState(() => _tags.removeWhere((tag) => tag.id == id));
  }

  Future<void> _save() async {
    setState(() {
      _isSaving = true;
      _error = null;
    });
    try {
      await widget.onSave(_tags.map((tag) => tag.id).toList());
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _error = 'Could not save the tags. Try again.';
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
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                'Manage tags',
                style: TextStyle(
                  color: SparrowColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_tags.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  'Nobody is tagged yet',
                  style: TextStyle(color: SparrowColors.textSecondary, fontSize: 13),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _tags.length,
                  itemBuilder: (context, index) {
                    final tag = _tags[index];
                    return ListTile(
                      dense: true,
                      title: Text(
                        tag.label,
                        style: const TextStyle(color: SparrowColors.textPrimary),
                      ),
                      subtitle: Text(
                        '@${tag.username}',
                        style: const TextStyle(color: SparrowColors.textTertiary),
                      ),
                      trailing: IconButton(
                        tooltip: 'Remove tag',
                        onPressed: _isSaving ? null : () => _remove(tag.id),
                        icon: const SparrowIcon('close', color: SparrowColors.textSecondary),
                      ),
                    );
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: TextField(
                controller: _queryController,
                onChanged: _search,
                style: const TextStyle(color: SparrowColors.textPrimary),
                decoration: const InputDecoration(
                  hintText: 'Search people to tag',
                  hintStyle: TextStyle(color: SparrowColors.textTertiary),
                  prefixIcon: SparrowIcon('search', color: SparrowColors.textTertiary),
                  border: OutlineInputBorder(),
                  counterText: '',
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
              child: _isSearching
                  ? const Padding(
                      padding: EdgeInsets.all(20),
                      child: CircularProgressIndicator(color: SparrowColors.primary),
                    )
                  : _results.isEmpty
                      ? const SizedBox.shrink()
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: _results.length,
                          itemBuilder: (context, index) {
                            final person = _results[index];
                            final already = _tags.any((tag) => tag.id == person.id);
                            return ListTile(
                              dense: true,
                              title: Text(
                                person.label,
                                style: const TextStyle(color: SparrowColors.textPrimary),
                              ),
                              subtitle: Text(
                                '@${person.username}',
                                style: const TextStyle(color: SparrowColors.textTertiary),
                              ),
                              trailing: already
                                  ? const SparrowIcon('check', color: SparrowColors.success)
                                  : TextButton(
                                      onPressed: _isSaving ? null : () => _add(person),
                                      child: const Text('Add'),
                                    ),
                            );
                          },
                        ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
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
                      : Text('Save (${_tags.length})'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}