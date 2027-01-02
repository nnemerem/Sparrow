import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/core/utils/notification_filter.dart';
import 'package:sparrow/core/utils/feed_pagination.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// Notifications screen — lists the signed-in user's activity
/// (flutters, follows, mentions, comments) from the notifications table.
class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  List<Map<String, dynamic>> _notifications = [];
  bool _isLoading = true;
  bool _isMarkingRead = false;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  String _selectedFilter = 'all';
  static const int _pageSize = 50;
  int _page = 0;
  FeedPageCursor? _cursor;
  int _requestGeneration = 0;
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> get _visibleNotifications => filterNotifications(
        _notifications,
        category: _selectedFilter,
        query: _searchController.text,
      );

  int _unreadInCategory(String category) => _notifications
      .where((notification) => notification['is_read'] != true)
      .where((notification) => notificationMatchesCategory(notification, category))
      .length;

  @override
  void initState() {
    super.initState();
    _loadNotifications();
  }

  Future<void> _loadNotifications({bool refresh = true}) async {
    if (!refresh && (_isLoadingMore || !_hasMore)) return;
    final requestGeneration = ++_requestGeneration;
    final userId = SupabaseService().currentUser?.id;
    if (userId == null) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isLoadingMore = false;
        });
      }
      return;
    }

    final request = feedKeysetPageRequest(
      page: refresh ? 0 : _page,
      pageSize: _pageSize,
      after: refresh ? null : _cursor,
    );
    if (mounted) {
      setState(() {
        if (refresh) {
          _isLoading = true;
          _isLoadingMore = false;
          _page = 0;
          _cursor = null;
          _hasMore = true;
        } else {
          _isLoadingMore = true;
        }
      });
    }

    try {
      var query = SupabaseService().client
          .from(SparrowConstants.tableNotifications)
          .select()
          .eq('user_id', userId);
      final after = request.after;
      if (after != null) query = query.or(feedKeysetFilter(after));
      final response = await query
          .order('created_at', ascending: false)
          .order('id', ascending: false)
          .limit(request.limit);
      if (!mounted || requestGeneration != _requestGeneration) return;

      final result = evaluateFeedPage(
        currentRows: _notifications,
        fetchedRows: List<Map<String, dynamic>>.from(response),
        request: request,
        refresh: refresh,
      );
      setState(() {
        _notifications = result.rows;
        _hasMore = result.hasMore;
        _cursor = result.nextCursor;
        _page = result.nextPage;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || requestGeneration != _requestGeneration) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load notifications: $error')),
      );
    } finally {
      if (!refresh && mounted && requestGeneration == _requestGeneration) {
        setState(() => _isLoadingMore = false);
      }
    }
  }

  Future<void> _markAllRead() async {
    if (_isMarkingRead) return;
    final userId = SupabaseService().currentUser?.id;
    if (userId == null) return;

    if (mounted) setState(() => _isMarkingRead = true);
    try {
      await SupabaseService().client
          .from(SparrowConstants.tableNotifications)
          .update({'is_read': true})
          .eq('user_id', userId)
          .eq('is_read', false);
      if (mounted) {
        setState(() {
          for (final n in _notifications) {
            n['is_read'] = true;
          }
        });
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not mark notifications read: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _isMarkingRead = false);
      else _isMarkingRead = false;
    }
  }

  int get _unreadCount =>
      _notifications.where((n) => n['is_read'] != true).length;

  /// Navigate to the content this notification refers to.
  void _openNotification(Map<String, dynamic> notification) {
    final type = notification['type'] as String?;
    final data = notification['data'] is Map
        ? Map<String, dynamic>.from(notification['data'] as Map)
        : <String, dynamic>{};

    // Best-effort single-row read update (instant + reload-safe)
    final userId = SupabaseService().currentUser?.id;
    final id = notification['id'] as String?;
    if (userId != null && id != null && notification['is_read'] != true) {
      _refreshNotificationReadState(id);
      _markOneRead(id, userId);
    }

    if (type == 'follow_request') {
      context.go(SparrowConstants.routeFollowRequests);
      return;
    } else if (type == 'post_like' || type == 'post_comment') {
      final chirpId = data['post_id'] as String?;
      if (chirpId != null && chirpId.isNotEmpty) {
        context.push('${SparrowConstants.routeFeed}/chirp/$chirpId');
        return;
      }
    } else if (type == 'reel_like' || type == 'reel_comment') {
      final reelId = data['reel_id'] as String?;
      if (reelId != null && reelId.isNotEmpty) {
        context.push('${SparrowConstants.routeReels}/reel/$reelId');
        return;
      }
    } else if (type == 'follow' ||
        type == 'follow_request_accepted' ||
        type == 'mention' ||
        type == 'tag' ||
        type == 'story_reaction' ||
        type == 'story_question_response' ||
        type == 'profile_review') {
      final username = data['target_username'] as String?;
      if (username != null && username.isNotEmpty) {
        context.push('/user/$username');
        return;
      }
      final actorId = data['actor_id'] as String?;
      if (actorId != null && actorId.isNotEmpty) {
        _goToActorProfile(actorId);
        return;
      }
    }

    // Fallback: no destination — just leave (notification already marked read)
  }

  Future<void> _setNotificationRead(Map<String, dynamic> notification, bool isRead) async {
    final id = notification['id'] as String?;
    final userId = SupabaseService().currentUser?.id;
    if (id == null || userId == null) return;
    final previous = notification['is_read'] == true;
    if (previous == isRead) return;
    setState(() => notification['is_read'] = isRead);
    try {
      await SupabaseService().client
          .from(SparrowConstants.tableNotifications)
          .update({'is_read': isRead})
          .eq('id', id)
          .eq('user_id', userId);
    } catch (error) {
      if (mounted) {
        setState(() => notification['is_read'] = previous);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update notification: $error')),
        );
      }
    }
  }

  Future<void> _markOneRead(String id, String userId) async {
    try {
      await SupabaseService()
          .client
          .from(SparrowConstants.tableNotifications)
          .update({'is_read': true})
          .eq('id', id)
          .eq('user_id', userId);
      _refreshNotificationReadState(id);
    } catch (_) {
      // Best effort
    }
  }

  void _refreshNotificationReadState(String id) {
    if (!mounted) return;
    setState(() {
      for (final n in _notifications) {
        if (n['id'] == id) n['is_read'] = true;
      }
    });
  }

  Future<void> _goToActorProfile(String actorId) async {
    try {
      final profile = await SupabaseService().getProfile(actorId);
      final username = profile?['username'] as String?;
      if (mounted && username != null && username.isNotEmpty) {
        context.push('/user/$username');
      }
    } catch (_) {
      // Best effort
    }
  }

  Future<void> _onRefresh() async {
    await _loadNotifications();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _iconFor(String? type) {
    switch (type) {
      case 'flutter':
      case 'post_like':
      case 'reel_like':
      case 'story_reaction':
        return 'assets/icons/heart_filled.svg';
      case 'follow':
      case 'follow_request':
      case 'follow_request_accepted':
        return 'assets/icons/person_add.svg';
      case 'story_question_response':
      case 'profile_review':
      case 'comment':
      case 'post_comment':
      case 'reel_comment':
        return 'assets/icons/comment.svg';
      case 'mention':
      case 'tag':
        return 'assets/icons/tag.svg';
      case 'share':
        return 'assets/icons/send.svg';
      default:
        return 'assets/icons/notification.svg';
    }
  }

  Color _colorFor(String? type) {
    switch (type) {
      case 'flutter':
      case 'post_like':
      case 'reel_like':
      case 'story_reaction':
        return SparrowColors.rose;
      case 'follow':
      case 'follow_request':
      case 'follow_request_accepted':
        return SparrowColors.primary;
      case 'story_question_response':
      case 'profile_review':
      case 'comment':
      case 'post_comment':
      case 'reel_comment':
        return SparrowColors.tertiary;
      case 'mention':
      case 'tag':
        return SparrowColors.quaternary;
      default:
        return SparrowColors.secondary;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: const Text(
          'Notifications',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        actions: [
          if (_unreadCount > 0)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: SparrowColors.primary.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                  ),
                  child: Text(
                    '$_unreadCount unread',
                    style: TextStyle(
                      color: SparrowColors.primary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          IconButton(
            icon: _isMarkingRead
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.done_all_outlined),
            tooltip: 'Mark all as read',
            onPressed: _isLoading || _isMarkingRead ? null : _markAllRead,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: SparrowColors.primary))
          : RefreshIndicator(
              onRefresh: _onRefresh,
              color: SparrowColors.primary,
              backgroundColor: SparrowColors.surface,
              child: _buildNotificationList(),
            ),
    );
  }

  Widget _buildNotificationList() {
    const filters = <Map<String, String>>[
      {'id': 'all', 'label': 'All'},
      {'id': 'unread', 'label': 'Unread'},
      {'id': 'follows', 'label': 'Follows'},
      {'id': 'likes', 'label': 'Likes'},
      {'id': 'comments', 'label': 'Comments'},
      {'id': 'stories', 'label': 'Stories'},
      {'id': 'mentions', 'label': 'Mentions'},
      {'id': 'reviews', 'label': 'Reviews'},
    ];
    final notifications = _visibleNotifications;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      children: [
        SizedBox(
          height: 44,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: filters.length,
            separatorBuilder: (context, index) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final filter = filters[index];
              final id = filter['id']!;
              final unread = id == 'all' ? _unreadCount : _unreadInCategory(id);
              return ChoiceChip(
                label: Text(unread > 0 ? '${filter['label']} · $unread' : filter['label']!),
                selected: _selectedFilter == id,
                onSelected: (_) => setState(() => _selectedFilter = id),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _searchController,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: 'Search notifications',
            prefixIcon: const SparrowIcon('search'),
            suffixIcon: _searchController.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    icon: const SparrowIcon('close'),
                    onPressed: () {
                      _searchController.clear();
                      setState(() {});
                    },
                  ),
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
        const SizedBox(height: 12),
        if (_notifications.isEmpty && _selectedFilter == 'all' && _searchController.text.isEmpty)
          SizedBox(height: 420, child: _buildEmptyState())
        else if (notifications.isEmpty)
          SizedBox(
            height: 300,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.filter_alt_off, size: 42, color: SparrowColors.textTertiary),
                  const SizedBox(height: 12),
                  Text('No matching notifications', style: Theme.of(context).textTheme.titleMedium),
                  TextButton(
                    onPressed: () => setState(() {
                      _selectedFilter = 'all';
                      _searchController.clear();
                    }),
                    child: const Text('Clear filters'),
                  ),
                ],
              ),
            ),
          )
        else ...notifications.map(_buildNotificationTile),
        if (_hasMore && _notifications.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: OutlinedButton.icon(
                onPressed: _isLoadingMore ? null : () => _loadNotifications(refresh: false),
                icon: _isLoadingMore
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.expand_more),
                label: Text(_isLoadingMore ? 'Loading…' : 'Load older notifications'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildNotificationTile(Map<String, dynamic> notification) {
    final type = notification['type'] as String?;
    final title = notification['title'] as String?;
    final body = notification['body'] as String?;
    final isRead = notification['is_read'] == true;
    final createdAt = notification['created_at'] as String?;

    return GestureDetector(
      onTap: () => _openNotification(notification),
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: isRead ? SparrowColors.surface : SparrowColors.surfaceVariant,
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
          border: Border.all(
            color: SparrowColors.divider,
            width: 0.5,
          ),
        ),
        child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: _colorFor(type).withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: SvgPicture.asset(
              _iconFor(type),
              width: 20,
              height: 20,
              colorFilter: ColorFilter.mode(_colorFor(type), BlendMode.srcIn),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null && title.isNotEmpty)
                  Text(
                    title,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: isRead ? SparrowColors.textSecondary : SparrowColors.textPrimary,
                        ),
                  ),
                if (body != null && body.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(top: title != null && title.isNotEmpty ? 2 : 0),
                    child: Text(
                      body,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: SparrowColors.textSecondary,
                          ),
                    ),
                  ),
                if (createdAt != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      timeago.format(DateTime.tryParse(createdAt) ?? DateTime.now()),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: SparrowColors.textTertiary,
                            fontSize: 11,
                          ),
                    ),
                  ),
              ],
            ),
          ),
          if (!isRead)
            Container(
              width: 8,
              height: 8,
              margin: const EdgeInsets.only(right: 4),
              decoration: const BoxDecoration(
                color: SparrowColors.primary,
                shape: BoxShape.circle,
              ),
            ),
          PopupMenuButton<bool>(
            tooltip: 'Notification options',
            onSelected: (read) => _setNotificationRead(notification, read),
            itemBuilder: (context) => [
              PopupMenuItem(value: !isRead, child: Text(isRead ? 'Mark as unread' : 'Mark as read')),
            ],
            icon: const SparrowIcon('more_vert', size: 20),
          ),
        ],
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
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: SparrowColors.surfaceVariant,
                shape: BoxShape.circle,
              ),
              child: SvgPicture.asset(
                'assets/icons/notification.svg',
                width: 42,
                height: 42,
                colorFilter: ColorFilter.mode(
                  SparrowColors.textTertiary,
                  BlendMode.srcIn,
                ),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'No notifications yet',
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: SparrowColors.textPrimary,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              'When people flutter, follow, or mention you,\nthey\'ll show up here.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: SparrowColors.textSecondary,
                  ),
            ),
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: () => context.go(SparrowConstants.routeFeed),
              icon: const Icon(Icons.home_outlined, size: 18),
              label: const Text('Back to feed'),
            ),
          ],
        ),
      ),
    );
  }
}
