import 'dart:io';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:uuid/uuid.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/animated_emoji.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/models/story_element.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/core/utils/media_upload.dart';
import 'package:sparrow/core/utils/story_mentions.dart';
import 'package:sparrow/core/utils/story_stickers.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class CreateStoryScreen extends StatefulWidget {
  const CreateStoryScreen({super.key});

  @override
  State<CreateStoryScreen> createState() => _CreateStoryScreenState();
}

class _CreateStoryScreenState extends State<CreateStoryScreen> {
  final ImagePicker _picker = ImagePicker();

  File? _selectedMedia;
  VideoPlayerController? _controller;
  bool _isInitialized = false;
  bool _isVideo = false;
  bool _isPosting = false;
  bool _closeFriendsOnly = false;

  // Story editor state
  List<StoryElement> _elements = [];
  Color _backgroundColor = Colors.black;
  String? _textContent;
  TextStyle _textStyle = const TextStyle(
    color: Colors.white,
    fontSize: 28,
    fontWeight: FontWeight.w500,
  );

  // Sticker state
  final List<StoryPoll> _polls = [];
  final List<StoryQuestion> _questions = [];

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _pickMedia() async {
    try {
      final XFile? media = await _picker.pickMedia();

      if (media != null) {
        final file = File(media.path);
        final extension = media.path.split('.').last.toLowerCase();
        final isVideo = ['mp4', 'mov', 'avi', 'mkv'].contains(extension);

        if (isVideo) {
          final duration = await _getVideoDuration(file);
          if (duration.inSeconds > SparrowConstants.maxStoryDurationSeconds) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Video must be ${SparrowConstants.maxStoryDurationSeconds} seconds or less',
                  ),
                  backgroundColor: SparrowColors.error,
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
            return;
          }
        }

        setState(() {
          _selectedMedia = file;
          _isVideo = isVideo;
          _elements.clear();
        });

        if (isVideo) {
          _initializeController(file);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to pick media: ${e.toString()}'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<Duration> _getVideoDuration(File file) async {
    final controller = VideoPlayerController.file(file);
    await controller.initialize();
    final duration = controller.value.duration;
    controller.dispose();
    return duration;
  }

  void _initializeController(File file) {
    _controller?.dispose();
    _controller = VideoPlayerController.file(file)
      ..initialize().then((_) {
        if (mounted) {
          setState(() {
            _isInitialized = true;
            _controller!.setLooping(true);
            _controller!.play();
          });
        }
      });
  }

  void _removeMedia() {
    setState(() {
      _selectedMedia = null;
      _controller?.dispose();
      _controller = null;
      _isInitialized = false;
      _isVideo = false;
      _elements.clear();
    });
  }

  /// Opens the sticker tray: emoji plus tappable hashtag, place and mention
  /// chips. Stickers land in the middle of the canvas and can be dragged.
  void _openStickerTray() {
    final canvas = MediaQuery.of(context).size;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: SparrowColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => _StickerTray(
        onEmoji: (glyph) => _addSticker(
          storySticker(StoryStickerKind.emoji, glyph, canvas: canvas),
        ),
        onChip: (kind, value) => _addSticker(
          storySticker(kind, value, canvas: canvas),
        ),
      ),
    );
  }

  void _addSticker(StoryElement sticker) {
    setState(() => _elements.add(sticker));
  }

  /// Long-press removes a sticker so the canvas never fills up with clutter.
  void _removeSticker(StoryElement sticker) {
    setState(() => _elements.remove(sticker));
  }

