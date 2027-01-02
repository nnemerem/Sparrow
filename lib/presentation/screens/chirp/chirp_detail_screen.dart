import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:sparrow/presentation/components/flutters_list_sheet.dart';
import 'package:sparrow/presentation/components/share_sheet.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:video_player/video_player.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/animated_emoji.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/utils/caption_links.dart';
import 'package:sparrow/core/utils/post_audience.dart';
import 'package:sparrow/core/utils/schema_drift.dart';
import 'package:sparrow/core/utils/search_results.dart';
import 'package:sparrow/core/utils/post_tags.dart';
import 'package:sparrow/presentation/components/manage_tags_sheet.dart';
import 'package:sparrow/presentation/components/sparrow_media_image.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/services/media_video_service.dart';
import 'package:sparrow/core/utils/auth_guard.dart';
import 'package:sparrow/core/utils/comment_sort.dart';
import 'package:sparrow/core/utils/comment_filter.dart';
import 'package:sparrow/core/utils/relation_count.dart';
import 'package:sparrow/core/utils/user_like_filter.dart';
import 'package:sparrow/core/services/app_preferences_service.dart';
import 'package:sparrow/presentation/components/comment_tools.dart';
import 'package:sparrow/presentation/components/animated_emoji_picker.dart';
import 'package:sparrow/presentation/screens/moderation/report_screen.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class ChirpDetailScreen extends StatefulWidget {
  final String chirpId;

  const ChirpDetailScreen({super.key, required this.chirpId});

  @override
  State<ChirpDetailScreen> createState() => _ChirpDetailScreenState();
}

class _ChirpDetailScreenState extends State<ChirpDetailScreen> {
  Map<String, dynamic>? _chirp;
  List<Map<String, dynamic>> _topLevelComments = [];
  Map<String, List<Map<String, dynamic>>> _repliesByParent = {};
  List<Map<String, dynamic>> _collections = [];
  Map<String, bool> _commentLikeStatus = {};   // commentId -> isLiked
  Map<String, int> _commentLikeCounts = {};    // commentId -> flutter count
  Map<String, bool> _commentPinnedStatus = {}; // commentId -> isPinned
  Map<String, Map<String, int>> _commentReactions = {}; // commentId -> emoji -> count
  Map<String, String?> _commentUserReaction = {}; // commentId -> user's emoji (or null)
  bool _isReposted = false;
  int _repostCount = 0;
  bool _isLoading = true;
  bool _isLoadingComments = false;
  bool _isSaved = false;
  final TextEditingController _commentController = TextEditingController();
  final TextEditingController _commentSearchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  bool _showAllComments = false;
  String _commentSortMode = 'newest';
  String? _replyingTo; // comment id whose reply input is open
  final Map<String, TextEditingController> _replyControllers = {};
  StreamSubscription<List<Map<String, dynamic>>>? _commentTypingSubscription;
  Timer? _commentTypingTimer;
  DateTime? _lastCommentTypingPublished;
  List<Map<String, dynamic>> _commentTypers = [];

  @override
  void initState() {
    super.initState();
    _commentSortMode = AppPreferencesService().commentSortMode;
    _loadPost();
    _loadComments();
    _loadCollections();
    _loadReposts();
    _loadCommentReactions();
    _subscribeToCommentTyping();
  }

