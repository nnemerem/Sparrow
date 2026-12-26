import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/presentation/components/sparrow_media_image.dart';
import 'package:sparrow/core/utils/relation_count.dart';
import 'package:sparrow/core/utils/reel_accessibility.dart';
import 'package:sparrow/core/utils/reel_playback_speed.dart';
import 'package:sparrow/core/utils/reel_watch_progress.dart';
import 'package:sparrow/services/media_video_service.dart';

typedef FlutterCallback = void Function(String reelId, bool currentlyFluttered);
typedef SaveCallback = void Function(String reelId);
typedef ShareCallback = void Function(String reelId);
typedef CommentCallback = void Function(String reelId);
typedef ProfileTapCallback = void Function(String username);
typedef ReelSearchCallback = void Function(String query);
typedef ReelWatchedCallback = void Function(String reelId);

class ReelCard extends StatefulWidget {
  final Map<String, dynamic> reel;
  final bool isCurrent;
  final bool isSaved;
  final FlutterCallback onFlutter;
  final SaveCallback onSave;
  final ShareCallback onShare;
  final CommentCallback onComment;
  final ProfileTapCallback onProfileTap;
  final ReelSearchCallback onSearch;
  final ReelWatchedCallback onWatched;

  const ReelCard({
    super.key,
    required this.reel,
    required this.isCurrent,
    this.isSaved = false,
    required this.onFlutter,
    required this.onSave,
    required this.onShare,
    required this.onComment,
    required this.onProfileTap,
    required this.onSearch,
    required this.onWatched,
  });

  @override
  State<ReelCard> createState() => _ReelCardState();
}

class _ReelCardState extends State<ReelCard> {
  late VideoPlayerController _controller;
  bool _controllerCreated = false;
  int _initializationGeneration = 0;
  bool _isInitialized = false;
  bool _isPlaying = false;
  bool _showControls = true;
  double _playbackSpeed = 1;
  bool _reportedHighCompletion = false;

  @override
  void initState() {
    super.initState();
    _initializeVideo();
  }