  /// Composer-side preview for one element. Poll and question stickers keep
  /// their existing editor dialogs, so only their label is shown here.
  Widget _buildElementPreview(StoryElement element) {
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
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.6),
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
                  colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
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
      );
    }
    return Text(
      element.content,
      style: element.style ??
          const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w500),
    );
  }

  void _addText() {
    showDialog(
      context: context,
      builder: (context) => _TextEditorDialog(
        initialText: _textContent,
        initialStyle: _textStyle,
        onSave: (text, style) {
          setState(() {
            _textContent = text;
            _textStyle = style;
            _elements.add(StoryElement(
              type: StoryElementType.text,
              content: text,
              style: style,
              position: Offset.zero,
            ));
          });
        },
      ),
    );
  }

  void _addPoll() {
    showDialog(
      context: context,
      builder: (context) => _PollEditorDialog(
        onSave: (question, options) {
          setState(() {
            final poll = StoryPoll(
              question: question,
              options: options,
            );
            _polls.add(poll);
            _elements.add(StoryElement(
              type: StoryElementType.sticker,
              content: question,
              position: Offset(
                MediaQuery.of(context).size.width / 2 - 100,
                MediaQuery.of(context).size.height / 2 - 60,
              ),
              poll: poll,
            ));
          });
        },
      ),
    );
  }

  void _addQuestion() {
    showDialog(
      context: context,
      builder: (context) => _QuestionEditorDialog(
        onSave: (prompt) {
          setState(() {
            final question = StoryQuestion(prompt: prompt);
            _questions.add(question);
            _elements.add(StoryElement(
              type: StoryElementType.sticker,
              content: prompt,
              position: Offset(
                MediaQuery.of(context).size.width / 2 - 100,
                MediaQuery.of(context).size.height / 2 - 60,
              ),
              question: question,
            ));
          });
        },
      ),
    );
  }

  Future<void> _postStory() async {
    if (_selectedMedia == null && _elements.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Please add a photo, video, or text'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    setState(() => _isPosting = true);

    final uploaded = <UploadedMedia>[];
    var parentCreated = false;
    var parentWriteAttempted = false;
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) {
        throw StateError('Sign in before sharing a story.');
      }
      final storyId = const Uuid().v4();
      final expiresAt = DateTime.now().add(const Duration(hours: 24));
      UploadedMedia? media;

      if (_selectedMedia != null) {
        final bytes = await _selectedMedia!.readAsBytes();
        media = await SupabaseService().uploadMedia(
          bucket: SparrowConstants.bucketStories,
          path: '$currentUserId/$storyId/${const Uuid().v4()}',
          bytes: bytes,
        );
        uploaded.add(media);
      }

      // Treat an attempted insert as a retention boundary because a network
      // error does not prove that the server rolled back the parent row.
      parentWriteAttempted = true;
      await SupabaseService().client.from(SparrowConstants.tableStories).insert({
        'id': storyId,
        'user_id': currentUserId,
        'media_url': media?.reference,
        'thumbnail_url': media?.spec.kind == MediaUploadKind.image ? media?.reference : null,
        'media_type': media?.spec.typeName ?? (_isVideo ? 'video' : 'image'),
        'audience': _closeFriendsOnly ? 'close_friends' : 'everyone',
        'caption': _textContent,
        'background_color': _backgroundColor.value.toRadixString(16),
        'elements': _elements.map((e) => e.toJson()).toList(),
        'expires_at': expiresAt.toIso8601String(),
        'created_at': DateTime.now().toIso8601String(),
      });
      parentCreated = true;

      // Story mentions are stored after the story exists, and a failure here
      // must not delete the published story.
      var mentionsSaved = true;
      final usernames = storyMentionUsernames(_textContent ?? '');
      if (usernames.isNotEmpty) {
        try {
          final ids = <String>[];
          for (final username in usernames) {
            final profile = await SupabaseService().getProfileByUsername(username);
            final id = profile?['id'] as String?;
            if (id != null && id != currentUserId) ids.add(id);
          }
          await SupabaseService().setStoryMentions(storyId, ids);
        } catch (_) {
          mentionsSaved = false;
        }
        // Best effort: never blocks the story, and never notifies the author.
        try {
          await SupabaseService().notifyMentions(
            actorId: currentUserId,
            text: _textContent ?? '',
            mentionedIn: 'mentioned you in their story',
            contextData: {
              'actor_id': currentUserId,
              'story_id': storyId,
            },
          );
        } catch (_) {
          // Mention notifications are non-fatal
        }
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              mentionsSaved
                  ? 'Story shared successfully!'
                  : 'Story shared, but some mentions could not be saved.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
        context.pop();
      }
    } catch (e) {
      var message = parentCreated
          ? 'Story was shared, but the screen closed with an error: $e'
          : 'Failed to share story: $e';
      if (!parentWriteAttempted && uploaded.isNotEmpty) {
        final cleanupError = await SupabaseService().cleanupUploadedMedia(uploaded);
        if (cleanupError != null) message = '$message\n$cleanupError';
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isPosting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('New Story', style: TextStyle(fontWeight: FontWeight.w600, color: Colors.white)),
        leading: IconButton(
          icon: SvgPicture.asset(
            'assets/icons/close.svg',
            width: 26,
            height: 26,
            colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
          ),
          onPressed: () => context.pop(),
        ),
        actions: [
          TextButton(
            onPressed: _isPosting || (_selectedMedia == null && _elements.isEmpty) ? null : _postStory,
            child: _isPosting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Text(
                    'Share',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16, color: Colors.white),
                  ),
          ),
        ],
      ),
      body: _selectedMedia == null
          ? _buildEmptyState()
          : _buildStoryEditor(),
    );
  }

  Widget _buildEmptyState() {
    return Column(
      children: [
        // Camera option
        Expanded(
          flex: 2,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 100,
                  height: 100,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: SparrowColors.brandGradient,
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    shape: BoxShape.circle,
                  ),
                  child: IconButton(
                    icon: SvgPicture.asset(
                      'assets/icons/camera.svg',
                      width: 40,
                      height: 40,
                      colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                    ),
                    onPressed: _pickMedia,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Create a Story',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: Colors.white),
                ),
                const SizedBox(height: 8),
                Text(
                  'Share moments that disappear after 24 hours',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: SparrowColors.textSecondary),
                ),
              ],
            ),
          ),
        ),

        // Gallery grid
        Expanded(
          flex: 3,
          child: _buildGalleryGrid(),
        ),
      ],
    );
  }

  Widget _buildGalleryGrid() {
    // Gallery picking uses _pickMedia (system picker); no fake recent-media
    // strip — an honest empty state instead of invented tiles.
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset(
              'assets/icons/photo_library.svg',
              width: 56,
              height: 56,
              colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
            ),
            const SizedBox(height: 16),
            Text(
              'Nothing picked yet',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: SparrowColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Use the camera button above to pick a photo or video',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SparrowColors.textTertiary,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStoryEditor() {
    return Stack(
      children: [
        // Background
        Container(
          width: double.infinity,
          height: double.infinity,
          color: _backgroundColor,
        ),

        // Media preview
        if (_selectedMedia != null)
          Positioned.fill(
            child: _isVideo
                ? _isInitialized
                    ? Center(
                        child: AspectRatio(
                          aspectRatio: _controller!.value.aspectRatio,
                          child: VideoPlayer(_controller!),
                        ),
                      )
                    : Center(child: CircularProgressIndicator(color: SparrowColors.primary))
                : Image.file(
                    _selectedMedia!,
                    fit: BoxFit.cover,
                    width: double.infinity,
                    height: double.infinity,
                  ),
          ),

        // Text and sticker elements
        ..._elements.map((element) {
          return Positioned(
            left: element.position.dx,
            top: element.position.dy,
            child: GestureDetector(
              onPanUpdate: (details) {
                setState(() {
                  final canvas = MediaQuery.of(context).size;
                  element.position = clampStickerPosition(
                    element.position + details.delta,
                    canvas,
                    box: stickerBox(element),
                  );
                });
              },
              onLongPress: () => _removeSticker(element),
              child: _buildElementPreview(element),
            ),
          );
        }),

        // Top toolbar
        Positioned(
          top: 16,
          left: 16,
          right: 16,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                icon: SvgPicture.asset(
                  'assets/icons/close.svg',
                  width: 28,
                  height: 28,
                  colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
                ),
                onPressed: _removeMedia,
              ),
              // Background color picker
              Row(
                children: [
                  Colors.black,
                  Colors.white,
                  SparrowColors.primary,
                  SparrowColors.tertiary,
                  SparrowColors.quaternary,
                ].map((color) => GestureDetector(
                  onTap: () => setState(() => _backgroundColor = color),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: _backgroundColor == color
                          ? Border.all(color: Colors.white, width: 2)
                          : null,
                    ),
                  ),
                )).toList(),
              ),
            ],
          ),
        ),

        // Bottom toolbar
        Positioned(
          bottom: 100,
          left: 16,
          right: 16,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _ToolbarButton(
                iconAsset: 'assets/icons/text.svg',
                label: 'Text',
                onTap: _addText,
              ),
              _ToolbarButton(
                iconAsset: 'assets/icons/sticker.svg',
                label: 'Stickers',
                onTap: _openStickerTray,
              ),
              _ToolbarButton(
                iconAsset: 'assets/icons/sticker.svg',
                label: 'Poll',
                onTap: _addPoll,
              ),
              _ToolbarButton(
                iconAsset: 'assets/icons/help.svg',
                label: 'Question',
                onTap: _addQuestion,
              ),
            ],
          ),
        ),
        Positioned(
          bottom: 22,
          left: 20,
          right: 20,
          child: Center(
            child: ChoiceChip(
              selected: _closeFriendsOnly,
              onSelected: (value) => setState(() => _closeFriendsOnly = value),
              avatar: Icon(
                _closeFriendsOnly ? Icons.favorite : Icons.public,
                size: 18,
                color: _closeFriendsOnly ? const Color(0xFF4CAF50) : Colors.white,
              ),
              label: Text(_closeFriendsOnly ? 'Close Friends only' : 'Your followers'),
              backgroundColor: Colors.black.withValues(alpha: 0.7),
              selectedColor: Colors.green.withValues(alpha: 0.25),
              labelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              side: BorderSide(color: _closeFriendsOnly ? Colors.green : Colors.white54),
            ),
          ),
        ),
      ],
    );
  }
}