  void _subscribeToCommentTyping() {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;
    _commentTypingSubscription = SupabaseService().client
        .from(SparrowConstants.tableCommentTypingIndicators)
        .stream(primaryKey: ['content_type', 'content_id', 'user_id'])
        .eq('content_id', widget.chirpId)
        .listen((rows) {
      if (!mounted) return;
      setState(() {
        _commentTypers = rows.where((row) =>
          row['content_type'] == 'chirp' &&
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
      service.setCommentTyping(contentType: 'chirp', contentId: widget.chirpId, isTyping: false)
          .catchError((_) {});
      _lastCommentTypingPublished = null;
      return;
    }
    final now = DateTime.now();
    if (_lastCommentTypingPublished == null ||
        now.difference(_lastCommentTypingPublished!) > const Duration(seconds: 1)) {
      _lastCommentTypingPublished = now;
      service.setCommentTyping(contentType: 'chirp', contentId: widget.chirpId, isTyping: true)
          .catchError((_) {});
    }
    _commentTypingTimer = Timer(const Duration(seconds: 4), () {
      service.setCommentTyping(contentType: 'chirp', contentId: widget.chirpId, isTyping: false)
          .catchError((_) {});
      _lastCommentTypingPublished = null;
    });
  }

  Future<void> _stopCommentTyping() async {
    _commentTypingTimer?.cancel();
    _lastCommentTypingPublished = null;
    try {
      await SupabaseService().setCommentTyping(
        contentType: 'chirp', contentId: widget.chirpId, isTyping: false,
      );
    } catch (_) {}
  }

  Future<void> _loadReposts() async {
    try {
      final results = await Future.wait([
        SupabaseService().isPostReposted(widget.chirpId),
        SupabaseService().getPostRepostCount(widget.chirpId),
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

  /// Toggle rechirp on this chirp.
  Future<void> _toggleRepost() async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    final currentlyReposted = _isReposted;
    final currentCount = _repostCount;

    // Optimistic update
    setState(() {
      _isReposted = !currentlyReposted;
      _repostCount = currentlyReposted
          ? (currentCount - 1).clamp(0, 1000000)
          : currentCount + 1;
    });

    try {
      if (currentlyReposted) {
        await SupabaseService().unrepostPost(widget.chirpId);
      } else {
        await SupabaseService().repostPost(widget.chirpId);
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
    _commentTypingTimer?.cancel();
    _commentTypingSubscription?.cancel();
    _stopCommentTyping();
    _commentController.dispose();
    _commentSearchController.dispose();
    _scrollController.dispose();
    for (final c in _replyControllers.values) c.dispose();
    _disposeCaptionRecognizers();
    super.dispose();
  }

  /// Recognizers for the tappable hashtags and mentions in the post caption.
  /// Rebuilt with every caption and disposed before being replaced.
  final List<TapGestureRecognizer> _captionRecognizers = [];

  void _disposeCaptionRecognizers() {
    for (final recognizer in _captionRecognizers) {
      recognizer.dispose();
    }
    _captionRecognizers.clear();
  }

  /// Caption spans where `#hashtag` opens the dedicated hashtag page and
  /// `@mention` opens the mentioned profile.
  List<InlineSpan> _captionLinkSpans(String caption) {
    _disposeCaptionRecognizers();
    final spans = <InlineSpan>[];
    for (final segment in captionSegments(caption)) {
      switch (segment.kind) {
        case CaptionSegmentKind.text:
          spans.add(TextSpan(text: segment.text));
        case CaptionSegmentKind.hashtag:
          final recognizer = TapGestureRecognizer()
            ..onTap = () => context.push(
                  searchResultPath(
                    SearchResultKind.hashtag,
                    normalizeHashtag(segment.value),
                  ),
                );
          _captionRecognizers.add(recognizer);
          spans.add(TextSpan(
            text: segment.text,
            recognizer: recognizer,
            style: const TextStyle(color: SparrowColors.primary),
          ));
        case CaptionSegmentKind.mention:
          final recognizer = TapGestureRecognizer()
            ..onTap = () =>
                context.push('/user/${segment.value.toLowerCase()}');
          _captionRecognizers.add(recognizer);
          spans.add(TextSpan(
            text: segment.text,
            recognizer: recognizer,
            style: const TextStyle(color: SparrowColors.primary),
          ));
      }
    }
    return spans;
  }

  /// Reads the post, dropping the people-tag embed when the deployed
  /// database predates `post_tags`.
  Future<Map<String, dynamic>> _fetchPost() async {
    const baseColumns = '''
            *,
            profiles:user_id (id, username, display_name, avatar_url),
            flutters:post_likes (count),
            comments:post_comments (count),
            is_liked:post_likes (user_id)
          ''';
    const tagColumns = '''
            , post_tags (user_id, profiles:user_id (username, display_name, avatar_url))
          ''';
    try {
      return await SupabaseService()
          .client
          .from(SparrowConstants.tableChirps)
          .select('$baseColumns$tagColumns')
          .eq('id', widget.chirpId)
          .single();
    } on Object catch (error) {
      if (!isMissingSchemaError(error)) rethrow;
      return SupabaseService()
          .client
          .from(SparrowConstants.tableChirps)
          .select(baseColumns)
          .eq('id', widget.chirpId)
          .single();
    }
  }

  Future<void> _loadPost() async {
    try {
      final response = await _fetchPost();

      final post = Map<String, dynamic>.from(response);
      final currentUserId = SupabaseService().currentUser?.id;
      post['is_liked'] = filterLikesForUser(
        post['is_liked'],
        userId: currentUserId,
      );

      if (mounted) {
        setState(() {
          _chirp = post;
          _isLoading = false;
        });
        _loadSavedState();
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
          .select('post_id')
          .eq('user_id', userId)
          .eq('post_id', widget.chirpId);

      if (mounted) {
        setState(() => _isSaved = (response as List).isNotEmpty);
      }
    } catch (e) {
      // Best effort
    }
  }

  Future<void> _loadComments() async {
    setState(() => _isLoadingComments = true);

    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableChirpComments)
          .select('''
            *,
            profiles:user_id (id, username, display_name, avatar_url)
          ''')
          .eq('post_id', widget.chirpId)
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
      sortComments(topLevel, mode: _commentSortMode, likeCounts: _commentLikeCounts);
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

    // Collect all comment ids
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
        final fluttered = await SupabaseService().isPostCommentLiked(id);
        final count = await SupabaseService().getPostCommentLikesCount(id);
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
        sortComments(_topLevelComments, mode: _commentSortMode, likeCounts: _commentLikeCounts);
      });
    }
  }

  /// Toggle flutter on a chirp comment.
  Future<void> _toggleCommentLike(String commentId) async {
    final currentlyFluttered = _commentLikeStatus[commentId] == true;
    final currentCount = _commentLikeCounts[commentId] ?? 0;

    // Optimistic update
    setState(() {
      _commentLikeStatus[commentId] = !currentlyFluttered;
      _commentLikeCounts[commentId] = currentlyFluttered
          ? (currentCount - 1).clamp(0, 1000000)
          : currentCount + 1;
      sortComments(_topLevelComments, mode: _commentSortMode, likeCounts: _commentLikeCounts);
    });

    try {
      if (currentlyFluttered) {
        await SupabaseService().unlikePostComment(commentId);
      } else {
        await SupabaseService().likePostComment(commentId);
      }
      // Refresh to get authoritative state
      _loadCommentLikes();
    } catch (e) {
      // Revert optimistic update on failure
      setState(() {
        _commentLikeStatus[commentId] = currentlyFluttered;
        _commentLikeCounts[commentId] = currentCount;
        sortComments(_topLevelComments, mode: _commentSortMode, likeCounts: _commentLikeCounts);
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
        final data = await SupabaseService().getPostCommentReactions(id);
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

    // Optimistic update
    if (currentUserReaction == emoji) {
      // User tapped their own reaction -> remove it
      reactions[emoji] = (reactions[emoji] ?? 1) - 1;
      if (reactions[emoji]! <= 0) reactions.remove(emoji);
      setState(() {
        _commentReactions[commentId] = reactions;
        _commentUserReaction[commentId] = null;
      });
      try {
        await SupabaseService().removePostCommentReaction(commentId);
        _loadCommentReactions();
      } catch (_) {
        setState(() {
          _commentUserReaction[commentId] = emoji;
          reactions[emoji] = (reactions[emoji] ?? 0) + 1;
          _commentReactions[commentId] = reactions;
        });
      }
    } else {
      // Replace with new emoji (one reaction per user per comment)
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
        await SupabaseService().addPostCommentReaction(commentId, emoji);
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
    final selected = await showAnimatedEmojiPicker(context);
    if (selected != null && mounted) {
      await _toggleCommentReaction(commentId, selected);
    }
  }

  /// Whether the current user can pin/unpin this comment
  /// (comment author or chirp owner).
  bool _canPinComment(Map<String, dynamic> comment) {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return false;
    final commentAuthorId = comment['user_id'] as String?;
    final postOwnerId = _chirp?['user_id'] as String?;
    return commentAuthorId == currentUserId || postOwnerId == currentUserId;
  }

  /// Toggle pin on a chirp comment.
  Future<void> _toggleCommentPin(String commentId) async {
    final currentlyPinned = _commentPinnedStatus[commentId] == true;

    // Optimistic update
    setState(() {
      _commentPinnedStatus[commentId] = !currentlyPinned;
    });

    try {
      if (currentlyPinned) {
        await SupabaseService().unpinPostComment(commentId, widget.chirpId);
      } else {
        await SupabaseService().pinPostComment(commentId, widget.chirpId);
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

  Future<void> _addComment({String? parentId}) async {
    await _stopCommentTyping();
    final content = _commentController.text.trim();
    if (content.isEmpty) return;

    AuthGuard.run(context, onAuthenticated: () async {
      try {
        await SupabaseService().createPostComment(
          chirpId: widget.chirpId,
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
              'post_id': widget.chirpId,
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
    if (_chirp == null) return;
    final isLiked = _getIsLiked();
    AuthGuard.run(context, onAuthenticated: () async {
      try {
        final currentUserId = SupabaseService().currentUser!.id;
        final ownerId = _chirp!['user_id'] as String?;

        if (isLiked) {
          await SupabaseService().client
              .from('post_likes')
              .delete()
              .eq('post_id', widget.chirpId)
              .eq('user_id', currentUserId);
        } else {
          await SupabaseService().client.from('post_likes').insert({
            'post_id': widget.chirpId,
            'user_id': currentUserId,
            'created_at': DateTime.now().toIso8601String(),
          });

          // Notify the chirp owner (skip self-flutters)
          if (ownerId != null && ownerId != currentUserId) {
            try {
              final myProfile = await SupabaseService().getProfile(currentUserId);
              final myUsername = myProfile?['username'] as String?;
              if (myUsername != null) {
                await SupabaseService().createNotification(
                  targetUserId: ownerId,
                  type: 'post_like',
                  title: '@$myUsername',
                  body: 'fluttered your chirp',
                  data: {'actor_id': currentUserId, 'post_id': widget.chirpId},
                );
              }
            } catch (_) {
              // Notification is best effort
            }
          }
        }

        setState(() {
          final fluttersCount = relationCount(
            _chirp!['likes'] ?? _chirp!['flutters'],
          );
          _chirp!['likes'] = {'count': isLiked ? fluttersCount - 1 : fluttersCount + 1};
          _chirp!['is_liked'] = !isLiked
              ? [
                  {'user_id': currentUserId}
                ]
              : [];
        });
      } catch (e) {
        setState(() {}); // Revert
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
              .eq('post_id', widget.chirpId);
        } else {
          await SupabaseService().client.from(SparrowConstants.tableSavedChirps).upsert({
            'user_id': userId,
            'post_id': widget.chirpId,
            'created_at': DateTime.now().toIso8601String(),
          }, onConflict: 'user_id,post_id');
        }
        if (mounted) {
          setState(() => _isSaved = !_isSaved);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(_isSaved ? 'Chirp saved' : 'Chirp unsaved'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Failed to update saved chirp'),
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
      _shareOrCopy();
    }, actionName: 'share');
  }

  int _getFluttersCount() =>
      relationCount(_chirp?['likes'] ?? _chirp?['flutters']);

  int _getCommentsCount() {
    final count = relationCount(_chirp?['comments']);
    if (_chirp?['comments'] != null) return count;
    return _topLevelComments.length +
        _repliesByParent.values.expand((r) => r).length;
  }

  bool _getIsLiked() {
    final isLiked = _chirp?['is_liked'];
    if (isLiked is List) {
      return isLiked.isNotEmpty;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: SparrowColors.background,
        appBar: AppBar(backgroundColor: SparrowColors.background),
        body: Center(child: CircularProgressIndicator(color: SparrowColors.primary)),
      );
    }

    if (_chirp == null) {
      return Scaffold(
        backgroundColor: SparrowColors.background,
        appBar: AppBar(backgroundColor: SparrowColors.background),
        body: Center(
          child: Text('Chirp not found', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: SparrowColors.textSecondary)),
        ),
      );
    }

    final profile = _chirp!['profiles'] as Map<String, dynamic>?;
    final mediaUrls = _getMediaUrls();
    final isCarousel = mediaUrls.length > 1;
    final fluttersCount = _getFluttersCount();
    final commentsCount = _getCommentsCount();
    final visibleComments = filterComments(
      _topLevelComments,
      query: _commentSearchController.text,
    );
    final isLiked = _getIsLiked();
    final caption = _chirp!['caption'] as String?;
    final location = _chirp!['location'] as String?;
    final createdAt = _chirp!['created_at'] as String?;

    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        backgroundColor: SparrowColors.background,
        leading: IconButton(
          icon: SvgPicture.asset(
            'assets/icons/arrow_back.svg',
            width: 24,
            height: 24,
            colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
          ),
          onPressed: () => context.pop(),
        ),
        actions: [
          IconButton(
            icon: SvgPicture.asset(
              'assets/icons/more_vert.svg',
              width: 24,
              height: 24,
              colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
            ),
            onPressed: () => _showPostOptions(),
          ),
        ],
      ),
      body: Column(
        children: [
          // Chirp content
          Expanded(
            child: SingleChildScrollView(
              controller: _scrollController,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header
                  _buildHeader(profile, location, createdAt),

                  // Media
                  _buildMedia(mediaUrls, isCarousel),

                  // Actions
                  _buildActions(fluttersCount, commentsCount, isLiked),

                  // Flutters
                  if (fluttersCount > 0) _buildFluttersCount(fluttersCount),

                  // Caption
                  if (caption != null && caption.isNotEmpty)
                    _buildCaption(profile, caption),

                  // People tags
                  _buildTaggedSection(),

                  // Audience
                  _buildAudienceRow(),

                  // Comments preview
                  if (commentsCount > 0)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: GestureDetector(
                        onTap: () {
                          setState(() => _showAllComments = !_showAllComments);
                        },
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _showAllComments
                                  ? 'Hide comments'
                                  : 'View all $commentsCount comments',
                              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: SparrowColors.textSecondary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Icon(
                              _showAllComments
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              size: 20,
                              color: SparrowColors.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),

          // Comments section
          Container(
            height: _showAllComments
                ? MediaQuery.of(context).size.height * 0.65
                : 300,
            decoration: BoxDecoration(
              color: SparrowColors.surface,
              border: Border(top: BorderSide(color: SparrowColors.divider)),
            ),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
                  child: Row(
                    children: [
                      Text('Comments', style: Theme.of(context).textTheme.titleSmall),
                      const Spacer(),
                      PopupMenuButton<String>(
                        tooltip: 'Sort comments',
                        initialValue: _commentSortMode,
                        onSelected: (mode) {
                          setState(() {
                            _commentSortMode = mode;
                            sortComments(_topLevelComments, mode: mode, likeCounts: _commentLikeCounts);
                          });
                          AppPreferencesService().setCommentSortMode(mode);
                        },
                        itemBuilder: (context) => const [
                          PopupMenuItem(value: 'newest', child: Text('Newest first')),
                          PopupMenuItem(value: 'top', child: Text('Top liked')),
                          PopupMenuItem(value: 'oldest', child: Text('Oldest first')),
                        ],
                        child: Row(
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
                    ],
                  ),
                ),
                if (_topLevelComments.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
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
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    Map<String, dynamic>? profile,
    String? location,
    String? createdAt,
  ) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          GestureDetector(
            onTap: () {
              if (profile?['username'] != null) {
                context.push('/user/${profile!['username']}');
              }
            },
            child: CircleAvatar(
              radius: 20,
              backgroundColor: SparrowColors.surfaceVariant,
              backgroundImage: profile?['avatar_url'] != null
                  ? CachedNetworkImageProvider(profile!['avatar_url'])
                  : null,
              child: profile?['avatar_url'] == null
                  ? Text(
                      profile?['username']?[0]?.toUpperCase() ?? '?',
                      style: const TextStyle(
                        color: SparrowColors.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    )
                  : null,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: GestureDetector(
              onTap: () {
                if (profile?['username'] != null) {
                  context.push('/user/${profile!['username']}');
                }
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    profile?['username'] ?? 'Unknown',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (location != null && location.isNotEmpty)
                    GestureDetector(
                      // Tapping the place opens the dedicated location result
                      // page instead of the profile behind it.
                      onTap: () => context.push(
                        searchResultPath(
                          SearchResultKind.location,
                          location,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SvgPicture.asset(
                            'assets/icons/location.svg',
                            width: 12,
                            height: 12,
                            colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              location,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: SparrowColors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (createdAt != null)
            Text(
              _formatTimestamp(createdAt),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: SparrowColors.textTertiary,
              ),
            ),
        ],
      ),
    );
  }

  List<String> _getMediaUrls() {
    final media = _chirp!['media'] as List<dynamic>?;
    if (media == null) return [];

    return media
        .where((m) => m['url'] != null && m['url'].toString().isNotEmpty)
        .map((m) => m['url'] as String)
        .toList();
  }

  Widget _buildMedia(List<String> mediaUrls, bool isCarousel) {
    if (mediaUrls.isEmpty) return const SizedBox.shrink();

    if (isCarousel) {
      return SizedBox(
        height: MediaQuery.of(context).size.width,
        child: PageView.builder(
          itemCount: mediaUrls.length,
          itemBuilder: (context, index) {
            final mediaUrl = mediaUrls[index];
            final mediaItem = _chirp!['media']?.firstWhere(
              (m) => m['url'] == mediaUrl,
              orElse: () => <String, dynamic>{},
            );
            final isVideo = mediaItem?['type'] == 'video';
            final altText = mediaItem?['alt_text'] as String?;

            return _buildMediaItem(mediaUrl, isVideo, altText: altText);
          },
        ),
      );
    }

    // Single media
    final mediaUrl = mediaUrls.first;
    final mediaItem = _chirp!['media']?.firstWhere(
      (m) => m['url'] == mediaUrl,
      orElse: () => <String, dynamic>{},
    );
    final isVideo = mediaItem?['type'] == 'video';

    return _buildMediaItem(
      mediaUrl,
      isVideo,
      altText: mediaItem?['alt_text'] as String?,
    );
  }

  Widget _buildMediaItem(String mediaUrl, bool isVideo, {String? altText}) {
    return GestureDetector(
      onDoubleTap: _onFlutter,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          Semantics(
            image: true,
            label: altText?.isNotEmpty == true ? altText : (isVideo ? 'Video' : 'Photo'),
            child: isVideo
                ? _VideoPlayerWidget(videoUrl: mediaUrl)
                : SparrowMediaImage(
              imageUrl: mediaUrl,
              fit: BoxFit.cover,
              width: double.infinity,
              height: MediaQuery.of(context).size.width,
              placeholder: (context, url) => Container(
                color: SparrowColors.surfaceVariant,
                height: MediaQuery.of(context).size.width,
                child: Center(
                  child: CircularProgressIndicator(color: SparrowColors.primary, strokeWidth: 2),
                ),
              ),
              errorWidget: (context, url, error) => Container(
                color: SparrowColors.surfaceVariant,
                height: MediaQuery.of(context).size.width,
                child: SvgPicture.asset(
                  'assets/icons/photo_library.svg',
                  width: 64,
                  height: 64,
                  colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActions(int fluttersCount, int commentsCount, bool isLiked) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Row(
        children: [
          IconButton(
            icon: SvgPicture.asset(
              isLiked ? 'assets/icons/heart_filled.svg' : 'assets/icons/heart.svg',
              width: 28,
              height: 28,
              colorFilter: ColorFilter.mode(
                isLiked ? SparrowColors.error : SparrowColors.textPrimary,
                BlendMode.srcIn,
              ),
            ),
            onPressed: _onFlutter,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: SvgPicture.asset(
              'assets/icons/comment.svg',
              width: 28,
              height: 28,
              colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
            ),
            onPressed: () {
              setState(() => _showAllComments = !_showAllComments);
            },
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: SvgPicture.asset(
              'assets/icons/send.svg',
              width: 28,
              height: 28,
              colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
            ),
            onPressed: _onShare,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: Icon(
              _isReposted ? Icons.repeat : Icons.repeat_outlined,
              size: 28,
              color: _isReposted ? SparrowColors.primary : SparrowColors.textPrimary,
            ),
            onPressed: _toggleRepost,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          ),
          const SizedBox(width: 4),
          if (_repostCount > 0)
            Text(
              '${_repostCount}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: SparrowColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          const Spacer(),
          IconButton(
            icon: SvgPicture.asset(
              _isSaved ? 'assets/icons/bookmark_filled.svg' : 'assets/icons/bookmark.svg',
              width: 28,
              height: 28,
              colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
            ),
            onPressed: _onSave,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          ),
        ],
      ),
    );
  }

  bool get _isOwner {
    final currentUserId = SupabaseService().currentUser?.id;
    return currentUserId != null && _chirp?['user_id'] == currentUserId;
  }

  void _confirmDeletePost() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
        ),
        title: const Text('Delete chirp?'),
        content: const Text(
          'This cannot be undone. Your flutters, comments, and saves will be removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _onDeletePost();
            },
            child: Text(
              'Delete',
              style: TextStyle(color: SparrowColors.error),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _onDeletePost() async {
    AuthGuard.run(context, onAuthenticated: () async {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null || _chirp == null) return;
      try {
        await SupabaseService().client
            .from(SparrowConstants.tableChirps)
            .delete()
            .eq('id', widget.chirpId)
            .eq('user_id', currentUserId);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Chirp deleted'), behavior: SnackBarBehavior.floating),
          );
          context.pop();
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Failed to delete chirp'),
              backgroundColor: SparrowColors.error,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    }, actionName: 'delete');
  }

  Future<void> _editChirp() async {
    final chirp = _chirp;
    final userId = SupabaseService().currentUser?.id;
    if (chirp == null || userId == null || !_isOwner) return;

    final captionController = TextEditingController(text: chirp['caption'] as String? ?? '');
    final locationController = TextEditingController(text: chirp['location'] as String? ?? '');
    final media = List<Map<String, dynamic>>.from(
      (chirp['media'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item)),
    );
    final altControllers = media
        .map((item) => TextEditingController(text: item['alt_text'] as String? ?? ''))
        .toList();
    var saving = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 8, 20, MediaQuery.of(context).viewInsets.bottom + 16),
            child: SizedBox(
              height: MediaQuery.of(context).size.height * 0.72,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Edit chirp', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  TextField(
                    controller: captionController,
                    maxLength: 2200,
                    maxLines: 4,
                    decoration: const InputDecoration(labelText: 'Caption', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: locationController,
                    maxLength: 120,
                    decoration: const InputDecoration(labelText: 'Location', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 8),
                  Text('Media accessibility descriptions', style: Theme.of(context).textTheme.titleSmall),
                  Expanded(
                    child: ListView.builder(
                      itemCount: media.length,
                      itemBuilder: (context, index) => Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: TextField(
                          controller: altControllers[index],
                          maxLength: 250,
                          maxLines: 2,
                          decoration: InputDecoration(
                            labelText: 'Description for item ${index + 1}',
                            hintText: 'Describe this media for screen readers',
                            border: const OutlineInputBorder(),
                            counterText: '',
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: saving
                        ? null
                        : () async {
                            setSheetState(() => saving = true);
                            final updatedMedia = [
                              for (var index = 0; index < media.length; index++)
                                <String, dynamic>{
                                  ...media[index],
                                  if (altControllers[index].text.trim().isEmpty)
                                    'alt_text': null
                                  else
                                    'alt_text': altControllers[index].text.trim(),
                                },
                            ];
                            try {
                              final updatedRow = await SupabaseService().client
                                  .from(SparrowConstants.tableChirps)
                                  .update({
                                    'caption': captionController.text.trim(),
                                    'location': locationController.text.trim().isEmpty
                                        ? null
                                        : locationController.text.trim(),
                                    'media': updatedMedia,
                                  })
                                  .eq('id', widget.chirpId)
                                  .eq('user_id', userId)
                                  .select('id')
                                  .maybeSingle();
                              if (updatedRow == null) {
                                throw StateError('Chirp was not updated. Check your connection and permissions.');
                              }
                              if (!mounted) return;
                              setState(() {
                                _chirp = {
                                  ..._chirp!,
                                  'caption': captionController.text.trim(),
                                  'location': locationController.text.trim().isEmpty
                                      ? null
                                      : locationController.text.trim(),
                                  'media': updatedMedia,
                                };
                              });
                              if (sheetContext.mounted) Navigator.pop(sheetContext);
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Chirp updated')),
                              );
                            } catch (error) {
                              if (sheetContext.mounted) {
                                setSheetState(() => saving = false);
                                ScaffoldMessenger.of(sheetContext).showSnackBar(
                                  SnackBar(content: Text('Could not update chirp: $error')),
                                );
                              }
                            }
                          },
                    child: saving
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Save changes'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      captionController.dispose();
      locationController.dispose();
      for (final controller in altControllers) {
        controller.dispose();
      }
    });
  }

  Widget _buildAudienceRow() {
    final label = postAudienceBadge(_chirp?['audience']?.toString());
    if (label == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SparrowIcon('lock', size: 14, color: SparrowColors.textTertiary),
          const SizedBox(width: 6),
          Text(
            '$label only',
            style: const TextStyle(color: SparrowColors.textSecondary, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildTaggedSection() {
    final post = _chirp;
    if (post == null) return const SizedBox.shrink();
    final people = taggedPeople(post);
    if (people.isEmpty) return const SizedBox.shrink();

    final currentUserId = SupabaseService().currentUser?.id;
    final isAuthor = canEditPostTags(post, currentUserId);
    final amTagged = currentUserId != null &&
        taggedUserIds(post).contains(currentUserId);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tagSummary(post) ?? '',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: SparrowColors.textSecondary,
                ),
          ),
          if (amTagged || isAuthor)
            Row(
              children: [
                if (amTagged)
                  TextButton(
                    onPressed: _removeMyTag,
                    child: const Text('Remove tag'),
                  ),
                if (isAuthor) ...[
                  if (amTagged) const SizedBox(width: 8),
                  TextButton(
                    onPressed: _openManageTags,
                    child: const Text('Manage tags'),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _removeMyTag() async {
    final currentUserId = SupabaseService().currentUser?.id;
    final postId = _chirp?['id'] as String?;
    if (currentUserId == null || postId == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        title: const Text('Remove tag?'),
        content: const Text(
          'This removes you from the tagged people on this post. The post stays up.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await SupabaseService().removePostTag(postId, currentUserId);
      await _loadPost();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Tag removed'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not remove the tag. Try again.'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _openManageTags() async {
    final postId = _chirp?['id'] as String?;
    if (postId == null) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => ManageTagsSheet(
        initialTags: taggedPeople(_chirp!),
        onSave: (userIds) => SupabaseService().setPostTags(postId, userIds),
      ),
    );
    // The sheet may have changed the tags; reload whether it saved or not.
    if (mounted) await _loadPost();
  }

  void _showPostOptions() {
    showModalBottomSheet(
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
                leading: SvgPicture.asset('assets/icons/link.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
                title: const Text('Copy link'),
                onTap: () {
                  Navigator.of(context).pop();
                  _shareOrCopy();
                },
              ),
              ListTile(
                leading: const SparrowIcon('plus_circle', color: SparrowColors.textPrimary),
                title: const Text('Add to your story'),
                onTap: () {
                  Navigator.of(context).pop();
                  _shareToStory();
                },
              ),
              ListTile(
                leading: SvgPicture.asset('assets/icons/flag.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
                title: const Text('Report'),
                onTap: () {
                  final rootNavigator = Navigator.of(context, rootNavigator: true);
                  Navigator.of(context).pop();
                  rootNavigator.push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReportScreen(
                        targetType: 'chirp',
                        targetId: widget.chirpId,
                      ),
                    ),
                  );
                },
              ),
              ListTile(
                leading: SvgPicture.asset('assets/icons/bookmark.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
                title: const Text('Add to collection'),
                onTap: () {
                  Navigator.of(context).pop();
                  _showAddToCollectionDialog(itemType: 'chirp');
                },
              ),
              if (_isOwner)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('Edit chirp'),
                  onTap: () {
                    Navigator.of(context).pop();
                    _editChirp();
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
                    'Delete chirp',
                    style: TextStyle(color: SparrowColors.error),
                  ),
                  onTap: () {
                    Navigator.of(context).pop();
                    _confirmDeletePost();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  /// Adds this post to the caller's story (best effort).
  Future<void> _shareToStory() async {
    try {
      final storyId = await SupabaseService().sharePostToStory(widget.chirpId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            storyId == null
                ? 'That post is already in your story.'
                : 'Added to your story for 24 hours.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Could not add this post to your story. Try again.'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  // Add to collection
  // ---------------------------------------------------------------------------

  void _showAddToCollectionDialog({required String itemType}) {
    showModalBottomSheet(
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
                  _showCreateCollectionDialog();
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
                      chirpId: itemType == 'chirp' ? widget.chirpId : null,
                      reelId: itemType == 'reel' ? widget.chirpId : null,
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
                  _showCreateCollectionDialog();
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  // Show a create-collection dialog
  void _showCreateCollectionDialog() {
    final controller = TextEditingController();
    showDialog(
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
    );
  }

  Future<void> _shareOrCopy() async {
    final caption = _chirp?['caption'] as String?;
    final author = _chirp?['profiles'] is Map
        ? (_chirp?['profiles'] as Map)['username']
        : null;
    final text = author != null
        ? 'Check out this chirp by @$author on Sparrow!'
        : 'Check out this chirp on Sparrow!';
    await ShareSheet.show(
      context,
      link: 'sparrow://chirp/${_chirp?['id'] ?? ''}',
      caption: caption,
      shareText: text,
    );
  }

  Widget _buildFluttersCount(int count) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: GestureDetector(
        onTap: () {
          FluttersListSheet.show(
            context,
            table: 'post_likes',
            idColumn: 'post_id',
            id: _chirp!['id'] as String,
          );
        },
        child: Text(
          '${_formatCount(count)} flutters',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildCaption(Map<String, dynamic>? profile, String caption) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: RichText(
        text: TextSpan(
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: SparrowColors.textPrimary,
            height: 1.4,
          ),
          children: [
            TextSpan(
              text: '${profile?['username'] ?? 'Unknown'} ',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            ..._captionLinkSpans(caption),
          ],
        ),
      ),
    );
  }

  Widget _buildComment(Map<String, dynamic> comment, Map<String, dynamic>? profile,
      {bool isReply = false}) {
    final content = comment['content'] as String?;
    final createdAt = comment['created_at'] as String?;
    final commentId = comment['id'] as String?;
    final isReplyingToThis = _replyingTo == commentId;
    final replyController =
        _replyControllers[commentId ?? ''];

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
              CircleAvatar(
                radius: 16,
                backgroundColor: SparrowColors.surfaceVariant,
                backgroundImage: profile?['avatar_url'] != null
                    ? CachedNetworkImageProvider(profile!['avatar_url'])
                    : null,
                child: profile?['avatar_url'] == null
                    ? Text(
                        profile?['username']?[0]?.toUpperCase() ?? '?',
                        style: const TextStyle(color: SparrowColors.textPrimary, fontWeight: FontWeight.w600, fontSize: 11),
                      )
                    : null,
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
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (createdAt != null)
                          Text(
                            _formatTimestamp(createdAt),
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: SparrowColors.textTertiary,
                            ),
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
                        // Pin toggle — only for comment author or chirp owner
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
                      style: const TextStyle(color: SparrowColors.textPrimary, fontSize: 13),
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
                      colorFilter: ColorFilter.mode(SparrowColors.primary, BlendMode.srcIn),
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

  List<String> _relatedCommentSearches() {
    final caption = _chirp?['caption'] as String? ?? '';
    final queries = RegExp(r'#([A-Za-z0-9_]+)')
        .allMatches(caption)
        .take(3)
        .map((match) => '#${match.group(1)}')
        .toList();
    if (caption.trim().isNotEmpty) {
      final phrase = caption
          .replaceAll(RegExp(r'#\S+'), '')
          .replaceAll(RegExp(r'@[\w.]+'), '')
          .trim()
          .split(RegExp(r'\s+'))
          .take(5)
          .join(' ');
      if (phrase.length > 2 && !queries.contains(phrase)) queries.add(phrase);
    }
    return queries.take(3).toList();
  }

  Widget _buildCommentInput() {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
      decoration: BoxDecoration(
        color: SparrowColors.surface,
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
                  style: const TextStyle(color: SparrowColors.textPrimary),
                  decoration: InputDecoration(
                    hintText: 'Add a comment...',
                    hintStyle: TextStyle(color: SparrowColors.textTertiary),
                    suffixIcon: IconButton(
                      tooltip: 'Choose a Microsoft emoji',
                      icon: const Icon(Icons.emoji_emotions_outlined),
                      onPressed: () async {
                        final inserted = await insertAnimatedEmojiIntoController(
                          context,
                          _commentController,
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
                  colorFilter: ColorFilter.mode(SparrowColors.primary, BlendMode.srcIn),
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
    final bodyStyle = Theme.of(context).textTheme.bodyMedium;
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
        style: bodyStyle?.copyWith(
          color: SparrowColors.primary,
          fontWeight: FontWeight.w600,
        ) ?? const TextStyle(color: SparrowColors.primary, fontWeight: FontWeight.w600),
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

class _VideoPlayerWidget extends StatefulWidget {
  final String videoUrl;

  const _VideoPlayerWidget({required this.videoUrl});

  @override
  State<_VideoPlayerWidget> createState() => _VideoPlayerWidgetState();
}

class _VideoPlayerWidgetState extends State<_VideoPlayerWidget> {
  late VideoPlayerController _controller;
  bool _controllerCreated = false;
  int _initializationGeneration = 0;
  bool _isInitialized = false;
  bool _hasError = false;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void didUpdateWidget(covariant _VideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoUrl != widget.videoUrl) _initialize();
  }

  Future<void> _initialize() async {
    final generation = ++_initializationGeneration;
    _isInitialized = false;
    _hasError = false;
    if (_controllerCreated) {
      final previous = _controller;
      _controllerCreated = false;
      await MediaVideoService.disposeController(previous);
    }
    if (!mounted || generation != _initializationGeneration) return;
    try {
      final controller = await MediaVideoService.createController(widget.videoUrl);
      if (!mounted || generation != _initializationGeneration) {
        await MediaVideoService.disposeController(controller);
        return;
      }
      _controller = controller;
      _controllerCreated = true;
      await controller.initialize();
      if (!mounted || generation != _initializationGeneration || !_controllerCreated) return;
      await controller.setLooping(true);
      if (!mounted || generation != _initializationGeneration || !_controllerCreated) return;
      await controller.play();
      if (mounted && generation == _initializationGeneration && _controllerCreated) {
        setState(() => _isInitialized = true);
      }
    } catch (_) {
      if (generation == _initializationGeneration && _controllerCreated) {
        final controller = _controller;
        _controllerCreated = false;
        _isInitialized = false;
        await MediaVideoService.disposeController(controller);
      }
      if (mounted && generation == _initializationGeneration) {
        setState(() => _hasError = true);
      }
    }
  }

  @override
  void dispose() {
    _initializationGeneration++;
    _isInitialized = false;
    if (_controllerCreated) {
      final controller = _controller;
      _controllerCreated = false;
      MediaVideoService.disposeController(controller);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_hasError) {
      return Container(
        color: SparrowColors.surfaceVariant,
        height: MediaQuery.of(context).size.width,
        child: const Center(child: Icon(Icons.videocam_off_outlined)),
      );
    }
    if (!_controllerCreated || !_isInitialized) {
      return Container(
        color: SparrowColors.surfaceVariant,
        height: MediaQuery.of(context).size.width,
        child: Center(child: CircularProgressIndicator(color: SparrowColors.primary)),
      );
    }

    return AspectRatio(
      aspectRatio: _controller.value.aspectRatio,
      child: VideoPlayer(_controller),
    );
  }
}
