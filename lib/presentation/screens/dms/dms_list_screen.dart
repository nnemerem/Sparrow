import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/animated_emoji.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/services/conversation_service.dart';
import 'package:sparrow/core/utils/conversation_filter.dart';
import 'package:sparrow/core/utils/group_conversation.dart';
import 'package:sparrow/core/utils/message_requests.dart';
import 'package:sparrow/core/utils/schema_drift.dart';
import 'package:sparrow/presentation/components/sparrow_load_error.dart';
import 'package:sparrow/core/utils/conversation_pin.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class DmsListScreen extends StatefulWidget {
  const DmsListScreen({super.key});

  @override
  State<DmsListScreen> createState() => _DmsListScreenState();
}

class _DmsListScreenState extends State<DmsListScreen> {
  List<Map<String, dynamic>> _conversations = [];
  final Map<String, int> _unreadCounts = {};
  final TextEditingController _searchController = TextEditingController();
  bool _unreadOnly = false;
  bool _isLoading = true;
  Object? _loadError;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadConversations();
  }

  Future<void> _loadConversations() async {
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) return;

      // Get conversations with last message and other participant
      final response = await _fetchConversations(currentUserId);

      final unread = await _loadUnreadCounts(currentUserId);

      if (mounted) {
        setState(() {
          _conversations = List<Map<String, dynamic>>.from(response)
            ..sort((a, b) => compareConversationsPinnedFirst(a, b, currentUserId));
          _unreadCounts
            ..clear()
            ..addAll(unread);
          _isLoading = false;
          _loadError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadError = e;
        });
      }
    }
  }

  /// Loads the inbox, falling back to the pre-migration column set when the
  /// deployed database predates message requests and pinned chats.
  Future<List<Map<String, dynamic>>> _fetchConversations(
      String currentUserId) async {
    const full = '''
            *,
            participants:conversation_participants!inner (
              user_id,
              request_status,
              pinned_at,
              profiles:user_id (id, username, display_name, avatar_url)
            ),
            last_message:messages!conversation_id (
              id,
              content,
              created_at,
              sender_id,
              is_read
            )
          ''';
    const legacy = '''
            *,
            participants:conversation_participants!inner (
              user_id,
              profiles:user_id (id, username, display_name, avatar_url)
            ),
            last_message:messages!conversation_id (
              id,
              content,
              created_at,
              sender_id,
              is_read
            )
          ''';
    try {
      return await SupabaseService()
          .client
          .from(SparrowConstants.tableConversations)
          .select(full)
          .eq('conversation_participants.user_id', currentUserId)
          .order('updated_at', ascending: false);
    } on Object catch (error) {
      if (!isMissingSchemaError(error)) rethrow;
      return SupabaseService()
          .client
          .from(SparrowConstants.tableConversations)
          .select(legacy)
          .eq('conversation_participants.user_id', currentUserId)
          .order('updated_at', ascending: false);
    }
  }

  void _retryLoad() {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    _loadConversations();
  }

  Future<Map<String, int>> _loadUnreadCounts(String currentUserId) async {
    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableMessages)
          .select('conversation_id, sender_id')
          .eq('is_read', false);

      final counts = <String, int>{};
      for (final row in (response as List)) {
        if (row['sender_id'] == currentUserId) continue;
        final cid = row['conversation_id'] as String?;
        if (cid == null) continue;
        counts[cid] = (counts[cid] ?? 0) + 1;
      }
      return counts;
    } catch (e) {
      return {};
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: const Text(
          'Messages',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            tooltip: 'Search message history',
            icon: const SparrowIcon('search'),
            onPressed: _showMessageSearch,
          ),
          IconButton(
            icon: SvgPicture.asset(
              'assets/icons/edit.svg',
              width: 26,
              height: 26,
              colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
            ),
            onPressed: () => _showNewMessageSheet(),
          ),
          IconButton(
            icon: SvgPicture.asset(
              'assets/icons/person_add.svg',
              width: 26,
              height: 26,
              colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
            ),
            onPressed: () => _showCreateGroupSheet(),
          ),
        ],
      ),
      body: _isLoading
          ? _buildLoadingState()
          : _loadError != null
              ? SparrowLoadError(
                  title: 'Couldn’t load your messages',
                  error: _loadError,
                  onRetry: _retryLoad,
                )
              : _conversations.isEmpty
                  ? _buildEmptyState()
                  : _buildConversationList(),
    );
  }

  Widget _buildConversationList() {
    final currentUserId = SupabaseService().currentUser?.id;
    final unreadIds = _unreadCounts.entries
        .where((entry) => entry.value > 0)
        .map((entry) => entry.key)
        .toSet();
    final inbox = inboxConversations(_conversations, currentUserId);
    final pending = pendingMessageRequests(_conversations, currentUserId);
    final visible = filterConversations(
      inbox,
      currentUserId: currentUserId,
      query: _searchController.text,
      unreadOnly: _unreadOnly,
      unreadConversationIds: unreadIds,
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            controller: _searchController,
            onChanged: (_) => setState(() {}),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Search people or messages',
              prefixIcon: const SparrowIcon('search'),
              suffixIcon: _searchController.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      onPressed: () {
                        _searchController.clear();
                        setState(() {});
                      },
                      icon: const SparrowIcon('close'),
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
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: FilterChip(
              label: Text(_unreadOnly ? 'Unread only' : 'All conversations'),
              selected: _unreadOnly,
              avatar: Icon(_unreadOnly ? Icons.mark_chat_unread : Icons.forum_outlined, size: 18),
              onSelected: (value) => setState(() => _unreadOnly = value),
            ),
          ),
        ),
        if (pending.isNotEmpty)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            leading: const Icon(
              Icons.mark_chat_unread_outlined,
              color: SparrowColors.primary,
            ),
            title: const Text(
              'Message requests',
              style: TextStyle(
                color: SparrowColors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              '${pending.length} pending',
              style: const TextStyle(
                color: SparrowColors.textTertiary,
                fontSize: 12,
              ),
            ),
            trailing: const Icon(
              Icons.chevron_right,
              color: SparrowColors.textTertiary,
            ),
            onTap: () => _showMessageRequestsSheet(pending),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadConversations,
            color: SparrowColors.primary,
            backgroundColor: SparrowColors.surface,
            child: visible.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      const SizedBox(height: 96),
                      Icon(Icons.search_off, size: 42, color: SparrowColors.textTertiary),
                      const SizedBox(height: 12),
                      Center(
                        child: Text(
                          _unreadOnly && _searchController.text.isEmpty
                              ? 'No unread conversations'
                              : _searchController.text.isNotEmpty
                                  ? 'No conversations match your search'
                                  : 'No conversations yet',
                          style: TextStyle(color: SparrowColors.textSecondary),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: visible.length,
                    itemBuilder: (context, index) => _buildConversationTile(visible[index]),
                  ),
          ),
        ),
      ],
    );
  }

  void _showConversationActions(Map<String, dynamic> conversation) {
    final currentUserId = SupabaseService().currentUser?.id;
    final id = conversation['id'] as String?;
    if (id == null) return;
    final pinned = isConversationPinned(conversation, currentUserId);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Container(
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
              ListTile(
                leading: Icon(
                  pinned ? Icons.push_pin_outlined : Icons.push_pin,
                  color: SparrowColors.textPrimary,
                ),
                title: Text(
                  pinned ? 'Unpin chat' : 'Pin chat',
                  style: const TextStyle(color: SparrowColors.textPrimary),
                ),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _togglePin(id, !pinned);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _togglePin(String conversationId, bool pinned) async {
    try {
      await SupabaseService().setConversationPinned(conversationId, pinned);
      await _loadConversations();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(pinned ? 'Could not pin the chat' : 'Could not unpin the chat'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _showMessageRequestsSheet(List<Map<String, dynamic>> requests) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _MessageRequestsSheet(
        requests: requests,
        onChanged: _loadConversations,
      ),
    );
  }

  void _showMessageSearch() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _MessageHistorySearchSheet(
        conversations: _conversations,
        onOpenConversation: (conversationId) {
          context.go('${SparrowConstants.routeDms}/chat/$conversationId');
        },
      ),
    );
  }

  void _showNewMessageSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => _NewMessageSheet(
        onSelectUser: (userId) async {
          Navigator.of(context).pop();
          final conversationId = await ConversationService.startConversation(userId);
          if (conversationId == null) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Could not start the conversation')),
              );
            }
            return;
          }
          if (mounted) {
            context.go('${SparrowConstants.routeDms}/chat/$conversationId');
          }
        },
      ),
    );
  }

  Widget _buildConversationTile(Map<String, dynamic> conversation) {
    final participants = conversation['participants'] as List<dynamic>?;
    final currentUserId = SupabaseService().currentUser?.id;
    final isGroup = isGroupConversation(conversation);
    final otherParticipant = participants?.whereType<Map>().firstWhere(
      (p) => p['user_id'] != currentUserId,
      orElse: () => <String, dynamic>{},
    );
    final profile = otherParticipant?['profiles'] as Map<String, dynamic>?;
    final avatarUrl = isGroup
        ? groupConversationAvatarUrl(conversation)
        : profile?['avatar_url'] as String?;
    final lastMessage = latestConversationMessage(conversation);
    final displayName = conversationDisplayName(
      conversation,
      currentUserId: currentUserId,
    );
    final unreadCount = _unreadCounts[conversation['id'] as String?] ?? 0;

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Stack(
        children: [
          CircleAvatar(
            radius: 26,
            backgroundColor: SparrowColors.surfaceVariant,
            backgroundImage: avatarUrl != null && avatarUrl.isNotEmpty
                ? CachedNetworkImageProvider(avatarUrl)
                : null,
            child: avatarUrl == null || avatarUrl.isEmpty
                ? (isGroup
                    ? const Icon(
                        Icons.group,
                        color: SparrowColors.textPrimary,
                        size: 24,
                      )
                    : Text(
                        displayName.isNotEmpty
                            ? displayName[0].toUpperCase()
                            : '?',
                        style: const TextStyle(
                          color: SparrowColors.textPrimary,
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ))
                : null,
          ),
        ],
      ),
      title: Text(
        displayName,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: lastMessage != null
          ? Row(
              children: [
                if (lastMessage['sender_id'] == currentUserId)
                  SvgPicture.asset(
                    'assets/icons/done_all.svg',
                    width: 14,
                    height: 14,
                    colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
                  ),
                const SizedBox(width: 4),
                Flexible(
                  child: AnimatedEmojiText(
                    data: lastMessage['content']?.toString() ?? '',
                    emojiSize: 16,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: SparrowColors.textSecondary,
                    ) ?? const TextStyle(),
                  ),
                ),
              ],
            )
          : Text(
              'No messages yet',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: SparrowColors.textTertiary,
              ),
            ),
      onLongPress: () => _showConversationActions(conversation),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (isConversationPinned(conversation, currentUserId))
            const Padding(
              padding: EdgeInsets.only(bottom: 2),
              child: Icon(
                Icons.push_pin,
                size: 14,
                color: SparrowColors.textTertiary,
              ),
            ),
          if (lastMessage != null)
            Text(
              _formatTimestamp(lastMessage['created_at'] as String),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: SparrowColors.textTertiary,
              ),
            ),
          if (unreadCount > 0)
            Container(
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: SparrowColors.primary,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                unreadCount > 99 ? '99+' : unreadCount.toString(),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
      onTap: () {
        context.go('${SparrowConstants.routeDms}/chat/${conversation['id']}');
      },
    );
  }

  String _formatTimestamp(String timestamp) {
    try {
      final dateTime = DateTime.parse(timestamp);
      return timeago.format(dateTime, locale: 'en_short');
    } catch (e) {
      return '';
    }
  }

  void _showCreateGroupSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => _CreateGroupSheet(
        onCreateGroup: (conversationId) async {
          Navigator.of(context).pop();
          if (mounted) {
            context.go('${SparrowConstants.routeDms}/chat/$conversationId');
          }
        },
      ),
    );
  }

  Widget _buildLoadingState() {
    return ListView.builder(
      itemCount: 6,
      itemBuilder: (context, index) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: CircleAvatar(
          radius: 26,
          backgroundColor: SparrowColors.surfaceVariant,
        ),
        title: Container(
          width: 100,
          height: 16,
          decoration: BoxDecoration(
            color: SparrowColors.surfaceVariant,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        subtitle: Container(
          width: 150,
          height: 14,
          margin: const EdgeInsets.only(top: 4),
          decoration: BoxDecoration(
            color: SparrowColors.surfaceVariant,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                color: SparrowColors.surfaceVariant,
                shape: BoxShape.circle,
              ),
              child: SvgPicture.asset(
                'assets/icons/chat.svg',
                width: 40,
                height: 40,
                colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'No messages yet',
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                color: SparrowColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'When you message people, your conversations will appear here.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SparrowColors.textSecondary,
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: () => _showNewMessageSheet(),
              icon: SvgPicture.asset('assets/icons/edit.svg', width: 20, height: 20, colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn)),
              label: const Text('Send Message'),
            ),
          ],
        ),
      ),
    );
  }
}

