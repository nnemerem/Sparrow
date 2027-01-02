import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class CloseFriendsScreen extends StatefulWidget {
  const CloseFriendsScreen({super.key});

  @override
  State<CloseFriendsScreen> createState() => _CloseFriendsScreenState();
}

class _CloseFriendsScreenState extends State<CloseFriendsScreen> {
  final _searchController = TextEditingController();
  List<Map<String, dynamic>> _following = [];
  Set<String> _closeFriendIds = {};
  final Set<String> _busyIds = {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        SupabaseService().getFollowingProfiles(),
        SupabaseService().getCloseFriendIds(),
      ]);
      if (mounted) {
        setState(() {
          _following = results[0] as List<Map<String, dynamic>>;
          _closeFriendIds = (results[1] as List<String>).toSet();
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggle(Map<String, dynamic> user) async {
    final id = user['id'] as String?;
    if (id == null || _busyIds.contains(id)) return;
    final wasCloseFriend = _closeFriendIds.contains(id);
    setState(() {
      _busyIds.add(id);
      if (wasCloseFriend) {
        _closeFriendIds.remove(id);
      } else {
        _closeFriendIds.add(id);
      }
    });
    try {
      await SupabaseService().setCloseFriend(id, !wasCloseFriend);
    } catch (error) {
      if (mounted) {
        setState(() {
          if (wasCloseFriend) {
            _closeFriendIds.add(id);
          } else {
            _closeFriendIds.remove(id);
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update Close Friends: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchController.text.trim().toLowerCase();
    final visibleUsers = _following.where((user) {
      final name = '${user['display_name'] ?? ''} ${user['username'] ?? ''}'.toLowerCase();
      return query.isEmpty || name.contains(query);
    }).toList();

    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(title: const Text('Close Friends')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(
              'Share private stories with people you trust. Only you can see this list.',
              style: TextStyle(color: SparrowColors.textSecondary, height: 1.4),
            ),
          ),
          if (_closeFriendIds.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${_closeFriendIds.length} close friend${_closeFriendIds.length == 1 ? '' : 's'}',
                  style: TextStyle(color: SparrowColors.primary, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchController,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Search people you follow',
                prefixIcon: const SparrowIcon('search'),
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _searchController.clear();
                          setState(() {});
                        },
                        icon: const Icon(Icons.clear),
                      ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!, textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            OutlinedButton(onPressed: _load, child: const Text('Retry')),
                          ],
                        ),
                      )
                    : visibleUsers.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                _following.isEmpty
                                    ? 'Follow people first, then add them to Close Friends.'
                                    : 'No people match your search.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: SparrowColors.textSecondary),
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.builder(
                              itemCount: visibleUsers.length,
                              itemBuilder: (context, index) {
                                final user = visibleUsers[index];
                                final id = user['id'] as String?;
                                final username = user['username'] as String? ?? 'user';
                                final avatar = user['avatar_url'] as String?;
                                final selected = id != null && _closeFriendIds.contains(id);
                                final busy = id != null && _busyIds.contains(id);
                                return ListTile(
                                  leading: CircleAvatar(
                                    backgroundColor: SparrowColors.surfaceVariant,
                                    backgroundImage: avatar == null || avatar.isEmpty
                                        ? null
                                        : CachedNetworkImageProvider(avatar),
                                    child: avatar == null || avatar.isEmpty
                                        ? Text(username.isEmpty ? '?' : username.substring(0, 1).toUpperCase())
                                        : null,
                                  ),
                                  title: Text(user['display_name'] as String? ?? username),
                                  subtitle: Text('@$username'),
                                  trailing: busy
                                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                                      : IconButton(
                                          tooltip: selected ? 'Remove from Close Friends' : 'Add to Close Friends',
                                          onPressed: id == null ? null : () => _toggle(user),
                                          icon: Icon(
                                            selected ? Icons.check_circle : Icons.circle_outlined,
                                            color: selected ? SparrowColors.primary : SparrowColors.textTertiary,
                                          ),
                                        ),
                                  onTap: id == null ? null : () => _toggle(user),
                                );
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}
