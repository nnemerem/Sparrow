import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/post_tags.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// Search-and-select sheet for tagging people in a post.
///
/// [search] is injectable so widget tests can drive the sheet without a
/// Supabase project; production searches profiles by username or name.
class TagPeopleSheet extends StatefulWidget {
  const TagPeopleSheet({
    super.key,
    required this.selected,
    required this.onDone,
    this.search,
  });

  /// People already tagged, so reopening the sheet keeps the selection.
  final List<TaggedPerson> selected;

  final ValueChanged<List<TaggedPerson>> onDone;

  final Future<List<TaggedPerson>> Function(String query)? search;

  @override
  State<TagPeopleSheet> createState() => _TagPeopleSheetState();
}

class _TagPeopleSheetState extends State<TagPeopleSheet> {
  final TextEditingController _queryController = TextEditingController();
  final Map<String, TaggedPerson> _selected = {};
  List<TaggedPerson> _results = const [];
  Timer? _debounce;
  bool _isSearching = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final person in widget.selected) {
      _selected[person.id] = person;
    }
    _search('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _queryController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(value));
  }

  Future<void> _search(String query) async {
    final trimmed = query.trim();
    if (trimmed.length < 2 && trimmed.isNotEmpty) {
      setState(() {
        _results = const [];
        _error = null;
      });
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
    // PostgREST's `or` filter treats these as operators, so strip them.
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

  void _toggle(TaggedPerson person) {
    setState(() {
      if (_selected.containsKey(person.id)) {
        _selected.remove(person.id);
      } else if (_selected.length < maxPostTags) {
        _selected[person.id] = person;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final count = _selected.length;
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
                'Tag people',
                style: TextStyle(
                  color: SparrowColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _queryController,
                onChanged: _onQueryChanged,
                style: const TextStyle(color: SparrowColors.textPrimary),
                decoration: InputDecoration(
                  hintText: 'Search by name or username',
                  hintStyle: const TextStyle(color: SparrowColors.textTertiary),
                  prefixIcon: const SparrowIcon('search', color: SparrowColors.textTertiary),
                  border: const OutlineInputBorder(),
                  counterText: '',
                ),
              ),
            ),
            if (count > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '$count of $maxPostTags tagged',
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
              child: _isSearching
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: CircularProgressIndicator(color: SparrowColors.primary),
                    )
                  : _results.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'No people found',
                            style: TextStyle(color: SparrowColors.textSecondary),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: _results.length,
                          itemBuilder: (context, index) {
                            final person = _results[index];
                            final isSelected = _selected.containsKey(person.id);
                            return CheckboxListTile(
                              value: isSelected,
                              onChanged: (_) => _toggle(person),
                              title: Text(
                                person.label,
                                style: const TextStyle(color: SparrowColors.textPrimary),
                              ),
                              subtitle: Text(
                                '@${person.username}',
                                style: const TextStyle(color: SparrowColors.textTertiary),
                              ),
                              controlAffinity: ListTileControlAffinity.trailing,
                              activeColor: SparrowColors.primary,
                            );
                          },
                        ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => widget.onDone(_selected.values.toList()),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: SparrowColors.primary,
                    foregroundColor: SparrowColors.textOnPrimary,
                  ),
                  child: Text(count == 0 ? 'Done' : 'Done ($count)'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}