class _NewMessageSheet extends StatefulWidget {
  final Future<void> Function(String userId) onSelectUser;

  const _NewMessageSheet({required this.onSelectUser});

  @override
  State<_NewMessageSheet> createState() => _NewMessageSheetState();
}

class _NewMessageSheetState extends State<_NewMessageSheet> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  List<Map<String, dynamic>> _users = [];
  bool _isLoading = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onQueryChanged);
    _focusNode.requestFocus();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    final query = _controller.text.trim();
    if (query == _query) return;
    _query = query;
    _search(query);
  }

  Future<void> _search(String query) async {
    if (query.length < 2) {
      setState(() => _users = []);
      return;
    }
    setState(() => _isLoading = true);
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      final response = await SupabaseService().client
          .from(SparrowConstants.tableProfiles)
          .select('id, username, display_name, avatar_url')
          .or('username.ilike.%$query%,display_name.ilike.%$query%')
          .neq('id', currentUserId ?? '')
          .limit(20);

      if (mounted) {
        setState(() {
          _users = List<Map<String, dynamic>>.from(response);
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.65,
      ),
      decoration: BoxDecoration(
        color: SparrowColors.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(SparrowConstants.borderRadiusXLarge),
        ),
      ),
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
            child: Row(
              children: [
                SvgPicture.asset(
                  'assets/icons/search.svg',
                  width: 18,
                  height: 18,
                  colorFilter: ColorFilter.mode(SparrowColors.textSecondary, BlendMode.srcIn),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _controller,
                    focusNode: _focusNode,
                    style: const TextStyle(color: SparrowColors.textPrimary),
                    decoration: const InputDecoration(
                      hintText: 'Search people',
                      hintStyle: TextStyle(color: SparrowColors.textTertiary),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                      fillColor: Colors.transparent,
                    ),
                    textInputAction: TextInputAction.search,
                  ),
                ),
                if (_query.isNotEmpty)
                  IconButton(
                    icon: const SparrowIcon('close', size: 20),
                    onPressed: () {
                      _controller.clear();
                      setState(() {
                        _query = '';
                        _users = [];
                      });
                    },
                  ),
              ],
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
                : _query.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(
                          child: Text(
                            'Type to search people',
                            style: TextStyle(color: SparrowColors.textSecondary),
                          ),
                        ),
                      )
                    : _users.isEmpty
                        ? const Padding(
                            padding: EdgeInsets.all(24),
                            child: Center(
                              child: Text(
                                'No people found',
                                style: TextStyle(color: SparrowColors.textSecondary),
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            shrinkWrap: true,
                            itemCount: _users.length,
                            itemBuilder: (context, index) {
                              final user = _users[index];
                              final username = user['username'] as String? ?? 'user';
                              final displayName = user['display_name'] as String? ?? username;
                              final avatarUrl = user['avatar_url'] as String?;
                              return ListTile(
                                leading: CircleAvatar(
                                  radius: 24,
                                  backgroundColor: SparrowColors.surfaceVariant,
                                  backgroundImage: avatarUrl != null && avatarUrl.isNotEmpty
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
                                  style: const TextStyle(color: SparrowColors.textPrimary),
                                ),
                                subtitle: Text(
                                  '@$username',
                                  style: const TextStyle(color: SparrowColors.textSecondary),
                                ),
                                trailing: const Icon(
                                  Icons.chevron_right,
                                  color: SparrowColors.textTertiary,
                                ),
                                onTap: () => widget.onSelectUser(user['id'] as String),
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}

/// Sheet for creating a new group conversation.
class _CreateGroupSheet extends StatefulWidget {
  final Future<void> Function(String conversationId) onCreateGroup;

  const _CreateGroupSheet({required this.onCreateGroup});

  @override
  State<_CreateGroupSheet> createState() => _CreateGroupSheetState();
}

class _CreateGroupSheetState extends State<_CreateGroupSheet> {
  final TextEditingController _nameController = TextEditingController();
  final List<Map<String, dynamic>> _participants = [];
  List<Map<String, dynamic>> _allUsers = [];
  bool _isLoading = true;
  bool _isCreating = false;

  @override
  void initState() {
    super.initState();
    _loadUsers();
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _loadUsers() async {
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      final response = await SupabaseService().client
          .from(SparrowConstants.tableProfiles)
          .select('id, username, display_name, avatar_url')
          .neq('id', currentUserId ?? '')
          .limit(50);

      if (mounted) {
        setState(() {
          _allUsers = List<Map<String, dynamic>>.from(response);
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _toggleParticipant(Map<String, dynamic> user) {
    final userId = user['id'] as String?;
    if (userId == null) return;
    setState(() {
      final exists = _participants.any((p) => p['id'] == userId);
      if (exists) {
        _participants.removeWhere((p) => p['id'] == userId);
      } else {
        _participants.add(user);
      }
    });
  }

  bool _isParticipant(Map<String, dynamic> user) {
    return _participants.any((p) => p['id'] == user['id']);
  }

  Future<void> _createGroup() async {
    final name = _nameController.text.trim();
    if (name.isEmpty || _participants.isEmpty) return;

    setState(() => _isCreating = true);

    try {
      final participantIds = _participants.map((p) => p['id'] as String).toList();
      final conversationId = await SupabaseService()
          .createGroupConversation(
            participantIds: participantIds,
            name: name,
          );

      if (mounted) {
        setState(() => _isCreating = false);
      }
      await widget.onCreateGroup(conversationId);
    } catch (e) {
      if (mounted) {
        setState(() => _isCreating = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to create group'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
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
                controller: _nameController,
                maxLength: 80,
                style: const TextStyle(color: SparrowColors.textPrimary),
                decoration: const InputDecoration(
                  hintText: 'Group name',
                  hintStyle: TextStyle(color: SparrowColors.textTertiary),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                ),
                autofocus: true,
              ),
            ),
            const Divider(color: SparrowColors.divider, height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Text(
                    'Participants',
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: SparrowColors.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${_participants.length} selected',
                    style: TextStyle(
                      color: SparrowColors.textTertiary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: _isLoading
                  ? const Center(
                      child: CircularProgressIndicator(color: SparrowColors.primary),
                    )
                  : _allUsers.isEmpty
                      ? const Center(
                          child: Text(
                            'No people available',
                            style: TextStyle(color: SparrowColors.textSecondary),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: _allUsers.length,
                          itemBuilder: (context, index) {
                            final user = _allUsers[index];
                            final username = user['username'] as String? ?? 'user';
                            final displayName =
                                user['display_name'] as String? ?? username;
                            final avatarUrl = user['avatar_url'] as String?;
                            final isSelected = _isParticipant(user);
                            return ListTile(
                              leading: CircleAvatar(
                                radius: 24,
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
                                style: const TextStyle(color: SparrowColors.textPrimary),
                              ),
                              subtitle: Text(
                                '@$username',
                                style: const TextStyle(color: SparrowColors.textSecondary),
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
                              onTap: () => _toggleParticipant(user),
                            );
                          },
                        ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                child: ElevatedButton(
                  onPressed: _participants.isEmpty || _isCreating ? null : _createGroup,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: SparrowColors.primary,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: _isCreating
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Create Group',
                          style: TextStyle(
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

class _MessageHistorySearchSheet extends StatefulWidget {
  final List<Map<String, dynamic>> conversations;
  final ValueChanged<String> onOpenConversation;

  const _MessageHistorySearchSheet({
    required this.conversations,
    required this.onOpenConversation,
  });

  @override
  State<_MessageHistorySearchSheet> createState() =>
      _MessageHistorySearchSheetState();
}

class _MessageHistorySearchSheetState extends State<_MessageHistorySearchSheet> {
  final TextEditingController _queryController = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _results = [];
  bool _isLoading = false;
  bool _hasSearched = false;
  bool _hasError = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _queryController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    final query = value.trim();
    if (query.length < 2) {
      setState(() {
        _results = [];
        _isLoading = false;
        _hasError = false;
        _hasSearched = false;
      });
      return;
    }
    setState(() {
      _results = [];
      _isLoading = true;
      _hasError = false;
      _hasSearched = true;
    });
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(query));
  }

  Future<void> _search(String query) async {
    setState(() {
      _isLoading = true;
      _hasError = false;
      _hasSearched = true;
    });
    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableMessages)
          .select('id, conversation_id, content, created_at')
          .ilike('content', '%$query%')
          .order('created_at', ascending: false)
          .limit(50);
      if (!mounted || _queryController.text.trim() != query) return;
      setState(() {
        _results = List<Map<String, dynamic>>.from(response as List);
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted || _queryController.text.trim() != query) return;
      setState(() {
        _isLoading = false;
        _hasError = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final conversationsById = {
      for (final conversation in widget.conversations)
        if (conversation['id'] != null)
          conversation['id'].toString(): conversation,
    };
    final visibleResults = _results.where((message) {
      return conversationsById.containsKey(message['conversation_id']?.toString());
    }).toList();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: Container(
          height: (MediaQuery.of(context).size.height -
                  MediaQuery.of(context).viewInsets.bottom) *
              0.78,
          decoration: BoxDecoration(
            color: SparrowColors.surface,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(SparrowConstants.borderRadiusXLarge),
            ),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Search message history',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close search',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const SparrowIcon('close'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _queryController,
                  autofocus: true,
                  onChanged: _onQueryChanged,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search all your conversations',
                    prefixIcon: const SparrowIcon('search'),
                    suffixIcon: _queryController.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            onPressed: () {
                              _queryController.clear();
                              _onQueryChanged('');
                            },
                            icon: const SparrowIcon('close'),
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
              const SizedBox(height: 8),
              Expanded(
                child: _isLoading
                    ? Center(child: CircularProgressIndicator(color: SparrowColors.primary))
                    : _hasError
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Text('Could not search messages.'),
                                TextButton(
                                  onPressed: () => _search(_queryController.text.trim()),
                                  child: const Text('Try again'),
                                ),
                              ],
                            ),
                          )
                        : visibleResults.isEmpty
                            ? Center(
                                child: Text(
                                  _hasSearched
                                      ? 'No matching messages'
                                      : 'Enter at least two characters to search',
                                  style: TextStyle(color: SparrowColors.textSecondary),
                                ),
                              )
                            : ListView.separated(
                                itemCount: visibleResults.length,
                                separatorBuilder: (_, __) => const Divider(height: 1),
                                itemBuilder: (context, index) {
                                  final message = visibleResults[index];
                                  final conversationId =
                                      message['conversation_id']?.toString();
                                  final conversation = conversationsById[conversationId];
                                  if (conversationId == null || conversation == null) {
                                    return const SizedBox.shrink();
                                  }
                                  final date = message['created_at']?.toString();
                                  return ListTile(
                                    leading: const CircleAvatar(
                                      child: SparrowIcon('comment'),
                                    ),
                                    title: Text(
                                      conversationDisplayName(
                                        conversation,
                                        currentUserId: SupabaseService().currentUser?.id,
                                      ),
                                    ),
                                    subtitle: AnimatedEmojiText(
                                      data: message['content']?.toString() ?? '',
                                      emojiSize: 16,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context).textTheme.bodyMedium ??
                                          const TextStyle(),
                                    ),
                                    trailing: date == null
                                        ? null
                                        : Text(
                                            _formatTimestamp(date),
                                            style: Theme.of(context).textTheme.labelSmall,
                                          ),
                                    onTap: () {
                                      Navigator.of(context).pop();
                                      widget.onOpenConversation(conversationId);
                                    },
                                  );
                                },
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatTimestamp(String timestamp) {
    try {
      return timeago.format(DateTime.parse(timestamp), locale: 'en_short');
    } catch (_) {
      return '';
    }
  }
}

/// Lists pending message requests with Accept and Delete actions.
class _MessageRequestsSheet extends StatefulWidget {
  const _MessageRequestsSheet({
    required this.requests,
    required this.onChanged,
  });

  final List<Map<String, dynamic>> requests;
  final Future<void> Function() onChanged;

  @override
  State<_MessageRequestsSheet> createState() => _MessageRequestsSheetState();
}

class _MessageRequestsSheetState extends State<_MessageRequestsSheet> {
  late List<Map<String, dynamic>> _requests = List<Map<String, dynamic>>.of(widget.requests);
  final Set<String> _busy = {};

  void _snack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? SparrowColors.error : null,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _accept(Map<String, dynamic> conversation) async {
    final id = conversation['id'] as String?;
    if (id == null || _busy.contains(id)) return;
    setState(() => _busy.add(id));
    try {
      await SupabaseService().acceptMessageRequest(id);
      await widget.onChanged();
      if (!mounted) return;
      setState(() {
        _requests.removeWhere((item) => item['id'] == id);
        _busy.remove(id);
      });
      _snack('Moved to your inbox');
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy.remove(id));
      _snack('Could not accept the request. Try again.', isError: true);
    }
  }

  Future<void> _delete(Map<String, dynamic> conversation) async {
    final id = conversation['id'] as String?;
    if (id == null || _busy.contains(id)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        title: const Text(
          'Delete this request?',
          style: TextStyle(color: SparrowColors.textPrimary),
        ),
        content: const Text(
          'This removes the conversation from your account. They will not be notified.',
          style: TextStyle(color: SparrowColors.textSecondary),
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
            child: const Text('Delete', style: TextStyle(color: SparrowColors.error)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _busy.add(id));
    try {
      await SupabaseService().deleteMessageRequest(id);
      await widget.onChanged();
      if (!mounted) return;
      setState(() {
        _requests.removeWhere((item) => item['id'] == id);
        _busy.remove(id);
      });
      _snack('Request deleted');
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy.remove(id));
      _snack('Could not delete the request. Try again.', isError: true);
    }
  }

  Widget _buildRequestTile(Map<String, dynamic> conversation) {
    final currentUserId = SupabaseService().currentUser?.id;
    final participants = conversation['participants'] as List<dynamic>?;
    final other = participants?.whereType<Map>().firstWhere(
          (participant) => participant['user_id'] != currentUserId,
          orElse: () => <String, dynamic>{},
        );
    final profile = other?['profiles'] as Map<String, dynamic>?;
    final name = conversationDisplayName(
      conversation,
      currentUserId: currentUserId,
    );
    final preview =
        latestConversationMessage(conversation)?['content']?.toString() ?? '';
    final id = conversation['id'] as String? ?? '';
    final busy = _busy.contains(id);
    final avatarUrl = profile?['avatar_url'] as String?;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          CircleAvatar(
            radius: 24,
            backgroundColor: SparrowColors.surfaceVariant,
            backgroundImage: avatarUrl != null && avatarUrl.isNotEmpty
                ? CachedNetworkImageProvider(avatarUrl)
                : null,
            child: avatarUrl == null || avatarUrl.isEmpty
                ? Text(
                    name.isNotEmpty ? name[0].toUpperCase() : '?',
                    style: const TextStyle(
                      color: SparrowColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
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
                  style: const TextStyle(
                    color: SparrowColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  preview.isEmpty ? 'No message preview' : preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SparrowColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: busy ? null : () => _delete(conversation),
            child: const Text(
              'Delete',
              style: TextStyle(color: SparrowColors.textSecondary),
            ),
          ),
          const SizedBox(width: 4),
          ElevatedButton(
            onPressed: busy ? null : () => _accept(conversation),
            style: ElevatedButton.styleFrom(
              backgroundColor: SparrowColors.primary,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: busy
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text(
                    'Accept',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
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
              child: Row(
                children: [
                  const Icon(
                    Icons.mark_chat_unread_outlined,
                    color: SparrowColors.primary,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Message requests',
                      style: TextStyle(
                        color: SparrowColors.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  Text(
                    '${_requests.length} pending',
                    style: const TextStyle(
                      color: SparrowColors.textTertiary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(color: SparrowColors.divider, height: 1),
            Flexible(
              child: _requests.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(
                        child: Text(
                          'No message requests',
                          style: TextStyle(color: SparrowColors.textSecondary),
                        ),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: _requests.length,
                      itemBuilder: (context, index) =>
                          _buildRequestTile(_requests[index]),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
