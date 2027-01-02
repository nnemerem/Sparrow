import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:video_player/video_player.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/presentation/components/sparrow_media_image.dart';
import 'package:sparrow/core/models/story_element.dart';
import 'package:sparrow/config/animated_emoji.dart';
import 'package:sparrow/core/utils/story_mentions.dart';
import 'package:sparrow/core/utils/story_stickers.dart';
import 'package:sparrow/core/utils/guest_mode.dart';
import 'package:sparrow/presentation/screens/moderation/report_screen.dart';
import 'package:sparrow/presentation/screens/profile/story_viewers_screen.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/services/media_video_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class StoryRing extends StatelessWidget {
  final String username;
  final String displayName;
  final String? avatarUrl;
  final bool hasStory;
  final bool isOwnStory;
  final bool isAddButton;
  final bool isViewed;
  final VoidCallback? onTap;
  final VoidCallback? onAddStory;
  final VoidCallback? onLongPress;

  const StoryRing({
    super.key,
    required this.username,
    required this.displayName,
    this.avatarUrl,
    required this.hasStory,
    this.isOwnStory = false,
    this.isAddButton = false,
    this.isViewed = false,
    this.onTap,
    this.onAddStory,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final hasAvatar = avatarUrl != null && avatarUrl!.isNotEmpty;
    final showAddBadge = isAddButton || isOwnStory;
    final ringSize = SparrowConstants.storyRingSize;
    final label = isAddButton ? 'Your story' : username;

    final avatar = Container(
      width: ringSize - 8,
      height: ringSize - 8,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: context.socialSurface,
        image: hasAvatar
            ? DecorationImage(
                image: CachedNetworkImageProvider(avatarUrl!),
                fit: BoxFit.cover,
              )
            : null,
      ),
      child: hasAvatar
          ? null
          : Center(
              child: SvgPicture.asset(
                'assets/icons/profile.svg',
                width: 27,
                height: 27,
                colorFilter: ColorFilter.mode(
                  context.socialSecondaryText,
                  BlendMode.srcIn,
                ),
              ),
            ),
    );

    return Semantics(
      button: true,
      label: isAddButton ? 'Add to your story' : '$label story',
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          width: 74,
          margin: const EdgeInsets.symmetric(horizontal: 3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: ringSize,
                height: ringSize,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: ringSize,
                      height: ringSize,
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: hasStory && !isViewed && !isAddButton
                            ? const LinearGradient(
                                colors: SparrowColors.storyRingGradient,
                                begin: Alignment.bottomLeft,
                                end: Alignment.topRight,
                              )
                            : null,
                        color: hasStory && !isViewed && !isAddButton
                            ? null
                            : context.socialBorder,
                      ),
                      child: Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          color: context.socialBackground,
                          shape: BoxShape.circle,
                        ),
                        child: avatar,
                      ),
                    ),
                    if (showAddBadge)
                      Positioned(
                        right: -1,
                        bottom: -1,
                        child: GestureDetector(
                          onTap: onAddStory ?? onTap,
                          child: Semantics(
                            button: true,
                            label: 'Add story',
                            child: Container(
                              width: 21,
                              height: 21,
                              decoration: BoxDecoration(
                                color: context.socialAction,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: context.socialBackground,
                                  width: 2,
                                ),
                              ),
                              child: const Icon(
                                Icons.add,
                                size: 14,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 5),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w400,
                      color: context.socialText,
                      fontSize: 11,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One user's stories as a single browsing group (Instagram parity).
class StoryUserGroup {
  final String userId;
  final Map<String, dynamic>? profile;
  final List<Map<String, dynamic>> stories;

  const StoryUserGroup({
    required this.userId,
    required this.profile,
    required this.stories,
  });
}

/// Fullscreen story viewer.
///
/// Browses every group (every user's story) as a flat PageView:
/// left tap = previous story, right tap = next story, swipe = next/prev,
/// long-press = pause. Progress bars reflect the stories in the current
/// group; video stories auto-advance at their real duration.
class StoryViewer extends StatefulWidget {
  final List<StoryUserGroup> groups;
  final int initialIndex;
  final String? currentUserId;
  final VoidCallback? onClose;
  final void Function(Map<String, dynamic> story, String ownerId)? onStoryShown;
  final void Function(String userId)? onHideGroup;

  const StoryViewer({
    super.key,
    required this.groups,
    this.initialIndex = 0,
    this.currentUserId,
    this.onClose,
    this.onStoryShown,
    this.onHideGroup,
  });

  @override
  State<StoryViewer> createState() => _StoryViewerState();
}

class _StoryViewerState extends State<StoryViewer>
    with SingleTickerProviderStateMixin {
  late PageController _pageController;
  late AnimationController _progressController;
  int _flatIndex = 0;
  bool _isPaused = false;
  static const Duration _imageDuration = Duration(seconds: 5);
  static const Duration _videoFallback = Duration(seconds: 5);
  final Map<int, Duration> _videoDurations = {};
  final Map<int, bool> _viewedPages = {};
  final Map<String, List<int>> _pollVoteCounts = {};
  final Map<String, int> _myPollVotes = {};
  final Set<String> _loadedPollKeys = {};
  final Map<String, List<Map<String, dynamic>>> _questionResponses = {};
  final Set<String> _loadedQuestionKeys = {};
  final Set<String> _reactedStoryIds = {};
  final Map<int, int> _lastStoryIndexByGroup = {};
  int _progressRun = 0;

  late final List<Map<String, dynamic>> _flat;
  late final List<int> _groupStart;
  late final List<int> _groupEnd;
  late final List<String> _groupUserId;

  @override
  void initState() {
    super.initState();
    _flat = [for (final g in widget.groups) ...g.stories];
    _groupStart = [];
    _groupEnd = [];
    _groupUserId = [];
    int cursor = 0;
    for (final g in widget.groups) {
      _groupStart.add(cursor);
      _groupEnd.add(cursor + g.stories.length - 1);
      _groupUserId.add(g.userId);
      cursor += g.stories.length;
    }
    _flatIndex = _flat.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, _flat.length - 1).toInt();
    _pageController = PageController(initialPage: _flatIndex);
    _createProgressController();
    if (_flat.isNotEmpty) {
      _markViewed(_flatIndex);
      _loadStoryPollResults(_flat[_flatIndex]);
      _startProgress();
    }
  }

  int get _totalPages => _flat.length;

  int _groupOf(int flatIndex) {
    for (int i = 0; i < _groupStart.length; i++) {
      if (flatIndex >= _groupStart[i] && flatIndex <= _groupEnd[i]) return i;
    }
    return 0;
  }

  int _storyIndexInGroup(int flatIndex) => flatIndex - _groupStart[_groupOf(flatIndex)];

  Duration _durationFor(int flatIndex) {
    final story = _flat[flatIndex];
    final mediaType = story['media_type'] as String? ?? 'image';
    if (mediaType == 'video') {
      final d = _videoDurations[flatIndex];
      return d != null && d.inMilliseconds > 0 ? d : _videoFallback;
    }
    return _imageDuration;
  }

  void _createProgressController() {
    _progressController = AnimationController(
      vsync: this,
      duration: _flat.isEmpty ? _imageDuration : _durationFor(_flatIndex),
    );
  }

  void _startProgress({bool resume = false}) {
    if (_flat.isEmpty || _isPaused) return;
    final run = ++_progressRun;
    final startedAtPage = _flatIndex;
    final future = resume
        ? _progressController.forward(from: _progressController.value)
        : _progressController.forward(from: 0);
    future.then((_) {
      if (!mounted ||
          run != _progressRun ||
          _isPaused ||
          _flatIndex != startedAtPage) return;
      _nextPage();
    });
  }

  void _pauseStory() {
    if (_isPaused || !mounted) return;
    _progressRun++;
    _progressController.stop();
    setState(() => _isPaused = true);
  }

  void _resumeStory() {
    if (!_isPaused || !mounted) return;
    setState(() => _isPaused = false);
    _resumeProgress();
  }

  void _closeViewer() {
    _progressRun++;
    _progressController.stop();
    widget.onClose?.call();
  }

  String _pollKey(String storyId, int elementIndex) => '$storyId:$elementIndex';

  Future<void> _loadStoryPollResults(Map<String, dynamic> story) async {
    final storyId = story['id'] as String?;
    final elementsJson = story['elements'] as List?;
    if (storyId == null || elementsJson == null) return;
    final userId = widget.currentUserId;
    for (var index = 0; index < elementsJson.length; index++) {
      final element = StoryElement.fromJson(elementsJson[index]);
      final key = _pollKey(storyId, index);
      final poll = element.poll;
      if (poll != null && _loadedPollKeys.add(key)) {
        try {
          final rows = await SupabaseService().getStoryPollVotes(storyId, index);
          final counts = List<int>.filled(poll.options.length, 0);
          for (final row in rows) {
            final option = row['option_index'] as int?;
            if (option != null && option >= 0 && option < counts.length) counts[option]++;
            if (row['user_id'] == userId && option != null) _myPollVotes[key] = option;
          }
          if (mounted) setState(() => _pollVoteCounts[key] = counts);
        } catch (_) {
          // Story can still be viewed if poll data is unavailable.
        }
      }

      if (element.question != null && _loadedQuestionKeys.add(key)) {
        try {
          final responses = await SupabaseService().getStoryQuestionResponses(storyId, index);
          if (mounted) setState(() => _questionResponses[key] = responses);
        } catch (_) {
          // Question stickers remain viewable if the response migration is pending.
        }
      }
    }
  }

  Future<void> _voteOnStoryPoll({
    required Map<String, dynamic> story,
    required int elementIndex,
    required int optionIndex,
  }) async {
    final storyId = story['id'] as String?;
    if (storyId == null) return;
    if (GuestMode.isGuestMode || widget.currentUserId == null) {
      GuestMode.showAuthRequired(context, 'vote in story polls');
      return;
    }
    final key = _pollKey(storyId, elementIndex);
    final previous = _myPollVotes[key];
    final elements = story['elements'] as List? ?? const [];
    if (elementIndex < 0 || elementIndex >= elements.length) return;
    final poll = StoryElement.fromJson(elements[elementIndex]).poll;
    if (poll == null) return;
    final counts = List<int>.from(
      _pollVoteCounts[key] ?? List<int>.filled(poll.options.length, 0),
    );
    if (optionIndex < 0 || optionIndex >= counts.length || previous == optionIndex) return;
    if (previous != null && counts[previous] > 0) counts[previous]--;
    counts[optionIndex]++;
    setState(() {
      _myPollVotes[key] = optionIndex;
      _pollVoteCounts[key] = counts;
    });
    try {
      await SupabaseService().castStoryPollVote(
        storyId: storyId,
        elementIndex: elementIndex,
        optionIndex: optionIndex,
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _myPollVotes.remove(key);
        if (previous != null) _myPollVotes[key] = previous;
        final rollback = List<int>.from(_pollVoteCounts[key] ?? counts);
        if (rollback[optionIndex] > 0) rollback[optionIndex]--;
        if (previous != null) rollback[previous]++;
        _pollVoteCounts[key] = rollback;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not submit poll vote: $error')),
      );
    }
  }

  void _markViewed(int flatIndex) {
    if (flatIndex < 0 || flatIndex >= _totalPages) return;
    if (_viewedPages[flatIndex] == true) return;
    _viewedPages[flatIndex] = true;
    final story = _flat[flatIndex];
    widget.onStoryShown?.call(story, _groupUserId[_groupOf(flatIndex)]);
  }

  void _restartProgress() {
    if (_flat.isEmpty) return;
    _progressRun++;
    _progressController.dispose();
    _createProgressController();
    if (!_isPaused) _startProgress();
  }

  void _onPageChanged(int page) {
    final previousGroup = _groupOf(_flatIndex);
    _lastStoryIndexByGroup[previousGroup] = _storyIndexInGroup(_flatIndex);
    setState(() => _flatIndex = page);
    _markViewed(page);
    _loadStoryPollResults(_flat[page]);
    _restartProgress();
  }

  void _resumeProgress() {
    _startProgress(resume: true);
  }

  void _goToPage(int page) {
    if (page < 0 || page >= _totalPages) return;
    if (page == _flatIndex) {
      _restartProgress();
      return;
    }
    _progressRun++;
    _progressController.stop();
    _pageController.animateToPage(
      page,
      duration: SparrowConstants.animationNormal,
      curve: Curves.easeInOut,
    );
  }

  void _goToGroup(int group) {
    if (group < 0 || group >= widget.groups.length) return;
    final lastIndex = widget.groups[group].stories.length - 1;
    final storyIndex = (_lastStoryIndexByGroup[group] ?? 0)
        .clamp(0, lastIndex)
        .toInt();
    _goToPage(_groupStart[group] + storyIndex);
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (velocity.abs() < 200) return;
    final group = _groupOf(_flatIndex);
    if (velocity < 0) {
      if (group < widget.groups.length - 1) {
        _goToGroup(group + 1);
      } else {
        _closeViewer();
      }
    } else {
      if (group > 0) {
        _goToGroup(group - 1);
      } else {
        _restartProgress();
      }
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if ((details.primaryVelocity ?? 0) > 300) _closeViewer();
  }

  void _nextPage() {
    if (_flatIndex < _totalPages - 1) {
      _goToPage(_flatIndex + 1);
    } else {
      _closeViewer();
    }
  }

  void _previousPage() {
    if (_flatIndex > 0) {
      _goToPage(_flatIndex - 1);
    } else {
      _restartProgress();
    }
  }

  void _onVideoReady(int flatIndex, Duration duration) {
    if (!mounted || flatIndex != _flatIndex) return;
    setState(() {
      _videoDurations[flatIndex] = duration;
    });
    if (!_isPaused && mounted) _restartProgress();
  }

  void _onVideoEnded(int flatIndex) {
    if (flatIndex != _flatIndex) return;
    _nextPage();
  }

  @override
  void dispose() {
    _progressRun++;
    _pageController.dispose();
    _progressController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_flat.isEmpty) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Align(
            alignment: Alignment.topRight,
            child: IconButton(
              tooltip: 'Close stories',
              onPressed: _closeViewer,
              icon: SvgPicture.asset(
                'assets/icons/close.svg',
                width: 28,
                height: 28,
                colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
              ),
            ),
          ),
        ),
      );
    }

    final group = _groupOf(_flatIndex);
    final groupStories = widget.groups[group].stories;
    final storyIdxInGroup = _storyIndexInGroup(_flatIndex);
    final currentStory = _flat[_flatIndex];
    final ownUserId = widget.currentUserId;
    final storyOwnerId = currentStory['user_id'] as String?;
    final elementsJson = currentStory['elements'] as List?;
    final currentElements = elementsJson != null
        ? elementsJson.map((e) => StoryElement.fromJson(e)).toList()
        : <StoryElement>[];

    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: _handleTapUp,
        onLongPressStart: (_) => _pauseStory(),
        onLongPressEnd: (_) => _resumeStory(),
        onLongPressCancel: _resumeStory,
        onHorizontalDragEnd: _onHorizontalDragEnd,
        onVerticalDragEnd: _onVerticalDragEnd,
        child: Stack(
          children: [
            // Media gestures are handled by the parent so horizontal swipes
            // move between people rather than individual flat-list pages.
            IgnorePointer(
              child: PageView.builder(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _totalPages,
                onPageChanged: _onPageChanged,
                itemBuilder: (context, index) {
                  final story = _flat[index];
                  final mediaUrl = story['media_url'] as String?;
                  final mediaType = story['media_type'] as String? ?? 'image';
                  final expiresAt = DateTime.tryParse(story['expires_at']?.toString() ?? '');

                  return Stack(
                    children: [
                      if (mediaType == 'video' && mediaUrl != null)
                        _VideoStoryPlayer(
                          key: ValueKey('story-video-${story['id']}-$mediaUrl'),
                          videoUrl: mediaUrl,
                          notAfter: expiresAt,
                          isPaused: _isPaused || index != _flatIndex,
                          onReady: (d) => _onVideoReady(index, d),
                          onEnded: () => _onVideoEnded(index),
                        )
                      else
                        Center(
                          child: mediaUrl != null
                              ? SparrowMediaImage(
                                  imageUrl: mediaUrl,
                                  notAfter: expiresAt,
                                  fit: BoxFit.contain,
                                  placeholder: (context, url) => Center(
                                    child: CircularProgressIndicator(
                                      color: SparrowColors.primary,
                                      strokeWidth: 2,
                                    ),
                                  ),
                                  errorWidget: (context, url, error) => Container(
                                    color: SparrowColors.surfaceVariant,
                                    child: SvgPicture.asset(
                                      'assets/icons/photo_library.svg',
                                      width: 64,
                                      height: 64,
                                      colorFilter: ColorFilter.mode(
                                        SparrowColors.textTertiary,
                                        BlendMode.srcIn,
                                      ),
                                    ),
                                  ),
                                )
                              : Container(
                                  color: SparrowColors.surfaceVariant,
                                  child: Center(
                                    child: SvgPicture.asset(
                                      'assets/icons/photo_library.svg',
                                      width: 64,
                                      height: 64,
                                      colorFilter: ColorFilter.mode(
                                        SparrowColors.textTertiary,
                                        BlendMode.srcIn,
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                    ],
                  );
                },
              ),
            ),

            // Only the visible story's stickers are interactive.
            ...currentElements.asMap().entries.map((entry) {
              final elementIndex = entry.key;
              final element = entry.value;
              final storyId = currentStory['id'] as String? ?? '';
              final pollKey = _pollKey(storyId, elementIndex);
              return Positioned(
                left: element.position.dx.clamp(
                  0,
                  MediaQuery.of(context).size.width - 200,
                ),
                top: element.position.dy.clamp(
                  0,
                  MediaQuery.of(context).size.height - 200,
                ),
                child: _StickerOverlay(
                  element: element,
                  selectedPollOption: _myPollVotes[pollKey],
                  pollVoteCounts: _pollVoteCounts[pollKey],
                  questionResponseCount: storyOwnerId == ownUserId
                      ? _questionResponses[pollKey]?.length ?? 0
                      : 0,
                  onPollVote: (optionIndex) => _voteOnStoryPoll(
                    story: currentStory,
                    elementIndex: elementIndex,
                    optionIndex: optionIndex,
                  ),
                  onQuestionResponse: storyOwnerId == ownUserId
                      ? (_) => _showQuestionResponses(
                            element.question?.prompt ?? 'Story question',
                            _questionResponses[pollKey] ?? const [],
                          )
                      : storyOwnerId != null
                          ? (_) => _showQuestionResponse(
                                currentStory,
                                storyOwnerId,
                                elementIndex,
                                element.question?.prompt ?? 'Story question',
                              )
                          : null,
                ),
              );
            }),

            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                height: 132,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.65),
                      Colors.transparent,
                    ],
                  ),
                ),
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  for (int i = 0; i < groupStories.length; i++)
                                    Expanded(
                                      child: Padding(
                                        padding: EdgeInsets.only(
                                          right: i < groupStories.length - 1 ? 4 : 0,
                                        ),
                                        child: _ProgressBar(
                                          index: i,
                                          currentIndex: storyIdxInGroup,
                                          controller: _progressController,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        _buildStoryHeader(currentStory, ownUserId, storyOwnerId),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            if (_storyCaption(currentStory).isNotEmpty ||
                currentStory['shared_from_post_id'] != null)
              Positioned(
                bottom: 156,
                left: 16,
                right: 16,
                child: IgnorePointer(
                  ignoring: false,
                  child: _buildStoryCaption(currentStory),
                ),
              ),

            if (storyOwnerId != null && storyOwnerId != ownUserId)
              Positioned(
                bottom: 108,
                left: 16,
                right: 16,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: ['❤️', '😂', '😍', '😮', '😢', '🔥', '👏', '🫶'].map((emoji) {
                      final storyId = currentStory['id'] as String?;
                      final reacted = storyId != null && _reactedStoryIds.contains(storyId);
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Material(
                          color: reacted
                              ? SparrowColors.primary.withValues(alpha: 0.35)
                              : Colors.black.withValues(alpha: 0.45),
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () => _reactToStory(currentStory, emoji),
                            child: Padding(
                              padding: const EdgeInsets.all(9),
                              child: Text(emoji, style: const TextStyle(fontSize: 21)),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),

            if (storyOwnerId != null && storyOwnerId != ownUserId)
              Positioned(
                bottom: 60,
                left: 16,
                right: 16,
                child: GestureDetector(
                  onTap: () => _showReplyInput(currentStory, storyOwnerId),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.reply,
                          color: SparrowColors.primary,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Send a reply',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const Icon(
                          Icons.send,
                          color: SparrowColors.primary,
                          size: 18,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _handleTapUp(TapUpDetails details) {
    final screenWidth = MediaQuery.of(context).size.width;
    final tapX = details.globalPosition.dx;

    if (tapX < screenWidth / 3) {
      _previousPage();
    } else if (tapX > screenWidth * 2 / 3) {
      _nextPage();
    }
  }

  /// Caption text for [story], trimmed so an empty caption renders nothing.
  String _storyCaption(Map<String, dynamic> story) {
    final caption = story['caption']?.toString() ?? '';
    return caption.trim();
  }

  /// Caption with tappable @mentions, plus the "shared post" attribution.
  Widget _buildStoryCaption(Map<String, dynamic> story) {
    final segments = storyMentionSegments(_storyCaption(story));
    final sharedPostId = story['shared_from_post_id']?.toString();
    if (segments.isEmpty && sharedPostId == null) {
      return const SizedBox.shrink();
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (sharedPostId != null)
          GestureDetector(
            onTap: () => context.push(
              '${SparrowConstants.routeFeed}/chirp/$sharedPostId',
            ),
            child: Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SparrowIcon('grid', size: 14, color: Colors.white),
                  const SizedBox(width: 6),
                  const Text(
                    'Shared post',
                    style: TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        if (segments.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text.rich(
              TextSpan(
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  height: 1.35,
                ),
                children: [
                  for (final segment in segments)
                    if (segment.isMention)
                      TextSpan(
                        text: segment.text,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                        recognizer: TapGestureRecognizer()
                          ..onTap = () => _openMentionedProfile(segment.username!),
                      )
                    else
                      TextSpan(text: segment.text),
                ],
              ),
            ),
          ),
      ],
    );
  }

  void _openMentionedProfile(String username) {
    final segments = username.split('/').where((part) => part.isNotEmpty).toList();
    final handle = segments.isEmpty ? username : segments.last;
    context.push('/user/$handle');
  }

  Widget _buildStoryHeader(
    Map<String, dynamic> story,
    String? currentUserId,
    String? storyOwnerId,
  ) {
    final profile = story['profiles'] as Map<String, dynamic>?;
    final avatarUrl = profile?['avatar_url']?.toString();
    final timestamp = story['created_at'] as String?;
    final isOwnStory = currentUserId != null && storyOwnerId == currentUserId;

    return Row(
      children: [
        CircleAvatar(
          radius: 16,
          backgroundColor: SparrowColors.surfaceVariant,
          backgroundImage: avatarUrl != null && avatarUrl.isNotEmpty
              ? CachedNetworkImageProvider(avatarUrl)
              : null,
          child: avatarUrl == null || avatarUrl.isEmpty
              ? SvgPicture.asset(
                  'assets/icons/profile.svg',
                  width: 16,
                  height: 16,
                  colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
                )
              : null,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                profile?['username'] ?? 'Unknown',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (timestamp != null)
                Text(
                  _formatTimestamp(timestamp),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.7),
                    fontSize: 11,
                  ),
                ),
            ],
          ),
        ),
        if (!isOwnStory && widget.onHideGroup != null) // Show actions only for others' stories
          IconButton(
            icon: SvgPicture.asset(
              'assets/icons/more_vert.svg',
              width: 22,
              height: 22,
              colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
            ),
            tooltip: 'Story actions',
            onPressed: () {
              final storyId = story['id'] as String?;
              if (storyId == null) return;
              final rootNavigator = Navigator.of(context, rootNavigator: true);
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
                  child: SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          leading: SvgPicture.asset('assets/icons/flag.svg', width: 24, height: 24, colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn)),
                          title: const Text('Report story'),
                          onTap: () {
                            Navigator.of(context).pop();
                            _pauseStory();
                            rootNavigator.push(
                              MaterialPageRoute<bool>(
                                builder: (_) => ReportScreen(
                                  targetType: 'story',
                                  targetId: storyId,
                                ),
                              ),
                            ).whenComplete(_resumeStory);
                          },
                        ),
                        ListTile(
                          leading: SvgPicture.asset('assets/icons/visibility_off.svg', width: 24, height: 24, colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn)),
                          title: const Text('Hide story'),
                          onTap: () {
                            Navigator.of(context).pop();
                            final viewerUserId = widget.groups[_groupOf(_flatIndex)].userId;
                            widget.onHideGroup?.call(viewerUserId);
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        if (isOwnStory)
          IconButton(
            icon: SvgPicture.asset(
              'assets/icons/visibility.svg',
              width: 22,
              height: 22,
              colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
            ),
            tooltip: 'Story viewers',
            onPressed: () => _showViewersList(story),
          ),
        IconButton(
          tooltip: 'Close stories',
          onPressed: _closeViewer,
          icon: SvgPicture.asset(
            'assets/icons/close.svg',
            width: 24,
            height: 24,
            colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
          ),
        ),
      ],
    );
  }

  void _showViewersList(Map<String, dynamic> story) {
    final storyId = story['id'] as String?;
    if (storyId == null) return;
    _pauseStory();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => StoryViewersScreen(storyId: storyId),
      ),
    ).whenComplete(_resumeStory);
  }

  String _formatTimestamp(String timestamp) {
    try {
      final dateTime = DateTime.parse(timestamp);
      return timeago.format(dateTime, locale: 'en_short');
    } catch (e) {
      return '';
    }
  }

  void _showQuestionResponses(
    String prompt,
    List<Map<String, dynamic>> responses,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.55,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                child: Column(
                  children: [
                    Text('Responses', style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 4),
                    Text(prompt, textAlign: TextAlign.center, style: TextStyle(color: SparrowColors.textSecondary)),
                  ],
                ),
              ),
              Expanded(
                child: responses.isEmpty
                    ? Center(child: Text('No answers yet', style: TextStyle(color: SparrowColors.textSecondary)))
                    : ListView.separated(
                        itemCount: responses.length,
                        separatorBuilder: (context, index) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final response = responses[index];
                          final profile = Map<String, dynamic>.from(response['responder'] as Map? ?? const {});
                          final username = profile['username'] as String? ?? 'Sparrow user';
                          final avatar = profile['avatar_url'] as String?;
                          return ListTile(
                            leading: CircleAvatar(
                              backgroundImage: avatar == null || avatar.isEmpty ? null : CachedNetworkImageProvider(avatar),
                              child: avatar == null || avatar.isEmpty ? Text(username.isEmpty ? '?' : username.substring(0, 1).toUpperCase()) : null,
                            ),
                            title: Text(profile['display_name'] as String? ?? username),
                            subtitle: Text(response['response'] as String? ?? ''),
                            trailing: Text(
                              timeago.format(DateTime.tryParse(response['created_at'] as String? ?? '') ?? DateTime.now()),
                              style: TextStyle(color: SparrowColors.textTertiary, fontSize: 11),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showQuestionResponse(
    Map<String, dynamic> story,
    String ownerId,
    int elementIndex,
    String prompt,
  ) {
    final userId = widget.currentUserId;
    final storyId = story['id'] as String?;
    if (userId == ownerId || storyId == null) return;
    if (GuestMode.isGuestMode || userId == null) {
      GuestMode.showAuthRequired(context, 'answer story questions');
      return;
    }
    final controller = TextEditingController();
    _pauseStory();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(sheetContext).viewInsets.bottom),
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          decoration: BoxDecoration(
            color: SparrowColors.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(prompt, style: Theme.of(sheetContext).textTheme.titleMedium),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  maxLength: 500,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    hintText: 'Write your answer…',
                    border: OutlineInputBorder(),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: () async {
                      final answer = controller.text.trim();
                      if (answer.isEmpty) return;
                      try {
                        await SupabaseService().submitStoryQuestionResponse(
                          storyId: storyId,
                          elementIndex: elementIndex,
                          ownerId: ownerId,
                          response: answer,
                        );
                        if (sheetContext.mounted) Navigator.pop(sheetContext);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Answer sent to the story owner')),
                          );
                        }
                      } catch (error) {
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Could not send answer: $error')),
                          );
                        }
                      }
                    },
                    icon: const SparrowIcon('send'),
                    label: const Text('Send answer'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      controller.dispose();
      _resumeStory();
    });
  }

  Future<void> _reactToStory(Map<String, dynamic> story, String emoji) async {
    final storyId = story['id'] as String?;
    final ownerId = story['user_id'] as String?;
    if (storyId == null || ownerId == null) return;
    if (GuestMode.isGuestMode || widget.currentUserId == null) {
      GuestMode.showAuthRequired(context, 'react to stories');
      return;
    }
    try {
      await SupabaseService().reactToStory(
        storyId: storyId,
        ownerId: ownerId,
        emoji: emoji,
      );
      if (mounted) {
        setState(() => _reactedStoryIds.add(storyId));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Reaction $emoji sent'),
            duration: const Duration(seconds: 1),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not send reaction: $error'),
            backgroundColor: SparrowColors.error,
          ),
        );
      }
    }
  }

  /// Show a reply input sheet for the current story.
  void _showReplyInput(Map<String, dynamic> story, String storyOwnerId) {
    final currentUserId = widget.currentUserId;
    if (currentUserId == storyOwnerId) return;
    if (GuestMode.isGuestMode || currentUserId == null) {
      GuestMode.showAuthRequired(context, 'reply to stories');
      return;
    }

    final textController = TextEditingController();
    _pauseStory();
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
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Reply to story',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: SparrowColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: textController,
                  maxLines: 3,
                  maxLength: 300,
                  style: const TextStyle(color: SparrowColors.textPrimary),
                  decoration: InputDecoration(
                    hintText: 'Send a reply...',
                    hintStyle: TextStyle(color: SparrowColors.textTertiary),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(
                        SparrowConstants.borderRadiusMedium,
                      ),
                      borderSide: BorderSide(color: SparrowColors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(
                        SparrowConstants.borderRadiusMedium,
                      ),
                      borderSide: BorderSide(color: SparrowColors.primary),
                    ),
                  ),
                  autofocus: true,
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () async {
                        final content = textController.text.trim();
                        if (content.isEmpty) return;
                        Navigator.pop(context);
                        try {
                          await SupabaseService().createStoryReply(
                            storyId: story['id'] as String,
                            content: content,
                            ownerId: storyOwnerId,
                          );
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Reply sent'),
                                behavior: SnackBarBehavior.floating,
                              ),
                            );
                          }
                        } catch (e) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Failed to send reply: $e'),
                                backgroundColor: SparrowColors.error,
                                behavior: SnackBarBehavior.floating,
                              ),
                            );
                          }
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: SparrowColors.primary,
                      ),
                      child: const Text('Send'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      textController.dispose();
      _resumeStory();
    });
  }
}

