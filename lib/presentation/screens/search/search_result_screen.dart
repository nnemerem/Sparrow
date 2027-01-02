import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/search_results.dart';
import 'package:sparrow/core/utils/schema_drift.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';
import 'package:sparrow/presentation/components/sparrow_load_error.dart';
import 'package:sparrow/presentation/components/sparrow_media_image.dart';
import 'package:sparrow/presentation/components/sparrow_shimmer.dart';
import 'package:sparrow/services/supabase_service.dart';

/// Dedicated destination for one hashtag, place or audio asset.
///
/// Reached from a discovery search, a caption hashtag, a post's location label
/// or a Reel's music chip, so every one of those opens the same grid instead of
/// silently re-running a text search.
class SearchResultScreen extends StatefulWidget {
  const SearchResultScreen({
    super.key,
    required this.kind,
    required this.value,
  });

  final SearchResultKind kind;

  /// Sigil-free tag, place name or audio asset id.
  final String value;

  @override
  State<SearchResultScreen> createState() => _SearchResultScreenState();
}

class _SearchResultScreenState extends State<SearchResultScreen> {
  bool _loading = true;
  bool _refreshing = false;
  Object? _error;
  List<Map<String, dynamic>> _items = const [];
  Map<String, dynamic>? _audioDetail;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant SearchResultScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.kind != widget.kind || oldWidget.value != widget.value) {
      _load();
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await _fetch();
      final audio = widget.kind == SearchResultKind.audio
          ? await SupabaseService().getAudioAssetDetail(widget.value)
          : null;
      if (!mounted) return;
      setState(() {
        _items = items;
        _audioDetail = audio;
        _error = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<List<Map<String, dynamic>>> _fetch() {
    final service = SupabaseService();
    switch (widget.kind) {
      case SearchResultKind.hashtag:
        return service.searchByHashtag(normalizeHashtag(widget.value));
      case SearchResultKind.location:
        return service.searchByLocation(widget.value.trim());
      case SearchResultKind.audio:
        return service.searchReelsByAudioAsset(widget.value);
    }
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    await _load();
    if (!mounted) return;
    setState(() => _refreshing = false);
  }

  String get _title {
    switch (widget.kind) {
      case SearchResultKind.hashtag:
        return '#${normalizeHashtag(widget.value)}';
      case SearchResultKind.location:
        return widget.value.trim();
      case SearchResultKind.audio:
        final title = _audioDetail?['title'] as String? ??
            _audioDetail?['original_name'] as String?;
        final trimmed = title?.trim();
        return (trimmed == null || trimmed.isEmpty) ? 'Audio' : trimmed;
    }
  }

  String get _iconName {
    switch (widget.kind) {
      case SearchResultKind.hashtag:
        return 'tag';
      case SearchResultKind.location:
        return 'location';
      case SearchResultKind.audio:
        return 'music';
    }
  }

  String _subtitle() {
    final count = _items.length;
    switch (widget.kind) {
      case SearchResultKind.hashtag:
        return '$count ${count == 1 ? 'post' : 'posts'}';
      case SearchResultKind.location:
        return '$count ${count == 1 ? 'post' : 'posts'} at this place';
      case SearchResultKind.audio:
        final profile = _audioDetail?['profiles'] as Map<String, dynamic>?;
        final owner = profile?['username'] as String?;
        final base = '$count ${count == 1 ? 'reel' : 'reels'}';
        return owner == null || owner.isEmpty ? base : '$base · @$owner';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        backgroundColor: SparrowColors.background,
        elevation: 0,
        leading: IconButton(
          icon: SparrowIcon('arrow_back', color: SparrowColors.textPrimary),
          tooltip: 'Back',
          onPressed: () => context.canPop()
              ? context.pop()
              : context.go(SparrowConstants.routeSearch),
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            SparrowIcon(
              _iconName,
              size: 20,
              color: SparrowColors.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: SparrowColors.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(28),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 56, bottom: 10),
              child: Text(
                _loading ? 'Loading…' : _subtitle(),
                style: const TextStyle(
                  color: SparrowColors.textSecondary,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: _refresh,
          color: SparrowColors.primary,
          backgroundColor: SparrowColors.surfaceVariant,
          child: _buildBody(context),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) return _buildLoading();
    final error = _error;
    if (error != null) {
      return SparrowLoadError(
        onRetry: _load,
        error: error,
        title: 'Couldn’t load these results',
        message: _errorCopy(error),
        icon: Icons.search,
      );
    }
    if (_items.isEmpty) return _buildEmpty(context);
    return _buildGrid(context);
  }

  String _errorCopy(Object error) {
    if (isMissingSchemaError(error)) {
      return 'This result page needs the latest database changes. They have not been applied to this account yet.';
    }
    return 'Check your connection and try again.';
  }

  Widget _buildLoading() {
    return GridView.builder(
      padding: const EdgeInsets.all(2),
      physics: const AlwaysScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 2,
        mainAxisSpacing: 2,
      ),
      itemCount: 9,
      itemBuilder: (context, index) => SparrowShimmer(
        child: Container(color: SparrowColors.surfaceVariant),
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final copy = switch (widget.kind) {
      SearchResultKind.hashtag =>
        'No posts use #${normalizeHashtag(widget.value)} yet.',
      SearchResultKind.location =>
        'No posts are tagged ${widget.value.trim()} yet.',
      SearchResultKind.audio => 'No reels use this audio yet.',
    };
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 120),
        Center(
          child: SparrowIcon(_iconName, size: 44, color: SparrowColors.textTertiary),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            copy,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: SparrowColors.textSecondary,
              fontSize: 14,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildGrid(BuildContext context) {
    return GridView.builder(
      padding: const EdgeInsets.all(2),
      physics: const AlwaysScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 2,
        mainAxisSpacing: 2,
      ),
      itemCount: _items.length,
      itemBuilder: (context, index) => _ResultTile(
        item: _items[index],
        kind: widget.kind,
      ),
    );
  }
}

class _ResultTile extends StatelessWidget {
  const _ResultTile({required this.item, required this.kind});

  final Map<String, dynamic> item;
  final SearchResultKind kind;

  String? get _thumbnailUrl {
    if (kind == SearchResultKind.audio) {
      return item['thumbnail_url'] as String?;
    }
    final media = item['media'] as List<dynamic>?;
    if (media == null || media.isEmpty) return null;
    final first = media.first;
    if (first is! Map) return null;
    return first['url'] as String?;
  }

  String? get _targetId {
    final id = item['id'] as String?;
    if (id == null || id.isEmpty) return null;
    return id;
  }

  void _open(BuildContext context) {
    final id = _targetId;
    if (id == null) return;
    final path = kind == SearchResultKind.audio
        ? '${SparrowConstants.routeReels}/reel/$id'
        : '${SparrowConstants.routeFeed}/chirp/$id';
    context.push(path);
  }

  @override
  Widget build(BuildContext context) {
    final url = _thumbnailUrl;
    return GestureDetector(
      onTap: () => _open(context),
      child: DecoratedBox(
        decoration: const BoxDecoration(color: SparrowColors.surfaceVariant),
        child: url == null
            ? Center(
                child: SparrowIcon(
                  kind == SearchResultKind.audio ? 'play' : 'grid',
                  size: 22,
                  color: SparrowColors.textTertiary,
                ),
              )
            : Stack(
                fit: StackFit.expand,
                children: [
                  SparrowMediaImage(
                    imageUrl: url,
                    fit: BoxFit.cover,
                    placeholder: (context, url) =>
                        const ColoredBox(color: SparrowColors.surfaceVariant),
                    errorWidget: (context, url, error) => const ColoredBox(
                      color: SparrowColors.surfaceVariant,
                    ),
                  ),
                  if (kind == SearchResultKind.audio)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: SvgPicture.asset(
                        'assets/icons/play.svg',
                        width: 14,
                        height: 14,
                        colorFilter: const ColorFilter.mode(
                          Colors.white,
                          BlendMode.srcIn,
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}