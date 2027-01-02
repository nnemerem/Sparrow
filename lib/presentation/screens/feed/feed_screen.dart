import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/router.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/core/utils/auth_guard.dart';
import 'package:sparrow/core/utils/guest_mode.dart';
import 'package:sparrow/core/utils/feed_pagination.dart';
import 'package:sparrow/core/services/app_preferences_service.dart';
import 'package:sparrow/core/utils/relation_count.dart';
import 'package:sparrow/core/utils/schema_drift.dart';
import 'package:sparrow/core/utils/user_like_filter.dart';
import 'package:sparrow/presentation/components/story_ring.dart';
import 'package:sparrow/presentation/components/chirp_card.dart';
import 'package:sparrow/presentation/components/share_sheet.dart';
import 'package:sparrow/presentation/components/sparrow_shimmer.dart';
import 'package:sparrow/presentation/components/update_banner.dart';

class FeedScreen extends StatefulWidget {
  const FeedScreen({super.key});

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen>
    with RouteAware {
  final ScrollController _scrollController = ScrollController();
  List<Map<String, dynamic>> _chirps = [];
  List<StoryUserGroup> _storyUsers = [];
  StoryUserGroup? _ownStoryUser;
  final Set<String> _viewedStoryIds = {};
  final Set<String> _savedChirpIds = {};
  final Set<String> _hiddenChirpIds = {};
  final Set<String> _pendingFlutterChirpIds = {};
  final Set<String> _pendingSavedChirpIds = {};
  bool _isLoadingPosts = false;
  String? _postsLoadError;
  bool _isLoadingStories = true;
  bool _hasMorePosts = true;
  int _postsPage = 0;
  FeedPageCursor? _postsCursor;
  int _postsRequestGeneration = 0;
  static const int _postsPerPage = 10;
  static const int _maxForYouRows = 10000;
  int _unreadNotifications = 0;
  String _feedMode = 'for_you';

  @override
  void initState() {
    super.initState();
    _hiddenChirpIds.addAll(AppPreferencesService().hiddenChirpIds);
    _loadStories();
    _loadPosts();
    _loadSavedPosts();
    _loadUnreadNotifications();
    _scrollController.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    routeObserver.subscribe(this, ModalRoute.of(context)!);
  }

  @override
  void didPopNext() {
    super.didPopNext();
    _loadUnreadNotifications();
    _loadStories();
    _loadPosts(refresh: true);
  }

  Future<void> _loadUnreadNotifications() async {
    final userId = SupabaseService().currentUser?.id;
    if (userId == null) return;

    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableNotifications)
          .select('id')
          .eq('user_id', userId)
          .eq('is_read', false);

      if (mounted) {
        setState(() => _unreadNotifications = (response as List).length);
      }
    } catch (e) {
      if (mounted) setState(() => _unreadNotifications = 0);
    }
  }

  @override
  void dispose() {
    routeObserver.unsubscribe(this);
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadStories() async {
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      final canPersonalize = currentUserId != null && !GuestMode.isGuestMode;
      final followedIds = <String>{};

      if (currentUserId != null && !GuestMode.isGuestMode) {
        final followsResponse = await SupabaseService().client
            .from(SparrowConstants.tableFollows)
            .select('following_id')
            .eq('follower_id', currentUserId);
        followedIds.addAll(
          (followsResponse as List)
              .map((row) => row['following_id'] as String?)
              .whereType<String>(),
        );
        followedIds.add(currentUserId);
      }

      // RLS still enforces public/close-friends/private audiences. Guests see
      // the public story audience instead of an anonymous user's empty follows.
      final response = await SupabaseService().client
          .from(SparrowConstants.tableStories)
          .select('''
            *,
            profiles:user_id (id, username, display_name, avatar_url)
          ''')
          .gte('expires_at', DateTime.now().toIso8601String())
          .order('created_at', ascending: false)
          .limit(50);

      final visibleStories = List<Map<String, dynamic>>.from(response)
          .where((story) =>
              !canPersonalize || followedIds.contains(story['user_id']))
          .toList();

      if (canPersonalize) {
        await _loadStoryViews(currentUserId);
      }

      if (mounted) {
        final storyUsers = _groupStoriesByUser(visibleStories);
        final own = canPersonalize
            ? storyUsers.where((u) => u.userId == currentUserId).toList()
            : <StoryUserGroup>[];
        setState(() {
          _ownStoryUser = own.isNotEmpty ? own.first : null;
          _storyUsers = canPersonalize
              ? storyUsers.where((u) => u.userId != currentUserId).toList()
              : storyUsers;
          if (!canPersonalize) _viewedStoryIds.clear();
          _isLoadingStories = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingStories = false);
      }
    }
  }

  /// Group stories by the person who owns them (one ring per user).
  Future<void> _loadStoryViews(String userId) async {
    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableStoryViews)
          .select('story_id')
          .eq('user_id', userId);

      final ids = (response as List)
          .map((row) => row['story_id'] as String?)
          .whereType<String>()
          .toSet();
      if (mounted) {
        setState(() => _viewedStoryIds.addAll(ids));
      }
    } catch (_) {
      // Best effort — viewed dimming is cosmetic
    }
  }

  Future<void> _persistViewed(String storyId, String userId) async {
    try {
      await SupabaseService().client.from(SparrowConstants.tableStoryViews).insert({
        'user_id': userId,
        'story_id': storyId,
        'viewed_at': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      // Duplicate rows are expected for already-viewed stories; ignore.
    }
  }

  void _onStoryShown(Map<String, dynamic> story, String ownerId) {
    if (GuestMode.isGuestMode) return;
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;
    if (ownerId == currentUserId) return; // don't mark own stories as viewed
    final storyId = story['id'] as String?;
    if (storyId == null) return;
    if (_viewedStoryIds.contains(storyId)) return;
    setState(() => _viewedStoryIds.add(storyId));
    _persistViewed(storyId, currentUserId);
  }

  void _hideStoryUser(String userId) {
    setState(() {
      _storyUsers = _storyUsers.where((u) => u.userId != userId).toList();
    });
  }

  Future<List<Map<String, dynamic>>> _fetchUserStories(String userId) async {
    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableStories)
          .select('''
            *,
            profiles:user_id (id, username, display_name, avatar_url)
          ''')
          .eq('user_id', userId)
          .gte('expires_at', DateTime.now().toIso8601String())
          .order('created_at', ascending: true);
      if (response.isNotEmpty) {
        return List<Map<String, dynamic>>.from(response);
      }
    } catch (_) {
      // Fall back to the feed-loaded stories
    }
    return [];
  }

  List<StoryUserGroup> _groupStoriesByUser(List<Map<String, dynamic>> stories) {
    final byUser = <String, List<Map<String, dynamic>>>{};
    for (final story in stories) {
      final userId = story['user_id'] as String?;
      if (userId == null) continue;
      byUser.putIfAbsent(userId, () => []).add(story);
    }

    final users = <StoryUserGroup>[];
    byUser.forEach((userId, userStories) {
      final profile = userStories.first['profiles'] as Map<String, dynamic>?;
      users.add(StoryUserGroup(
        userId: userId,
        profile: profile,
        stories: userStories,
      ));
    });
    return users;
  }

  Future<void> _loadPosts({bool refresh = false}) async {
    if (_isLoadingPosts && !refresh) return;
    final requestGeneration = ++_postsRequestGeneration;
    final requestedMode = _feedMode;
    final requestedPage = refresh ? 0 : _postsPage;
    final maxRows = requestedMode == 'for_you' ? _maxForYouRows : null;
    final request = requestedMode == 'for_you'
        ? feedPageRequest(
            page: requestedPage,
            pageSize: _postsPerPage,
            maxRows: maxRows,
          )
        : feedKeysetPageRequest(
            page: requestedPage,
            pageSize: _postsPerPage,
            after: refresh ? null : _postsCursor,
          );

    setState(() {
      _isLoadingPosts = true;
      _postsLoadError = null;
      if (refresh) {
        _postsPage = 0;
        _postsCursor = null;
        _hasMorePosts = true;
      }
    });

    try {
      final currentUserId = SupabaseService().currentUser?.id;
      var fetchedPosts = <Map<String, dynamic>>[];

      if (requestedMode == 'for_you') {
        // The RPC also supports anonymous browsing; never replace its ranking
        // with a client-side chronological query. A zero limit at the cap must
        // not be sent to PostgREST.
        if (request.limit > 0) {
          fetchedPosts = await SupabaseService().getForYouPosts(
            limit: request.limit,
            offset: request.offset,
          );
        }
      } else if (currentUserId != null) {
        final Set<String> accountIds;
        if (requestedMode == 'favorites') {
          accountIds = (await SupabaseService().getFavoriteAccountIds()).toSet();
        } else {
          final follows = await SupabaseService().client
              .from(SparrowConstants.tableFollows)
              .select('following_id')
              .eq('follower_id', currentUserId);
          accountIds = (follows as List)
              .map((row) => row['following_id'] as String?)
              .whereType<String>()
              .toSet()
            ..add(currentUserId);
        }

        if (accountIds.isNotEmpty) {
          // People tags are an additive embed: a deployed database that predates
          // `post_tags` rejects the whole select, so retry without it rather
          // than showing an empty feed.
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
          final after = request.after;
          List<dynamic> response;
          try {
            var query = SupabaseService()
                .client
                .from(SparrowConstants.tableChirps)
                .select('$baseColumns$tagColumns')
                .inFilter('user_id', accountIds.toList());
            if (after != null) query = query.or(feedKeysetFilter(after));
            response = await query
                .order('created_at', ascending: false)
                .order('id', ascending: false)
                .limit(request.limit);
          } on Object catch (error) {
            if (!isMissingSchemaError(error)) rethrow;
            var query = SupabaseService()
                .client
                .from(SparrowConstants.tableChirps)
                .select(baseColumns)
                .inFilter('user_id', accountIds.toList());
            if (after != null) query = query.or(feedKeysetFilter(after));
            response = await query
                .order('created_at', ascending: false)
                .order('id', ascending: false)
                .limit(request.limit);
          }
          fetchedPosts = List<Map<String, dynamic>>.from(response);
        }
      }

      if (!mounted ||
          requestGeneration != _postsRequestGeneration ||
          requestedMode != _feedMode) return;

      for (final post in fetchedPosts) {
        post['is_liked'] = filterLikesForUser(
          post['is_liked'],
          userId: currentUserId,
        );
      }

      final result = evaluateFeedPage(
        currentRows: _chirps,
        fetchedRows: fetchedPosts,
        request: request,
        refresh: refresh,
        hiddenIds: _hiddenChirpIds,
        maxRows: maxRows,
      );
      setState(() {
        _chirps = result.rows;
        _hasMorePosts = result.hasMore;
        _postsPage = result.nextPage;
        if (request.useKeyset) _postsCursor = result.nextCursor;
        _isLoadingPosts = false;
        _postsLoadError = null;
      });

      // Hidden or duplicate rows must not leave a blank feed when more raw
      // pages are available. A newer refresh/tab request always wins.
      if (result.shouldFetchNext &&
          requestGeneration == _postsRequestGeneration) {
        await _loadPosts();
      }
    } catch (_) {
      if (mounted && requestGeneration == _postsRequestGeneration) {
        setState(() {
          _isLoadingPosts = false;
          _postsLoadError = 'Could not load posts. Check your connection and try again.';
        });
      }
    }
  }

  void _onScroll() {
    if (!_hasMorePosts || _isLoadingPosts || _postsLoadError != null) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadPosts();
    }
  }

  Future<void> _onRefresh() async {
    await _loadPosts(refresh: true);
    await _loadStories();
  }

  void _setFeedMode(String mode) {
    if (_feedMode == mode) return;
    // Invalidate any in-flight page so a slow prior feed cannot overwrite the
    // newly selected tab when its request eventually completes.
    _postsRequestGeneration++;
    setState(() {
      _isLoadingPosts = false;
      _postsLoadError = null;
      _feedMode = mode;
      _chirps = [];
      _postsPage = 0;
      _postsCursor = null;
      _hasMorePosts = true;
    });
    _loadPosts(refresh: true);
  }

  Widget _buildFeedModeSelector() {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.socialBorder, width: 0.5),
        ),
      ),
      child: Row(
        children: [
          Expanded(child: _buildFeedModeTab('For you', 'for_you')),
          Expanded(child: _buildFeedModeTab('Following', 'following')),
          Expanded(child: _buildFeedModeTab('Favorites', 'favorites')),
          if (_feedMode == 'favorites')
            IconButton(
              tooltip: 'Manage Favorites',
              onPressed: () => context.go(SparrowConstants.routeFavorites),
              icon: Icon(Icons.tune, color: context.socialText),
            ),
        ],
      ),
    );
  }

  Widget _buildFeedModeTab(String label, String mode) {
    final isSelected = _feedMode == mode;
    return Semantics(
      button: true,
      selected: isSelected,
      label: '$label feed',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _setFeedMode(mode),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              label,
              style: TextStyle(
                color: isSelected
                    ? context.socialText
                    : context.socialSecondaryText,
                fontSize: 14,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            const SizedBox(height: 5),
            AnimatedContainer(
              duration: SparrowConstants.animationFast,
              width: 32,
              height: 2,
              color: isSelected ? context.socialText : Colors.transparent,
            ),
          ],
        ),
      ),
    );
  }

  void _onFlutterChirp(String chirpId, bool currentlyFluttered) {
    AuthGuard.run(context, onAuthenticated: () async {
      if (_pendingFlutterChirpIds.contains(chirpId)) return;
      final currentUserId = SupabaseService().currentUser?.id;
      final chirpIndex = _chirps.indexWhere((post) => post['id'] == chirpId);
      if (currentUserId == null || chirpIndex < 0 || !mounted) return;

      final chirp = _chirps[chirpIndex];
      final ownerId = chirp['user_id'] as String?;
      final hadLikesValue = chirp.containsKey('likes');
      final previousLikesValue = chirp['likes'];
      final previousIsLiked = chirp['is_liked'];
      final previousCount = relationCount(
        previousLikesValue ?? chirp['flutters'],
      );
      final requestGeneration = _postsRequestGeneration;
      final updatedCount = (currentlyFluttered
              ? previousCount - 1
              : previousCount + 1)
          .clamp(0, 1000000000)
          .toInt();

      _pendingFlutterChirpIds.add(chirpId);
      setState(() {
        chirp['likes'] = {'count': updatedCount};
        chirp['is_liked'] = currentlyFluttered
            ? <Map<String, dynamic>>[]
            : <Map<String, dynamic>>[
                {'user_id': currentUserId},
              ];
      });

      try {
        if (currentlyFluttered) {
          await SupabaseService().client
              .from('post_likes')
              .delete()
              .eq('post_id', chirpId)
              .eq('user_id', currentUserId);
        } else {
          await SupabaseService().client.from('post_likes').insert({
            'post_id': chirpId,
            'user_id': currentUserId,
            'created_at': DateTime.now().toIso8601String(),
          });
          if (ownerId != null && ownerId != currentUserId) {
            unawaited(_notifyChirpFlutter(
              ownerId: ownerId,
              actorId: currentUserId,
              chirpId: chirpId,
            ));
          }
        }
      } catch (_) {
        if (!mounted || requestGeneration != _postsRequestGeneration) return;
        setState(() {
          final index = _chirps.indexWhere((post) => post['id'] == chirpId);
          if (index < 0) return;
          final currentChirp = _chirps[index];
          if (hadLikesValue) {
            currentChirp['likes'] = previousLikesValue;
          } else {
            currentChirp.remove('likes');
          }
          currentChirp['is_liked'] = previousIsLiked;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not update flutter. Try again.')),
        );
      } finally {
        _pendingFlutterChirpIds.remove(chirpId);
      }
    }, actionName: 'flutter');
  }

  Future<void> _notifyChirpFlutter({
    required String ownerId,
    required String actorId,
    required String chirpId,
  }) async {
    try {
      final myProfile = await SupabaseService().getProfile(actorId);
      final myUsername = myProfile?['username'] as String?;
      if (myUsername == null) return;
      await SupabaseService().createNotification(
        targetUserId: ownerId,
        type: 'post_like',
        title: '@$myUsername',
        body: 'fluttered your chirp',
        data: {'actor_id': actorId, 'post_id': chirpId},
      );
    } catch (_) {
      // Notification delivery is best effort and must not roll back a flutter.
    }
  }

  Future<void> _loadSavedPosts() async {
    final userId = SupabaseService().currentUser?.id;
    if (userId == null) return;

    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableSavedChirps)
          .select('post_id')
          .eq('user_id', userId);

      if (mounted) {
        setState(() {
          _savedChirpIds.addAll(
            (response as List)
                .map((row) => row['post_id'] as String?)
                .whereType<String>(),
          );
        });
      }
    } catch (e) {
      // Saved-posts state is best effort; the UI keeps working
    }
  }

  void _onSaveChirp(String chirpId) {
    AuthGuard.run(context, onAuthenticated: () async {
      final userId = SupabaseService().currentUser?.id;
      if (userId == null ||
          _pendingSavedChirpIds.contains(chirpId) ||
          !mounted) return;

      final isSaved = _savedChirpIds.contains(chirpId);
      final post = _chirps.firstWhere(
        (item) => item['id'] == chirpId,
        orElse: () => <String, dynamic>{},
      );
      final caption = post['caption'] as String?;

      _pendingSavedChirpIds.add(chirpId);
      setState(() {
        if (isSaved) {
          _savedChirpIds.remove(chirpId);
        } else {
          _savedChirpIds.add(chirpId);
        }
      });

      try {
        if (isSaved) {
          await SupabaseService().client
              .from(SparrowConstants.tableSavedChirps)
              .delete()
              .eq('user_id', userId)
              .eq('post_id', chirpId);
        } else {
          await SupabaseService().client
              .from(SparrowConstants.tableSavedChirps)
              .upsert({
            'user_id': userId,
            'post_id': chirpId,
            'created_at': DateTime.now().toIso8601String(),
          }, onConflict: 'user_id,post_id');
        }
        if (!isSaved && caption != null && caption.trim().length >= 2) {
          unawaited(
            SupabaseService()
                .recordRecommendationSignal(caption, signalType: 'save')
                .catchError((_) {}),
          );
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(isSaved ? 'Chirp unsaved' : 'Chirp saved'),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      } catch (_) {
        if (!mounted) return;
        setState(() {
          if (isSaved) {
            _savedChirpIds.add(chirpId);
          } else {
            _savedChirpIds.remove(chirpId);
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Failed to update saved chirp'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      } finally {
        _pendingSavedChirpIds.remove(chirpId);
      }
    }, actionName: 'save');
  }

  Future<void> _onHideChirp(String chirpId) async {
    final index = _chirps.indexWhere((post) => post['id'] == chirpId);
    if (index < 0) return;
    final hiddenPost = _chirps[index];

    setState(() {
      _hiddenChirpIds.add(chirpId);
      _chirps.removeAt(index);
    });

    try {
      await AppPreferencesService().setHiddenChirpIds(_hiddenChirpIds);
    } catch (_) {
      if (mounted) {
        setState(() {
          _hiddenChirpIds.remove(chirpId);
          _chirps.insert(index.clamp(0, _chirps.length).toInt(), hiddenPost);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not hide this post. Try again.')),
        );
      }
      return;
    }

    var syncedToAccount = false;
    if (SupabaseService().currentUser != null) {
      try {
        await SupabaseService().markPostNotInterested(chirpId);
        syncedToAccount = true;
      } catch (_) {
        // Device-local hiding still works if backend feedback is unavailable.
      }
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          syncedToAccount
              ? 'Post hidden. We’ll use this feedback to improve your For You feed.'
              : 'Post hidden from your feed on this device.',
        ),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => _restoreHiddenChirp(chirpId, hiddenPost, index),
        ),
      ),
    );
  }

  Future<void> _restoreHiddenChirp(
    String chirpId,
    Map<String, dynamic> post,
    int originalIndex,
  ) async {
    setState(() {
      _hiddenChirpIds.remove(chirpId);
      _chirps.insert(originalIndex.clamp(0, _chirps.length).toInt(), post);
    });
    try {
      await AppPreferencesService().setHiddenChirpIds(_hiddenChirpIds);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _hiddenChirpIds.add(chirpId);
        _chirps.removeWhere((item) => item['id'] == chirpId);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not undo this change.')),
      );
      return;
    }

    final hasAccount = SupabaseService().currentUser != null;
    var syncedToAccount = false;
    if (hasAccount) {
      try {
        await SupabaseService().undoPostNotInterested(chirpId);
        syncedToAccount = true;
      } catch (_) {
        // The local undo remains applied; remote preference can be retried later.
      }
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            syncedToAccount
                ? 'Post restored and For You feedback removed.'
                : hasAccount
                    ? 'Post restored on this device; account feedback could not be removed.'
                    : 'Post restored on this device.',
          ),
        ),
      );
    }
  }

  void _onSharePost(String chirpId) {
    AuthGuard.run(context, onAuthenticated: () {
      final chirp = _chirps.firstWhere(
        (p) => p['id'] == chirpId,
        orElse: () => <String, dynamic>{},
      );
      final author = chirp['profiles'] is Map ? (chirp['profiles'] as Map)['username'] : null;
      final caption = chirp['caption'] as String?;
      final text = author != null
          ? 'Check out this chirp by @$author on Sparrow!'
          : 'Check out this chirp on Sparrow!';
      if (caption != null && caption.trim().length >= 2) {
        SupabaseService()
            .recordRecommendationSignal(caption, signalType: 'share')
            .catchError((_) {});
      }

      ShareSheet.show(
        context,
        link: 'sparrow://chirp/$chirpId',
        caption: caption,
        shareText: text,
      );
    }, actionName: 'share');
  }

  Future<void> _openStoryViewer(StoryUserGroup storyUser) async {
    // Fresh stories for the tapped user so the viewer is current
    var fresh = await _fetchUserStories(storyUser.userId);
    if (fresh.isEmpty) {
      fresh = List<Map<String, dynamic>>.from(storyUser.stories);
    }

    // Build the browsing groups: own group first (Instagram parity), then the rest.
    final groups = <StoryUserGroup>[];
    if (_ownStoryUser != null) {
      final ownStories = _ownStoryUser!.userId == storyUser.userId && fresh.isNotEmpty
          ? fresh
          : _ownStoryUser!.stories;
      if (ownStories.isNotEmpty) {
        groups.add(StoryUserGroup(
          userId: _ownStoryUser!.userId,
          profile: _ownStoryUser!.profile,
          stories: ownStories,
        ));
      }
    }
    for (final u in _storyUsers) {
      final stories = u.userId == storyUser.userId ? fresh : u.stories;
      if (stories.isEmpty) continue;
      groups.add(StoryUserGroup(userId: u.userId, profile: u.profile, stories: stories));
    }

    if (groups.isEmpty || !mounted) return;

    // Sort stories chronologically (oldest first) within every group
    final sortedGroups = <StoryUserGroup>[];
    for (final g in groups) {
      final sorted = List<Map<String, dynamic>>.from(g.stories)
        ..sort((a, b) {
          final ac = (a['created_at'] as String?) ?? '';
          final bc = (b['created_at'] as String?) ?? '';
          return ac.compareTo(bc);
        });
      sortedGroups.add(StoryUserGroup(
        userId: g.userId,
        profile: g.profile,
        stories: sorted,
      ));
    }

    // Resolve the flat starting index for the tapped user
    int start = 0;
    int targetStart = 0;
    for (var i = 0; i < sortedGroups.length; i++) {
      if (sortedGroups[i].userId == storyUser.userId) {
        targetStart = start;
        break;
      }
      start += sortedGroups[i].stories.length;
    }

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => StoryViewer(
          groups: sortedGroups,
          initialIndex: targetStart,
          currentUserId: SupabaseService().currentUser?.id,
          onStoryShown: _onStoryShown,
          onHideGroup: (userId) {
            _hideStoryUser(userId);
            Navigator.of(context).pop();
          },
          onClose: () => Navigator.of(context).pop(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.socialBackground,
      appBar: _buildAppBar(),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: SparrowConstants.maxContentWidth,
          ),
          child: RefreshIndicator(
            onRefresh: _onRefresh,
            color: context.socialAction,
            backgroundColor: context.socialElevatedSurface,
            child: CustomScrollView(
              controller: _scrollController,
              slivers: [
                const SliverToBoxAdapter(child: UpdateBanner()),

                // Stories remain visible even when only the current user's
                // add-story ring is available.
                if (_isLoadingStories)
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 96,
                      child: ListView.builder(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        itemCount: 8,
                        itemBuilder: (context, index) => _buildStorySkeleton(),
                      ),
                    ),
                  )
                else
                  SliverToBoxAdapter(child: _buildStoriesBar()),

                SliverToBoxAdapter(child: _buildFeedModeSelector()),

                _chirps.isEmpty && !_isLoadingPosts
                    ? SliverFillRemaining(
                        child: _postsLoadError == null
                            ? _buildEmptyState()
                            : _buildPostsErrorState(),
                      )
                    : SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            if (index == _chirps.length) {
                              if (_isLoadingPosts) return _buildLoadingPost();
                              if (_postsLoadError != null) {
                                return _buildPostsRetryFooter();
                              }
                              return _hasMorePosts
                                  ? const SizedBox.shrink()
                                  : _buildEndOfFeed();
                            }
                            return ChirpCard(
                              key: ValueKey(_chirps[index]['id']),
                              chirp: _chirps[index],
                              isSaved: _savedChirpIds.contains(
                                _chirps[index]['id'] as String?,
                              ),
                              onFlutter: _onFlutterChirp,
                              onSave: _onSaveChirp,
                              onShare: _onSharePost,
                              onHide: _onHideChirp,
                              onTap: () => context.go(
                                '${SparrowConstants.routeFeed}/chirp/${_chirps[index]['id']}',
                              ),
                            );
                          },
                          childCount: _chirps.length + 1,
                        ),
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      backgroundColor: context.socialBackground,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      toolbarHeight: SparrowConstants.topNavHeight,
      titleSpacing: 16,
      title: ShaderMask(
        shaderCallback: (bounds) => LinearGradient(
          colors: SparrowColors.brandGradient,
        ).createShader(bounds),
        child: const Text(
          SparrowConstants.appName,
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w600,
            color: Colors.white,
            letterSpacing: -0.8,
          ),
        ),
      ),
      actions: [
        Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            IconButton(
              icon: SvgPicture.asset(
                'assets/icons/heart.svg',
                width: 26,
                height: 26,
                colorFilter: ColorFilter.mode(
                  context.socialText,
                  BlendMode.srcIn,
                ),
              ),
              tooltip: 'Notifications',
              onPressed: () => context.go(SparrowConstants.routeNotifications),
            ),
            if (_unreadNotifications > 0)
              Positioned(
                right: 5,
                top: 5,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 17, minHeight: 17),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  decoration: BoxDecoration(
                    color: context.socialLike,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: context.socialBackground,
                      width: 1.5,
                    ),
                  ),
                  child: Text(
                    _unreadNotifications > 99 ? '99+' : '$_unreadNotifications',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      height: 1.1,
                    ),
                  ),
                ),
              ),
          ],
        ),
        IconButton(
          icon: SvgPicture.asset(
            'assets/icons/messenger.svg',
            width: 26,
            height: 26,
            colorFilter: ColorFilter.mode(
              context.socialText,
              BlendMode.srcIn,
            ),
          ),
          tooltip: 'Messages',
          onPressed: () => context.go(SparrowConstants.routeDms),
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _buildStoriesBar() {
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.socialBorder, width: 0.5),
        ),
      ),
      child: SizedBox(
        height: 96,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          itemCount: _storyUsers.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              if (_ownStoryUser != null) {
                final ownProfile = _ownStoryUser!.profile;
                return StoryRing(
                  username: 'Your story',
                  displayName: ownProfile?['display_name'] ?? 'You',
                  avatarUrl: ownProfile?['avatar_url'],
                  hasStory: true,
                  isOwnStory: true,
                  onTap: () => _openStoryViewer(_ownStoryUser!),
                  onAddStory: _openCreateStory,
                );
              }
              return _buildAddStoryButton();
            }
            final storyUser = _storyUsers[index - 1];
            final profile = storyUser.profile;
            final isViewed = storyUser.stories.every(
              (s) => _viewedStoryIds.contains(s['id'] as String?),
            );
            return StoryRing(
              username: profile?['username'] ?? 'Unknown',
              displayName: profile?['display_name'] ?? 'Unknown',
              avatarUrl: profile?['avatar_url'],
              hasStory: true,
              isViewed: isViewed,
              onTap: () => _openStoryViewer(storyUser),
            );
          },
        ),
      ),
    );
  }

  void _openCreateStory() {
    if (GuestMode.isGuestMode) {
      GuestMode.showAuthRequired(context, 'create stories');
      return;
    }
    context.go(SparrowConstants.routeCreateStory);
  }

  Widget _buildAddStoryButton() {
    final currentUser = SupabaseService().currentUser;
    final profile = currentUser != null
        ? SupabaseService().getProfile(currentUser.id)
        : null;

    return FutureBuilder<Map<String, dynamic>?>(
      future: profile,
      builder: (context, snapshot) {
        return StoryRing(
          username: 'Your story',
          displayName: snapshot.data?['display_name'] ?? 'You',
          avatarUrl: snapshot.data?['avatar_url'],
          hasStory: false,
          isAddButton: true,
          onTap: _openCreateStory,
        );
      },
    );
  }

  Widget _buildStorySkeleton() {
    return Container(
      width: 68,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        children: [
          SparrowShimmer(
            shape: BoxShape.circle,
            child: Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: context.socialSurface,
              ),
            ),
          ),
          const SizedBox(height: 6),
          SparrowShimmer(
            borderRadius: BorderRadius.circular(6),
            child: Container(
              width: double.infinity,
              height: 12,
              decoration: BoxDecoration(
                color: context.socialSurface,
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPostsErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 48,
              color: context.socialSecondaryText,
            ),
            const SizedBox(height: 16),
            Text(
              _postsLoadError!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: context.socialSecondaryText,
              ),
            ),
            const SizedBox(height: 16),
            TextButton.icon(
              onPressed: () => _loadPosts(refresh: true),
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPostsRetryFooter() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Expanded(
            child: Text(
              'Could not load more posts.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: context.socialSecondaryText,
              ),
            ),
          ),
          TextButton.icon(
            onPressed: () => _loadPosts(),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Retry'),
          ),
        ],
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
                color: context.socialSurface,
                shape: BoxShape.circle,
              ),
              child: SvgPicture.asset(
                'assets/icons/photo_library.svg',
                width: 40,
                height: 40,
                colorFilter: ColorFilter.mode(context.socialSecondaryText, BlendMode.srcIn),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              _feedMode == 'favorites'
                  ? 'No Favorites posts yet'
                  : _feedMode == 'for_you'
                      ? 'Your feed is getting ready'
                      : 'No posts yet',
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                color: context.socialText,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _feedMode == 'favorites'
                  ? 'Add accounts to Favorites to see their posts here.'
                  : _feedMode == 'for_you'
                      ? 'Explore Sparrow and connect with people to get recommendations.'
                      : 'Follow people to see their posts here.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: context.socialSecondaryText,
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: () => context.go(
                _feedMode == 'favorites'
                    ? SparrowConstants.routeFavorites
                    : SparrowConstants.routeExplore,
              ),
              icon: SvgPicture.asset(
                'assets/icons/search.svg',
                width: 20,
                height: 20,
                colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
              ),
              label: Text(
                _feedMode == 'favorites'
                    ? 'Manage Favorites'
                    : _feedMode == 'for_you'
                        ? 'Explore'
                        : 'Explore People',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoadingPost() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        children: [
          // Header skeleton
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                SparrowShimmer(
                  shape: BoxShape.circle,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: context.socialSurface,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SparrowShimmer(
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        width: 100,
                        height: 14,
                        decoration: BoxDecoration(
                          color: context.socialSurface,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    SparrowShimmer(
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        width: 60,
                        height: 12,
                        decoration: BoxDecoration(
                          color: context.socialSurface,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          // Image skeleton
          SparrowShimmer(
            child: Container(
              width: double.infinity,
              color: context.socialSurface,
              height: MediaQuery.of(context).size.width,
            ),
          ),
          // Actions skeleton
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: List.generate(4, (index) => Expanded(
                child: SparrowShimmer(
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: double.infinity,
                    height: 24,
                    decoration: BoxDecoration(
                      color: context.socialSurface,
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              )),
            ),
          ),
          // Caption skeleton
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: List.generate(3, (index) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SparrowShimmer(
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    width: double.infinity,
                    height: 14,
                    decoration: BoxDecoration(
                      color: context.socialSurface,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              )),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEndOfFeed() {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Center(
        child: Text(
          'You\'re all caught up!',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: context.socialSecondaryText,
          ),
        ),
      ),
    );
  }
}

