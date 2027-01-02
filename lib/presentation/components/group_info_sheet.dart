import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/group_conversation.dart';
import 'package:sparrow/services/supabase_service.dart';

/// Member list with role badges and per-member actions.
///
/// Purely presentational: the permission rules from `group_conversation.dart`
/// decide which actions appear, so the list can be widget-tested without a
/// backend.
class GroupMemberList extends StatelessWidget {
  const GroupMemberList({
    super.key,
    required this.members,
    required this.currentUserId,
    required this.actorRole,
    this.onSetRole,
    this.onRemove,
  });

  final List<Map<String, dynamic>> members;
  final String? currentUserId;
  final String? actorRole;

  /// Called with the member and the role to switch to (`admin` or `member`).
  final void Function(Map<String, dynamic> member, String role)? onSetRole;

  /// Called with the member to remove. For the signed-in user this means
  /// leaving the group.
  final void Function(Map<String, dynamic> member)? onRemove;

  @override
  Widget build(BuildContext context) {
    final sorted = [...members]..sort(compareGroupMembers);
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: sorted.length,
      itemBuilder: (context, index) {
        final member = sorted[index];
        final memberId = member['user_id'] as String?;
        final role = member['member_role'] as String?;
        final isSelf = memberId != null && memberId == currentUserId;
        final canSetRole = onSetRole != null &&
            canChangeGroupRole(actorRole: actorRole, targetRole: role);
        final canRemove = onRemove != null &&
            canRemoveGroupMember(
              actorRole: actorRole,
              targetRole: role,
              isSelf: isSelf,
            );
        final displayName = groupMemberDisplayName(member);
        final username = groupMemberUsername(member);
        final avatarUrl = groupMemberAvatarUrl(member);
        final isAdmin = role == groupRoleAdmin;

        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: CircleAvatar(
            radius: 22,
            backgroundColor: SparrowColors.surfaceVariant,
            backgroundImage:
                avatarUrl != null ? CachedNetworkImageProvider(avatarUrl) : null,
            child: avatarUrl == null
                ? Text(
                    displayName.isNotEmpty ? displayName[0].toUpperCase() : '?',
                    style: const TextStyle(
                      color: SparrowColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                : null,
          ),
          title: Text(
            isSelf ? '$displayName (you)' : displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: SparrowColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Row(
            children: [
              Flexible(
                child: Text(
                  username != null ? '@$username' : 'Sparrow member',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SparrowColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _RoleBadge(role: role),
            ],
          ),
          trailing: (canSetRole || canRemove)
              ? PopupMenuButton<String>(
                  tooltip: 'Member options',
                  icon: const Icon(
                    Icons.more_horiz,
                    color: SparrowColors.textSecondary,
                  ),
                  color: SparrowColors.surface,
                  onSelected: (value) {
                    if (value == 'promote') {
                      onSetRole?.call(member, groupRoleAdmin);
                    } else if (value == 'demote') {
                      onSetRole?.call(member, groupRoleMember);
                    } else if (value == 'remove') {
                      onRemove?.call(member);
                    }
                  },
                  itemBuilder: (context) => [
                    if (canSetRole)
                      PopupMenuItem<String>(
                        value: isAdmin ? 'demote' : 'promote',
                        child: Text(
                          isAdmin ? 'Remove admin' : 'Make admin',
                          style: const TextStyle(color: SparrowColors.textPrimary),
                        ),
                      ),
                    if (canRemove)
                      PopupMenuItem<String>(
                        value: 'remove',
                        child: Text(
                          isSelf ? 'Leave group' : 'Remove from group',
                          style: TextStyle(
                            color: isSelf
                                ? SparrowColors.textPrimary
                                : SparrowColors.error,
                          ),
                        ),
                      ),
                  ],
                )
              : null,
        );
      },
    );
  }
}

class _RoleBadge extends StatelessWidget {
  const _RoleBadge({required this.role});

  final String? role;

  @override
  Widget build(BuildContext context) {
    final isOwner = role == groupRoleOwner;
    final isAdmin = role == groupRoleAdmin;
    final color = isOwner
        ? SparrowColors.primary
        : isAdmin
            ? SparrowColors.secondary
            : SparrowColors.textTertiary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusSmall),
      ),
      child: Text(
        groupRoleLabel(role),
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Group details, member list and management actions for a group conversation.
class GroupInfoSheet extends StatefulWidget {
  const GroupInfoSheet({
    super.key,
    required this.conversationId,
    this.onChanged,
    this.onLeftGroup,
  });

  final String conversationId;

  /// Called after membership, roles or details change so the chat can reload.
  final VoidCallback? onChanged;

  /// Called after the signed-in user leaves; the chat should exit the group.
  final VoidCallback? onLeftGroup;

  @override
  State<GroupInfoSheet> createState() => _GroupInfoSheetState();
}

class _GroupInfoSheetState extends State<GroupInfoSheet> {
  final SupabaseService _service = SupabaseService();
  List<Map<String, dynamic>> _members = [];
  Map<String, dynamic>? _conversation;
  bool _isLoading = true;
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String? get _currentUserId => _service.currentUser?.id;

  String? get _actorRole => groupActorRole(_members, _currentUserId);

  Future<void> _load() async {
    try {
      final conversation = await _service.client
          .from(SparrowConstants.tableConversations)
          .select('is_group, group_name, group_avatar_url, group_owner_id')
          .eq('id', widget.conversationId)
          .single();
      final members = await _service.getGroupMembers(widget.conversationId);
      if (!mounted) return;
      setState(() {
        _conversation = Map<String, dynamic>.from(conversation);
        _members = List<Map<String, dynamic>>.from(members);
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoading = false);
    }
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? SparrowColors.error : null,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _run(Future<void> Function() action, String successMessage) async {
    setState(() => _isBusy = true);
    try {
      await action();
      await _load();
      widget.onChanged?.call();
      _showMessage(successMessage);
    } catch (_) {
      _showMessage(
        'Could not update the group. Check your permissions and try again.',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<bool> _confirm(String title, String message, String actionLabel) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        title: Text(
          title,
          style: const TextStyle(color: SparrowColors.textPrimary),
        ),
        content: Text(
          message,
          style: const TextStyle(color: SparrowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SparrowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              actionLabel,
              style: const TextStyle(color: SparrowColors.primary),
            ),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _setRole(Map<String, dynamic> member, String role) async {
    final userId = member['user_id'] as String?;
    if (userId == null) return;
    final name = groupMemberDisplayName(member);
    await _run(
      () => _service.setGroupMemberRole(
        conversationId: widget.conversationId,
        userId: userId,
        role: role,
      ),
      role == groupRoleAdmin ? 'Made $name an admin' : 'Removed admin from $name',
    );
  }

  Future<void> _remove(Map<String, dynamic> member) async {
    final userId = member['user_id'] as String?;
    if (userId == null) return;
    if (userId == _currentUserId) {
      await _confirmLeave();
      return;
    }
    final name = groupMemberDisplayName(member);
    final confirmed = await _confirm(
      'Remove $name?',
      'They will no longer see this group or its messages.',
      'Remove',
    );
    if (!confirmed) return;
    await _run(
      () => _service.removeGroupParticipant(
        conversationId: widget.conversationId,
        userId: userId,
      ),
      'Removed $name',
    );
  }

  Future<void> _confirmLeave() async {
    final message = _actorRole == groupRoleOwner
        ? 'You are the owner. Ownership passes to the next admin or member when you leave.'
        : 'You will stop seeing this group and its messages.';
    final confirmed = await _confirm('Leave this group?', message, 'Leave');
    if (!confirmed) return;

    setState(() => _isBusy = true);
    try {
      await _service.leaveGroupConversation(widget.conversationId);
      if (!mounted) return;
      Navigator.of(context).pop();
      widget.onLeftGroup?.call();
    } catch (_) {
      if (!mounted) return;
      setState(() => _isBusy = false);
      _showMessage('Could not leave the group. Try again.', isError: true);
    }
  }

  Future<void> _rename() async {
    final currentName = groupConversationName(_conversation ?? const {});
    final controller = TextEditingController(text: currentName);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        title: const Text(
          'Group name',
          style: TextStyle(color: SparrowColors.textPrimary),
        ),
        content: TextField(
          controller: controller,
          maxLength: 80,
          autofocus: true,
          style: const TextStyle(color: SparrowColors.textPrimary),
          decoration: const InputDecoration(
            hintText: 'Group name',
            hintStyle: TextStyle(color: SparrowColors.textTertiary),
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SparrowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('Save', style: TextStyle(color: SparrowColors.primary)),
          ),
        ],
      ),
    );
    controller.dispose();

    final newName = result?.trim() ?? '';
    if (newName.isEmpty || newName == currentName) return;
    await _run(
      () => _service.updateGroupConversation(
        conversationId: widget.conversationId,
        name: newName,
        // The RPC replaces the avatar, so keep the current one when renaming.
        avatarUrl: groupConversationAvatarUrl(_conversation ?? const {}),
      ),
      'Group name updated',
    );
  }

  Future<void> _addPeople() async {
    final existingIds = _members
        .map((member) => member['user_id'])
        .whereType<String>()
        .toSet();
    final added = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AddPeopleSheet(
        conversationId: widget.conversationId,
        existingMemberIds: existingIds,
      ),
    );
    if (added == null || added <= 0) return;
    await _load();
    widget.onChanged?.call();
    _showMessage(added == 1 ? 'Added 1 person' : 'Added $added people');
  }

  @override
  Widget build(BuildContext context) {
    final conversation = _conversation ?? const <String, dynamic>{};
    final actorRole = _actorRole;
    final canManage = canManageGroupDetails(actorRole);
    final avatarUrl = groupConversationAvatarUrl(conversation);
    final name = groupConversationName(conversation);

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.8,
      ),
      decoration: BoxDecoration(
        color: SparrowColors.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(SparrowConstants.borderRadiusXLarge),
        ),
      ),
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
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 28,
                    backgroundColor: SparrowColors.surfaceVariant,
                    backgroundImage: avatarUrl != null
                        ? CachedNetworkImageProvider(avatarUrl)
                        : null,
                    child: avatarUrl == null
                        ? const Icon(
                            Icons.group,
                            color: SparrowColors.textPrimary,
                            size: 26,
                          )
                        : null,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                color: SparrowColors.textPrimary,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                        Text(
                          groupMemberCountLabel(_members.length),
                          style: const TextStyle(
                            color: SparrowColors.textTertiary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (canManage)
                    IconButton(
                      tooltip: 'Edit group name',
                      onPressed: _isBusy ? null : _rename,
                      icon: const Icon(
                        Icons.edit_outlined,
                        color: SparrowColors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            if (canManage)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _isBusy ? null : _addPeople,
                    icon: const Icon(Icons.person_add_alt_1, size: 18),
                    label: const Text('Add people'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: SparrowColors.textPrimary,
                      side: const BorderSide(color: SparrowColors.divider),
                    ),
                  ),
                ),
              ),
            const Divider(color: SparrowColors.divider, height: 1),
            Flexible(
              child: _isLoading
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                        child: CircularProgressIndicator(color: SparrowColors.primary),
                      ),
                    )
                  : _members.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'No members to show',
                            style: TextStyle(color: SparrowColors.textSecondary),
                          ),
                        )
                      : SingleChildScrollView(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: GroupMemberList(
                              members: _members,
                              currentUserId: _currentUserId,
                              actorRole: actorRole,
                              onSetRole: _isBusy ? null : _setRole,
                              onRemove: _isBusy ? null : _remove,
                            ),
                          ),
                        ),
            ),
            const Divider(color: SparrowColors.divider, height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: _isBusy ? null : _confirmLeave,
                  child: const Text(
                    'Leave group',
                    style: TextStyle(
                      color: SparrowColors.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Search people and add them to the group (owner or admin only).
class _AddPeopleSheet extends StatefulWidget {
  const _AddPeopleSheet({
    required this.conversationId,
    required this.existingMemberIds,
  });

  final String conversationId;
  final Set<String> existingMemberIds;

  @override
  State<_AddPeopleSheet> createState() => _AddPeopleSheetState();
}

class _AddPeopleSheetState extends State<_AddPeopleSheet> {
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _users = [];
  final Set<String> _selected = {};
  bool _isLoading = true;
  bool _isAdding = false;

  @override
  void initState() {
    super.initState();
    _search('');
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _search(String query) async {
    setState(() => _isLoading = true);
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      final trimmed = query.trim();
      final sanitized = trimmed.replaceAll(RegExp(r'[,()%]'), ' ');
      var request = SupabaseService()
          .client
          .from(SparrowConstants.tableProfiles)
          .select('id, username, display_name, avatar_url');
      if (currentUserId != null) {
        request = request.neq('id', currentUserId);
      }
      if (sanitized.isNotEmpty) {
        request = request.or(
          'username.ilike.%$sanitized%,display_name.ilike.%$sanitized%',
        );
      }
      final response = await request.limit(50);
      if (!mounted) return;
      setState(() {
        _users = List<Map<String, dynamic>>.from(response);
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _users = [];
        _isLoading = false;
      });
    }
  }

  void _toggle(String userId) {
    setState(() {
      if (_selected.contains(userId)) {
        _selected.remove(userId);
      } else {
        _selected.add(userId);
      }
    });
  }

  Future<void> _add() async {
    if (_selected.isEmpty) return;
    setState(() => _isAdding = true);
    try {
      final added = await SupabaseService().addGroupParticipants(
        conversationId: widget.conversationId,
        participantIds: _selected.toList(),
      );
      if (!mounted) return;
      Navigator.of(context).pop(added);
    } catch (_) {
      if (!mounted) return;
      setState(() => _isAdding = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Could not add people to the group.'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final available = _users
        .where((user) => !widget.existingMemberIds.contains(user['id']))
        .toList();

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.75,
      ),
      decoration: BoxDecoration(
        color: SparrowColors.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(SparrowConstants.borderRadiusXLarge),
        ),
      ),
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
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: TextField(
                controller: _searchController,
                autofocus: true,
                style: const TextStyle(color: SparrowColors.textPrimary),
                onChanged: (value) => _search(value),
                decoration: InputDecoration(
                  hintText: 'Search people',
                  hintStyle: const TextStyle(color: SparrowColors.textTertiary),
                  prefixIcon: const Icon(
                    Icons.search,
                    color: SparrowColors.textTertiary,
                  ),
                  filled: true,
                  fillColor: SparrowColors.surfaceVariant,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            Flexible(
              child: _isLoading
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                        child: CircularProgressIndicator(color: SparrowColors.primary),
                      ),
                    )
                  : available.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'No people to add',
                            style: TextStyle(color: SparrowColors.textSecondary),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: available.length,
                          itemBuilder: (context, index) {
                            final user = available[index];
                            final userId = user['id'] as String? ?? '';
                            final username = user['username'] as String? ?? 'user';
                            final displayName =
                                user['display_name'] as String? ?? username;
                            final avatarUrl = user['avatar_url'] as String?;
                            final isSelected = _selected.contains(userId);
                            return ListTile(
                              leading: CircleAvatar(
                                radius: 22,
                                backgroundColor: SparrowColors.surfaceVariant,
                                backgroundImage:
                                    avatarUrl != null && avatarUrl.isNotEmpty
                                        ? CachedNetworkImageProvider(avatarUrl)
                                        : null,
                                child: avatarUrl == null || avatarUrl.isEmpty
                                    ? Text(
                                        username.isNotEmpty
                                            ? username[0].toUpperCase()
                                            : '?',
                                        style: const TextStyle(
                                          color: SparrowColors.textPrimary,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      )
                                    : null,
                              ),
                              title: Text(
                                displayName,
                                style: const TextStyle(
                                  color: SparrowColors.textPrimary,
                                ),
                              ),
                              subtitle: Text(
                                '@$username',
                                style: const TextStyle(
                                  color: SparrowColors.textSecondary,
                                ),
                              ),
                              trailing: isSelected
                                  ? const Icon(
                                      Icons.check_circle,
                                      color: SparrowColors.primary,
                                    )
                                  : const Icon(
                                      Icons.circle_outlined,
                                      color: SparrowColors.textTertiary,
                                    ),
                              onTap: () => _toggle(userId),
                            );
                          },
                        ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _selected.isEmpty || _isAdding ? null : _add,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: SparrowColors.primary,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: _isAdding
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          _selected.isEmpty
                              ? 'Add people'
                              : 'Add ${_selected.length}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                          ),
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}