class _ToolbarButton extends StatelessWidget {
  final String iconAsset;
  final String label;
  final VoidCallback onTap;

  const _ToolbarButton({
    required this.iconAsset,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.5),
              shape: BoxShape.circle,
            ),
            child: SvgPicture.asset(
              iconAsset,
              width: 26,
              height: 26,
              colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(color: Colors.white, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _TextEditorDialog extends StatefulWidget {
  final String? initialText;
  final TextStyle initialStyle;
  final Function(String, TextStyle) onSave;

  const _TextEditorDialog({
    this.initialText,
    required this.initialStyle,
    required this.onSave,
  });

  @override
  State<_TextEditorDialog> createState() => _TextEditorDialogState();
}

class _TextEditorDialogState extends State<_TextEditorDialog> {
  late TextEditingController _controller;
  late TextStyle _currentStyle;
  final List<Color> _colors = [
    Colors.white,
    Colors.black,
    SparrowColors.primary,
    SparrowColors.tertiary,
    SparrowColors.quaternary,
    Colors.red,
    Colors.green,
    Colors.blue,
    Colors.pink,
    Colors.purple,
  ];

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    _currentStyle = widget.initialStyle;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: SparrowColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusXLarge),
      ),
      title: const Text('Add Text', style: TextStyle(color: Colors.white)),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _controller,
              maxLines: 4,
              maxLength: 200,
              style: _currentStyle.copyWith(color: Colors.white),
              decoration: InputDecoration(
                hintText: 'Type something...',
                hintStyle: TextStyle(color: SparrowColors.textTertiary),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
                  borderSide: BorderSide(color: SparrowColors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
                  borderSide: BorderSide(color: SparrowColors.primary),
                ),
              ),
              autofocus: true,
            ),
            const SizedBox(height: 16),
            Text('Color', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: SparrowColors.textSecondary)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: _colors.map((color) => GestureDetector(
                onTap: () => setState(() => _currentStyle = _currentStyle.copyWith(color: color)),
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: _currentStyle.color == color
                        ? Border.all(color: Colors.white, width: 2)
                        : null,
                  ),
                ),
              )).toList(),
            ),
            const SizedBox(height: 16),
            Text('Style', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: SparrowColors.textSecondary)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                _StyleButton(
                  label: 'Normal',
                  isSelected: _currentStyle.fontWeight != FontWeight.bold,
                  onTap: () => setState(() => _currentStyle = _currentStyle.copyWith(fontWeight: FontWeight.normal)),
                ),
                _StyleButton(
                  label: 'Bold',
                  isSelected: _currentStyle.fontWeight == FontWeight.bold,
                  onTap: () => setState(() => _currentStyle = _currentStyle.copyWith(fontWeight: FontWeight.bold)),
                ),
                _StyleButton(
                  label: 'Outline',
                  isSelected: false,
                  onTap: () => setState(() => _currentStyle = _currentStyle.copyWith(
                    foreground: Paint()..style = PaintingStyle.stroke..strokeWidth = 2,
                  )),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            if (_controller.text.trim().isNotEmpty) {
              widget.onSave(_controller.text.trim(), _currentStyle);
              Navigator.pop(context);
            }
          },
          style: ElevatedButton.styleFrom(backgroundColor: SparrowColors.primary),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

