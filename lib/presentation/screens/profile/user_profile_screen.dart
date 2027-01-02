import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/presentation/components/highlight_strip.dart';
import 'package:sparrow/presentation/components/highlight_viewer.dart';
import 'package:sparrow/presentation/components/sparrow_media_image.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/services/conversation_service.dart';
import 'package:sparrow/core/utils/auth_guard.dart';
import 'package:sparrow/core/utils/chirp_sort.dart';
import 'package:sparrow/core/utils/social_feed_format.dart';
import 'package:sparrow/presentation/components/followers_list_sheet.dart';
import 'package:sparrow/presentation/components/profile_reviews_section.dart';
import 'package:sparrow/presentation/components/sparrow_bottom_nav.dart';
import 'package:sparrow/presentation/screens/moderation/report_screen.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class UserProfileScreen extends StatefulWidget {
  final String username;

  const UserProfileScreen({super.key, required this.username});

  @override
  State<UserProfileScreen> createState() => _UserProfileScreenState();
}

class _UserProfileScreenState extends State<UserProfileScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  Map<String, dynamic>? _profile;
  List<Map<String, dynamic>> _chirps = [];
  List<Map<String, dynamic>> _taggedPosts = [];
  List<Map<String, dynamic>> _highlights = [];
  List<Map<String, dynamic>> _reels = [];
  bool _isLoading = true;
  int _postsCount = 0;
  int _followersCount = 0;
  int _followingCount = 0;
  bool _isFollowing = false;
  bool _followRequested = false;
  bool _followBusy = false;
  bool _isOwnProfile = false;

  String get _followButtonLabel =>
      _isFollowing ? 'Following' : _followRequested ? 'Requested' : 'Follow';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _loadProfile();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    try {
      final profile = await SupabaseService().getProfileByUsername(widget.username);
      if (profile == null) {
        if (mounted) {
          setState(() => _isLoading = false);
        }
        return;
      }

      final currentUserId = SupabaseService().currentUser?.id;
      _isOwnProfile = currentUserId == profile['id'];

      final followersCount = await SupabaseService().getFollowersCount(profile['id']);
      final followingCount = await SupabaseService().getFollowingCount(profile['id']);
      String followStatus = 'none';

      if (!_isOwnProfile && currentUserId != null) {
        followStatus = await SupabaseService().getFollowStatus(profile['id']);
      }

      if (mounted) {
        setState(() {
          _profile = profile;
          _followersCount = followersCount;
          _followingCount = followingCount;
          _isFollowing = followStatus == 'following';
          _followRequested = followStatus == 'requested';
          _isLoading = false;
        });
        await Future.wait([
          _loadPosts(),
          _loadReels(),
          _loadTaggedPosts(),
          _loadHighlights(),
        ]);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _loadHighlights() async {
    final profileId = _profile?['id'] as String?;
    if (profileId == null) return;
    try {
      final highlights = await SupabaseService().fetchHighlights(profileId);
      if (mounted) setState(() => _highlights = highlights);
    } catch (_) {
      // A private account or a failed read leaves the strip empty.
      if (mounted) setState(() => _highlights = []);
    }
  }

  Future<void> _loadTaggedPosts() async {
    if (_profile == null) return;
    final profileId = _profile!['id'] as String?;
    if (profileId == null) return;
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
          .eq('user_id', profileId)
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
      // A private account or a failed read leaves the tab empty, not broken.
      if (mounted) setState(() => _taggedPosts = []);
    }
  }

  Future<void> _loadPosts() async {
    if (_profile == null) return;

    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableChirps)
          .select()
          .eq('user_id', _profile!['id'])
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
    if (_profile == null) return;

    try {
      final response = await SupabaseService().client
          .from(SparrowConstants.tableReels)
          .select()
          .eq('user_id', _profile!['id'])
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

  Future<void> _openChatWithProfile() async {
    if (_profile == null) return;

    AuthGuard.run(context, onAuthenticated: () async {
      final targetId = _profile!['id'] as String?;
      if (targetId == null) return;

      final conversationId = await ConversationService.startConversation(targetId);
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
    }, actionName: 'message');
  }

  Future<void> _toggleFollow() async {
    if (_profile == null || _isOwnProfile || _followBusy) return;
    final targetId = _profile!['id'] as String;
    setState(() => _followBusy = true);

    try {
      if (_isFollowing) {
        await SupabaseService().unfollowUser(targetId);
        if (mounted) {
          setState(() {
            _isFollowing = false;
            if (_followersCount > 0) _followersCount--;
          });
        }
      } else if (_followRequested) {
        await SupabaseService().cancelFollowRequest(targetId);
        if (mounted) setState(() => _followRequested = false);
      } else {
        final isFollowing = await SupabaseService().followUser(targetId);
        if (mounted) {
          setState(() {
            _isFollowing = isFollowing;
            _followRequested = !isFollowing;
            if (isFollowing) _followersCount++;
          });
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not update follow status: $error'),
            backgroundColor: SparrowColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _followBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: _profile != null
            ? Text(
                _profile!['username'] ?? '',
                style: const TextStyle(fontWeight: FontWeight.w600),
              )
            : const Text('Profile'),
        actions: _isOwnProfile
            ? [
                IconButton(
                  icon: SvgPicture.asset(
                    'assets/icons/menu.svg',
                    width: 26,
                    height: 26,
                    colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
                  ),
                  onPressed: () => _showMenuOptions(),
                ),
              ]
            : [
                IconButton(
                  tooltip: _followButtonLabel,
                  icon: Icon(
                    _isFollowing
                        ? Icons.person_remove_alt_1_outlined
                        : _followRequested
                            ? Icons.hourglass_top_rounded
                            : Icons.person_add_alt_1_outlined,
                  ),
                  onPressed: _followBusy ? null : _toggleFollow,
                ),
                IconButton(
                  icon: SvgPicture.asset(
                    'assets/icons/more_vert.svg',
                    width: 26,
                    height: 26,
                    colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
                  ),
                  onPressed: () => _showUserOptions(),
                ),
              ],
      ),
      body: _isLoading
          ? Center(child: CircularProgressIndicator(color: SparrowColors.primary))
          : _profile == null
              ? _buildUserNotFound()
              : RefreshIndicator(
                  onRefresh: _loadProfile,
                  color: SparrowColors.primary,
                  backgroundColor: SparrowColors.surface,
                  child: NestedScrollView(
                    headerSliverBuilder: (context, innerBoxIsScrolled) => [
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
                          const Tab(icon: SparrowIcon('star')),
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
                        ProfileReviewsSection(
                          profileId: _profile!['id'] as String,
                          isOwnProfile: _isOwnProfile,
                        ),
                        _buildTaggedGrid(),
                      ],
                    ),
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
            final id = _profile?['id'] as String?;
            if (id != null) {
              FollowersListSheet.show(context, profileId: id, isFollowers: true);
            }
          },
        ),
        _StatItem(
          count: _followingCount,
          label: 'Following',
          onTap: () {
            final id = _profile?['id'] as String?;
            if (id != null) {
              FollowersListSheet.show(context, profileId: id, isFollowers: false);
            }
          },
        ),
      ],
    );
  }

  Widget _buildBio() {
    final displayName = _profile?['display_name'] as String?;
    final bio = _profile?['bio'] as String?;
    final website = _profile?['website'] as String?;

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
    if (_isOwnProfile) {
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
                  colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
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

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: ElevatedButton(
              onPressed: _followBusy ? null : _toggleFollow,
              style: ElevatedButton.styleFrom(
                backgroundColor: (_isFollowing || _followRequested)
                    ? SparrowColors.surfaceVariant
                    : SparrowColors.primary,
                foregroundColor: (_isFollowing || _followRequested)
                    ? SparrowColors.textPrimary
                    : SparrowColors.textOnPrimary,
                side: (_isFollowing || _followRequested)
                    ? BorderSide(color: SparrowColors.border, width: 1)
                    : BorderSide.none,
                padding: const EdgeInsets.symmetric(vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                ),
              ),
              child: Text(_followButtonLabel),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: OutlinedButton(
              onPressed: () => _openChatWithProfile(),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                ),
              ),
              child: const Text('Message'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHighlightsStrip() {
    if (_highlights.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: HighlightStrip(
        highlights: _highlights,
        currentUserId: SupabaseService().currentUser?.id,
        onOpen: (highlight) => openHighlightViewer(
          context,
          highlight: highlight,
          ownerId: highlight['user_id']?.toString() ?? '',
          profile: _profile,
        ),
      ),
    );
  }

  Widget _buildTaggedGrid() {
    if (_taggedPosts.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No tagged posts yet',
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
        ],
      ),
    );
  }

  Widget _buildReelGridItem(Map<String, dynamic> reel) {
    final thumb = reel['thumbnail_url'] as String? ?? reel['video_url'] as String?;
    if (thumb == null || thumb.isEmpty) return const SizedBox.shrink();

    return GestureDetector(
      onTap: () => context.push('${SparrowConstants.routeReels}/reel/${reel['id']}'),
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


  Widget _buildGridItem(Map<String, dynamic> chirp) {
    final mediaUrls = _getMediaUrls(chirp);
    if (mediaUrls.isEmpty) return const SizedBox.shrink();

    final mediaUrl = mediaUrls.first;
    final isVideo = chirp['media']?.firstWhere(
      (m) => m['url'] == mediaUrl,
      orElse: () => <String, dynamic>{},
    )['type'] == 'video';

    return GestureDetector(
      onTap: () => context.push('${SparrowConstants.routeFeed}/chirp/${chirp['id']}'),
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
          if (chirp['pinned_at'] != null)
            Positioned(
              top: 6,
              left: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Padding(
                  padding: EdgeInsets.all(5),
                  child: Icon(Icons.push_pin, size: 14, color: Colors.white),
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

  List<String> _getMediaUrls(Map<String, dynamic> chirp) {
    final media = chirp['media'] as List<dynamic>?;
    if (media == null) return [];

    return media
        .where((m) => m['url'] != null && m['url'].toString().isNotEmpty)
        .map((m) => m['url'] as String)
        .toList();
  }

  Widget _buildUserNotFound() {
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
                'assets/icons/person_off.svg',
                width: 40,
                height: 40,
                colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'User not found',
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                color: SparrowColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'The user @${widget.username} doesn\'t exist.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SparrowColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showMenuOptions() {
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
            ListTile(
              leading: SvgPicture.asset('assets/icons/settings.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
              title: const Text('Settings'),
              onTap: () {
                Navigator.pop(context);
                context.go(SparrowConstants.routeSettings);
              },
            ),
            ListTile(
              leading: SvgPicture.asset('assets/icons/help.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
              title: const Text('Help'),
              onTap: () => Navigator.pop(context),
            ),
            ListTile(
              leading: SvgPicture.asset('assets/icons/info.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
              title: const Text('About'),
              onTap: () => Navigator.pop(context),
            ),
            const Divider(color: SparrowColors.divider),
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

  void _showUserOptions() {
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
            ListTile(
              leading: SvgPicture.asset('assets/icons/flag.svg', width: 24, height: 24, colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn)),
              title: const Text('Report'),
              onTap: () {
                Navigator.pop(context);
                final profileId = _profile?['id'] as String?;
                if (profileId == null) return;
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ReportScreen(
                      targetType: 'profile',
                      targetId: profileId,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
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