class _ProgressBar extends StatelessWidget {
  final int index;
  final int currentIndex;
  final AnimationController controller;

  const _ProgressBar({
    required this.index,
    required this.currentIndex,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        double progress = 0;
        if (index < currentIndex) {
          progress = 1;
        } else if (index == currentIndex) {
          progress = controller.value;
        }
        return Container(
          height: 3,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(1.5),
            color: Colors.white.withValues(alpha: 0.3),
          ),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: progress,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(1.5),
                color: Colors.white,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _VideoStoryPlayer extends StatefulWidget {
  final String videoUrl;
  final DateTime? notAfter;
  final bool isPaused;
  final void Function(Duration duration)? onReady;
  final VoidCallback? onEnded;

  const _VideoStoryPlayer({
    super.key,
    required this.videoUrl,
    this.notAfter,
    this.isPaused = false,
    this.onReady,
    this.onEnded,
  });

  @override
  State<_VideoStoryPlayer> createState() => _VideoStoryPlayerState();
}

class _VideoStoryPlayerState extends State<_VideoStoryPlayer> {
  late VideoPlayerController _controller;
  bool _controllerCreated = false;
  int _initializationGeneration = 0;
  bool _isInitialized = false;
  bool _hasError = false;
  bool _sentEnd = false;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    final generation = ++_initializationGeneration;
    _isInitialized = false;
    _hasError = false;
    _sentEnd = false;
    if (_controllerCreated) {
      final previous = _controller;
      _controllerCreated = false;
      previous.removeListener(_onVideoTick);
      await MediaVideoService.disposeController(previous);
    }
    if (!mounted || generation != _initializationGeneration) return;
    try {
      final controller = await MediaVideoService.createController(
        widget.videoUrl,
        notAfter: widget.notAfter,
      );
      if (!mounted || generation != _initializationGeneration) {
        await MediaVideoService.disposeController(controller);
        return;
      }
      _controller = controller;
      _controllerCreated = true;
      controller.addListener(_onVideoTick);
      await controller.initialize();
      if (!mounted || generation != _initializationGeneration || !_controllerCreated) return;
      final duration = controller.value.duration;
      setState(() => _isInitialized = true);
      widget.onReady?.call(duration);
      _play();
    } catch (_) {
      if (generation == _initializationGeneration && _controllerCreated) {
        final controller = _controller;
        _controllerCreated = false;
        _isInitialized = false;
        controller.removeListener(_onVideoTick);
        await MediaVideoService.disposeController(controller);
      }
      if (mounted && generation == _initializationGeneration) {
        setState(() => _hasError = true);
      }
    }
  }

  void _play() {
    if (!mounted || !_controllerCreated || !_isInitialized || widget.isPaused) return;
    final generation = _initializationGeneration;
    final controller = _controller;
    final value = controller.value;
    if (value.duration.inMilliseconds > 0 && value.position >= value.duration) {
      _sentEnd = false;
      controller.seekTo(Duration.zero).then((_) {
        if (mounted &&
            _controllerCreated &&
            identical(_controller, controller) &&
            generation == _initializationGeneration &&
            !widget.isPaused) {
          return controller.play();
        }
      }).catchError((_) {
        // A stale or disposed platform player must not create an unhandled error.
      });
    } else {
      controller.play().catchError((_) {
        // Playback can be retried after the platform player recovers.
      });
    }
  }

  void _onVideoTick() {
    if (!mounted || !_controllerCreated || !_isInitialized) return;
    final value = _controller.value;
    if (value.hasError) {
      if (!_hasError) setState(() => _hasError = true);
      return;
    }
    if (_sentEnd || widget.isPaused) return;
    if (value.duration.inMilliseconds > 0 && value.position >= value.duration) {
      _sentEnd = true;
      _controller.pause().catchError((_) {});
      widget.onEnded?.call();
    }
  }

  @override
  void didUpdateWidget(covariant _VideoStoryPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoUrl != widget.videoUrl || oldWidget.notAfter != widget.notAfter) {
      _initialize();
      return;
    }
    if (!_controllerCreated || oldWidget.isPaused == widget.isPaused) return;
    if (widget.isPaused) {
      _controller.pause();
    } else {
      _play();
    }
  }

  @override
  void dispose() {
    _initializationGeneration++;
    _isInitialized = false;
    if (_controllerCreated) {
      final controller = _controller;
      _controllerCreated = false;
      controller.removeListener(_onVideoTick);
      MediaVideoService.disposeController(controller);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_hasError) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: Icon(Icons.videocam_off_outlined, color: Colors.white70, size: 40),
        ),
      );
    }
    if (!_controllerCreated || !_isInitialized || !_controller.value.isInitialized) {
      return const Center(
        child: CircularProgressIndicator(
          color: SparrowColors.primary,
          strokeWidth: 2,
        ),
      );
    }
    final aspectRatio = _controller.value.aspectRatio;
    if (!aspectRatio.isFinite || aspectRatio <= 0) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: Icon(Icons.play_circle_outline, color: Colors.white70, size: 40),
        ),
      );
    }
    return Center(
      child: AspectRatio(
        aspectRatio: aspectRatio,
        child: VideoPlayer(_controller),
      ),
    );
  }
}

