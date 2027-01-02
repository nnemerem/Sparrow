import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/utils/story_highlights.dart';
import 'package:sparrow/presentation/components/highlight_editor_sheet.dart';
import 'package:sparrow/presentation/components/highlight_strip.dart';
import 'package:sparrow/presentation/components/highlight_viewer.dart';
import 'package:sparrow/presentation/components/sparrow_media_image.dart';
import 'package:sparrow/config/router.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/core/utils/guest_mode.dart';
import 'package:sparrow/core/utils/auth_guard.dart';
import 'package:sparrow/core/utils/chirp_sort.dart';
import 'package:sparrow/core/utils/social_feed_format.dart';
import 'package:sparrow/presentation/components/followers_list_sheet.dart';
import 'package:sparrow/presentation/components/update_banner.dart';
import 'package:sparrow/presentation/components/share_sheet.dart';
import 'package:sparrow/presentation/components/sparrow_bottom_nav.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen>
    with SingleTickerProviderStateMixin, RouteAware {
  late TabController _tabController;
  Map<String, dynamic>? _profile;
  List<Map<String, dynamic>> _chirps = [];
  List<Map<String, dynamic>> _reels = [];
  List<Map<String, dynamic>> _savedPosts = [];
  List<Map<String, dynamic>> _likedPosts = [];
  List<Map<String, dynamic>> _taggedPosts = [];
  List<Map<String, dynamic>> _highlights = [];
  List<Map<String, dynamic>> _collections = [];
  String? _selectedCollectionId; // null = view all saved items
  Map<String, List<Map<String, dynamic>>> _collectionItems = {};
  bool _isLoading = true;
  int _postsCount = 0;
  int _followersCount = 0;
  int _followingCount = 0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this);
    _loadAll();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    routeObserver.subscribe(this, ModalRoute.of(context)!);
  }

  @override
  void didPopNext() {
    super.didPopNext();
    _loadAll();
  }

  @override
  void dispose() {
    routeObserver.unsubscribe(this);
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) return;

      final profile = await SupabaseService().getProfile(currentUserId);
      final followersCount = await SupabaseService().getFollowersCount(currentUserId);
      final followingCount = await SupabaseService().getFollowingCount(currentUserId);

      if (mounted) {
        setState(() {
          _profile = profile;
          _followersCount = followersCount;
          _followingCount = followingCount;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _loadAll() async {
    if (GuestMode.isGuestMode || SupabaseService().currentUser == null) {
      if (mounted) {
        setState(() {
          _profile = null;
          _chirps = [];
          _reels = [];
          _savedPosts = [];
          _likedPosts = [];
          _taggedPosts = [];
          _highlights = [];
          _collections = [];
          _collectionItems = {};
          _isLoading = false;
        });
      }
      return;
    }

    await Future.wait([
      _loadProfile(),
      _loadPosts(),
      _loadReels(),
      _loadSavedPosts(),
      _loadLikedPosts(),
      _loadTaggedPosts(),
      _loadHighlights(),
      _loadCollections(),
    ]);
    final selectedCollectionId = _selectedCollectionId;
    if (selectedCollectionId != null) {
      await _loadCollectionItems(selectedCollectionId);
    }
  }

  Future<void> _loadPosts() async {
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) return;

      final response = await SupabaseService().client
          .from(SparrowConstants.tableChirps)
          .select()
          .eq('user_id', currentUserId)
          .order('created_at', ascending: false);
      final chirps = List<Map<String, dynamic>>.from(response);
      sortChirpsForProfile(chirps);

      if (mounted) {
        setState(() {
          _chirps = chirps;
          _postsCount = chirps.length;
        });
      }
    } catch (e) {
      // Ignore
    }
  }

  Future<void> _loadReels() async {
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) return;

      final response = await SupabaseService().client
          .from(SparrowConstants.tableReels)
          .select()
          .eq('user_id', currentUserId)
          .order('created_at', ascending: false);

      if (mounted) {
        setState(() {
          _reels = List<Map<String, dynamic>>.from(response);
        });
      }
    } catch (e) {
      // Ignore
    }
  }

  Future<void> _loadSavedPosts() async {
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) return;

      final response = await SupabaseService().client
          .from(SparrowConstants.tableSavedChirps)
          .select('post_id, reel_id, posts:posts(*), reels:reels(*)')
          .eq('user_id', currentUserId)
          .order('created_at', ascending: false);

      final savedItems = <Map<String, dynamic>>[];
      for (final row in List<Map<String, dynamic>>.from(response)) {
        final post = row['posts'];
        final reel = row['reels'];
        if (post is Map) {
          savedItems.add(Map<String, dynamic>.from(post));
        }
        if (reel is Map) {
          savedItems.add({
            ...Map<String, dynamic>.from(reel),
            '_isReel': true,
          });
        }
      }

      if (mounted) setState(() => _savedPosts = savedItems);
    } catch (_) {
      // Saved items are non-critical; keep the rest of the profile usable.
    }
  }

  // ---------------------------------------------------------------------------
  // Saved collections
  // ---------------------------------------------------------------------------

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

  /// Open (or close) a specific collection. null = view all saved items.
  void _selectCollection(String? collectionId) {
    setState(() => _selectedCollectionId = collectionId);
    if (collectionId != null) {
      _loadCollectionItems(collectionId);
    } else {
      _collectionItems.remove(collectionId);
    }
  }

  /// Load items inside a specific collection.
  Future<void> _loadCollectionItems(String collectionId) async {
    try {
      final items = await SupabaseService().getCollectionItems(collectionId);
      if (mounted) {
        setState(() {
          _collectionItems[collectionId] =
              List<Map<String, dynamic>>.from(items);
        });
      }
    } catch (e) {
      // Non-critical
    }
  }

  /// Show a dialog to create a new saved collection.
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
                  _selectCollection(id);
                });
              }
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  Future<void> _loadLikedPosts() async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    Future<List<Map<String, dynamic>>> loadLikes(
      String table,
      String relation,
      bool isReel,
    ) async {
      try {
        final response = await SupabaseService().client
            .from(table)
            .select('created_at, $relation:$relation(*)')
            .eq('user_id', currentUserId)
            .order('created_at', ascending: false);
        final items = <Map<String, dynamic>>[];
        for (final row in List<Map<String, dynamic>>.from(response)) {
          final media = row[relation];
          if (media is Map) {
            items.add({
              ...Map<String, dynamic>.from(media),
              '_likedAt': row['created_at'],
              if (isReel) '_isReel': true,
            });
          }
        }
        return items;
      } catch (_) {
        // A failure in one media type must not hide the other type.
        return [];
      }
    }

    final results = await Future.wait([
      loadLikes('post_likes', 'posts', false),
      loadLikes('reel_likes', 'reels', true),
    ]);
    final likedItems = [...results[0], ...results[1]];
    likedItems.sort((a, b) {
      final aDate = DateTime.tryParse(a['_likedAt']?.toString() ?? '');
      final bDate = DateTime.tryParse(b['_likedAt']?.toString() ?? '');
      if (aDate == null || bDate == null) return 0;
      return bDate.compareTo(aDate);
    });
    if (mounted) setState(() => _likedPosts = likedItems);
  }

  Future<void> _loadHighlights() async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;
    try {
      final highlights = await SupabaseService().fetchHighlights(currentUserId);
      if (mounted) setState(() => _highlights = highlights);
    } catch (_) {
      if (mounted) setState(() => _highlights = []);
    }
  }

  Future<void> _openHighlightEditor(Map<String, dynamic>? highlight) async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    List<Map<String, dynamic>> stories;
    List<String> initialStoryIds = const [];
    try {
      stories = await SupabaseService().fetchOwnHighlightableStories();
      if (highlight != null) {
        final rows = await SupabaseService().fetchHighlightStories(
          highlight['id'] as String? ?? '',
        );
        initialStoryIds = orderedHighlightStories(rows)
            .map((story) => story['id']?.toString() ?? '')
            .where((id) => id.isNotEmpty)
            .toList();
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not load your stories.'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => HighlightEditorSheet(
        highlight: highlight,
        initialStoryIds: initialStoryIds,
        stories: stories,
        onSave: (title, storyIds) async {
          final service = SupabaseService();
          if (highlight == null) {
            await service.createHighlight(title, storyIds);
            return;
          }
          final highlightId = highlight['id'] as String? ?? '';
          await service.renameHighlight(highlightId, title);
          final removed =
              initialStoryIds.where((id) => !storyIds.contains(id)).toList();
          for (final storyId in removed) {
            await service.removeHighlightStory(highlightId, storyId);
          }
          final added = storyIds.where((id) => !initialStoryIds.contains(id)).toList();
          if (added.isNotEmpty) {
            await service.addHighlightStories(highlightId, added);
          }
        },
        onDelete: highlight == null
            ? null
            : () async {
                await SupabaseService().deleteHighlight(
                  highlight['id'] as String? ?? '',
                );
              },
      ),
    );
    if (mounted) await _loadHighlights();
  }

  Widget _buildHighlightsStrip() {
    final currentUserId = SupabaseService().currentUser?.id;
    if (_highlights.isEmpty && currentUserId == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: HighlightStrip(
        highlights: _highlights,
        currentUserId: currentUserId,
        onOpen: (highlight) => openHighlightViewer(
          context,
          highlight: highlight,
          ownerId: highlight['user_id']?.toString() ?? '',
          profile: _profile,
        ),
        onCreate: currentUserId == null ? null : () => _openHighlightEditor(null),
        onEdit: currentUserId == null ? null : _openHighlightEditor,
      ),
    );
  }

  Future<void> _loadTaggedPosts() async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;
    try {
      final response = await SupabaseService()
          .client
          .from('post_tags')
          .select('''
            created_at,
            posts:post_id (
              *,
              profiles:user_id (id, username, display_name, avatar_url),
              flutters:post_likes (count),
              comments:post_comments (count)
            )
          ''')
          .eq('user_id', currentUserId)
          .order('created_at', ascending: false)
          .limit(60);
      final items = <Map<String, dynamic>>[];
      for (final row in List<Map<String, dynamic>>.from(response)) {
        final post = row['posts'];
        if (post is Map) {
          items.add({
            ...Map<String, dynamic>.from(post),
            '_taggedAt': row['created_at'],
          });
        }
      }
      if (mounted) setState(() => _taggedPosts = items);
    } catch (_) {
      // Tags are a secondary tab; a failed read must not break the profile.
      if (mounted) setState(() => _taggedPosts = []);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isGuest = GuestMode.isGuestMode || SupabaseService().currentUser == null;
    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: _profile != null
            ? Row(
                children: [
                  Text(
                    _profile!['username'] ?? '',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (isGuest) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: SparrowColors.primary.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                      ),
                      child: Text(
                        'Guest',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: SparrowColors.primary,
                        ),
                      ),
                    ),
                  ],
                ],
              )
            : const Text('Profile'),
        actions: [
          if (!isGuest)
            IconButton(
              icon: SvgPicture.asset(
                'assets/icons/plus_circle.svg',
                width: 26,
                height: 26,
                colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
              ),
              onPressed: () => SparrowBottomNav.showCreateOptions(context),
            ),
          IconButton(
            icon: SvgPicture.asset(
              'assets/icons/menu.svg',
              width: 26,
              height: 26,
              colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
            ),
            onPressed: () => _showMenuOptions(),
          ),
        ],
      ),
      body: _isLoading
          ? Center(child: CircularProgressIndicator(color: SparrowColors.primary))
          : isGuest
              ? _buildGuestProfile()
              : RefreshIndicator(
              onRefresh: _loadAll,
              color: SparrowColors.primary,
              backgroundColor: SparrowColors.surface,
              child: NestedScrollView(
                headerSliverBuilder: (context, innerBoxIsScrolled) => [
                  const SliverToBoxAdapter(child: UpdateBanner()),
                  SliverToBoxAdapter(child: _buildProfileHeader()),
                  SliverToBoxAdapter(child: _buildBio()),
                  SliverToBoxAdapter(child: _buildActionButtons()),
                  SliverToBoxAdapter(child: _buildHighlightsStrip()),
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _SliverTabBarDelegate(
                      TabBar(
                        controller: _tabController,
                        dividerColor: SparrowColors.border,
                        indicatorColor: SparrowColors.primary,
                        indicatorWeight: 2,
                        labelColor: SparrowColors.textPrimary,
                        unselectedLabelColor: SparrowColors.textSecondary,
                        tabs: [
                          Tab(icon: SvgPicture.asset('assets/icons/grid_on.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textSecondary, BlendMode.srcIn))),
                          Tab(icon: SvgPicture.asset('assets/icons/video_library.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textSecondary, BlendMode.srcIn))),
                          Tab(icon: SvgPicture.asset('assets/icons/bookmark.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textSecondary, BlendMode.srcIn))),
                          Tab(icon: SvgPicture.asset('assets/icons/heart.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textSecondary, BlendMode.srcIn))),
                          Tab(icon: SvgPicture.asset('assets/icons/tag.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textSecondary, BlendMode.srcIn))),
                        ],
                      ),
                    ),
                  ),
                ],
                body: TabBarView(
                  controller: _tabController,
                  children: [
                    _buildPostsGrid(),
                    _buildReelsGrid(),
                    _buildSavedGrid(),
                    _buildLikedGrid(),
                    _buildTaggedGrid(),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildGuestProfile() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset(
              'assets/icons/profile.svg',
              width: 64,
              height: 64,
              colorFilter: ColorFilter.mode(
                SparrowColors.textTertiary,
                BlendMode.srcIn,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Sign in to view your profile',
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Your Chirps, Reels, Saved items, Collections, and flutters will appear here.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SparrowColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            ElevatedButton(
              onPressed: () => GuestMode.showAuthRequired(
                context,
                'view your profile',
              ),
              child: const Text('Sign in'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProfileHeader() {
    final username = _profile?['username']?.toString() ?? '';
    final avatarUrl = _profile?['avatar_url']?.toString();
    final hasAvatar = avatarUrl != null && avatarUrl.isNotEmpty;
    final initial = username.isEmpty ? '?' : username[0].toUpperCase();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Row(
        children: [
          CircleAvatar(
            radius: SparrowConstants.avatarSizeLarge / 2,
            backgroundColor: SparrowColors.surfaceVariant,
            backgroundImage: hasAvatar ? CachedNetworkImageProvider(avatarUrl) : null,
            child: hasAvatar
                ? null
                : Text(
                    initial,
                    style: const TextStyle(
                      color: SparrowColors.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 32,
                    ),
                  ),
          ),
          const SizedBox(width: 16),
          Expanded(child: _buildStats()),
        ],
      ),
    );
  }

  Widget _buildStats() {
    return Row(
      children: [
        _StatItem(
          count: _postsCount,
          label: 'Posts',
          onTap: () => _tabController.animateTo(0),
        ),
        _StatItem(
          count: _followersCount,
          label: 'Followers',
          onTap: () {
            final id = SupabaseService().currentUser?.id;
            if (id != null) {
              FollowersListSheet.show(context, profileId: id, isFollowers: true);
            }
          },
        ),
        _StatItem(
          count: _followingCount,
          label: 'Following',
          onTap: () {
            final id = SupabaseService().currentUser?.id;
            if (id != null) {
              FollowersListSheet.show(context, profileId: id, isFollowers: false);
            }
          },
        ),
      ],
    );
  }

  Widget _buildBio() {
    if (_profile == null) return const SizedBox.shrink();

    final displayName = _profile!['display_name'] as String?;
    final bio = _profile!['bio'] as String?;
    final website = _profile!['website'] as String?;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (displayName != null && displayName.isNotEmpty)
            Text(
              displayName,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          if (bio != null && bio.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              bio,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
          if (website != null && website.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              website,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SparrowColors.primary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildActionButtons() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () => context.go(SparrowConstants.routeEditProfile),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                ),
              ),
              child: const Text('Edit Profile'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ElevatedButton.icon(
              onPressed: () => SparrowBottomNav.showCreateOptions(context),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                ),
              ),
              icon: SvgPicture.asset(
                'assets/icons/plus.svg',
                width: 18,
                height: 18,
                colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
              ),
              label: const Text('Create'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              onPressed: () => context.go(SparrowConstants.routeSettings),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                ),
              ),
              child: const Text('Settings'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTaggedGrid() {
    if (_taggedPosts.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Posts you are tagged in will appear here',
            textAlign: TextAlign.center,
            style: TextStyle(color: SparrowColors.textSecondary),
          ),
        ),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.all(2),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 2,
        mainAxisSpacing: 2,
        childAspectRatio: 1,
      ),
      itemCount: _taggedPosts.length,
      itemBuilder: (context, index) => _buildGridItem(_taggedPosts[index]),
    );
  }

  Widget _buildLikedGrid() {
    if (_likedPosts.isNotEmpty) {
      return GridView.builder(
        padding: const EdgeInsets.all(2),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          crossAxisSpacing: 2,
          mainAxisSpacing: 2,
          childAspectRatio: 1,
        ),
        itemCount: _likedPosts.length,
        itemBuilder: (context, index) {
          final item = _likedPosts[index];
          if (item['_isReel'] == true) {
            return _buildReelGridItem(item, likedView: true);
          }
          return _buildGridItem(item, likedView: true);
        },
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SvgPicture.asset(
            'assets/icons/heart.svg',
            width: 64,
            height: 64,
            colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
          ),
          const SizedBox(height: 16),
          Text(
            'Nothing fluttered yet',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: SparrowColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Posts you flutter will appear here.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SparrowColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteGridItem(Map<String, dynamic> item, {bool isReel = false}) {
    final isOwner = item['user_id'] == SupabaseService().currentUser?.id;
    if (!isOwner) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Only your own items can be deleted'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
        ),
        title: Text(isReel ? 'Delete reel?' : 'Delete chirp?'),
        content: const Text(
          'This cannot be undone. Flutters, comments, and saves will be removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _onDeleteGridItem(item, isReel: isReel);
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

  Future<void> _onDeleteGridItem(Map<String, dynamic> item, {bool isReel = false}) async {
    AuthGuard.run(context, onAuthenticated: () async {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) return;
      try {
        await SupabaseService().client
            .from(isReel ? SparrowConstants.tableReels : SparrowConstants.tableChirps)
            .delete()
            .eq('id', item['id'] as String)
            .eq('user_id', currentUserId);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(isReel ? 'Reel deleted' : 'Chirp deleted'),
              behavior: SnackBarBehavior.floating,
            ),
          );
          _loadAll();
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Failed to delete item'),
              backgroundColor: SparrowColors.error,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    }, actionName: 'delete');
  }

  Widget _buildPostsGrid() {
    if (_chirps.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset(
              'assets/icons/photo_library.svg',
              width: 64,
              height: 64,
              colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
            ),
            const SizedBox(height: 16),
            Text(
              'No posts yet',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: SparrowColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'When you share posts, they\'ll appear here.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SparrowColors.textTertiary,
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: () => context.go(SparrowConstants.routeCreateChirp),
              icon: SvgPicture.asset('assets/icons/photo_library.svg', width: 20, height: 20, colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn)),
              label: const Text('Create Chirp'),
            ),
          ],
        ),
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.all(2),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 2,
        mainAxisSpacing: 2,
        childAspectRatio: 1,
      ),
      itemCount: _chirps.length,
      itemBuilder: (context, index) => _buildGridItem(_chirps[index]),
    );
  }

  Widget _buildReelsGrid() {
    if (_reels.isNotEmpty) {
      return GridView.builder(
        padding: const EdgeInsets.all(2),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          crossAxisSpacing: 2,
          mainAxisSpacing: 2,
          childAspectRatio: 1,
        ),
        itemCount: _reels.length,
        itemBuilder: (context, index) => _buildReelGridItem(_reels[index]),
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SvgPicture.asset(
            'assets/icons/video_library.svg',
            width: 64,
            height: 64,
            colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
          ),
          const SizedBox(height: 16),
          Text(
            'No Reels yet',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: SparrowColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'When you create Reels, they\'ll appear here.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SparrowColors.textTertiary,
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: () => context.go(SparrowConstants.routeCreateReel),
            icon: SvgPicture.asset('assets/icons/video.svg', width: 20, height: 20, colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn)),
            label: const Text('Create Reel'),
          ),
        ],
      ),
    );
  }

  Widget _buildSavedGrid() {
    final isGuest = GuestMode.isGuestMode;

    if (isGuest) {
      return _buildGuestSavedEmpty();
    }

    // Items for the currently selected collection (or all saved)
    final itemsForCollection = _selectedCollectionId == null
        ? _savedPosts
        : (_collectionItems[_selectedCollectionId] ?? []);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Collections selector row
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Text(
                'Collections',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              IconButton(
                icon: const Icon(
                  Icons.add,
                  size: 20,
                  color: SparrowColors.primary,
                ),
                onPressed: _showCreateCollectionDialog,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                tooltip: 'New collection',
              ),
            ],
          ),
        ),
        SizedBox(
          height: 64,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: _collections.length + 1,
            itemBuilder: (context, index) {
              final isAll = index == 0;
              final collection = isAll
                  ? null
                  : _collections[index - 1];
              final isSelected = _selectedCollectionId ==
                  (isAll ? null : collection!['id']);
              return GestureDetector(
                onTap: () => _selectCollection(isAll ? null : collection!['id']),
                child: Container(
                  margin: index == 0
                      ? const EdgeInsets.only(left: 16, right: 8)
                      : const EdgeInsets.only(right: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? SparrowColors.primary.withValues(alpha: 0.15)
                        : SparrowColors.surfaceVariant,
                    borderRadius: BorderRadius.circular(20),
                    border: isSelected
                        ? Border.all(color: SparrowColors.primary, width: 1.5)
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!isSelected)
                        Icon(
                          Icons.bookmark_border,
                          size: 16,
                          color: isSelected
                              ? SparrowColors.primary
                              : SparrowColors.textSecondary,
                        ),
                      const SizedBox(width: 6),
                      Text(
                        isAll ? 'All Saved' : (collection!['name'] ?? 'Collection'),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isSelected
                              ? SparrowColors.primary
                              : SparrowColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),

        // Items grid
        Expanded(
          child: itemsForCollection.isEmpty
              ? _buildSavedEmpty(collectionName: _selectedCollectionId == null
                  ? null
                  : _collections
                      .firstWhere((c) => c['id'] == _selectedCollectionId, orElse: () => {})['name'])
              : GridView.builder(
                  padding: const EdgeInsets.all(2),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 2,
                    mainAxisSpacing: 2,
                    childAspectRatio: 1,
                  ),
                  itemCount: itemsForCollection.length,
                  itemBuilder: (context, index) {
                    final item = itemsForCollection[index];
                    if (item['_isReel'] == true) {
                      return _buildReelGridItem(
                        item,
                        savedView: true,
                        collectionId: _selectedCollectionId,
                      );
                    }
                    return _buildGridItem(
                      item,
                      savedView: true,
                      collectionId: _selectedCollectionId,
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildGuestSavedEmpty() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SvgPicture.asset(
            'assets/icons/bookmark.svg',
            width: 64,
            height: 64,
            colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
          ),
          const SizedBox(height: 16),
          Text(
            'Sign in to save',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: SparrowColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Posts and Reels you save will appear here.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SparrowColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSavedEmpty({String? collectionName}) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SvgPicture.asset(
            'assets/icons/bookmark.svg',
            width: 64,
            height: 64,
            colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
          ),
          const SizedBox(height: 16),
          Text(
            collectionName != null
                ? 'No items in "$collectionName"'
                : 'No saved items',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: SparrowColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            collectionName != null
                ? 'Save posts and Reels to this collection.'
                : 'Posts and Reels you save will appear here.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SparrowColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleChirpPin(Map<String, dynamic> chirp) async {
    final userId = SupabaseService().currentUser?.id;
    final chirpId = chirp['id'] as String?;
    if (userId == null || chirpId == null || chirp['user_id'] != userId) return;
    final wasPinned = chirp['pinned_at'] != null;
    try {
      final pinnedAt = await SupabaseService().client.rpc(
        'set_profile_chirp_pin',
        params: {'p_chirp_id': chirpId, 'p_is_pinned': !wasPinned},
      );
      if (!mounted) return;
      final updated = Map<String, dynamic>.from(chirp)..['pinned_at'] = pinnedAt;
      setState(() {
        _chirps = _chirps
            .map((item) => item['id'] == chirpId ? updated : item)
            .toList();
        sortChirpsForProfile(_chirps);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(wasPinned ? 'Removed from profile pins' : 'Pinned to your profile')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update pin: $error')),
        );
      }
    }
  }

  Widget _buildGridItem(
    Map<String, dynamic> chirp, {
    bool savedView = false,
    bool likedView = false,
    String? collectionId,
  }) {
    final mediaUrls = _getMediaUrls(chirp);
    if (mediaUrls.isEmpty) return const SizedBox.shrink();

    final mediaUrl = mediaUrls.first;
    final media = chirp['media'] as List<dynamic>? ?? const [];
    final selectedMedia = media.cast<dynamic>().firstWhere(
      (m) => m is Map && m['url'] == mediaUrl,
      orElse: () => const <String, dynamic>{},
    );
    final isVideo = selectedMedia is Map && selectedMedia['type'] == 'video';

    return GestureDetector(
      onTap: () => context.push('${SparrowConstants.routeFeed}/chirp/${chirp['id']}'),
      onLongPress: () => savedView || likedView
          ? _showGridItemActions(
              chirp,
              savedView: savedView,
              likedView: likedView,
              collectionId: collectionId,
            )
          : _confirmDeleteGridItem(chirp),
      child: Stack(
        fit: StackFit.expand,
        children: [
          SparrowMediaImage(
            imageUrl: mediaUrl,
            fit: BoxFit.cover,
            placeholder: (context, url) => Container(
              color: SparrowColors.surfaceVariant,
              child: Center(
                child: CircularProgressIndicator(
                  color: SparrowColors.primary,
                  strokeWidth: 1.5,
                ),
              ),
            ),
            errorWidget: (context, url, error) => Container(
              color: SparrowColors.surfaceVariant,
              child: SvgPicture.asset(
                'assets/icons/photo_library.svg',
                width: 32,
                height: 32,
                colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
              ),
            ),
          ),
          if (chirp['user_id'] == SupabaseService().currentUser?.id)
            Positioned(
              top: 2,
              left: 2,
              child: Material(
                color: Colors.black.withValues(alpha: 0.65),
                shape: const CircleBorder(),
                child: IconButton(
                  tooltip: chirp['pinned_at'] != null ? 'Unpin from profile' : 'Pin to profile',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                  onPressed: () => _toggleChirpPin(chirp),
                  icon: Icon(
                    Icons.push_pin,
                    size: 18,
                    color: chirp['pinned_at'] != null ? SparrowColors.primary : Colors.white,
                  ),
                ),
              ),
            ),
          if (isVideo)
            Positioned(
              bottom: 4,
              right: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: SvgPicture.asset(
                  'assets/icons/play.svg',
                  width: 14,
                  height: 14,
                  colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildReelGridItem(
    Map<String, dynamic> reel, {
    bool savedView = false,
    bool likedView = false,
    String? collectionId,
  }) {
    final thumb = reel['thumbnail_url'] as String? ?? reel['video_url'] as String?;
    if (thumb == null || thumb.isEmpty) return const SizedBox.shrink();

    return GestureDetector(
      onTap: () => context.push('${SparrowConstants.routeReels}/reel/${reel['id']}'),
      onLongPress: () => savedView || likedView
          ? _showGridItemActions(
              reel,
              isReel: true,
              savedView: savedView,
              likedView: likedView,
              collectionId: collectionId,
            )
          : _confirmDeleteGridItem(reel, isReel: true),
      child: Stack(
        fit: StackFit.expand,
        children: [
          SparrowMediaImage(
            imageUrl: thumb,
            fit: BoxFit.cover,
            placeholder: (context, url) => Container(
              color: SparrowColors.surfaceVariant,
              child: Center(
                child: CircularProgressIndicator(
                  color: SparrowColors.primary,
                  strokeWidth: 1.5,
                ),
              ),
            ),
            errorWidget: (context, url, error) => Container(
              color: SparrowColors.surfaceVariant,
              child: SvgPicture.asset(
                'assets/icons/video_library.svg',
                width: 32,
                height: 32,
                colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
              ),
            ),
          ),
          Positioned(
            bottom: 4,
            right: 4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(4),
              ),
              child: SvgPicture.asset(
                'assets/icons/play.svg',
                width: 14,
                height: 14,
                colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showGridItemActions(
    Map<String, dynamic> item, {
    bool isReel = false,
    bool savedView = false,
    bool likedView = false,
    String? collectionId,
  }) {
    final mediaName = isReel ? 'reel' : 'chirp';
    final actionLabel = likedView
        ? 'Remove flutter'
        : collectionId != null
            ? 'Remove from collection'
            : 'Unsave $mediaName';
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SparrowColors.surface,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: SvgPicture.asset(
                likedView
                    ? 'assets/icons/heart.svg'
                    : 'assets/icons/bookmark.svg',
                width: 24,
                height: 24,
                colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
              ),
              title: Text(actionLabel),
              onTap: () {
                Navigator.pop(sheetContext);
                _removeGridItem(
                  item,
                  isReel: isReel,
                  savedView: savedView,
                  likedView: likedView,
                  collectionId: collectionId,
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  void _removeGridItem(
    Map<String, dynamic> item, {
    bool isReel = false,
    bool savedView = false,
    bool likedView = false,
    String? collectionId,
  }) {
    AuthGuard.run(context, onAuthenticated: () async {
      final userId = SupabaseService().currentUser?.id;
      final itemId = item['id'] as String?;
      if (userId == null || itemId == null) return;
      try {
        if (likedView) {
          await SupabaseService().client
              .from(isReel ? 'reel_likes' : 'post_likes')
              .delete()
              .eq('user_id', userId)
              .eq(isReel ? 'reel_id' : 'post_id', itemId);
        } else if (savedView && collectionId != null) {
          await SupabaseService().removeFromCollection(
            collectionId: collectionId,
            chirpId: isReel ? null : itemId,
            reelId: isReel ? itemId : null,
          );
        } else if (savedView) {
          await SupabaseService().client
              .from(SparrowConstants.tableSavedChirps)
              .delete()
              .eq('user_id', userId)
              .eq(isReel ? 'reel_id' : 'post_id', itemId);
        } else {
          return;
        }

        if (!mounted) return;
        final message = likedView
            ? 'Flutter removed'
            : collectionId != null
                ? 'Removed from collection'
                : isReel
                    ? 'Reel unsaved'
                    : 'Chirp unsaved';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            behavior: SnackBarBehavior.floating,
          ),
        );
        await _loadAll();
        final selectedCollectionId = _selectedCollectionId;
        if (selectedCollectionId != null) {
          await _loadCollectionItems(selectedCollectionId);
        }
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not update item: $error'),
              backgroundColor: SparrowColors.error,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    }, actionName: likedView ? 'flutter' : 'save');
  }

  List<String> _getMediaUrls(Map<String, dynamic> chirp) {
    final media = chirp['media'] as List<dynamic>?;
    if (media == null) return [];

    return media
        .where((m) =>
            m is Map &&
            m['url'] != null &&
            m['url'].toString().isNotEmpty)
        .map((m) => m['url'].toString())
        .toList();
  }

  void _showMenuOptions() {
    final isGuest = GuestMode.isGuestMode;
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
            if (isGuest)
              ListTile(
                leading: SvgPicture.asset('assets/icons/person_add.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
                title: const Text('Switch to Real Account'),
                onTap: () {
                  Navigator.pop(context);
                  GuestMode.exitGuestMode(context);
                },
              ),
            if (!isGuest)
              ListTile(
                leading: SvgPicture.asset('assets/icons/settings.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
                title: const Text('Settings'),
                onTap: () {
                  Navigator.pop(context);
                  context.go(SparrowConstants.routeSettings);
                },
              ),
            ListTile(
              leading: SvgPicture.asset('assets/icons/send.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
              title: const Text('Share Profile'),
              onTap: () {
                Navigator.pop(context);
                final username = _profile?['username'] as String?;
                if (username == null || username.isEmpty) return;
                ShareSheet.show(
                  context,
                  link: 'sparrow://user/$username',
                  shareText: 'Check out my profile on Sparrow @$username!',
                );
              },
            ),
            ListTile(
              leading: SvgPicture.asset('assets/icons/info.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
              title: const Text('About'),
              onTap: () {
                Navigator.pop(context);
                _showAboutDialog();
              },
            ),
            const Divider(color: SparrowColors.divider),
            if (!isGuest)
              ListTile(
                leading: SvgPicture.asset(
                  'assets/icons/logout.svg',
                  width: 24,
                  height: 24,
                  colorFilter: ColorFilter.mode(SparrowColors.error, BlendMode.srcIn),
                ),
                title: Text(
                  'Log Out',
                  style: TextStyle(color: SparrowColors.error),
                ),
                onTap: () async {
                  Navigator.pop(context);
                  await SupabaseService().signOut();
                  if (mounted) {
                    context.go(SparrowConstants.routeLogin);
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showAboutDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
        ),
        title: const Text('About Sparrow'),
        content: Text(
          'Sparrow v${SparrowConstants.appVersion}\n\nYour visual social world.\n\n'
          'Posts, Reels, Stories, and DMs in one place.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  final int count;
  final String label;
  final VoidCallback onTap;

  const _StatItem({
    required this.count,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Column(
          children: [
            Text(
              formatSocialCount(count),
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SparrowColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }


}

class _SliverTabBarDelegate extends SliverPersistentHeaderDelegate {
  final TabBar tabBar;

  _SliverTabBarDelegate(this.tabBar);

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return Container(
      color: SparrowColors.background,
      child: tabBar,
    );
  }

  @override
  double get maxExtent => tabBar.preferredSize.height;

  @override
  double get minExtent => tabBar.preferredSize.height;

  @override
  bool shouldRebuild(covariant SliverPersistentHeaderDelegate oldDelegate) {
    return false;
  }
}