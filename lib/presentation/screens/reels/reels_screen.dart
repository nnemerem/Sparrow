import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/router.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/core/utils/guest_mode.dart';
import 'package:sparrow/core/utils/feed_pagination.dart';
import 'package:sparrow/core/utils/auth_guard.dart';
import 'package:sparrow/core/utils/relation_count.dart';
import 'package:sparrow/core/utils/user_like_filter.dart';
import 'package:sparrow/presentation/components/reel_card.dart';
import 'package:sparrow/presentation/components/share_sheet.dart';

class ReelsScreen extends StatefulWidget {
  const ReelsScreen({super.key});

  @override
  State<ReelsScreen> createState() => _ReelsScreenState();
}

class _ReelsScreenState extends State<ReelsScreen>
    with RouteAware, WidgetsBindingObserver {
  final PageController _pageController = PageController();
  List<Map<String, dynamic>> _reels = [];
  bool _isLoading = false;
  bool _hasMore = true;
  String? _loadError;
  int _requestGeneration = 0;
  int _page = 0;
  FeedPageCursor? _cursor;
  static const int _perPage = 10;
  int _currentIndex = 0;
  bool _isRouteActive = true;
  bool _isAppActive = true;
  final Set<String> _savedReelIds = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _isAppActive = lifecycleState == null ||
        lifecycleState == AppLifecycleState.resumed;
    _loadReels();
    _loadSavedReels();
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
    _loadReels(refresh: true);
    _loadSavedReels();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    final isActive = state == AppLifecycleState.resumed;
    if (_isAppActive == isActive) return;
    setState(() => _isAppActive = isActive);
  }

  void _setRouteActive(bool isActive) {
    if (!mounted || _isRouteActive == isActive) return;
    setState(() => _isRouteActive = isActive);
  }

  @override
  void dispose() {
    routeObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedReels() async {
    final userId = SupabaseService().currentUser?.id;
    if (userId == null) {
      if (mounted) setState(() => _savedReelIds.clear());
      return;
    }

    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableSavedChirps)
          .select('reel_id')
          .eq('user_id', userId);
      if (mounted) {
        setState(() {
          _savedReelIds
            ..clear()
            ..addAll(
              (response as List)
                  .map((r) => r['reel_id'] as String?)
                  .whereType<String>(),
            );
        });
      }
    } catch (e) {
      // Saved-posts state is best effort; the UI keeps working
    }
  }

  Future<void> _loadReels({bool refresh = false}) async {
    if (_isLoading && !refresh) return;
    final requestGeneration = ++_requestGeneration;
    final requestedPage = refresh ? 0 : _page;
    final request = feedKeysetPageRequest(
      page: requestedPage,
      pageSize: _perPage,
      after: refresh ? null : _cursor,
    );

    setState(() {
      _isLoading = true;
      _loadError = null;
      if (refresh) {
        _page = 0;
        _cursor = null;
        _hasMore = true;
      }
    });

    try {
      var query = SupabaseService().client
          .from(SparrowConstants.tableReels)
          .select('''
            *,
            profiles:user_id (id, username, display_name, avatar_url),
            flutters:reel_likes (count),
            comments:reel_comments (count),
            is_liked:reel_likes (user_id)
          ''');
      final after = request.after;
      if (after != null) query = query.or(feedKeysetFilter(after));
      final response = await query
          .order('created_at', ascending: false)
          .order('id', ascending: false)
          .limit(request.limit);

      if (!mounted || requestGeneration != _requestGeneration) return;
      final rawReels = List<Map<String, dynamic>>.from(response);
      final currentUserId = SupabaseService().currentUser?.id;
      for (final reel in rawReels) {
        reel['is_liked'] = filterLikesForUser(
          reel['is_liked'],
          userId: currentUserId,
        );
      }

      final result = evaluateFeedPage(
        currentRows: _reels,
        fetchedRows: rawReels,
        request: request,
        refresh: refresh,
      );
      setState(() {
        _reels = result.rows;
        _hasMore = result.hasMore;
        _page = result.nextPage;
        _cursor = result.nextCursor;
        _isLoading = false;
      });

      if (result.shouldFetchNext && requestGeneration == _requestGeneration) {
        await _loadReels();
      }
    } catch (_) {
      if (!mounted || requestGeneration != _requestGeneration) return;
      setState(() {
        _isLoading = false;
        _loadError = 'Could not load Reels. Check your connection and try again.';
      });
    }
  }

  void _onPageChanged(int index) {
    setState(() => _currentIndex = index);

    // Preload next reel
    if (index >= _reels.length - 2 &&
        _hasMore &&
        !_isLoading &&
        _loadError == null) {
      _loadReels();
    }
  }

  void _onFlutterReel(String reelId, bool currentlyFluttered) {
    AuthGuard.run(context, onAuthenticated: () async {
      try {
        final userId = SupabaseService().currentUser!.id;
        final reelIndex = _reels.indexWhere((r) => r['id'] == reelId);
        final ownerId = reelIndex != -1 ? _reels[reelIndex]['user_id'] as String? : null;
        if (currentlyFluttered) {
          await SupabaseService().client
              .from('reel_likes')
              .delete()
              .eq('reel_id', reelId)
              .eq('user_id', userId);
        } else {
          await SupabaseService().client.from('reel_likes').insert({
            'reel_id': reelId,
            'user_id': userId,
            'created_at': DateTime.now().toIso8601String(),
          });

          // Notify the reel owner (skip self-flutters)
          if (ownerId != null && ownerId != userId) {
            try {
              final myProfile = await SupabaseService().getProfile(userId);
              final myUsername = myProfile?['username'] as String?;
              if (myUsername != null) {
                await SupabaseService().createNotification(
                  targetUserId: ownerId,
                  type: 'reel_like',
                  title: '@$myUsername',
                  body: 'fluttered your reel',
                  data: {'actor_id': userId, 'reel_id': reelId},
                );
              }
            } catch (_) {
              // Notification is best effort
            }
          }
        }
        if (!mounted) return;
        setState(() {
          final index = _reels.indexWhere((r) => r['id'] == reelId);
          if (index != -1) {
            final count = relationCount(
              _reels[index]['likes'] ?? _reels[index]['flutters'],
            );
            _reels[index]['likes'] = {'count': currentlyFluttered ? count - 1 : count + 1};
            _reels[index]['is_liked'] = currentlyFluttered
                ? <Map<String, dynamic>>[]
                : [
                    {'user_id': SupabaseService().currentUser!.id}
                  ];
          }
        });
      } catch (e) {
        if (mounted) setState(() {});
      }
    }, actionName: 'flutter');
  }

  void _onSaveReel(String reelId) {
    AuthGuard.run(context, onAuthenticated: () async {
      final userId = SupabaseService().currentUser?.id;
      if (userId == null) return;

      final isSaved = _savedReelIds.contains(reelId);
      try {
        if (isSaved) {
          await SupabaseService().client
              .from(SparrowConstants.tableSavedChirps)
              .delete()
              .eq('user_id', userId)
              .eq('reel_id', reelId);
        } else {
          await SupabaseService().client.from(SparrowConstants.tableSavedChirps).upsert({
            'user_id': userId,
            'reel_id': reelId,
            'created_at': DateTime.now().toIso8601String(),
          }, onConflict: 'user_id,reel_id');
        }
        if (!isSaved) {
          final reel = _reels.firstWhere(
            (item) => item['id'] == reelId,
            orElse: () => <String, dynamic>{},
          );
          final caption = reel['caption'] as String?;
          if (caption != null && caption.trim().length >= 2) {
            SupabaseService()
                .recordRecommendationSignal(caption, signalType: 'save')
                .catchError((_) {});
          }
        }
        if (mounted) {
          setState(() {
            if (isSaved) {
              _savedReelIds.remove(reelId);
            } else {
              _savedReelIds.add(reelId);
            }
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(isSaved ? 'Reel unsaved' : 'Reel saved'),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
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

  void _onShareReel(String reelId) {
    AuthGuard.run(context, onAuthenticated: () {
      String? caption;
      for (final reel in _reels) {
        if (reel['id'] == reelId) {
          caption = reel['caption'] as String?;
          break;
        }
      }
      if (caption != null && caption.trim().length >= 2) {
        SupabaseService()
            .recordRecommendationSignal(caption, signalType: 'share')
            .catchError((_) {});
      }
      ShareSheet.show(
        context,
        link: 'sparrow://reel/$reelId',
        caption: caption,
        shareText: 'Check out this reel',
      );
    }, actionName: 'share');
  }

  void _onCommentReel(String reelId) {
    context.push('${SparrowConstants.routeReels}/reel/$reelId');
  }

  void _onProfileTap(String username) {
    context.push('/user/$username');
  }

  void _onWatchedReel(String reelId) {
    for (final reel in _reels) {
      if (reel['id'] != reelId) continue;
      final caption = reel['caption'] as String?;
      if (caption == null || caption.trim().length < 2) return;
      SupabaseService()
          .recordRecommendationSignal(caption, signalType: 'watch')
          .catchError((_) {});
      return;
    }
  }

  void _onSearchRelated(String query) {
    context.go('${SparrowConstants.routeSearch}?q=${Uri.encodeQueryComponent(query)}');
  }

  @override
  Widget build(BuildContext context) {
    final isGuest = GuestMode.isGuestMode;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          _isLoading && _reels.isEmpty
              ? _buildLoadingState()
              : _reels.isEmpty
                  ? _buildEmptyState()
                  : PageView.builder(
              controller: _pageController,
              scrollDirection: Axis.vertical,
              itemCount: _reels.length + (_hasMore || _loadError != null ? 1 : 0),
              onPageChanged: _onPageChanged,
              physics: const ClampingScrollPhysics(),
              itemBuilder: (context, index) {
                if (index >= _reels.length) {
                  return _loadError != null
                      ? _buildRetryReel()
                      : _buildLoadingReel();
                }

                final reel = _reels[index];
                final isCurrent = index == _currentIndex;

                return ReelCard(
                  reel: reel,
                  isCurrent: isCurrent,
                  isRouteActive: _isRouteActive,
                  isAppActive: _isAppActive,
                  isSaved: _savedReelIds.contains(reel['id'] as String?),
                  onFlutter: _onFlutterReel,
                  onSave: _onSaveReel,
                  onShare: _onShareReel,
                  onComment: _onCommentReel,
                  onProfileTap: _onProfileTap,
                  onSearch: _onSearchRelated,
                  onWatched: _onWatchedReel,
                );
              },
            ),
          // Guest indicator
          if (isGuest)
            Positioned(
              top: MediaQuery.of(context).padding.top + 12,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SvgPicture.asset(
                        'assets/icons/visibility.svg',
                        width: 14,
                        height: 14,
                        colorFilter: ColorFilter.mode(SparrowColors.primary, BlendMode.srcIn),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Guest Mode',
                        style: TextStyle(
                          color: SparrowColors.primary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLoadingState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: SparrowColors.primary),
          const SizedBox(height: 16),
          Text(
            'Loading Reels...',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SparrowColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final hasError = _loadError != null;
    return Container(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SvgPicture.asset(
                hasError
                    ? 'assets/icons/visibility_off.svg'
                    : 'assets/icons/video_library.svg',
                width: 56,
                height: 56,
                colorFilter: const ColorFilter.mode(Colors.white70, BlendMode.srcIn),
              ),
              const SizedBox(height: 16),
              Text(
                hasError ? 'Couldn’t load Reels' : 'No Reels yet',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _loadError ?? 'New Reels will appear here.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Colors.white70,
                ),
              ),
              if (hasError) ...[
                const SizedBox(height: 16),
                TextButton.icon(
                  onPressed: () => _loadReels(refresh: true),
                  icon: const Icon(Icons.refresh, color: Colors.white),
                  label: const Text(
                    'Try again',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRetryReel() {
    return Container(
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Could not load more Reels.',
              style: TextStyle(color: Colors.white70),
            ),
            TextButton.icon(
              onPressed: () => _loadReels(),
              icon: const Icon(Icons.refresh, color: Colors.white),
              label: const Text(
                'Try again',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoadingReel() {
    return Container(
      color: SparrowColors.surfaceVariant,
      child: Center(
        child: CircularProgressIndicator(color: SparrowColors.primary),
      ),
    );
  }
}