/// Sticker overlay rendered on top of story media (poll, question, text).
class _StickerOverlay extends StatelessWidget {
  final StoryElement element;
  final void Function(int pollIndex)? onPollVote;
  final void Function(String response)? onQuestionResponse;
  final int? selectedPollOption;
  final List<int>? pollVoteCounts;
  final int questionResponseCount;

  const _StickerOverlay({
    required this.element,
    this.onPollVote,
    this.onQuestionResponse,
    this.selectedPollOption,
    this.pollVoteCounts,
    this.questionResponseCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    if (element.poll != null) {
      return _PollOverlay(
        poll: element.poll!,
        onVote: onPollVote,
        selectedIndex: selectedPollOption,
        voteCounts: pollVoteCounts,
      );
    }
    if (element.question != null) {
      return _QuestionOverlay(
        question: element.question!,
        onResponse: onQuestionResponse,
        responseCount: questionResponseCount,
      );
    }
    final kind = element.stickerKind;
    if (kind == StoryStickerKind.emoji) {
      final emoji = AnimatedEmojiRegistry.byGlyph(element.content);
      final asset = emoji?.staticAssetPath;
      if (asset != null) {
        return SvgPicture.asset(
          asset,
          width: storyStickerEmojiSize,
          height: storyStickerEmojiSize,
        );
      }
      return Text(
        element.content,
        style: const TextStyle(fontSize: storyStickerEmojiSize * 0.8),
      );
    }
    if (kind != null) {
      // Hashtag, place and mention stickers open their result page or profile.
      final route = stickerRoute(element);
      return GestureDetector(
        onTap: route == null ? null : () => context.push(route),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white24),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (kind == StoryStickerKind.location)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: SvgPicture.asset(
                    'assets/icons/location.svg',
                    width: 14,
                    height: 14,
                    colorFilter: const ColorFilter.mode(
                      Colors.white,
                      BlendMode.srcIn,
                    ),
                  ),
                ),
              Flexible(
                child: Text(
                  element.content,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    // Text element
    return Container(
      constraints: const BoxConstraints(maxWidth: 260),
      child: Text(
        element.content,
        style: element.style ?? const TextStyle(
          color: Colors.white,
          fontSize: 24,
          fontWeight: FontWeight.w500,
          shadows: [Shadow(blurRadius: 4, color: Colors.black)],
        ),
        textAlign: TextAlign.center,
      ),
    );
  }
}

/// Poll sticker overlay with tappable options.
class _PollOverlay extends StatefulWidget {
  final StoryPoll poll;
  final void Function(int)? onVote;
  final int? selectedIndex;
  final List<int>? voteCounts;

  const _PollOverlay({
    required this.poll,
    this.onVote,
    this.selectedIndex,
    this.voteCounts,
  });

  @override
  State<_PollOverlay> createState() => _PollOverlayState();
}

class _PollOverlayState extends State<_PollOverlay> {
  int? _selectedIndex;

  @override
  void initState() {
    super.initState();
    _selectedIndex = widget.selectedIndex;
  }

  @override
  void didUpdateWidget(covariant _PollOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    _selectedIndex = widget.selectedIndex;
  }

  @override
  Widget build(BuildContext context) {
    final voteCounts = widget.voteCounts ?? List<int>.filled(widget.poll.options.length, 0);
    final totalVotes = voteCounts.fold<int>(0, (total, count) => total + count);
    return Container(
      width: 220,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.poll.question,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 12),
          ...widget.poll.options.asMap().entries.map((entry) {
            final index = entry.key;
            final option = entry.value;
            final isSelected = _selectedIndex == index;
            final isVoted = totalVotes > 0;
            return GestureDetector(
              onTap: isSelected ? null : () {
                setState(() => _selectedIndex = index);
                widget.onVote?.call(index);
              },
              child: Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: isSelected
                      ? SparrowColors.primary.withValues(alpha: 0.3)
                      : Colors.white.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isSelected
                        ? SparrowColors.primary
                        : Colors.white.withValues(alpha: 0.2),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isSelected ? SparrowColors.primary : Colors.transparent,
                        border: Border.all(
                          color: isSelected ? SparrowColors.primary : Colors.white,
                          width: 2,
                        ),
                      ),
                      child: isSelected
                          ? const SparrowIcon('check', size: 12, color: Colors.white)
                          : null,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        option,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ),
                    if (isVoted)
                      Text(
                        '${totalVotes == 0 ? 0 : ((voteCounts[index] / totalVotes) * 100).round()}%',
                        style: TextStyle(
                          color: SparrowColors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
            );
          }).toList(),
          if (totalVotes > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '${totalVotes} vote${totalVotes == 1 ? '' : 's'}',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.7),
                  fontSize: 11,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Question sticker overlay with response prompt.
class _QuestionOverlay extends StatelessWidget {
  final StoryQuestion question;
  final void Function(String)? onResponse;
  final int responseCount;

  const _QuestionOverlay({
    required this.question,
    this.onResponse,
    this.responseCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 220,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question.prompt,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 12),
          GestureDetector(
            onTap: () {
              onResponse?.call('');
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.reply,
                    color: SparrowColors.primary,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      responseCount > 0 ? 'View responses' : 'Reply',
                      style: TextStyle(
                        color: SparrowColors.primary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (responseCount > 0 || question.responses.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              '${responseCount > 0 ? responseCount : question.responses.length} response(s)',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.7),
                fontSize: 11,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