  @override
  void didUpdateWidget(covariant ReelCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reel['video_url'] != oldWidget.reel['video_url']) {
      _initializeVideo();
      return;
    }
    if (!_controllerCreated || widget.isCurrent == oldWidget.isCurrent) return;
    if (widget.isCurrent && _isInitialized) {
      _controller.play();
      setState(() => _isPlaying = true);
    } else if (_isInitialized) {
      _controller.pause();
      setState(() => _isPlaying = false);
    }
  }

  Future<void> _initializeVideo() async {
    final generation = ++_initializationGeneration;
    final videoUrl = widget.reel['video_url'] as String?;
    _isInitialized = false;
    _isPlaying = false;
    _reportedHighCompletion = false;
    if (_controllerCreated) {
      final previous = _controller;
      _controllerCreated = false;
      await MediaVideoService.disposeController(previous);
    }
    if (!mounted || generation != _initializationGeneration || videoUrl == null) return;

    try {
      final controller = await MediaVideoService.createController(videoUrl);
      if (!mounted || generation != _initializationGeneration) {
        await MediaVideoService.disposeController(controller);
        return;
      }
      _controller = controller;
      _controllerCreated = true;
      await controller.initialize();
      if (!mounted ||
          generation != _initializationGeneration ||
          !_controllerCreated) {
        return;
      }
      await controller.setLooping(true);
      if (!mounted || generation != _initializationGeneration || !_controllerCreated) return;
      controller.addListener(_reportHighCompletion);
      if (mounted && generation == _initializationGeneration) {
        setState(() {
          _isInitialized = true;
          if (widget.isCurrent) {
            controller.play();
            _isPlaying = true;
          }
        });
      }
    } catch (_) {
      if (generation == _initializationGeneration && _controllerCreated) {
        final controller = _controller;
        _controllerCreated = false;
        _isInitialized = false;
        _isPlaying = false;
        controller.removeListener(_reportHighCompletion);
        await MediaVideoService.disposeController(controller);
      }
      if (mounted && generation == _initializationGeneration) {
        setState(() {
          _isInitialized = false;
          _isPlaying = false;
        });
      }
    }
  }

  void _reportHighCompletion() {
    if (_reportedHighCompletion ||
        !_controllerCreated ||
        !widget.isCurrent ||
        !_isInitialized ||
        !_controller.value.isPlaying) {
      return;
    }
    if (reachedHighReelCompletion(
      position: _controller.value.position,
      duration: _controller.value.duration,
    )) {
      _reportedHighCompletion = true;
      widget.onWatched(widget.reel['id'] as String);
    }
  }

  void _togglePlayPause() {
    if (!_controllerCreated || !_isInitialized) return;

    setState(() {
      if (_isPlaying) {
        _controller.pause();
        _isPlaying = false;
      } else {
        _controller.play();
        _isPlaying = true;
      }
    });
  }

  void _cyclePlaybackSpeed() {
    final nextSpeed = nextReelPlaybackSpeed(_playbackSpeed);
    setState(() => _playbackSpeed = nextSpeed);
    if (_controllerCreated && _isInitialized) {
      _controller.setPlaybackSpeed(nextSpeed);
    }
  }

  Widget _buildPlaybackSpeedControl() {
    final label = '${_playbackSpeed}x playback speed';
    return Semantics(
      button: true,
      label: '$label. Tap to change speed.',
      child: Material(
        color: Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: _cyclePlaybackSpeed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              '${_playbackSpeed}×',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _initializationGeneration++;
    _isInitialized = false;
    _isPlaying = false;
    if (_controllerCreated) {
      final controller = _controller;
      _controllerCreated = false;
      controller.removeListener(_reportHighCompletion);
      MediaVideoService.disposeController(controller);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.reel['profiles'] as Map<String, dynamic>?;
    final caption = widget.reel['caption'] as String?;
    final accessibleLabel = reelAccessibleLabel(
      description: widget.reel['accessibility_description'] as String?,
      caption: caption,
    );
    final musicTitle = widget.reel['music_title'] as String?;
    final musicArtist = widget.reel['music_artist'] as String?;
    final fluttersCount = _getFluttersCount();
    final commentsCount = _getCommentsCount();
    final isLiked = _getIsLiked();
    final thumbnailUrl = widget.reel['thumbnail_url'] as String?;
    final relatedQueries = _relatedSearchQueries(musicTitle, musicArtist, caption);
    final searchQuery = relatedQueries.isEmpty ? '' : relatedQueries.first;

    return GestureDetector(
      onTap: _togglePlayPause,
      onDoubleTap: () {
        // Instagram parity: double-tap always flutters; it never unlikes.
        if (!isLiked) {
          widget.onFlutter(widget.reel['id'] as String, false);
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Video player
          if (_controllerCreated && _isInitialized)
            Center(
              child: AspectRatio(
                aspectRatio: _controller.value.aspectRatio,
                child: Semantics(
                  label: accessibleLabel,
                  image: true,
                  child: VideoPlayer(_controller),
                ),
              ),
            )
          else if (thumbnailUrl != null)
            Semantics(
              label: accessibleLabel,
              image: true,
              child: SparrowMediaImage(
                imageUrl: thumbnailUrl,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              placeholder: (context, url) => Container(
                color: SparrowColors.surfaceVariant,
                child: Center(
                  child: CircularProgressIndicator(color: SparrowColors.primary),
                ),
              ),
              errorWidget: (context, url, error) => Container(
                color: SparrowColors.surfaceVariant,
                child: SvgPicture.asset(
                  'assets/icons/photo_library.svg',
                  width: 64,
                  height: 64,
                  colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
                ),
              ),
              ),
            )
          else
            Container(color: SparrowColors.surfaceVariant),

          Positioned(
            top: 52,
            right: 16,
            child: _buildPlaybackSpeedControl(),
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

          // Play/pause indicator (center)
          if (!_isInitialized || !widget.isCurrent)
            Center(
              child: AnimatedOpacity(
                opacity: _showControls ? 1.0 : 0.0,
                duration: SparrowConstants.animationFast,
                child: Container(
                  width: 80,
                  height: 80,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.5),
                    shape: BoxShape.circle,
                  ),
                  child: SvgPicture.asset(
                    _isPlaying ? 'assets/icons/pause.svg' : 'assets/icons/play.svg',
                    width: 40,
                    height: 40,
                    colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                  ),
                ),
              ),
            ),

          if (searchQuery.isNotEmpty)
            Positioned(
              left: 16,
              right: 16,
              bottom: 72,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.64),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => widget.onSearch(searchQuery),
                      child: Row(
                        children: [
                          const Icon(Icons.search, color: Colors.white, size: 21),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Search · $searchQuery',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const Icon(Icons.chevron_right, color: Colors.white, size: 22),
                        ],
                      ),
                    ),
                    if (relatedQueries.length > 1) ...[
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: relatedQueries.skip(1).map((query) => Padding(
                            padding: const EdgeInsets.only(right: 7),
                            child: ActionChip(
                              visualDensity: VisualDensity.compact,
                              backgroundColor: Colors.white.withValues(alpha: 0.12),
                              side: BorderSide.none,
                              label: Text(
                                query,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 11),
                              ),
                              onPressed: () => widget.onSearch(query),
                            ),
                          )).toList(),
                        ),
                      ),
                    ],
                  ],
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
                  onTap: () => widget.onFlutter(
                    widget.reel['id'] as String,
                    isLiked,
                  ),
                ),
                const SizedBox(height: 24),
                _ActionButton(
                  iconAsset: 'assets/icons/comment.svg',
                  label: _formatCount(commentsCount),
                  onTap: () => widget.onComment(widget.reel['id'] as String),
                ),
                const SizedBox(height: 24),
                _ActionButton(
                  iconAsset: 'assets/icons/send.svg',
                  label: '',
                  onTap: () => widget.onShare(widget.reel['id'] as String),
                ),
                const SizedBox(height: 24),
                _ActionButton(
                  iconAsset: 'assets/icons/bookmark.svg',
                  activeIconAsset: 'assets/icons/bookmark_filled.svg',
                  label: '',
                  isActive: widget.isSaved,
                  onTap: () => widget.onSave(widget.reel['id'] as String),
                ),
                const SizedBox(height: 24),
                // Music/remix button
                if (musicTitle != null)
                  _MusicButton(
                    musicTitle: musicTitle,
                    musicArtist: musicArtist,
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
                  onTap: () => widget.onProfileTap(profile?['username'] ?? ''),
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
                      Column(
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
                            Row(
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
                        ],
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
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  int _getFluttersCount() =>
      relationCount(widget.reel['likes'] ?? widget.reel['flutters']);

  int _getCommentsCount() => relationCount(widget.reel['comments']);

  bool _getIsLiked() {
    final isLiked = widget.reel['is_liked'];
    if (isLiked is List) {
      return isLiked.isNotEmpty;
    }
    return false;
  }

  List<String> _relatedSearchQueries(
    String? title,
    String? artist,
    String? caption,
  ) {
    final queries = <String>[];
    final musicQuery = [title, artist]
        .whereType<String>()
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .join(' ');
    if (musicQuery.isNotEmpty) queries.add(musicQuery);

    if (caption != null && caption.trim().isNotEmpty) {
      final hashtags = RegExp(r'#([A-Za-z0-9_]+)')
          .allMatches(caption)
          .map((match) => match.group(1)!)
          .take(3)
          .map((tag) => '#$tag');
      queries.addAll(hashtags);

      final cleanCaption = caption
          .replaceAll(RegExp(r'#\S+'), '')
          .replaceAll(RegExp(r'@[\w.]+'), '')
          .replaceAll(RegExp(r'[\n.!?]+'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (cleanCaption.isNotEmpty) {
        final phrase = cleanCaption.split(' ').take(6).join(' ');
        if (phrase.length > 2) queries.add(phrase);
      }
    }

    if (queries.isEmpty) return const [];
    final unique = <String>[];
    for (final query in queries) {
      if (!unique.any((existing) => existing.toLowerCase() == query.toLowerCase())) {
        unique.add(query);
      }
    }
    return unique.take(4).toList();
  }

  String _formatCount(int count) {
    if (count >= 1000000) {
      return '${(count / 1000000).toStringAsFixed(1)}M';
    } else if (count >= 1000) {
      return '${(count / 1000).toStringAsFixed(1)}K';
    }
    return count.toString();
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

  const _MusicButton({
    required this.musicTitle,
    this.musicArtist,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        showDialog(
          context: context,
          builder: (context) => AlertDialog(
            backgroundColor: SparrowColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
            ),
            title: const Text('Music'),
            content: Text('$musicTitle${musicArtist != null ? ' — $musicArtist' : ''}'),
          ),
        );
      },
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