/// Dialog for creating a poll sticker.
class _PollEditorDialog extends StatefulWidget {
  final ValueCallback2<String, List<String>> onSave;

  const _PollEditorDialog({required this.onSave});

  @override
  State<_PollEditorDialog> createState() => _PollEditorDialogState();
}

typedef ValueCallback2<T1, T2> = void Function(T1, T2);

class _PollEditorDialogState extends State<_PollEditorDialog> {
  final _questionController = TextEditingController();
  final List<TextEditingController> _optionControllers = [
    TextEditingController(),
    TextEditingController(),
  ];

  @override
  void dispose() {
    _questionController.dispose();
    for (final c in _optionControllers) c.dispose();
    super.dispose();
  }

  void _addOption() {
    setState(() => _optionControllers.add(TextEditingController()));
  }

  void _removeOption(int index) {
    if (_optionControllers.length > 2) {
      setState(() {
        _optionControllers[index].dispose();
        _optionControllers.removeAt(index);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: SparrowColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusXLarge),
      ),
      title: const Text('Poll', style: TextStyle(color: Colors.white)),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _questionController,
              maxLines: 2,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: 'Ask a question...',
                hintStyle: TextStyle(color: SparrowColors.textTertiary),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
                  borderSide: BorderSide(color: SparrowColors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
                  borderSide: BorderSide(color: SparrowColors.primary),
                ),
              ),
              autofocus: true,
            ),
            const SizedBox(height: 16),
            ..._optionControllers.asMap().entries.map((entry) {
              final index = entry.key;
              final controller = entry.value;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: controller,
                        style: const TextStyle(color: Colors.white),
                        decoration: InputDecoration(
                          hintText: 'Option ${index + 1}',
                          hintStyle: TextStyle(color: SparrowColors.textTertiary),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
                            borderSide: BorderSide(color: SparrowColors.border),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
                            borderSide: BorderSide(color: SparrowColors.primary),
                          ),
                        ),
                      ),
                    ),
                    if (_optionControllers.length > 2)
                      GestureDetector(
                        onTap: () => _removeOption(index),
                        child: SparrowIcon('close', color: SparrowColors.error, size: 20),
                      ),
                  ],
                ),
              );
            }).toList(),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _addOption,
                child: Text(
                  'Add option',
                  style: TextStyle(color: SparrowColors.primary, fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            final question = _questionController.text.trim();
            final options = _optionControllers
                .map((c) => c.text.trim())
                .where((t) => t.isNotEmpty)
                .toList();
            if (question.isNotEmpty && options.length >= 2) {
              widget.onSave(question, options);
              Navigator.pop(context);
            }
          },
          style: ElevatedButton.styleFrom(backgroundColor: SparrowColors.primary),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

/// Dialog for creating a question sticker.
class _QuestionEditorDialog extends StatefulWidget {
  final ValueCallback1<String> onSave;

  const _QuestionEditorDialog({required this.onSave});

  @override
  State<_QuestionEditorDialog> createState() => _QuestionEditorDialogState();
}

typedef ValueCallback1<T> = void Function(T);

class _QuestionEditorDialogState extends State<_QuestionEditorDialog> {
  final _promptController = TextEditingController();

  @override
  void dispose() {
    _promptController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: SparrowColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusXLarge),
      ),
      title: const Text('Question', style: TextStyle(color: Colors.white)),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _promptController,
              maxLines: 2,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: 'Ask a question...',
                hintStyle: TextStyle(color: SparrowColors.textTertiary),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
                  borderSide: BorderSide(color: SparrowColors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
                  borderSide: BorderSide(color: SparrowColors.primary),
                ),
              ),
              autofocus: true,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            final prompt = _promptController.text.trim();
            if (prompt.isNotEmpty) {
              widget.onSave(prompt);
              Navigator.pop(context);
            }
          },
          style: ElevatedButton.styleFrom(backgroundColor: SparrowColors.primary),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

