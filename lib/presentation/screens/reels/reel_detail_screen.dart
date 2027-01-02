import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:video_player/video_player.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/animated_emoji.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/router.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/services/reel_playback_controller.dart';
import 'package:sparrow/core/utils/auth_guard.dart';
import 'package:sparrow/presentation/components/share_sheet.dart';
import 'package:sparrow/presentation/components/comment_tools.dart';
import 'package:sparrow/core/utils/reel_accessibility.dart';
import 'package:sparrow/core/utils/search_results.dart';
import 'package:sparrow/core/utils/reel_playback_speed.dart';
import 'package:sparrow/core/utils/comment_filter.dart';
import 'package:sparrow/core/utils/comment_sort.dart';
import 'package:sparrow/core/utils/relation_count.dart';
import 'package:sparrow/core/utils/user_like_filter.dart';
import 'package:sparrow/core/services/app_preferences_service.dart';
import 'package:sparrow/presentation/components/animated_emoji_picker.dart';
import 'package:sparrow/presentation/screens/moderation/report_screen.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class ReelDetailScreen extends StatefulWidget {
  final String reelId;

  const ReelDetailScreen({super.key, required this.reelId});

  @override
  State<ReelDetailScreen> createState() => _ReelDetailScreenState();
}

class _ReelDetailScreenState extends State<ReelDetailScreen>
    with RouteAware, WidgetsBindingObserver {
  Map<String, dynamic>? _reel;
  List<Map<String, dynamic>> _topLevelComments = [];
  Map<String, List<Map<String, dynamic>>> _repliesByParent = {};
  String _commentSortMode = 'newest';
  List<Map<String, dynamic>> _collections = [];
  Map<String, bool> _commentLikeStatus = {};
  Map<String, int> _commentLikeCounts = {};
  Map<String, bool> _commentPinnedStatus = {};
  Map<String, Map<String, int>> _commentReactions = {}; // commentId -> emoji -> count
  Map<String, String?> _commentUserReaction = {}; // commentId -> user's emoji (or null)
  bool _isReposted = false;
  int _repostCount = 0;
  bool _isSaved = false;
  bool _isLoading = true;
  bool _isLoadingComments = false;
  final TextEditingController _commentController = TextEditingController();
  final TextEditingController _commentSearchController = TextEditingController();
  final FocusNode _commentFocusNode = FocusNode();
  StreamSubscription<List<Map<String, dynamic>>>? _commentTypingSubscription;
  Timer? _commentTypingTimer;
  DateTime? _lastCommentTypingPublished;
  List<Map<String, dynamic>> _commentTypers = [];
  String? _replyingTo;
  final Map<String, TextEditingController> _replyControllers = {};
  late final ReelPlaybackController _playback;
  bool _isRouteActive = true;
  bool _isAppActive = true;

  @override
  void initState() {
    super.initState();
    _playback = ReelPlaybackController(onStateChanged: _handlePlaybackState);
    WidgetsBinding.instance.addObserver(this);
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _isAppActive = lifecycleState == null ||
        lifecycleState == AppLifecycleState.resumed;
    _playback.setAppActive(_isAppActive);
    _commentSortMode = AppPreferencesService().commentSortMode;
    _loadReel();
    _loadComments();
    _loadCollections();
    _loadReposts();
    _loadCommentReactions();
    _subscribeToCommentTyping();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    routeObserver.subscribe(this, ModalRoute.of(context)!);
  }

  @override
  void didPushNext() {
    super.didPushNext();
    _setRouteActive(false);
  }

  @override
  void didPopNext() {
    super.didPopNext();
    _setRouteActive(true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    final isActive = state == AppLifecycleState.resumed;
    if (_isAppActive == isActive) return;
    _isAppActive = isActive;
    _playback.setAppActive(isActive);
  }

  void _setRouteActive(bool isActive) {
    if (!mounted || _isRouteActive == isActive) return;
    _isRouteActive = isActive;
    _playback.setRouteActive(isActive);
  }

  void _handlePlaybackState() {
    if (mounted) setState(() {});
  }

  void _subscribeToCommentTyping() {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;
    _commentTypingSubscription = SupabaseService().client
        .from(SparrowConstants.tableCommentTypingIndicators)
        .stream(primaryKey: ['content_type', 'content_id', 'user_id'])
        .eq('content_id', widget.reelId)
        .listen((rows) {
      if (!mounted) return;
      setState(() {
        _commentTypers = rows.where((row) =>
          row['content_type'] == 'reel' &&
          row['user_id'] != currentUserId &&
          DateTime.tryParse(row['updated_at'] as String? ?? '')
                  ?.isAfter(DateTime.now().subtract(const Duration(seconds: 8))) == true,
        ).toList();
      });
    }, onError: (_) {});
  }

  void _onCommentTextChanged(String value) {
    _commentTypingTimer?.cancel();
    final service = SupabaseService();
    if (value.trim().isEmpty) {
      service.setCommentTyping(contentType: 'reel', contentId: widget.reelId, isTyping: false);
      _lastCommentTypingPublished = null;
      return;
    }
    final now = DateTime.now();
    if (_lastCommentTypingPublished == null ||
        now.difference(_lastCommentTypingPublished!) > const Duration(seconds: 1)) {
      _lastCommentTypingPublished = now;
      service.setCommentTyping(contentType: 'reel', contentId: widget.reelId, isTyping: true)
          .catchError((_) {});
    }
    _commentTypingTimer = Timer(const Duration(seconds: 4), () {
      service.setCommentTyping(contentType: 'reel', contentId: widget.reelId, isTyping: false)
          .catchError((_) {});
      _lastCommentTypingPublished = null;
    });
  }

  Future<void> _stopCommentTyping() async {
    _commentTypingTimer?.cancel();
    _lastCommentTypingPublished = null;
    try {
      await SupabaseService().setCommentTyping(
        contentType: 'reel', contentId: widget.reelId, isTyping: false,
      );
    } catch (_) {}
  }

  Future<void> _loadReposts() async {
    try {
      final results = await Future.wait([
        SupabaseService().isReelReposted(widget.reelId),
        SupabaseService().getReelRepostCount(widget.reelId),
      ]);
      if (mounted) {
        setState(() {
          _isReposted = results[0] as bool;
          _repostCount = results[1] as int;
        });
      }
    } catch (_) {
      // Rechirp status is non-critical
    }
  }

  /// Toggle rechirp on this reel.
  Future<void> _toggleRepost() async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    final currentlyReposted = _isReposted;
    final currentCount = _repostCount;

    setState(() {
      _isReposted = !currentlyReposted;
      _repostCount = currentlyReposted
          ? (currentCount - 1).clamp(0, 1000000)
          : currentCount + 1;
    });

    try {
      if (currentlyReposted) {
        await SupabaseService().unrepostReel(widget.reelId);
      } else {
        await SupabaseService().repostReel(widget.reelId);
      }
      _loadReposts();
    } catch (e) {
      setState(() {
        _isReposted = currentlyReposted;
        _repostCount = currentCount;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Failed to ${currentlyReposted ? 'unrepost' : 'rechirp'}',
            ),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _loadCollections() async {
    try {
      final collections = await SupabaseService().getCollections();
      if (mounted) {
        setState(() => _collections = List<Map<String, dynamic>>.from(collections));
      }
    } catch (e) {
      // Collections are non-critical
    }
  }

  @override
  void dispose() {
    routeObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _commentTypingTimer?.cancel();
    _commentTypingSubscription?.cancel();
    _stopCommentTyping();
    _commentFocusNode.dispose();
    _commentController.dispose();
    _commentSearchController.dispose();
    for (final c in _replyControllers.values) c.dispose();
    unawaited(_playback.dispose());
    super.dispose();
  }

  void _exitReelDetail() {
    if (!mounted) return;
    if (Navigator.of(context).canPop()) {
      context.pop();
    } else {
      context.go(SparrowConstants.routeReels);
    }
  }

  Future<void> _openReport() async {
    // Report uses the root navigator. Keep an explicit gate as well as
    // RouteAware so this flow cannot leave the Reel playing underneath it.
    _setRouteActive(false);
    if (!mounted) return;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => ReportScreen(
          targetType: 'reel',
          targetId: widget.reelId,
        ),
      ),
    );
    if (mounted) _setRouteActive(true);
  }

  Future<void> _loadReel() async {
    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableReels)
          .select('''
            *,
            profiles:user_id (id, username, display_name, avatar_url),
            flutters:reel_likes (count),
            comments:reel_comments (count),
            is_liked:reel_likes (user_id)
          ''')
          .eq('id', widget.reelId)
          .single();

      final reel = Map<String, dynamic>.from(response);
      final currentUserId = SupabaseService().currentUser?.id;
      reel['is_liked'] = filterLikesForUser(
        reel['is_liked'],
        userId: currentUserId,
      );

      if (mounted) {
        setState(() {
          _reel = reel;
          _isLoading = false;
        });
        _loadSavedState();
        unawaited(_initializeVideo());
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _loadSavedState() async {
    final userId = SupabaseService().currentUser?.id;
    if (userId == null) return;

    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableSavedChirps)
          .select('reel_id')
          .eq('user_id', userId)
          .eq('reel_id', widget.reelId);

      if (mounted) {
        setState(() => _isSaved = (response as List).isNotEmpty);
      }
    } catch (e) {
      // Best effort
    }
  }

  Future<void> _initializeVideo() {
    final audioAssetId = _reel?['audio_asset_id'];
    return _playback.load(
      reelId: widget.reelId,
      videoUrl: _reel?['video_url'] as String?,
      audioAssetId: audioAssetId is String ? audioAssetId : null,
    );
  }

  Future<void> _loadComments() async {
    setState(() => _isLoadingComments = true);

    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableReelComments)
          .select('''
            *,
            profiles:user_id (id, username, display_name, avatar_url)
          ''')
          .eq('reel_id', widget.reelId)
          .order('created_at', ascending: true);

      final all = List<Map<String, dynamic>>.from(response);

      // Sort: pinned comments first, then by created_at
      all.sort((a, b) {
        final aPinned = a['is_pinned'] == true;
        final bPinned = b['is_pinned'] == true;
        if (aPinned && !bPinned) return -1;
        if (!aPinned && bPinned) return 1;
        final aTime = DateTime.tryParse(a['created_at'] ?? '') ?? DateTime(1970);
        final bTime = DateTime.tryParse(b['created_at'] ?? '') ?? DateTime(1970);
        return bTime.compareTo(aTime);
      });

      final topLevel = all.where((c) => c['parent_id'] == null).toList();
      final repliesByParent = <String, List<Map<String, dynamic>>>{};
      for (final c in all) {
        final pid = c['parent_id'];
        if (pid != null) {
          repliesByParent.putIfAbsent(pid, () => []).add(c);
        }
      }

      // Sort replies within each parent: pinned first
      repliesByParent.updateAll((pid, replies) {
        replies.sort((a, b) {
          final aPinned = a['is_pinned'] == true;
          final bPinned = b['is_pinned'] == true;
          if (aPinned && !bPinned) return -1;
          if (!aPinned && bPinned) return 1;
          return 0;
        });
        return replies;
      });

      if (mounted) {
        setState(() {
          _topLevelComments = topLevel;
          _repliesByParent = repliesByParent;
          sortComments(
            _topLevelComments,
            mode: _commentSortMode,
            likeCounts: _commentLikeCounts,
          );
          _isLoadingComments = false;
        });
        _loadCommentLikes();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingComments = false);
      }
    }
  }

  /// Load flutter status and counts for all comments (top-level + replies).
  Future<void> _loadCommentLikes() async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    final allIds = <String>[];
    for (final c in _topLevelComments) {
      final id = c['id'];
      if (id != null) allIds.add(id);
    }
    for (final replies in _repliesByParent.values) {
      for (final c in replies) {
        final id = c['id'];
        if (id != null) allIds.add(id);
      }
    }

    final likeStatus = <String, bool>{};
    final likeCounts = <String, int>{};
    final pinnedStatus = <String, bool>{};

    // Collect pinned status from already-loaded comment data
    for (final c in _topLevelComments) {
      final id = c['id'];
      if (id != null) pinnedStatus[id] = c['is_pinned'] == true;
    }
    for (final replies in _repliesByParent.values) {
      for (final c in replies) {
        final id = c['id'];
        if (id != null) pinnedStatus[id] = c['is_pinned'] == true;
      }
    }

    for (final id in allIds) {
      try {
        final fluttered = await SupabaseService().isReelCommentLiked(id);
        final count = await SupabaseService().getReelCommentLikesCount(id);
        likeStatus[id] = fluttered;
        likeCounts[id] = count;
      } catch (_) {
        likeStatus[id] = false;
        likeCounts[id] = 0;
      }
    }

    if (mounted) {
      setState(() {
        _commentLikeStatus = likeStatus;
        _commentLikeCounts = likeCounts;
        _commentPinnedStatus = pinnedStatus;
        sortComments(
          _topLevelComments,
          mode: _commentSortMode,
          likeCounts: _commentLikeCounts,
        );
      });
    }
  }

  /// Toggle flutter on a reel comment.
  Future<void> _toggleCommentLike(String commentId) async {
    final currentlyFluttered = _commentLikeStatus[commentId] == true;
    final currentCount = _commentLikeCounts[commentId] ?? 0;

    setState(() {
      _commentLikeStatus[commentId] = !currentlyFluttered;
      _commentLikeCounts[commentId] = currentlyFluttered
          ? (currentCount - 1).clamp(0, 1000000)
          : currentCount + 1;
    });

    try {
      if (currentlyFluttered) {
        await SupabaseService().unlikeReelComment(commentId);
      } else {
        await SupabaseService().likeReelComment(commentId);
      }
      _loadCommentLikes();
    } catch (e) {
      setState(() {
        _commentLikeStatus[commentId] = currentlyFluttered;
        _commentLikeCounts[commentId] = currentCount;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to ${currentlyFluttered ? 'unlike' : 'flutter'} comment'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  /// Load emoji reactions for all comments (top-level + replies).
  Future<void> _loadCommentReactions() async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    final allIds = <String>[];
    for (final c in _topLevelComments) {
      final id = c['id'];
      if (id != null) allIds.add(id);
    }
    for (final replies in _repliesByParent.values) {
      for (final c in replies) {
        final id = c['id'];
        if (id != null) allIds.add(id);
      }
    }

    final reactions = <String, Map<String, int>>{};
    final userReaction = <String, String?>{};

    for (final id in allIds) {
      try {
        final data = await SupabaseService().getReelCommentReactions(id);
        reactions[id] = (data['reactions'] as Map?)?.cast<String, int>() ?? {};
        userReaction[id] = data['userReaction'] as String?;
      } catch (_) {
        reactions[id] = {};
        userReaction[id] = null;
      }
    }

    if (mounted) {
      setState(() {
        _commentReactions = reactions;
        _commentUserReaction = userReaction;
      });
    }
  }

  /// Add, replace, or remove the current user's emoji reaction on a comment.
  Future<void> _toggleCommentReaction(String commentId, String emoji) async {
    final currentUserReaction = _commentUserReaction[commentId];
    final reactions = Map<String, int>.from(_commentReactions[commentId] ?? {});

    if (currentUserReaction == emoji) {
      reactions[emoji] = (reactions[emoji] ?? 1) - 1;
      if (reactions[emoji]! <= 0) reactions.remove(emoji);
      setState(() {
        _commentReactions[commentId] = reactions;
        _commentUserReaction[commentId] = null;
      });
      try {
        await SupabaseService().removeReelCommentReaction(commentId);
        _loadCommentReactions();
      } catch (_) {
        setState(() {
          _commentUserReaction[commentId] = emoji;
          reactions[emoji] = (reactions[emoji] ?? 0) + 1;
          _commentReactions[commentId] = reactions;
        });
      }
    } else {
      final previous = currentUserReaction;
      if (previous != null) {
        reactions[previous] = (reactions[previous] ?? 1) - 1;
        if (reactions[previous]! <= 0) reactions.remove(previous);
      }
      reactions[emoji] = (reactions[emoji] ?? 0) + 1;
      setState(() {
        _commentReactions[commentId] = reactions;
        _commentUserReaction[commentId] = emoji;
      });
      try {
        await SupabaseService().addReelCommentReaction(commentId, emoji);
        _loadCommentReactions();
      } catch (_) {
        setState(() {
          _commentUserReaction[commentId] = previous;
          reactions[emoji] = (reactions[emoji] ?? 1) - 1;
          if (reactions[emoji]! <= 0) reactions.remove(emoji);
          if (previous != null) {
            reactions[previous] = (reactions[previous] ?? 0) + 1;
          }
          _commentReactions[commentId] = reactions;
        });
      }
    }
  }

  /// Open the complete Microsoft emoji catalog for a comment reaction.
  Future<void> _showEmojiPicker(String commentId) async {
    final selected = await _playback.runOverlay(
      () => showAnimatedEmojiPicker(context),
    );
    if (selected != null && mounted) {
      await _toggleCommentReaction(commentId, selected);
    }
  }

  /// Whether the current user can pin/unpin this comment
  /// (comment author or reel owner).
  bool _canPinComment(Map<String, dynamic> comment) {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return false;
    final commentAuthorId = comment['user_id'] as String?;
    final reelOwnerId = _reel?['user_id'] as String?;
    return commentAuthorId == currentUserId || reelOwnerId == currentUserId;
  }

  /// Toggle pin on a reel comment.
  Future<void> _toggleCommentPin(String commentId) async {
    final currentlyPinned = _commentPinnedStatus[commentId] == true;

    // Optimistic update
    setState(() {
      _commentPinnedStatus[commentId] = !currentlyPinned;
    });

    try {
      if (currentlyPinned) {
        await SupabaseService().unpinReelComment(commentId, widget.reelId);
      } else {
        await SupabaseService().pinReelComment(commentId, widget.reelId);
      }
      // Refresh to get authoritative state (re-sorts pinned to top)
      _loadComments();
    } catch (e) {
      // Revert optimistic update on failure
      setState(() {
        _commentPinnedStatus[commentId] = currentlyPinned;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to ${currentlyPinned ? 'unpin' : 'pin'} comment'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  void _togglePlayPause() => _playback.togglePlayPause();

  void _cyclePlaybackSpeed() {
    _playback.setPlaybackSpeed(
      nextReelPlaybackSpeed(_playback.playbackSpeed),
    );
  }

  Future<void> _addComment({String? parentId}) async {
    await _stopCommentTyping();
    final content = _commentController.text.trim();
    if (content.isEmpty) return;

    AuthGuard.run(context, onAuthenticated: () async {
      try {
        await SupabaseService().createReelComment(
          reelId: widget.reelId,
          content: content,
          parentId: parentId,
        );

        // Notify mentioned users (best effort — never breaks the comment)
        try {
          final myProfile = await SupabaseService().getProfile(
            SupabaseService().currentUser!.id,
          );
          final myUsername = myProfile?['username'] as String?;
          await SupabaseService().notifyMentions(
            actorId: SupabaseService().currentUser!.id,
            text: content,
            mentionedIn: myUsername != null
                ? '@$myUsername mentioned you in a comment'
                : 'mentioned you in a comment',
            contextData: {
              'actor_id': SupabaseService().currentUser!.id,
              'reel_id': widget.reelId,
              'parent_id': parentId,
            },
          );
        } catch (_) {
          // Mention notifications are non-fatal
        }

        _commentController.clear();
        if (parentId != null) {
          setState(() => _replyingTo = null);
          _replyControllers.remove(parentId)?.dispose();
        }
        _loadComments();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to add comment'),
              backgroundColor: SparrowColors.error,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    }, actionName: 'comment');
  }

  void _onFlutter() {
    if (_reel == null) return;
    final isLiked = _getIsLiked();
    AuthGuard.run(context, onAuthenticated: () async {
      try {
        final currentUserId = SupabaseService().currentUser!.id;
        final ownerId = _reel!['user_id'] as String?;
        if (isLiked) {
          await SupabaseService().client
              .from('reel_likes')
              .delete()
              .eq('reel_id', widget.reelId)
              .eq('user_id', currentUserId);
        } else {
          await SupabaseService().client.from('reel_likes').insert({
            'reel_id': widget.reelId,
            'user_id': currentUserId,
            'created_at': DateTime.now().toIso8601String(),
          });

          // Notify the reel owner (skip self-flutters)
          if (ownerId != null && ownerId != currentUserId) {
            try {
              final myProfile = await SupabaseService().getProfile(currentUserId);
              final myUsername = myProfile?['username'] as String?;
              if (myUsername != null) {
                await SupabaseService().createNotification(
                  targetUserId: ownerId,
                  type: 'reel_like',
                  title: '@$myUsername',
                  body: 'fluttered your reel',
                  data: {'actor_id': currentUserId, 'reel_id': widget.reelId},
                );
              }
            } catch (_) {
              // Notification is best effort
            }
          }
        }
        setState(() {
          final fluttersCount = relationCount(
            _reel!['likes'] ?? _reel!['flutters'],
          );
          _reel!['likes'] = {'count': isLiked ? fluttersCount - 1 : fluttersCount + 1};
          _reel!['is_liked'] = !isLiked
              ? [
                  {'user_id': SupabaseService().currentUser!.id}
                ]
              : [];
        });
      } catch (e) {
        setState(() {});
      }
    }, actionName: 'flutter');
  }

  void _onSave() {
    AuthGuard.run(context, onAuthenticated: () async {
      final userId = SupabaseService().currentUser?.id;
      if (userId == null) return;

      try {
        if (_isSaved) {
          await SupabaseService().client
              .from(SparrowConstants.tableSavedChirps)
              .delete()
              .eq('user_id', userId)
              .eq('reel_id', widget.reelId);
        } else {
          await SupabaseService().client.from(SparrowConstants.tableSavedChirps).upsert({
            'user_id': userId,
            'reel_id': widget.reelId,
            'created_at': DateTime.now().toIso8601String(),
          }, onConflict: 'user_id,reel_id');
        }
        if (mounted) {
          setState(() => _isSaved = !_isSaved);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(_isSaved ? 'Reel saved' : 'Reel unsaved'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Failed to update saved reel'),
              backgroundColor: SparrowColors.error,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    }, actionName: 'save');
  }

  void _onShare() {
    AuthGuard.run(context, onAuthenticated: () {
      unawaited(_playback.runOverlay<void>(
        () => ShareSheet.show(
          context,
          link: 'sparrow://reel/${widget.reelId}',
          caption: _reel?['caption'] as String?,
          shareText: 'Check out this reel',
        ),
      ));
    }, actionName: 'share');
  }

  /// Opens the dedicated audio result page when this Reel uses a library
  /// asset, otherwise falls back to the simple music details dialog. Playback
  /// stays paused for as long as either surface is open.
  Future<void> _openMusic(String title, String? artist) async {
    final assetId = _reel?['audio_asset_id'];
    if (assetId is String && assetId.isNotEmpty) {
      await _playback.runOverlay(
        () => context.push(searchResultPath(SearchResultKind.audio, assetId)),
      );
      return;
    }
    await _showMusicDetails(title, artist);
  }

  Future<void> _showMusicDetails(String title, String? artist) async {
    await _playback.runOverlay(
      () => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: SparrowColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
          ),
          title: const Text('Music'),
          content: Text('$title${artist != null ? ' — $artist' : ''}'),
        ),
      ),
    );
  }

  int _getFluttersCount() =>
      relationCount(_reel?['likes'] ?? _reel?['flutters']);

  int _getCommentsCount() {
    final count = relationCount(_reel?['comments']);
    if (_reel?['comments'] != null) return count;
    return _topLevelComments.length +
        _repliesByParent.values.expand((r) => r).length;
  }

  bool _getIsLiked() {
    final isLiked = _reel?['is_liked'];
    if (isLiked is List) {
      return isLiked.isNotEmpty;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: CircularProgressIndicator(color: SparrowColors.primary)),
      );
    }

    if (_reel == null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Text('Reel not found', style: TextStyle(color: SparrowColors.textSecondary)),
        ),
      );
    }

    final profile = _reel!['profiles'] as Map<String, dynamic>?;
    final caption = _reel!['caption'] as String?;
    final accessibleLabel = reelAccessibleLabel(
      description: _reel!['accessibility_description'] as String?,
      caption: caption,
    );
    final musicTitle = _reel!['music_title'] as String?;
    final musicArtist = _reel!['music_artist'] as String?;
    final fluttersCount = _getFluttersCount();
    final commentsCount = _getCommentsCount();
    final isLiked = _getIsLiked();
    final videoController = _playback.videoController;

    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: _togglePlayPause,
        onDoubleTap: _onFlutter,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Video player
            if (videoController != null && _playback.isInitialized)
              Center(
                child: AspectRatio(
                  aspectRatio: _playback.aspectRatio,
                  child: Semantics(
                    label: accessibleLabel,
                    image: true,
                    child: VideoPlayer(videoController),
                  ),
                ),
              )
            else if (_playback.hasVideoError)
              const Center(child: Icon(Icons.videocam_off_outlined, color: Colors.white70, size: 42))
            else
              Center(child: CircularProgressIndicator(color: SparrowColors.primary)),

            Positioned(
              top: 56,
              right: 16,
              child: SafeArea(
                child: Semantics(
                  button: true,
                  label: '${_playback.playbackSpeed}x playback speed. Tap to change speed.',
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(20),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: _cyclePlaybackSpeed,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Text(
                          '${_playback.playbackSpeed}×',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            if (_playback.hasAudioError)
              Positioned(
                top: 56,
                left: 16,
                child: SafeArea(
                  child: Tooltip(
                    message: 'Attached sound unavailable. Playing original video audio.',
                    child: Semantics(
                      label: 'Attached sound unavailable. Playing original video audio.',
                      child: Icon(Icons.music_off_outlined, color: Colors.white70),
                    ),
                  ),
                ),
              ),

            // Gradient overlay at bottom
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Container(
                height: 300,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.8),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),

            // Play/pause indicator
            if (!_playback.isInitialized || !_playback.isPlaying)
              Center(
                child: Container(
                  width: 80,
                  height: 80,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.5),
                    shape: BoxShape.circle,
                  ),
                  child: SvgPicture.asset(
                    _playback.isPlaying
                        ? 'assets/icons/pause.svg'
                        : 'assets/icons/play.svg',
                    width: 40,
                    height: 40,
                    colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                  ),
                ),
              ),

            // Top controls
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        icon: SvgPicture.asset(
                          'assets/icons/arrow_back.svg',
                          width: 26,
                          height: 26,
                          colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                        ),
                        onPressed: _exitReelDetail,
                      ),
                      IconButton(
                        icon: SvgPicture.asset(
                          'assets/icons/more_vert.svg',
                          width: 26,
                          height: 26,
                          colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                        ),
                        onPressed: _showReelOptions,
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Right side actions
            Positioned(
              right: 16,
              bottom: 120,
              child: Column(
                children: [
                  _ActionButton(
                    iconAsset: 'assets/icons/heart.svg',
                    activeIconAsset: 'assets/icons/heart_filled.svg',
                    label: _formatCount(fluttersCount),
                    isActive: isLiked,
                    activeColor: SparrowColors.error,
                    onTap: _onFlutter,
                  ),
                  const SizedBox(height: 24),
                  _ActionButton(
                    iconAsset: 'assets/icons/comment.svg',
                    label: _formatCount(commentsCount),
                    onTap: _focusCommentInput,
                  ),
                  const SizedBox(height: 24),
                  _ActionButton(
                    iconAsset: 'assets/icons/send.svg',
                    label: '',
                    onTap: _onShare,
                  ),
                  const SizedBox(height: 24),
                  GestureDetector(
                    onTap: _toggleRepost,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _isReposted ? Icons.repeat : Icons.repeat_outlined,
                          size: 28,
                          color: _isReposted ? SparrowColors.primary : Colors.white,
                        ),
                        if (_repostCount > 0) ...[
                          const SizedBox(height: 4),
                          Text(
                            '${_repostCount}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  _ActionButton(
                    iconAsset: 'assets/icons/bookmark.svg',
                    activeIconAsset: 'assets/icons/bookmark_filled.svg',
                    label: '',
                    isActive: _isSaved,
                    onTap: _onSave,
                  ),
                  const SizedBox(height: 24),
                  if (musicTitle != null)
                    _MusicButton(
                      musicTitle: musicTitle,
                      musicArtist: musicArtist,
                      onTap: () => unawaited(
                        _openMusic(musicTitle, musicArtist),
                      ),
                    ),
                ],
              ),
            ),

            // Left side - profile and caption
            Positioned(
              left: 16,
              right: 100,
              bottom: 32,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Profile row
                  GestureDetector(
                    onTap: () {
                      if (profile?['username'] != null) {
                        context.push('/user/${profile!['username']}');
                      }
                    },
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 18,
                          backgroundColor: SparrowColors.surfaceVariant,
                          backgroundImage: profile?['avatar_url'] != null
                              ? CachedNetworkImageProvider(profile!['avatar_url'])
                              : null,
                          child: profile?['avatar_url'] == null
                              ? Text(
                                  profile?['username']?[0]?.toUpperCase() ?? '?',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                )
                              : null,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                profile?['display_name'] ?? profile?['username'] ?? 'Unknown',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (musicTitle != null)
                                GestureDetector(
                                  onTap: () => unawaited(
                                    _openMusic(musicTitle, musicArtist),
                                  ),
                                  child: Row(
                                    children: [
                                      SvgPicture.asset(
                                        'assets/icons/music.svg',
                                        width: 12,
                                        height: 12,
                                        colorFilter: ColorFilter.mode(Colors.white.withValues(alpha: 0.8), BlendMode.srcIn),
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          '$musicTitle${musicArtist != null ? ' - $musicArtist' : ''}',
                                          style: TextStyle(
                                            color: Colors.white.withValues(alpha: 0.8),
                                            fontSize: 12,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  // Caption
                  if (caption != null && caption.isNotEmpty)
                    Text(
                      caption,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        height: 1.4,
                      ),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),

            // Comments panel (bottom sheet style)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: _buildCommentsPanel(),
            ),
          ],
        ),
      ),
    );
  }

  bool get _isOwner {
    final currentUserId = SupabaseService().currentUser?.id;
    return currentUserId != null && _reel?['user_id'] == currentUserId;
  }

  Future<void> _showReelOptions() async {
    await _playback.runOverlay(
      () => showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (context) => Container(
          constraints: const BoxConstraints(maxHeight: 400),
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
                ListTile(
                  leading: SvgPicture.asset('assets/icons/flag.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
                  title: const Text('Report'),
                  onTap: () {
                    Navigator.of(context).pop();
                    _openReport();
                  },
                ),
                ListTile(
                  leading: SvgPicture.asset('assets/icons/bookmark.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
                  title: const Text('Add to collection'),
                  onTap: () {
                    Navigator.of(context).pop();
                    unawaited(_showAddToCollectionDialog(itemType: 'reel'));
                  },
                ),
                if (_isOwner)
                  ListTile(
                    leading: SvgPicture.asset(
                      'assets/icons/delete.svg',
                      width: 24,
                      height: 24,
                      colorFilter: ColorFilter.mode(SparrowColors.error, BlendMode.srcIn),
                    ),
                    title: Text(
                      'Delete reel',
                      style: TextStyle(color: SparrowColors.error),
                    ),
                    onTap: () {
                      Navigator.of(context).pop();
                      unawaited(_confirmDeleteReel());
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Add to collection
  // ---------------------------------------------------------------------------

  Future<void> _showAddToCollectionDialog({required String itemType}) async {
    await _playback.runOverlay(
      () => showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (context) => Container(
          decoration: BoxDecoration(
            color: SparrowColors.surface,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(SparrowConstants.borderRadiusXLarge),
            ),
          ),
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: SparrowColors.divider,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const Text(
                'Save to collection',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: SparrowColors.textPrimary,
                ),
              ),
              const SizedBox(height: 16),
              if (_collections.isEmpty) ...[
                const Text(
                  'No collections yet. Create one from your profile.',
                  style: TextStyle(
                    fontSize: 14,
                    color: SparrowColors.textTertiary,
                  ),
                ),
                const SizedBox(height: 16),
                ListTile(
                  leading: const Icon(
                    Icons.add,
                    color: SparrowColors.primary,
                    size: 20,
                  ),
                  title: const Text('New Collection'),
                  onTap: () {
                    Navigator.pop(context);
                    unawaited(_showCreateCollectionDialog());
                  },
                ),
              ] else ...[
                ..._collections.map((collection) {
                  return ListTile(
                    leading: const Icon(
                      Icons.bookmark,
                      color: SparrowColors.textSecondary,
                      size: 22,
                    ),
                    title: Text(
                      collection['name'] ?? 'Collection',
                      style: TextStyle(
                        color: SparrowColors.textPrimary,
                        fontSize: 15,
                      ),
                    ),
                    onTap: () async {
                      Navigator.pop(context);
                      await SupabaseService().addToCollection(
                        collectionId: collection['id'] as String,
                        chirpId: itemType == 'chirp' ? widget.reelId : null,
                        reelId: itemType == 'reel' ? widget.reelId : null,
                      );
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Saved to collection'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      }
                    },
                  );
                }).toList(),
                const Divider(color: SparrowColors.divider),
                ListTile(
                  leading: const Icon(
                    Icons.add,
                    color: SparrowColors.primary,
                    size: 20,
                  ),
                  title: const Text('New Collection'),
                  onTap: () {
                    Navigator.pop(context);
                    unawaited(_showCreateCollectionDialog());
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // Show a create-collection dialog (reused from profile screen pattern)
  Future<void> _showCreateCollectionDialog() async {
    final controller = TextEditingController();
    try {
      await _playback.runOverlay(
        () => showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            backgroundColor: SparrowColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
            ),
            title: const Text('New Collection'),
            content: TextField(
              controller: controller,
              autofocus: true,
              style: const TextStyle(color: SparrowColors.textPrimary),
              decoration: InputDecoration(
                hintText: 'Collection name',
                hintStyle: TextStyle(color: SparrowColors.textTertiary),
                border: const UnderlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () async {
                  final name = controller.text.trim();
                  if (name.isEmpty) return;
                  Navigator.pop(context);
                  final id = await SupabaseService().createCollection(name);
                  if (id != null && mounted) {
                    setState(() {
                      _collections.insert(0, {
                        'id': id,
                        'name': name,
                        'user_id': SupabaseService().currentUser?.id,
                        'created_at': DateTime.now().toIso8601String(),
                      });
                    });
                  }
                },
                child: const Text('Create'),
              ),
            ],
          ),
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  Future<void> _confirmDeleteReel() async {
    await _playback.runOverlay(
      () => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: SparrowColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
          ),
          title: const Text('Delete reel?'),
          content: const Text(
            'This cannot be undone. Flutters and comments on the reel will be removed.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                _onDeleteReel();
              },
              child: Text(
                'Delete',
                style: TextStyle(color: SparrowColors.error),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _onDeleteReel() async {
    AuthGuard.run(context, onAuthenticated: () async {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null || _reel == null) return;
      try {
        await SupabaseService().client
            .from(SparrowConstants.tableReels)
            .delete()
            .eq('id', widget.reelId)
            .eq('user_id', currentUserId);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Reel deleted'), behavior: SnackBarBehavior.floating),
          );
          _exitReelDetail();
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Failed to delete reel'),
              backgroundColor: SparrowColors.error,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    }, actionName: 'delete');
  }

  Widget _buildCommentsPanel() {
    final visibleComments = filterComments(
      _topLevelComments,
      query: _commentSearchController.text,
    );
    return Container(
      height: 350,
      decoration: BoxDecoration(
        color: SparrowColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(SparrowConstants.borderRadiusXLarge)),
      ),
      child: Column(
        children: [
          // Handle
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(top: 12, bottom: 8),
            decoration: BoxDecoration(
              color: SparrowColors.divider,
              borderRadius: BorderRadius.circular(2),
            ),
          ),

          // Comments header
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text(
                  'Comments',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${_getCommentsCount()}',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: SparrowColors.textSecondary,
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<String>(
                  tooltip: 'Sort comments',
                  initialValue: _commentSortMode,
                  onSelected: (mode) {
                    setState(() {
                      _commentSortMode = mode;
                      sortComments(
                        _topLevelComments,
                        mode: mode,
                        likeCounts: _commentLikeCounts,
                      );
                    });
                    AppPreferencesService().setCommentSortMode(mode);
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'newest', child: Text('Newest first')),
                    PopupMenuItem(value: 'top', child: Text('Top liked')),
                    PopupMenuItem(value: 'oldest', child: Text('Oldest first')),
                  ],
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        switch (_commentSortMode) {
                          'top' => 'Top liked',
                          'oldest' => 'Oldest',
                          _ => 'Newest',
                        },
                        style: TextStyle(color: SparrowColors.textSecondary, fontSize: 12),
                      ),
                      const Icon(Icons.expand_more, size: 18),
                    ],
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon: SvgPicture.asset(
                    'assets/icons/keyboard_arrow_down.svg',
                    width: 28,
                    height: 28,
                    colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
                  ),
                  onPressed: () => context.pop(),
                ),
              ],
            ),
          ),

          const Divider(height: 1, color: SparrowColors.divider),
          if (_topLevelComments.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
              child: TextField(
                controller: _commentSearchController,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Search comments or people',
                  prefixIcon: const SparrowIcon('search', size: 20),
                  suffixIcon: _commentSearchController.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear comment search',
                          onPressed: () {
                            _commentSearchController.clear();
                            setState(() {});
                          },
                          icon: const SparrowIcon('close', size: 18),
                        ),
                  isDense: true,
                  filled: true,
                  fillColor: SparrowColors.surfaceVariant,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),

          // Comments list
          Expanded(
            child: _isLoadingComments
                ? Center(child: CircularProgressIndicator(color: SparrowColors.primary))
                : _topLevelComments.isEmpty
                    ? Center(
                        child: Text(
                          'No comments yet',
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: SparrowColors.textSecondary,
                          ),
                        ),
                      )
                    : visibleComments.isEmpty
                        ? Center(
                            child: Text(
                              'No comments match your search',
                              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: SparrowColors.textSecondary,
                              ),
                            ),
                          )
                        : ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: visibleComments.length,
                        itemBuilder: (context, index) {
                          final comment = visibleComments[index];
                          final commentProfile = comment['profiles'] as Map<String, dynamic>?;
                          return _buildComment(comment, commentProfile);
                        },
                      ),
          ),

          // Comment input
          _buildCommentInput(),
        ],
      ),
    );
  }

  Widget _buildComment(Map<String, dynamic> comment, Map<String, dynamic>? profile,
      {bool isReply = false}) {
    final content = comment['content'] as String?;
    final createdAt = comment['created_at'] as String?;
    final commentId = comment['id'] as String?;
    final isReplyingToThis = _replyingTo == commentId;
    final replyController = _replyControllers[commentId ?? ''];

    return Padding(
      padding: EdgeInsets.only(
        bottom: 12,
        left: isReply ? 56 : 0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onTap: () {
                  if (profile?['username'] != null) {
                    context.push('/user/${profile!['username']}');
                  }
                },
                child: CircleAvatar(
                  radius: 16,
                  backgroundColor: SparrowColors.surfaceVariant,
                  backgroundImage: profile?['avatar_url'] != null
                      ? CachedNetworkImageProvider(profile!['avatar_url'])
                      : null,
                  child: profile?['avatar_url'] == null
                      ? Text(
                          profile?['username']?[0]?.toUpperCase() ?? '?',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 11),
                        )
                      : null,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        GestureDetector(
                          onTap: () {
                            if (profile?['username'] != null) {
                              context.push('/user/${profile!['username']}');
                            }
                          },
                          child: Text(
                            profile?['username'] ?? 'Unknown',
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (createdAt != null)
                          Text(
                            _formatTimestamp(createdAt),
                            style: TextStyle(color: SparrowColors.textTertiary, fontSize: 11),
                          ),
                        if (_commentPinnedStatus[commentId ?? ''] == true) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                            decoration: BoxDecoration(
                              color: SparrowColors.primary.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: SparrowColors.primary, width: 0.5),
                            ),
                            child: const Text(
                              'Pinned',
                              style: TextStyle(
                                color: SparrowColors.primary,
                                fontSize: 9,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                        const Spacer(),
                        GestureDetector(
                          onTap: () {
                            final id = commentId;
                            if (id == null) return;
                            setState(() {
                              _replyingTo = id;
                              _replyControllers.putIfAbsent(id, () => TextEditingController());
                            });
                          },
                          child: Text(
                            'Reply',
                            style: TextStyle(
                              color: SparrowColors.primary,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: () {
                            final id = commentId;
                            if (id == null) return;
                            _showEmojiPicker(id);
                          },
                          child: const Text(
                            '😀',
                            style: TextStyle(fontSize: 14),
                          ),
                        ),
                        const SizedBox(width: 12),
                        GestureDetector(
                          onTap: () {
                            final id = commentId;
                            if (id == null) return;
                            _toggleCommentLike(id);
                          },
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SvgPicture.asset(
                                _commentLikeStatus[commentId ?? ''] == true
                                    ? 'assets/icons/heart_filled.svg'
                                    : 'assets/icons/heart.svg',
                                width: 16,
                                height: 16,
                                colorFilter: ColorFilter.mode(
                                  _commentLikeStatus[commentId ?? ''] == true
                                      ? SparrowColors.error
                                      : SparrowColors.textSecondary,
                                  BlendMode.srcIn,
                                ),
                              ),
                              if ((_commentLikeCounts[commentId ?? ''] ?? 0) > 0) ...[
                                const SizedBox(width: 4),
                                Text(
                                  '${_commentLikeCounts[commentId ?? ''] ?? 0}',
                                  style: TextStyle(
                                    color: SparrowColors.textSecondary,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        // Pin toggle — only for comment author or reel owner
                        if (_canPinComment(comment)) ...[
                          const SizedBox(width: 12),
                          GestureDetector(
                            onTap: () {
                              final id = commentId;
                              if (id == null) return;
                              _toggleCommentPin(id);
                            },
                            child: Icon(
                              _commentPinnedStatus[commentId ?? ''] == true
                                  ? Icons.push_pin
                                  : Icons.push_pin_outlined,
                              size: 16,
                              color: _commentPinnedStatus[commentId ?? ''] == true
                                  ? SparrowColors.primary
                                  : SparrowColors.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    _buildCommentContent(content ?? ''),
                    const SizedBox(height: 6),
                    _buildCommentReactions(commentId ?? ''),
                  ],
                ),
              ),
            ],
          ),
          if (isReplyingToThis && commentId != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: SparrowColors.surfaceVariant,
                borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 14,
                    backgroundColor: SparrowColors.surfaceVariant,
                    backgroundImage: SupabaseService().currentUser?.userMetadata?['avatar_url'] != null
                        ? CachedNetworkImageProvider(
                            SupabaseService().currentUser!.userMetadata!['avatar_url'])
                        : null,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: replyController,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'Reply...',
                        hintStyle: TextStyle(color: SparrowColors.textTertiary, fontSize: 13),
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                      ),
                      onSubmitted: (_) => _addComment(parentId: commentId),
                    ),
                  ),
                  IconButton(
                    icon: SvgPicture.asset(
                      'assets/icons/send.svg',
                      width: 20,
                      height: 20,
                      colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                    ),
                    onPressed: () => _addComment(parentId: commentId),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                  IconButton(
                    icon: const SparrowIcon('close', size: 20, color: SparrowColors.textTertiary),
                    onPressed: () {
                      setState(() {
                        _replyControllers[commentId]?.dispose();
                        _replyControllers.remove(commentId);
                        _replyingTo = null;
                      });
                    },
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ),
          ],
          // Nested replies
          if (commentId != null) ...[
            for (final reply in _repliesByParent[commentId] ?? [])
              _buildComment(
                reply,
                reply['profiles'] as Map<String, dynamic>?,
                isReply: true,
              ),
          ],
        ],
      ),
    );
  }

  void _focusCommentInput() {
    _commentFocusNode.requestFocus();
  }

  List<String> _relatedCommentSearches() {
    final reel = _reel;
    if (reel == null) return const [];
    final queries = <String>[];
    final audio = [reel['music_title'], reel['music_artist']]
        .whereType<String>()
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .join(' ');
    if (audio.isNotEmpty) queries.add(audio);
    final caption = reel['caption'] as String? ?? '';
    queries.addAll(RegExp(r'#([A-Za-z0-9_]+)')
        .allMatches(caption)
        .take(2)
        .map((match) => '#${match.group(1)}'));
    return queries.take(3).toList();
  }

  Widget _buildCommentInput() {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.94),
        border: Border(top: BorderSide(color: SparrowColors.divider)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CommentTypingIndicator(typers: _commentTypers),
          RelatedCommentSearches(queries: _relatedCommentSearches()),
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: SparrowColors.surfaceVariant,
                backgroundImage: SupabaseService().currentUser?.userMetadata?['avatar_url'] != null
                    ? CachedNetworkImageProvider(SupabaseService().currentUser!.userMetadata!['avatar_url'])
                    : null,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _commentController,
                  focusNode: _commentFocusNode,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    hintText: 'Add a comment...',
                    hintStyle: TextStyle(color: SparrowColors.textTertiary),
                    suffixIcon: IconButton(
                      tooltip: 'Choose a Microsoft emoji',
                      icon: const Icon(Icons.emoji_emotions_outlined, color: Colors.white),
                      onPressed: () async {
                        final inserted = await _playback.runOverlay(
                          () => insertAnimatedEmojiIntoController(
                            context,
                            _commentController,
                          ),
                        );
                        if (inserted && mounted) {
                          setState(() {});
                          _onCommentTextChanged(_commentController.text);
                        }
                      },
                    ),
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.zero,
                  ),
                  onChanged: _onCommentTextChanged,
                  onSubmitted: (_) => _addComment(),
                ),
              ),
              IconButton(
                icon: SvgPicture.asset(
                  'assets/icons/send.svg',
                  width: 24,
                  height: 24,
                  colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                ),
                onPressed: _addComment,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Render Unicode emoji through the Microsoft animated set and preserve mentions.
  Widget _buildCommentContent(String content) {
    final mentionRegex = RegExp(r'@(\w[\w\.]*)');
    final matches = mentionRegex.allMatches(content);
    final spans = <InlineSpan>[];
    final bodyStyle = const TextStyle(color: Colors.white, fontSize: 14);
    var lastIndex = 0;

    for (final match in matches) {
      if (match.start > lastIndex) {
        spans.addAll(buildAnimatedEmojiSpans(
          content.substring(lastIndex, match.start),
          style: bodyStyle,
          emojiSize: 20,
        ));
      }
      final username = match.group(1)!;
      spans.add(TextSpan(
        text: match.group(0),
        style: bodyStyle.copyWith(
          color: SparrowColors.primary,
          fontWeight: FontWeight.w600,
        ),
        recognizer: TapGestureRecognizer()
          ..onTap = () => context.push('/user/$username'),
      ));
      lastIndex = match.end;
    }
    if (lastIndex < content.length || spans.isEmpty) {
      spans.addAll(buildAnimatedEmojiSpans(
        content.substring(lastIndex),
        style: bodyStyle,
        emojiSize: 20,
      ));
    }
    return RichText(text: TextSpan(children: spans));
  }

  /// Reaction chips for a comment: one chip per emoji, highlighted when the
  /// current user reacted. Tapping a chip toggles that reaction.
  Widget _buildCommentReactions(String commentId) {
    final reactions = _commentReactions[commentId] ?? {};
    final userReaction = _commentUserReaction[commentId];

    if (reactions.isEmpty) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: reactions.entries.map((entry) {
          final emoji = entry.key;
          final count = entry.value;
          final selected = userReaction == emoji;
          return GestureDetector(
            onTap: () => _toggleCommentReaction(commentId, emoji),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: selected
                    ? SparrowColors.primary.withValues(alpha: 0.2)
                    : SparrowColors.surfaceVariant,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: selected ? SparrowColors.primary : SparrowColors.border,
                  width: selected ? 1.5 : 0.5,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedEmojiInline(glyph: emoji, size: 18),
                  if (count > 1) ...[
                    const SizedBox(width: 4),
                    Text(
                      '$count',
                      style: TextStyle(
                        color: selected ? SparrowColors.primary : SparrowColors.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  String _formatCount(int count) {
    if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}K';
    return count.toString();
  }

  String _formatTimestamp(String timestamp) {
    try {
      final dateTime = DateTime.parse(timestamp);
      return timeago.format(dateTime, locale: 'en_short');
    } catch (e) {
      return '';
    }
  }
}

class _ActionButton extends StatelessWidget {
  final String iconAsset;
  final String? activeIconAsset;
  final String label;
  final bool isActive;
  final Color activeColor;
  final VoidCallback onTap;

  const _ActionButton({
    required this.iconAsset,
    this.activeIconAsset,
    required this.label,
    this.isActive = false,
    this.activeColor = Colors.white,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final asset = isActive && activeIconAsset != null
        ? activeIconAsset!
        : iconAsset;
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.3),
              shape: BoxShape.circle,
            ),
            child: SvgPicture.asset(
              asset,
              width: 28,
              height: 28,
              colorFilter: ColorFilter.mode(
                isActive ? activeColor : Colors.white,
                BlendMode.srcIn,
              ),
            ),
          ),
          if (label.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MusicButton extends StatelessWidget {
  final String musicTitle;
  final String? musicArtist;
  final VoidCallback onTap;

  const _MusicButton({
    required this.musicTitle,
    required this.onTap,
    this.musicArtist,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset(
              'assets/icons/music.svg',
              width: 18,
              height: 18,
              colorFilter: ColorFilter.mode(SparrowColors.primary, BlendMode.srcIn),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    musicTitle,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (musicArtist != null)
                    Text(
                      musicArtist!,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.7),
                        fontSize: 10,
                      ),
                      overflow: TextOverflow.ellipsis,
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
