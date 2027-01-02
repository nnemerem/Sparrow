import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:uuid/uuid.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/services/media_service.dart';
import 'package:sparrow/core/utils/reel_accessibility.dart';
import 'package:sparrow/core/utils/media_upload.dart';
import 'package:sparrow/core/utils/staged_media_journal.dart';
import 'package:sparrow/core/models/audio/audio_asset.dart';
import 'package:sparrow/core/models/reel_trim.dart';
import 'package:sparrow/features/audio/audio_catalog_store.dart';
import 'package:sparrow/features/audio/widgets/community_sound_picker.dart';
import 'package:sparrow/features/editor/audio_player_widget.dart';
import 'package:sparrow/services/audio_api_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class CreateReelScreen extends StatefulWidget {
  const CreateReelScreen({super.key});

  @override
  State<CreateReelScreen> createState() => _CreateReelScreenState();
}

class _CreateReelScreenState extends State<CreateReelScreen>
    with SingleTickerProviderStateMixin {
  final _captionController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _musicController = TextEditingController();
  final _musicArtistController = TextEditingController();
  final ImagePicker _picker = ImagePicker();
  late final AudioApiService _audioApi;
  late final AudioCatalogStore _audioCatalog;
  late final AudioPlayerController _audioPlayer;

  AudioLibraryEntry? _selectedSound;
  String? _publishedReelId;
  String? _unconfirmedReelId;
  File? _selectedVideo;
  File? _selectedCover;
  VideoPlayerController? _controller;
  bool _isInitialized = false;
  bool _isPosting = false;
  String _uploadStage = 'Uploading video…';
  Duration _videoDuration = Duration.zero;

  // Reel editor state
  double _trimStart = 0.0;
  double _trimEnd = 1.0;
  bool _isEditing = false;
  bool _isSeekingPreview = false;

  @override
  void initState() {
    super.initState();
    _audioApi = AudioApiService();
    _audioCatalog = AudioCatalogStore(_audioApi);
    _audioPlayer = AudioPlayerController(
      api: _audioApi,
      userId: SupabaseService().currentUser?.id,
    );
  }

  @override
  void dispose() {
    _audioPlayer.dispose();
    _audioCatalog.dispose();
    _captionController.dispose();
    _descriptionController.dispose();
    _musicController.dispose();
    _musicArtistController.dispose();
    _controller?.removeListener(_handlePreviewTick);
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _pickVideo() async {
    try {
      final XFile? video = await _picker.pickVideo(
        source: ImageSource.gallery,
        maxDuration: const Duration(seconds: SparrowConstants.maxReelSourceDurationSeconds),
      );

      if (video != null) {
        final file = File(video.path);
        final duration = await _getVideoDuration(file);

        if (duration.inMilliseconds < 100 ||
            duration.inMilliseconds > SparrowConstants.maxReelSourceDurationSeconds * 1000) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Choose a video from 100 ms to ${SparrowConstants.maxReelSourceDurationSeconds ~/ 60} minutes, then trim it to ${SparrowConstants.maxReelDurationSeconds} seconds or less.',
                ),
                backgroundColor: SparrowColors.error,
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }

        final maxOutputMs = SparrowConstants.maxReelDurationSeconds * 1000;
        final initialEndMs = duration.inMilliseconds < maxOutputMs
            ? duration.inMilliseconds
            : maxOutputMs;
        setState(() {
          _selectedVideo = file;
          _selectedCover = null;
          _isInitialized = false;
          _videoDuration = duration;
          _trimStart = 0.0;
          _trimEnd = initialEndMs / duration.inMilliseconds;
          _isEditing = false;
        });

        _initializeController(file);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to pick video: ${e.toString()}'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<Duration> _getVideoDuration(File file) async {
    final controller = VideoPlayerController.file(file);
    try {
      await controller.initialize();
      return controller.value.duration;
    } finally {
      await controller.dispose();
    }
  }

  void _initializeController(File file) {
    _controller?.removeListener(_handlePreviewTick);
    _controller?.dispose();
    final controller = VideoPlayerController.file(file);
    _controller = controller;
    _isInitialized = false;
    _isSeekingPreview = false;
    controller.initialize().then((_) {
      if (mounted && identical(_controller, controller)) {
        setState(() => _isInitialized = true);
        controller.setLooping(false);
        controller.addListener(_handlePreviewTick);
        unawaited(_restartPreviewAtStart());
      }
    }).catchError((_) {
      if (mounted && identical(_controller, controller)) {
        setState(() => _isInitialized = false);
      }
    });
  }

  int get _trimStartMs => (_videoDuration.inMilliseconds * _trimStart).round();
  int get _trimEndMs => (_videoDuration.inMilliseconds * _trimEnd).round();
  Duration get _trimSelectionDuration {
    final milliseconds = _trimEndMs - _trimStartMs;
    return Duration(milliseconds: milliseconds < 0 ? 0 : milliseconds);
  }
  bool get _hasFullRangeSelection =>
      _trimStartMs == 0 && _trimEndMs == _videoDuration.inMilliseconds;
  bool get _hasValidTrimSelection {
    final durationMs = _trimEndMs - _trimStartMs;
    return _trimStartMs >= 0 &&
        _trimEndMs <= _videoDuration.inMilliseconds &&
        durationMs >= 100 &&
        durationMs <= SparrowConstants.maxReelDurationSeconds * 1000;
  }

  ReelTrimRange _selectedTrimRange() =>
      ReelTrimRange.milliseconds(_trimStartMs, _trimEndMs);

  void _handlePreviewTick() {
    final controller = _controller;
    if (!_isInitialized || _isSeekingPreview || controller == null ||
        !controller.value.isInitialized || _trimEndMs <= _trimStartMs) return;
    final positionMs = controller.value.position.inMilliseconds;
    if (positionMs < _trimStartMs || positionMs >= _trimEndMs) {
      unawaited(_restartPreviewAtStart());
    }
  }

  Future<void> _restartPreviewAtStart() async {
    final controller = _controller;
    if (_isSeekingPreview || controller == null || !controller.value.isInitialized ||
        _trimEndMs <= _trimStartMs) return;
    _isSeekingPreview = true;
    try {
      await controller.seekTo(Duration(milliseconds: _trimStartMs));
      if (mounted && identical(_controller, controller) && !_isPosting) {
        await controller.play();
      }
    } catch (_) {
      // A disposed/replaced player must not break editing or publishing.
    } finally {
      _isSeekingPreview = false;
    }
  }

  Future<void> _pickCover() async {
    if (_selectedVideo == null || _isPosting) return;
    try {
      final image = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1080,
        maxHeight: 1080,
        imageQuality: 85,
      );
      if (image != null && mounted) {
        setState(() => _selectedCover = File(image.path));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not select cover image: $error')),
        );
      }
    }
  }

  void _removeVideo() {
    if (_isPosting || _publishedReelId != null || _unconfirmedReelId != null) return;
    setState(() {
      _selectedVideo = null;
      _selectedCover = null;
      _controller?.removeListener(_handlePreviewTick);
      _controller?.dispose();
      _controller = null;
      _isInitialized = false;
      _isSeekingPreview = false;
      _videoDuration = Duration.zero;
      _trimStart = 0.0;
      _trimEnd = 1.0;
      _isEditing = false;
    });
  }

  Future<void> _chooseSound() async {
    if (_isPosting) return;
    final selected = await showCommunitySoundPicker(
      context: context,
      store: _audioCatalog,
      playerController: _audioPlayer,
      selected: _selectedSound,
      onUpload: () => unawaited(_openAudioStudio()),
    );
    if (selected != null) await _applySelectedSound(selected);
  }

  Future<void> _applySelectedSound(AudioLibraryEntry selected) async {
    if (!mounted) return;
    setState(() {
      _selectedSound = selected;
      _musicController.text = selected.asset.title;
      _musicArtistController.text = selected.creatorDisplayName;
    });
    await _audioPlayer.openAsset(
      selected.asset,
      autoplay: false,
      persist: false,
    );
  }

  Future<void> _openAudioStudio() async {
    final selected = await context.push<AudioLibraryEntry>(
      '${SparrowConstants.routeAudioStudio}?select=true',
    );
    if (selected != null) await _applySelectedSound(selected);
  }

  Future<void> _removeSound() async {
    if (_isPosting) return;
    setState(() => _selectedSound = null);
    await _audioPlayer.stop();
  }

  Future<void> _attachSelectedSound(String reelId) async {
    final sound = _selectedSound;
    if (sound == null) throw StateError('Choose a sound before retrying.');
    if (mounted) setState(() => _uploadStage = 'Attaching sound…');
    await _audioApi.attachAudio(
      assetId: sound.asset.id,
      parentType: AudioParentType.reel,
      parentId: reelId,
      role: 'soundtrack',
    );
  }

  void _finishPublish() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Reel shared successfully!'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    context.pop();
  }

  Future<void> _retrySoundAttachment() async {
    final reelId = _publishedReelId;
    if (reelId == null) return;
    if (_selectedSound == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a sound before retrying.')),
      );
      return;
    }
    setState(() {
      _isPosting = true;
      _uploadStage = 'Attaching sound…';
    });
    try {
      await _attachSelectedSound(reelId);
      _finishPublish();
    } catch (error) {
      debugPrint('Reel sound attachment retry failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('The reel is published, but its sound is not attached yet. Check your connection and tap “Retry sound”.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isPosting = false);
    }
  }

  Future<void> _checkUnconfirmedReel(String reelId) async {
    if (!mounted) return;
    setState(() {
      _isPosting = true;
      _uploadStage = 'Checking reel status…';
    });
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) {
        throw StateError('Sign in to check this reel.');
      }
      final row = await SupabaseService().client
          .from(SparrowConstants.tableReels)
          .select('id')
          .eq('id', reelId)
          .eq('user_id', currentUserId)
          .maybeSingle();
      if (!mounted) return;
      if (row == null) {
        _unconfirmedReelId = null;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No matching reel was found. Review the draft and tap Share to retry.'),
          ),
        );
        return;
      }
      _unconfirmedReelId = null;
      _publishedReelId = reelId;
    } catch (error) {
      debugPrint('Reel status reconciliation failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('The reel status could not be confirmed. Check your profile before retrying; this draft will not create a duplicate.'),
          ),
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _isPosting = false);
    }

    if (_selectedSound == null) {
      _finishPublish();
      return;
    }
    await _retrySoundAttachment();
  }

  Future<void> _postReel() async {
    final unconfirmedReelId = _unconfirmedReelId;
    if (unconfirmedReelId != null) {
      await _checkUnconfirmedReel(unconfirmedReelId);
      return;
    }
    if (_publishedReelId != null) {
      if (_selectedSound == null) {
        _finishPublish();
        return;
      }
      await _retrySoundAttachment();
      return;
    }
    if (_selectedVideo == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Please select a video'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final ReelTrimRange trimRange;
    try {
      trimRange = _selectedTrimRange();
    } on ArgumentError catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.message.toString()),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    setState(() {
      _isPosting = true;
      _uploadStage = 'Uploading video…';
    });
    unawaited(_controller?.pause());

    final stagedMedia = StagedMediaJournal();
    var parentCreated = false;
    var parentWriteAttempted = false;
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) {
        throw StateError('Sign in before sharing a reel.');
      }
      final reelId = const Uuid().v4();
      final sourceBytes = await _selectedVideo!.readAsBytes();
      final sourcePath = '$currentUserId/$reelId/${const Uuid().v4()}';
      late final MediaObjectReference sourceObject;
      final source = await SupabaseService().uploadMedia(
        bucket: SparrowConstants.bucketReels,
        path: sourcePath,
        bytes: sourceBytes,
        onUploadAttempt: () {
          sourceObject = stagedMedia.stage(
            bucket: SparrowConstants.bucketReels,
            path: sourcePath,
            ownerId: currentUserId,
          );
        },
      );
      if (source.spec.kind != MediaUploadKind.video) {
        throw const MediaValidationException('A reel requires a video file.');
      }

      var video = source;
      var outputDuration = _videoDuration;
      if (!trimRange.covers(_videoDuration)) {
        if (mounted) setState(() => _uploadStage = 'Trimming and exporting video…');
        final outputPath = '$currentUserId/$reelId/${const Uuid().v4()}';
        final trimmed = await _audioApi.trimReelVideo(
          sourceReference: source.reference,
          outputPath: outputPath,
          startMs: trimRange.startMs,
          endMs: trimRange.endMs,
          onRequestAttempt: () {
            stagedMedia.stage(
              bucket: SparrowConstants.bucketReels,
              path: outputPath,
              ownerId: currentUserId,
            );
          },
        );
        // A lost trim response still leaves the exact output path journaled.
        // Forget the source only after Storage confirms its deletion.
        await SupabaseService().deleteFile(source.bucket, source.path);
        stagedMedia.confirmDeleted(sourceObject);
        video = trimmed.media;
        outputDuration = Duration(milliseconds: trimmed.durationMs);
      }

      UploadedMedia? cover;
      if (_selectedCover != null) {
        if (mounted) setState(() => _uploadStage = 'Uploading cover image…');
        final coverBytes = await _selectedCover!.readAsBytes();
        final coverPath = '$currentUserId/$reelId/${const Uuid().v4()}';
        cover = await SupabaseService().uploadMedia(
          bucket: SparrowConstants.bucketReels,
          path: coverPath,
          bytes: coverBytes,
          onUploadAttempt: () {
            stagedMedia.stage(
              bucket: SparrowConstants.bucketReels,
              path: coverPath,
              ownerId: currentUserId,
            );
          },
        );
        if (cover.spec.kind != MediaUploadKind.image) {
          throw const MediaValidationException('A reel cover must be an image.');
        }
      }

      if (mounted) setState(() => _uploadStage = 'Publishing reel…');
      // A lost response can hide a committed insert. Do not delete possibly
      // referenced media after the write has been attempted.
      parentWriteAttempted = true;
      _unconfirmedReelId = reelId;
      await SupabaseService().client.from(SparrowConstants.tableReels).insert({
        'id': reelId,
        'user_id': currentUserId,
        'caption': _captionController.text.trim(),
        'accessibility_description': normalizeReelDescription(_descriptionController.text),
        'video_url': video.reference,
        'thumbnail_url': cover?.reference,
        'music_title': _musicController.text.trim().isEmpty ? null : _musicController.text.trim(),
        'music_artist': _musicArtistController.text.trim().isEmpty
            ? null
            : _musicArtistController.text.trim(),
        'duration_seconds': outputDuration.inSeconds < 1 ? 1 : outputDuration.inSeconds,
        'created_at': DateTime.now().toIso8601String(),
      });
      parentCreated = true;
      _publishedReelId = reelId;
      _unconfirmedReelId = null;
      if (_selectedSound != null) await _attachSelectedSound(reelId);
      _finishPublish();
    } catch (e) {
      debugPrint('Reel publishing failed: $e');
      var message = parentCreated
          ? (_selectedSound != null
              ? 'The reel is published, but its sound is not attached yet. Tap “Retry sound” to try again.'
              : 'The reel was published, but the screen could not close cleanly.')
          : parentWriteAttempted
              ? 'The reel insert result was not confirmed. Tap “Check status” to avoid creating a duplicate.'
              : 'Failed to share reel. ${e is AudioApiException || e is MediaValidationException ? e.toString() : 'Check your connection and try again.'}';
      final cleanupFailures = await stagedMedia.cleanup(
        parentWriteAttempted: parentWriteAttempted,
        delete: SupabaseService().deleteFile,
      );
      if (cleanupFailures > 0) {
        message = '$message\n$cleanupFailures uploaded file(s) could not be cleaned up. Retry or contact support.';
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

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('New Reel', style: TextStyle(fontWeight: FontWeight.w600, color: Colors.white)),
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
            onPressed: _isPosting ||
                    (_selectedVideo == null &&
                        _publishedReelId == null &&
                        _unconfirmedReelId == null)
                ? null
                : _postReel,
            child: _isPosting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : Text(
                    _unconfirmedReelId != null
                        ? 'Check status'
                        : _publishedReelId != null
                            ? (_selectedSound == null ? 'Finish' : 'Retry sound')
                            : 'Share',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16, color: Colors.white),
                  ),
          ),
        ],
      ),
      body: _selectedVideo == null
          ? _buildEmptyState()
          : _buildVideoEditor(),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 100,
            height: 100,
            decoration: BoxDecoration(
              color: SparrowColors.surfaceVariant,
              shape: BoxShape.circle,
            ),
            child: SvgPicture.asset(
              'assets/icons/video.svg',
              width: 48,
              height: 48,
              colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            'Create a Reel',
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Select a video to create your first Reel',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SparrowColors.textSecondary,
            ),
          ),
          const SizedBox(height: 32),
          ElevatedButton.icon(
            onPressed: _pickVideo,
            icon: SvgPicture.asset('assets/icons/video_library.svg', width: 20, height: 20, colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn)),
            label: const Text('Select Video'),
            style: ElevatedButton.styleFrom(
              backgroundColor: SparrowColors.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVideoEditor() {
    return Column(
      children: [
        if (_isPosting)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const LinearProgressIndicator(),
                const SizedBox(height: 6),
                Text(_uploadStage, style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ],
            ),
          ),
        // Video preview
        Expanded(
          flex: 3,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (_isInitialized)
                Center(
                  child: AspectRatio(
                    aspectRatio: _controller!.value.aspectRatio,
                    child: VideoPlayer(_controller!),
                  ),
                )
              else
                Center(child: CircularProgressIndicator(color: SparrowColors.primary)),

              // Trim indicator
              if (_isEditing)
                Positioned(
                  bottom: 60,
                  left: 16,
                  right: 16,
                  child: _buildTrimSlider(),
                ),

              // Duration
              Positioned(
                top: 16,
                right: 16,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                  ),
                  child: Text(
                    '${_formatDuration(_trimSelectionDuration)} selected',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                  ),
                ),
              ),
            ],
          ),
        ),

        // Controls remain scrollable on smaller screens when accessibility
        // descriptions and optional cover previews are present.
        Expanded(
          flex: 2,
          child: SingleChildScrollView(
            child: Container(
          color: SparrowColors.surface,
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                children: [
                  if (_selectedCover != null) ...[
                    Semantics(
                      label: 'Selected reel cover image',
                      image: true,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(
                          _selectedCover!,
                          width: 58,
                          height: 76,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _isPosting ? null : _pickCover,
                      icon: const Icon(Icons.image_outlined),
                      label: Text(_selectedCover == null ? 'Choose cover image' : 'Change cover image'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(color: SparrowColors.border),
                      ),
                    ),
                  ),
                  if (_selectedCover != null)
                    IconButton(
                      tooltip: 'Remove cover image',
                      onPressed: _isPosting ? null : () => setState(() => _selectedCover = null),
                      icon: const SparrowIcon('close', color: Colors.white),
                    ),
                ],
              ),
              const SizedBox(height: 12),

              // Trim button and an explicit statement of the export range.
              if (!_isEditing) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _isPosting ? null : () => setState(() => _isEditing = true),
                    icon: SvgPicture.asset('assets/icons/trim.svg', width: 20, height: 20, colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn)),
                    label: Text(
                      _hasFullRangeSelection
                          ? 'Trim video'
                          : 'Trim video · ${_formatDuration(_trimSelectionDuration)} selected',
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: SparrowColors.border),
                    ),
                  ),
                ),
                if (!_hasFullRangeSelection || !_hasValidTrimSelection)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _hasValidTrimSelection
                          ? 'Publishing ${_formatDuration(Duration(milliseconds: _trimStartMs))}–${_formatDuration(Duration(milliseconds: _trimEndMs))} of ${_formatDuration(_videoDuration)}. The exported MP4 contains only this range.'
                          : 'Choose a range from 100 ms to ${SparrowConstants.maxReelDurationSeconds} seconds. The current selection cannot be exported.',
                      style: TextStyle(
                        color: _hasValidTrimSelection
                            ? SparrowColors.textSecondary
                            : SparrowColors.error,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],

              // Trim controls
              if (_isEditing)
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _isPosting ? null : () => setState(() => _isEditing = false),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: SparrowColors.surfaceVariant,
                        ),
                        child: const Text('Done'),
                      ),
                    ),
                  ],
                ),

              const SizedBox(height: 16),

              // Caption
              TextField(
                controller: _captionController,
                maxLines: 3,
                maxLength: 2200,
                style: const TextStyle(color: Colors.white, fontSize: 16),
                decoration: InputDecoration(
                  hintText: 'Write a caption...',
                  hintStyle: TextStyle(color: SparrowColors.textTertiary),
                  border: InputBorder.none,
                  counterText: '',
                ),
              ),

              const SizedBox(height: 8),

              TextField(
                controller: _descriptionController,
                maxLines: 2,
                maxLength: 500,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: InputDecoration(
                  labelText: 'Video description for screen readers',
                  labelStyle: TextStyle(color: SparrowColors.textSecondary),
                  hintText: 'Describe important visual details (optional)',
                  hintStyle: TextStyle(color: SparrowColors.textTertiary),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: SparrowColors.border),
                  ),
                  counterStyle: TextStyle(color: SparrowColors.textTertiary),
                ),
              ),

              const SizedBox(height: 12),

              // Reusable community audio. The actual attachment is written by
              // the checked RPC after the reel row has been created.
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Sound',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white),
                  ),
                  TextButton.icon(
                    onPressed: _isPosting ? null : _chooseSound,
                    icon: const Icon(Icons.library_music_outlined),
                    label: Text(_selectedSound == null ? 'Browse sounds' : 'Change sound'),
                  ),
                  TextButton.icon(
                    onPressed: _isPosting ? null : () => unawaited(_openAudioStudio()),
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Upload new'),
                  ),
                ],
              ),
              if (_selectedSound == null)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'Choose from reusable uploads shared by Sparrow creators. Uploads are private unless their owner allows reuse.',
                    style: TextStyle(color: SparrowColors.textSecondary, fontSize: 12),
                  ),
                )
              else ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: SparrowColors.surfaceVariant,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: ListTile(
                    leading: const SparrowIcon('music'),
                    title: Text(
                      _selectedSound!.asset.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white),
                    ),
                    subtitle: Text(
                      '${_selectedSound!.creatorDisplayName} · '
                      '${_formatDuration(Duration(milliseconds: _selectedSound!.asset.durationMs ?? 0))}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      tooltip: 'Remove selected sound',
                      onPressed: _isPosting || _publishedReelId != null ? null : _removeSound,
                      icon: const SparrowIcon('close'),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: AudioPlayerWidget(
                    controller: _audioPlayer,
                    compact: true,
                    showExport: false,
                  ),
                ),
              ],

              // Optional display credits remain editable independently of the
              // reusable asset reference.
              TextField(
                controller: _musicController,
                maxLength: 160,
                style: const TextStyle(color: Colors.white, fontSize: 16),
                decoration: InputDecoration(
                  hintText: 'Add music (optional)',
                  hintStyle: TextStyle(color: SparrowColors.textTertiary),
                  border: InputBorder.none,
                  prefixIcon: SvgPicture.asset(
                    'assets/icons/music.svg',
                    width: 24,
                    height: 24,
                    colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _musicArtistController,
                maxLength: 120,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: InputDecoration(
                  labelText: 'Artist (optional credit)',
                  labelStyle: TextStyle(color: SparrowColors.textSecondary),
                  hintText: 'Enter artist name',
                  hintStyle: TextStyle(color: SparrowColors.textTertiary),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: SparrowColors.border),
                  ),
                  counterText: '',
                ),
              ),

              const SizedBox(height: 16),

              // Action buttons
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _removeVideo,
                      icon: SvgPicture.asset(
                        'assets/icons/delete.svg',
                        width: 20,
                        height: 20,
                        colorFilter: ColorFilter.mode(SparrowColors.error, BlendMode.srcIn),
                      ),
                      label: Text('Remove', style: TextStyle(color: SparrowColors.error)),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: SparrowColors.error),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTrimSlider() {
    final preciseDivisions = (_videoDuration.inMilliseconds / 100).round();
    final divisions = preciseDivisions < 100
        ? 100
        : preciseDivisions > 6000 ? 6000 : preciseDivisions;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _formatDuration(Duration(milliseconds: _trimStartMs)),
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
              Text(
                '${_formatDuration(_trimSelectionDuration)} selected',
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
              ),
              Text(
                _formatDuration(Duration(milliseconds: _trimEndMs)),
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 8),
          RangeSlider(
            values: RangeValues(_trimStart, _trimEnd),
            min: 0.0,
            max: 1.0,
            divisions: divisions,
            activeColor: SparrowColors.primary,
            inactiveColor: SparrowColors.border,
            onChanged: _isPosting ? null : (values) {
              setState(() {
                _trimStart = values.start;
                _trimEnd = values.end;
              });
              unawaited(_restartPreviewAtStart());
            },
          ),
        ],
      ),
    );
  }
}