class _StyleButton extends StatelessWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _StyleButton({
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? SparrowColors.primary : SparrowColors.surfaceVariant,
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
          border: Border.all(
            color: isSelected ? SparrowColors.primary : SparrowColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? Colors.white : SparrowColors.textPrimary,
            fontWeight: FontWeight.w500,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

/// Bottom sheet with the emoji grid plus hashtag, place and mention chips.
class _StickerTray extends StatelessWidget {
  const _StickerTray({required this.onEmoji, required this.onChip});

  final void Function(String glyph) onEmoji;
  final void Function(StoryStickerKind kind, String value) onChip;

  Future<void> _prompt(BuildContext context, StoryStickerKind kind) async {
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _StickerTextDialog(kind: kind),
    );
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) return;
    if (context.mounted) Navigator.of(context).pop();
    onChip(kind, trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  'Stickers',
                  style: TextStyle(
                    color: SparrowColors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                Text(
                  'Drag to move · long-press to remove',
                  style: TextStyle(
                    color: SparrowColors.textTertiary,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            GridView.count(
              crossAxisCount: 8,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 4,
              crossAxisSpacing: 4,
              children: [
                for (final glyph in storyStickerEmoji)
                  GestureDetector(
                    onTap: () {
                      Navigator.of(context).pop();
                      onEmoji(glyph);
                    },
                    child: Center(
                      child: Text(
                        glyph,
                        style: const TextStyle(fontSize: 24),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _StickerChipButton(
                  icon: 'tag',
                  label: 'Hashtag',
                  onTap: () => _prompt(context, StoryStickerKind.hashtag),
                ),
                _StickerChipButton(
                  icon: 'location',
                  label: 'Place',
                  onTap: () => _prompt(context, StoryStickerKind.location),
                ),
                _StickerChipButton(
                  icon: 'profile',
                  label: 'Mention',
                  onTap: () => _prompt(context, StoryStickerKind.mention),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StickerChipButton extends StatelessWidget {
  const _StickerChipButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final String icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: SparrowColors.surfaceVariant,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: SparrowColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SparrowIcon(icon, size: 16, color: SparrowColors.textPrimary),
            const SizedBox(width: 8),
            Text(
              label,
              style: const TextStyle(
                color: SparrowColors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Text prompt for a hashtag, place or mention sticker.
class _StickerTextDialog extends StatefulWidget {
  const _StickerTextDialog({required this.kind});

  final StoryStickerKind kind;

  @override
  State<_StickerTextDialog> createState() => _StickerTextDialogState();
}

class _StickerTextDialogState extends State<_StickerTextDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _title => switch (widget.kind) {
        StoryStickerKind.hashtag => 'Hashtag sticker',
        StoryStickerKind.location => 'Place sticker',
        StoryStickerKind.mention => 'Mention sticker',
        StoryStickerKind.emoji => 'Sticker',
      };

  String get _hint => switch (widget.kind) {
        StoryStickerKind.hashtag => '#sunset',
        StoryStickerKind.location => 'Kano City Mall',
        StoryStickerKind.mention => '@username',
        StoryStickerKind.emoji => '',
      };

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: SparrowColors.surface,
      title: Text(_title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(hintText: _hint),
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Add'),
        ),
      ],
    );
  }
}
