import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/presentation/components/sparrow_media_image.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/guest_mode.dart';
import 'package:sparrow/core/utils/feed_pagination.dart';
import 'package:sparrow/services/supabase_service.dart';

class ExploreScreen extends StatefulWidget {
  const ExploreScreen({super.key});

  @override
  State<ExploreScreen> createState() => _ExploreScreenState();
}

class _ExploreScreenState extends State<ExploreScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final ScrollController _scrollController = ScrollController();
  List<Map<String, dynamic>> _chirps = [];
  bool _isLoading = false;
  bool _hasMore = true;
  String? _loadError;
  int _page = 0;
  FeedPageCursor? _cursor;
  int _requestGeneration = 0;
  int _selectedGridCount = 3;
  String _selectedCategory = 'For You';
  static const int _perPage = 20;
  static const int _maxForYouRows = 10000;
  static const List<String> _categories = ['For You', 'Following', 'Reels'];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _categories.length, vsync: this);
    _loadPosts();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadPosts({bool refresh = false}) async {
    if (_isLoading && !refresh) return;
    final requestGeneration = ++_requestGeneration;
    final requestedCategory = _selectedCategory;
    final requestedPage = refresh ? 0 : _page;
    final maxRows = requestedCategory == 'For You' ? _maxForYouRows : null;
    final request = requestedCategory == 'For You'
        ? feedPageRequest(
            page: requestedPage,
            pageSize: _perPage,
            maxRows: maxRows,
          )
        : feedKeysetPageRequest(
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
      var fetchedPosts = <Map<String, dynamic>>[];

      if (requestedCategory == 'For You') {
        // Keep Explore on the same server-ranked recommendation path as Home.
        if (request.limit > 0) {
          fetchedPosts = await SupabaseService().getForYouPosts(
            limit: request.limit,
            offset: request.offset,
          );
        }
      } else if (requestedCategory == 'Following') {
        final currentUserId = SupabaseService().currentUser?.id;
        if (currentUserId != null) {
          final followsResponse = await SupabaseService().client
              .from(SparrowConstants.tableFollows)
              .select('following_id')
              .eq('follower_id', currentUserId);
          final followedIds = (followsResponse as List)
              .map((row) => row['following_id'] as String?)
              .whereType<String>()
              .toSet();

          if (followedIds.isNotEmpty) {
            var query = SupabaseService().client
                .from(SparrowConstants.tableChirps)
                .select('''
                  *,
                  profiles:user_id (id, username, display_name, avatar_url),
                  flutters:post_likes (count),
                  comments:post_comments (count)
                ''')
                .inFilter('user_id', followedIds.toList());
            final after = request.after;
            if (after != null) query = query.or(feedKeysetFilter(after));
            final response = await query
                .order('created_at', ascending: false)
                .order('id', ascending: false)
                .limit(request.limit);
            fetchedPosts = List<Map<String, dynamic>>.from(response);
          }
        }
      }

      if (!mounted ||
          requestGeneration != _requestGeneration ||
          requestedCategory != _selectedCategory) return;
      final result = evaluateFeedPage(
        currentRows: _chirps,
        fetchedRows: fetchedPosts,
        request: request,
        refresh: refresh,
        maxRows: maxRows,
      );

      setState(() {
        _chirps = result.rows;
        _hasMore = result.hasMore;
        _page = result.nextPage;
        if (request.useKeyset) _cursor = result.nextCursor;
        _isLoading = false;
      });

      if (result.shouldFetchNext && requestGeneration == _requestGeneration) {
        await _loadPosts();
      }
    } catch (_) {
      if (!mounted || requestGeneration != _requestGeneration) return;
      setState(() {
        _isLoading = false;
        _loadError = 'Couldn’t load chirps. Check your connection and try again.';
      });
    }
  }

  void _onScroll() {
    if (!_hasMore || _isLoading || _loadError != null) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 300) {
      _loadPosts();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.socialBackground,
      appBar: AppBar(
        backgroundColor: context.socialBackground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        toolbarHeight: 60,
        titleSpacing: 12,
        title: Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                label: 'Search',
                child: GestureDetector(
                  onTap: () => context.go(SparrowConstants.routeSearch),
                  child: Container(
                    height: 40,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: context.socialSurface,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.search,
                          size: 21,
                          color: context.socialSecondaryText,
                        ),
                        const SizedBox(width: 9),
                        Text(
                          'Search',
                          style: TextStyle(
                            color: context.socialSecondaryText,
                            fontSize: 16,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (GuestMode.isGuestMode) ...[
              const SizedBox(width: 8),
              Semantics(
                label: 'Guest mode',
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: context.socialAction.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    'Guest',
                    style: TextStyle(
                      color: context.socialAction,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          IconButton(
            tooltip: _selectedGridCount == 3
                ? 'Switch to two-column grid'
                : 'Switch to three-column grid',
            onPressed: () => setState(
              () => _selectedGridCount = _selectedGridCount == 3 ? 2 : 3,
            ),
            icon: Icon(
              _selectedGridCount == 3 ? Icons.grid_view : Icons.view_agenda_outlined,
              color: context.socialText,
            ),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(44),
          child: TabBar(
            controller: _tabController,
            dividerColor: context.socialBorder,
            indicatorColor: context.socialAction,
            indicatorWeight: 2,
            labelColor: context.socialText,
            unselectedLabelColor: context.socialSecondaryText,
            labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            unselectedLabelStyle:
                const TextStyle(fontSize: 14, fontWeight: FontWeight.w400),
            tabs: _categories.map((category) => Tab(text: category)).toList(),
            onTap: (index) => _selectCategory(_categories[index]),
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 935),
          child: RefreshIndicator(
            onRefresh: () => _loadPosts(refresh: true),
            color: context.socialAction,
            backgroundColor: context.socialElevatedSurface,
            child: _buildContent(),
          ),
        ),
      ),
    );
  }

  void _selectCategory(String category) {
    if (category == 'Reels') {
      // Reels is a destination, not a grid category. Keep the grid tab state
      // aligned with the category that will be shown when the user returns.
      _tabController.animateTo(
        _categories.indexOf(_selectedCategory),
        duration: SparrowConstants.animationFast,
      );
      context.go(SparrowConstants.routeReels);
      return;
    }
    if (_selectedCategory == category &&
        _chirps.isNotEmpty &&
        _loadError == null) return;

    // Invalidate any in-flight page before clearing the previous category.
    _requestGeneration++;
    setState(() {
      _selectedCategory = category;
      _chirps = [];
      _page = 0;
      _cursor = null;
      _hasMore = true;
      _loadError = null;
      _isLoading = false;
    });
    _loadPosts(refresh: true);
  }

  Widget _buildContent() {
    if (_chirps.isEmpty && _isLoading) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.55,
            child: Center(
              child: CircularProgressIndicator(color: context.socialAction),
            ),
          ),
        ],
      );
    }

    if (_chirps.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.65,
            child: _loadError != null ? _buildErrorState() : _buildEmptyState(),
          ),
        ],
      );
    }

    final showFooter = _isLoading || _loadError != null || _hasMore;
    return GridView.builder(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(2),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: _selectedGridCount,
        crossAxisSpacing: 2,
        mainAxisSpacing: 2,
        childAspectRatio: 1,
      ),
      itemCount: _chirps.length + (showFooter ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= _chirps.length) {
          if (_loadError != null) return _buildRetryGridItem();
          return _buildLoadingGridItem();
        }
        return _buildGridPost(_chirps[index]);
      },
    );
  }

  Widget _buildGridPost(Map<String, dynamic> chirp) {
    final mediaItems = _getMediaItems(chirp);
    final firstItem = mediaItems.isNotEmpty ? mediaItems.first : null;
    final mediaUrl = firstItem?['url']?.toString();
    final isVideo = firstItem?['type'] == 'video';
    final isCarousel = mediaItems.length > 1;

    return Semantics(
      button: true,
      label: isVideo ? 'Open video chirp' : 'Open photo chirp',
      child: GestureDetector(
        onTap: () {
          context.push('${SparrowConstants.routeFeed}/chirp/${chirp['id']}');
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (mediaUrl != null)
              SparrowMediaImage(
                imageUrl: mediaUrl,
                fit: BoxFit.cover,
                placeholder: (context, url) => Container(
                  color: context.socialSurface,
                ),
                errorWidget: (context, url, error) => Container(
                  color: context.socialSurface,
                  child: Center(
                    child: Icon(
                      Icons.image_not_supported_outlined,
                      color: context.socialSecondaryText,
                      size: 28,
                    ),
                  ),
                ),
              )
            else
              Container(
                color: context.socialSurface,
                child: Center(
                  child: Icon(
                    Icons.image_outlined,
                    color: context.socialSecondaryText,
                    size: 28,
                  ),
                ),
              ),
            if (isCarousel || isVideo)
              Positioned(
                top: 6,
                right: 6,
                child: IgnorePointer(
                  child: isCarousel
                      ? const Icon(
                          Icons.collections_outlined,
                          color: Colors.white,
                          size: 19,
                          shadows: [Shadow(color: Colors.black54, blurRadius: 3)],
                        )
                      : SvgPicture.asset(
                          'assets/icons/reels_filled.svg',
                          width: 19,
                          height: 19,
                          colorFilter: const ColorFilter.mode(
                            Colors.white,
                            BlendMode.srcIn,
                          ),
                        ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Map<String, dynamic>> _getMediaItems(Map<String, dynamic> chirp) {
    final media = chirp['media'] as List?;
    if (media == null) return const [];
    return media
        .where((item) => item is Map)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .where((item) => item['url']?.toString().isNotEmpty == true)
        .toList();
  }

  Widget _buildLoadingGridItem() {
    return Container(
      color: context.socialSurface,
      child: Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
            color: context.socialSecondaryText,
            strokeWidth: 1.5,
          ),
        ),
      ),
    );
  }

  Widget _buildRetryGridItem() {
    return Semantics(
      button: true,
      label: 'Retry loading chirps',
      child: GestureDetector(
        onTap: () => _loadPosts(refresh: _page == 0),
        child: Container(
          color: context.socialSurface,
          child: Center(
            child: Icon(Icons.refresh, color: context.socialSecondaryText),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 46,
              color: context.socialSecondaryText,
            ),
            const SizedBox(height: 16),
            Text(
              _loadError!,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.socialSecondaryText, fontSize: 14),
            ),
            const SizedBox(height: 16),
            TextButton(
              onPressed: () => _loadPosts(refresh: true),
              child: const Text('Try again'),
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
            Icon(
              Icons.grid_on_outlined,
              size: 52,
              color: context.socialSecondaryText,
            ),
            const SizedBox(height: 18),
            Text(
              _selectedCategory == 'Following'
                  ? 'No chirps from followed accounts'
                  : _selectedCategory == 'For You'
                      ? 'Your Explore feed is getting ready'
                      : 'No chirps yet',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.socialText,
                fontSize: 20,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _selectedCategory == 'Following'
                  ? 'Follow people to see their chirps here.'
                  : _selectedCategory == 'For You'
                      ? 'Explore Sparrow and interact with chirps to tune your recommendations.'
                      : 'Photos and videos from the community will appear here.',
              textAlign: TextAlign.center,
              style: TextStyle(color: context.socialSecondaryText, fontSize: 14),
            ),

          ],
        ),
      ),
    );
  }
}
