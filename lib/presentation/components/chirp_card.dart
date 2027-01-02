import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:video_player/video_player.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/presentation/components/sparrow_media_image.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/caption_links.dart';
import 'package:sparrow/core/utils/post_audience.dart';
import 'package:sparrow/core/utils/search_results.dart';
import 'package:sparrow/core/utils/post_tags.dart';
import 'package:sparrow/core/utils/relation_count.dart';
import 'package:sparrow/core/utils/social_feed_format.dart';
import 'package:sparrow/presentation/components/animated_action_button.dart';
import 'package:sparrow/presentation/components/double_tap_flutter_burst.dart';
import 'package:sparrow/presentation/components/flutters_list_sheet.dart';
import 'package:sparrow/services/media_video_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

typedef FlutterCallback = void Function(String chirpId, bool currentlyFluttered);
typedef SaveCallback = void Function(String chirpId);
typedef ShareCallback = void Function(String chirpId);
typedef HideCallback = void Function(String chirpId);
typedef TapCallback = void Function();

class ChirpCard extends StatelessWidget {
  final Map<String, dynamic> chirp;
  final bool isSaved;
  final FlutterCallback onFlutter;
  final SaveCallback onSave;
  final ShareCallback onShare;
  final HideCallback onHide;
  final TapCallback onTap;

  const ChirpCard({
    super.key,
    required this.chirp,
    this.isSaved = false,
    required this.onFlutter,
    required this.onSave,
    required this.onShare,
    required this.onHide,
    required this.onTap,
  });

  String get _chirpId => chirp['id']?.toString() ?? '';

  List<TaggedPerson> get _taggedPeople => taggedPeople(chirp);

  @override
  Widget build(BuildContext context) {
    final profile = chirp['profiles'] is Map
        ? Map<String, dynamic>.from(chirp['profiles'] as Map)
        : null;
    final mediaItems = _getMediaItems();
    final fluttersCount = relationCount(chirp['likes'] ?? chirp['flutters']);
    final commentsCount = relationCount(chirp['comments']);
    final isLiked = _getIsLiked();
    final caption = chirp['caption'] as String?;
    final location = chirp['location'] as String?;
    final createdAt = chirp['created_at'] as String?;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: context.socialBackground,
        border: Border(
          bottom: BorderSide(color: context.socialBorder, width: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(context, profile, location),
          if (mediaItems.isNotEmpty)
            mediaItems.length > 1
                ? _CarouselMedia(
                    items: mediaItems,
                    aspectRatio: _mediaAspectRatio(mediaItems.first),
                    onTap: onTap,
                    onDoubleTap: _onMediaDoubleTap,
                    mediaBuilder: (item) => _buildMediaContent(context, item),
                  )
                : AspectRatio(
                    aspectRatio: _mediaAspectRatio(mediaItems.first),
                    child: DoubleTapFlutterBurst(
                      onTap: onTap,
                      onDoubleTap: _onMediaDoubleTap,
                      child: _buildMediaContent(context, mediaItems.first),
                    ),
                  ),
          _buildActions(context, isLiked),
          if (fluttersCount > 0) _buildFluttersCount(context, fluttersCount),
          if (caption != null && caption.trim().isNotEmpty)
            _ExpandableCaption(
              username: profile?['username']?.toString() ?? 'Unknown',
              caption: caption,
              onUsernameTap: () => _openProfile(context, profile),
            ),
          if (_taggedPeople.isNotEmpty) _buildTaggedLine(context),
          if (postAudienceBadge(chirp['audience']?.toString()) != null)
            _buildAudienceBadge(context),
          if (commentsCount > 0) _buildCommentsPreview(context, commentsCount),
          if (createdAt != null) _buildTimestamp(context, createdAt),
        ],
      ),
    );
  }

  Widget _buildAudienceBadge(BuildContext context) {
    final label = postAudienceBadge(chirp['audience']?.toString());
    if (label == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SparrowIcon('lock', size: 14, color: SparrowColors.textTertiary),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(color: SparrowColors.textSecondary, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildTaggedLine(BuildContext context) {
    final people = taggedPeople(chirp);
    if (people.isEmpty) return const SizedBox.shrink();
    final visible = people.take(2).toList();
    final remaining = people.length - visible.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text(
            'with',
            style: TextStyle(color: SparrowColors.textSecondary, fontSize: 13),
          ),
          for (final person in visible)
            GestureDetector(
              onTap: () => context.push('/user/${person.username}'),
              child: Text(
                '@${person.username}',
                style: const TextStyle(
                  color: SparrowColors.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (remaining > 0)
            Text(
              'and $remaining other${remaining == 1 ? '' : 's'}',
              style: const TextStyle(color: SparrowColors.textSecondary, fontSize: 13),
            ),
        ],
      ),
    );
  }

  List<Map<String, dynamic>> _getMediaItems() {
    final media = chirp['media'] as List?;
    if (media == null) return const [];
    return media
        .where((item) => item is Map)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .where((item) => item['url']?.toString().isNotEmpty == true)
        .toList();
  }

  bool _getIsLiked() => chirp['is_liked'] is List && (chirp['is_liked'] as List).isNotEmpty;

  double _mediaAspectRatio(Map<String, dynamic> item) {
    final width = _numericValue(item['width']);
    final height = _numericValue(item['height']);
    if (width == null || height == null || width <= 0 || height <= 0) {
      return 1;
    }
    // Feed media is capped to Instagram's common 4:5 portrait and 1.91:1
    // landscape bounds rather than allowing extreme aspect ratios.
    return (width / height).clamp(0.8, 1.91).toDouble();
  }

  double? _numericValue(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  void _onMediaDoubleTap() {
    if (!_getIsLiked() && _chirpId.isNotEmpty) onFlutter(_chirpId, false);
  }

  void _openProfile(BuildContext context, Map<String, dynamic>? profile) {
    final username = profile?['username']?.toString();
    if (username != null && username.isNotEmpty) context.push('/user/$username');
  }

  Widget _buildHeader(
    BuildContext context,
    Map<String, dynamic>? profile,
    String? location,
  ) {
    final username = profile?['username']?.toString() ?? '';
    final initial = username.isEmpty ? '?' : username[0].toUpperCase();
    final avatarUrl = profile?['avatar_url']?.toString();

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => _openProfile(context, profile),
            child: CircleAvatar(
              radius: SparrowConstants.avatarSizeMedium / 2,
              backgroundColor: context.socialElevatedSurface,
              backgroundImage: avatarUrl != null && avatarUrl.isNotEmpty
                  ? CachedNetworkImageProvider(avatarUrl)
                  : null,
              child: avatarUrl == null || avatarUrl.isEmpty
                  ? Text(
                      initial,
                      style: TextStyle(
                        color: context.socialText,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    )
                  : null,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: GestureDetector(
              onTap: () => _openProfile(context, profile),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    username.isEmpty ? 'Unknown' : username,
                    style: TextStyle(
                      color: context.socialText,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (location != null && location.isNotEmpty)
                    Text(
                      location,
                      style: TextStyle(
                        color: context.socialText,
                        fontSize: 11,
                        fontWeight: FontWeight.w400,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'More options',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: SvgPicture.asset(
              'assets/icons/more_horiz.svg',
              width: 22,
              height: 22,
              colorFilter: ColorFilter.mode(context.socialText, BlendMode.srcIn),
            ),
            color: context.socialElevatedSurface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            onSelected: (value) async {
              if (value == 'copy_link') {
                await Clipboard.setData(
                  ClipboardData(text: 'sparrow://chirp/$_chirpId'),
                );
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Link copied to clipboard')),
                );
              } else if (value == 'share') {
                onShare(_chirpId);
              } else if (value == 'not_interested') {
                onHide(_chirpId);
              } else if (value == 'report' && context.mounted) {
                context.go('/report/chirp/$_chirpId');
              }
            },
            itemBuilder: (context) => [
              _menuItem(context, 'copy_link', Icons.link_outlined, 'Copy link'),
              _menuItem(context, 'share', Icons.send_outlined, 'Share to…'),
              _menuItem(
                context,
                'not_interested',
                Icons.visibility_off_outlined,
                'Not interested',
              ),
              _menuItem(context, 'report', Icons.flag_outlined, 'Report'),
            ],
          ),
        ],
      ),
    );
  }

  PopupMenuItem<String> _menuItem(
    BuildContext context,
    String value,
    IconData icon,
    String label,
  ) {
    return PopupMenuItem(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 20, color: context.socialText),
          const SizedBox(width: 12),
          Text(label, style: TextStyle(color: context.socialText, fontSize: 14)),
        ],
      ),
    );
  }

  Widget _buildMediaContent(BuildContext context, Map<String, dynamic> item) {
    final mediaUrl = item['url'].toString();
    final isVideo = item['type'] == 'video';
    final altText = item['alt_text'] as String?;

    return Semantics(
      image: true,
      label: altText?.isNotEmpty == true ? altText : (isVideo ? 'Video' : 'Photo'),
      child: SizedBox.expand(
        child: isVideo
            ? _VideoPlayerWidget(videoUrl: mediaUrl)
            : SparrowMediaImage(
                imageUrl: mediaUrl,
                fit: BoxFit.cover,
                width: double.infinity,
                height: double.infinity,
                placeholder: (context, url) => Container(
                  color: context.socialSurface,
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        color: context.socialSecondaryText,
                        strokeWidth: 1.5,
                      ),
                    ),
                  ),
                ),
                errorWidget: (context, url, error) => Container(
                  color: context.socialSurface,
                  child: Center(
                    child: Icon(
                      Icons.image_not_supported_outlined,
                      size: 40,
                      color: context.socialSecondaryText,
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildActions(BuildContext context, bool isLiked) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
      child: Row(
        children: [
          AnimatedActionButton(
            semanticLabel: isLiked ? 'Remove flutter' : 'Flutter chirp',
            icon: SvgPicture.asset(
              isLiked ? 'assets/icons/heart_filled.svg' : 'assets/icons/heart.svg',
              width: 27,
              height: 27,
              colorFilter: ColorFilter.mode(
                isLiked ? context.socialLike : context.socialText,
                BlendMode.srcIn,
              ),
            ),
            onTap: () => onFlutter(_chirpId, isLiked),
          ),
          IconButton(
            tooltip: 'Comment on chirp',
            icon: SvgPicture.asset(
              'assets/icons/social_comment.svg',
              width: 26,
              height: 26,
              colorFilter: ColorFilter.mode(context.socialText, BlendMode.srcIn),
            ),
            onPressed: onTap,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          ),
          IconButton(
            tooltip: 'Share chirp',
            icon: SvgPicture.asset(
              'assets/icons/send.svg',
              width: 25,
              height: 25,
              colorFilter: ColorFilter.mode(context.socialText, BlendMode.srcIn),
            ),
            onPressed: () => onShare(_chirpId),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          ),
          const Spacer(),
          AnimatedActionButton(
            semanticLabel: isSaved ? 'Remove chirp from saved' : 'Save chirp',
            icon: SvgPicture.asset(
              isSaved ? 'assets/icons/bookmark_filled.svg' : 'assets/icons/bookmark.svg',
              width: 26,
              height: 26,
              colorFilter: ColorFilter.mode(context.socialText, BlendMode.srcIn),
            ),
            onTap: () => onSave(_chirpId),
          ),
        ],
      ),
    );
  }

  Widget _buildFluttersCount(BuildContext context, int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 0),
      child: GestureDetector(
        onTap: () {
          FluttersListSheet.show(
            context,
            table: 'post_likes',
            idColumn: 'post_id',
            id: _chirpId,
          );
        },
        child: Text(
          '${formatSocialCount(count)} ${count == 1 ? 'flutter' : 'flutters'}',
          style: TextStyle(
            color: context.socialText,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildCommentsPreview(BuildContext context, int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 5, 14, 0),
      child: GestureDetector(
        onTap: onTap,
        child: Text(
          'View all ${formatSocialCount(count)} comments',
          style: TextStyle(color: context.socialSecondaryText, fontSize: 14),
        ),
      ),
    );
  }

  Widget _buildTimestamp(BuildContext context, String createdAt) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
      child: Text(
        _formatTimestamp(createdAt).toUpperCase(),
        style: TextStyle(
          color: context.socialSecondaryText,
          fontSize: 10,
          letterSpacing: 0.2,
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

class _CarouselMedia extends StatefulWidget {
  final List<Map<String, dynamic>> items;
  final double aspectRatio;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final Widget Function(Map<String, dynamic> item) mediaBuilder;

  const _CarouselMedia({
    required this.items,
    required this.aspectRatio,
    required this.onTap,
    required this.onDoubleTap,
    required this.mediaBuilder,
  });

  @override
  State<_CarouselMedia> createState() => _CarouselMediaState();
}

class _CarouselMediaState extends State<_CarouselMedia> {
  final PageController _pageController = PageController();
  int _currentPage = 0;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: widget.aspectRatio,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            controller: _pageController,
            itemCount: widget.items.length,
            onPageChanged: (page) => setState(() => _currentPage = page),
            itemBuilder: (context, index) {
              final item = widget.items[index];
              return DoubleTapFlutterBurst(
                key: ValueKey(item['url']),
                onTap: widget.onTap,
                onDoubleTap: widget.onDoubleTap,
                child: widget.mediaBuilder(item),
              );
            },
          ),
          Positioned(
            top: 12,
            right: 12,
            child: Semantics(
              label: 'Media ${_currentPage + 1} of ${widget.items.length}',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  '${_currentPage + 1}/${widget.items.length}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 12,
            child: IgnorePointer(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(widget.items.length, (index) {
                  final isCurrent = index == _currentPage;
                  return AnimatedContainer(
                    duration: SparrowConstants.animationFast,
                    width: 6,
                    height: 6,
                    margin: const EdgeInsets.symmetric(horizontal: 2.5),
                    decoration: BoxDecoration(
                      color: isCurrent
                          ? Colors.white
                          : Colors.white.withValues(alpha: 0.4),
                      shape: BoxShape.circle,
                      boxShadow: const [
                        BoxShadow(color: Colors.black26, blurRadius: 2),
                      ],
                    ),
                  );
                }),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ExpandableCaption extends StatefulWidget {
  final String username;
  final String caption;
  final VoidCallback onUsernameTap;

  const _ExpandableCaption({
    required this.username,
    required this.caption,
    required this.onUsernameTap,
  });

  @override
  State<_ExpandableCaption> createState() => _ExpandableCaptionState();
}

class _ExpandableCaptionState extends State<_ExpandableCaption> {
  bool _expanded = false;
  late final TapGestureRecognizer _usernameRecognizer;
  late final TapGestureRecognizer _toggleRecognizer;

  /// Recognizers for the tappable hashtags and mentions in the caption.
  /// Rebuilt with every caption, and always disposed before being replaced.
  final List<TapGestureRecognizer> _linkRecognizers = [];

  @override
  void initState() {
    super.initState();
    _usernameRecognizer = TapGestureRecognizer()..onTap = widget.onUsernameTap;
    _toggleRecognizer = TapGestureRecognizer()
      ..onTap = () => setState(() => _expanded = !_expanded);
  }

  @override
  void didUpdateWidget(covariant _ExpandableCaption oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.caption != widget.caption || oldWidget.username != widget.username) {
      _expanded = false;
      _usernameRecognizer.onTap = widget.onUsernameTap;
    }
  }

  @override
  void dispose() {
    _usernameRecognizer.dispose();
    _toggleRecognizer.dispose();
    _disposeLinkRecognizers();
    super.dispose();
  }

  void _disposeLinkRecognizers() {
    for (final recognizer in _linkRecognizers) {
      recognizer.dispose();
    }
    _linkRecognizers.clear();
  }

  /// Caption text with `#hashtag` and `@mention` tokens wired to the
  /// dedicated result pages and profile routes.
  List<InlineSpan> _linkSpans(BuildContext context, String text) {
    _disposeLinkRecognizers();
    final spans = <InlineSpan>[];
    for (final segment in captionSegments(text)) {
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
          _linkRecognizers.add(recognizer);
          spans.add(TextSpan(
            text: segment.text,
            recognizer: recognizer,
            style: TextStyle(color: context.socialAction),
          ));
        case CaptionSegmentKind.mention:
          final recognizer = TapGestureRecognizer()
            ..onTap = () =>
                context.push('/user/${segment.value.toLowerCase()}');
          _linkRecognizers.add(recognizer);
          spans.add(TextSpan(
            text: segment.text,
            recognizer: recognizer,
            style: TextStyle(color: context.socialAction),
          ));
      }
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final needsExpansion = captionExceedsFeedPreview(widget.caption);
    final visibleCaption = needsExpansion && !_expanded
        ? captionPreviewForFeed(widget.caption)
        : widget.caption.trimRight();
    final baseStyle = TextStyle(
      color: context.socialText,
      fontSize: 14,
      height: 1.35,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 5, 14, 0),
      child: RichText(
        text: TextSpan(
          style: baseStyle,
          children: [
            TextSpan(
              text: widget.username,
              recognizer: _usernameRecognizer,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            TextSpan(text: ' '),
            ..._linkSpans(context, visibleCaption),
            if (needsExpansion)
              TextSpan(
                text: _expanded ? ' less' : '… more',
                recognizer: _toggleRecognizer,
                style: TextStyle(color: context.socialSecondaryText),
              ),
          ],
        ),
      ),
    );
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
  bool _isMuted = true;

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
      previous.removeListener(_onVideoChanged);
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
      controller.addListener(_onVideoChanged);
      await controller.initialize();
      if (!mounted || generation != _initializationGeneration || !_controllerCreated) return;
      await controller.setLooping(true);
      if (!mounted || generation != _initializationGeneration) return;
      await controller.setVolume(0);
      if (!mounted || generation != _initializationGeneration) return;
      await controller.play();
      if (mounted && generation == _initializationGeneration) {
        setState(() => _isInitialized = true);
      }
    } catch (_) {
      if (generation == _initializationGeneration && _controllerCreated) {
        final controller = _controller;
        _controllerCreated = false;
        _isInitialized = false;
        controller.removeListener(_onVideoChanged);
        await MediaVideoService.disposeController(controller);
      }
      if (mounted && generation == _initializationGeneration) {
        setState(() => _hasError = true);
      }
    }
  }

  void _onVideoChanged() {
    if (mounted && _controllerCreated && _controller.value.hasError && !_hasError) {
      setState(() => _hasError = true);
    }
  }

  Future<void> _toggleSound() async {
    if (!_controllerCreated || !_isInitialized) return;
    final generation = _initializationGeneration;
    final controller = _controller;
    final nextMuted = !_isMuted;
    setState(() => _isMuted = nextMuted);
    try {
      await controller.setVolume(nextMuted ? 0 : 1);
    } catch (_) {
      if (mounted &&
          generation == _initializationGeneration &&
          _controllerCreated &&
          identical(_controller, controller)) {
        setState(() => _isMuted = !nextMuted);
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
      controller.removeListener(_onVideoChanged);
      MediaVideoService.disposeController(controller);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_hasError) {
      return Container(
        color: Colors.black,
        child: const Center(
          child: Icon(Icons.videocam_off_outlined, color: Colors.white70, size: 38),
        ),
      );
    }
    if (!_controllerCreated || !_isInitialized) {
      return Container(
        color: Colors.black,
        child: const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(color: Colors.white70, strokeWidth: 1.5),
          ),
        ),
      );
    }

    final size = _controller.value.size;
    if (size.isEmpty) {
      return Container(
        color: Colors.black,
        child: const Center(
          child: Icon(Icons.play_circle_outline, color: Colors.white70, size: 40),
        ),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRect(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: VideoPlayer(_controller),
            ),
          ),
        ),
        Positioned(
          right: 10,
          bottom: 10,
          child: IconButton(
            tooltip: _isMuted ? 'Unmute video' : 'Mute video',
            onPressed: _toggleSound,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            style: IconButton.styleFrom(
              backgroundColor: Colors.black.withValues(alpha: 0.55),
            ),
            icon: Icon(
              _isMuted ? Icons.volume_off_outlined : Icons.volume_up_outlined,
              color: Colors.white,
              size: 18,
            ),
          ),
        ),
      ],
    );
  }
}
