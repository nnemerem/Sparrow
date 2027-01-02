import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:uuid/uuid.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/post_audience.dart';
import 'package:sparrow/core/utils/post_tags.dart';
import 'package:sparrow/core/utils/schema_drift.dart';
import 'package:sparrow/presentation/components/audience_picker.dart';
import 'package:sparrow/presentation/components/tag_people_sheet.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/core/services/chirp_draft_service.dart';
import 'package:sparrow/core/utils/media_upload.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class CreateChirpScreen extends StatefulWidget {
  const CreateChirpScreen({super.key});

  @override
  State<CreateChirpScreen> createState() => _CreateChirpScreenState();
}

class _CreateChirpScreenState extends State<CreateChirpScreen> {
  final _captionController = TextEditingController();
  final _locationController = TextEditingController();
  final List<XFile> _selectedFiles = [];
  final Map<String, TextEditingController> _altTextControllers = {};
  bool _showAltText = false;
  bool _isPosting = false;
  double _uploadProgress = 0;
  bool _isSavingDraft = false;
  String? _activeDraftId;
  List<Map<String, dynamic>> _drafts = [];
  final List<TaggedPerson> _taggedPeople = [];
  String _audience = postAudiencePublic;
  bool _shareToStory = false;
  bool _storyCloseFriends = false;
  final ImagePicker _picker = ImagePicker();
  Timer? _draftSaveTimer;
  bool _suspendAutoSave = false;
  int _draftRevision = 0;
  int _savedDraftRevision = 0;

  TextEditingController _newAltTextController([String initialText = '']) {
    final controller = TextEditingController(text: initialText)
      ..addListener(_scheduleAutoSave);
    return controller;
  }

  @override
  void initState() {
    super.initState();
    _captionController.addListener(_scheduleAutoSave);
    _locationController.addListener(_scheduleAutoSave);
    _loadDrafts();
  }

  void _scheduleAutoSave() {
    if (_suspendAutoSave) return;
    _draftRevision++;
    _draftSaveTimer?.cancel();
    if (_isPosting || _isSavingDraft) return;
    if (_captionController.text.trim().isEmpty &&
        _locationController.text.trim().isEmpty &&
        _selectedFiles.isEmpty) {
      return;
    }
    _draftSaveTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) _saveDraft(silent: true);
    });
  }

  Future<void> _loadDrafts() async {
    final drafts = await ChirpDraftService.instance.getDrafts();
    if (mounted) setState(() => _drafts = drafts);
  }

  @override
  void dispose() {
    _draftSaveTimer?.cancel();
    _captionController.dispose();
    _locationController.dispose();
    for (final controller in _altTextControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _pickMedia() async {
    if (_selectedFiles.length >= 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Maximum 10 items allowed'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    try {
      final List<XFile>? images = await _picker.pickMultiImage(
        maxWidth: 1080,
        maxHeight: 1080,
        imageQuality: 85,
      );

      if (images != null && images.isNotEmpty) {
        final remainingSlots = 10 - _selectedFiles.length;
        final toAdd = images.take(remainingSlots).toList();

        setState(() {
          _selectedFiles.addAll(toAdd);
          for (final file in toAdd) {
            _altTextControllers.putIfAbsent(file.path, _newAltTextController);
          }
        });
        _scheduleAutoSave();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to pick images: ${e.toString()}'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _pickVideo() async {
    if (_selectedFiles.length >= 10) return;
    try {
      final video = await _picker.pickVideo(source: ImageSource.gallery);
      if (video == null) return;
      setState(() {
        _selectedFiles.add(video);
        _altTextControllers.putIfAbsent(video.path, _newAltTextController);
      });
      _scheduleAutoSave();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not select video: $error')),
        );
      }
    }
  }

  void _moveMedia(int index, int direction) {
    final destination = index + direction;
    if (destination < 0 || destination >= _selectedFiles.length) return;
    setState(() {
      final item = _selectedFiles.removeAt(index);
      _selectedFiles.insert(destination, item);
    });
    _scheduleAutoSave();
  }

  void _removeMedia(int index) {
    setState(() {
      final removed = _selectedFiles.removeAt(index);
      final controller = _altTextControllers.remove(removed.path);
      controller?.removeListener(_scheduleAutoSave);
      controller?.dispose();
    });
    _scheduleAutoSave();
  }

  Future<void> _closeComposer() async {
    if (_isPosting || _isSavingDraft) return;
    _draftSaveTimer?.cancel();
    await _saveDraft(silent: true);
    if (mounted) context.pop();
  }

  Future<void> _saveDraft({bool silent = false}) async {
    if (_isSavingDraft || _isPosting) return;
    _draftSaveTimer?.cancel();
    if (_captionController.text.trim().isEmpty && _locationController.text.trim().isEmpty && _selectedFiles.isEmpty) {
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Add a caption, location, or media before saving a draft')),
        );
      }
      return;
    }
    setState(() => _isSavingDraft = true);
    final revisionAtStart = _draftRevision;
    var didSave = false;
    try {
      final id = _activeDraftId ?? DateTime.now().microsecondsSinceEpoch.toString();
      await ChirpDraftService.instance.saveDraft(
        id: id,
        caption: _captionController.text,
        location: _locationController.text,
        mediaPaths: _selectedFiles.map((file) => file.path).toList(),
        altTexts: {
          for (final entry in _altTextControllers.entries) entry.key: entry.value.text,
        },
      );
      _activeDraftId = id;
      _savedDraftRevision = revisionAtStart;
      didSave = true;
      await _loadDrafts();
      if (mounted && !silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Draft saved on this device')),
        );
      }
    } catch (error) {
      if (mounted && !silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save draft: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingDraft = false);
      if (didSave && _draftRevision != _savedDraftRevision && mounted) {
        _draftSaveTimer?.cancel();
        _draftSaveTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) _saveDraft(silent: true);
        });
      }
    }
  }

  Future<void> _restoreDraft(Map<String, dynamic> draft) async {
    final media = draft['media'] as List? ?? const [];
    final files = <XFile>[];
    final altTexts = <String, String>{};
    for (final raw in media) {
      if (raw is! Map) continue;
      final path = raw['path'] as String?;
      if (path == null || !await File(path).exists()) continue;
      files.add(XFile(path));
      altTexts[path] = raw['alt_text'] as String? ?? '';
    }
    for (final controller in _altTextControllers.values) {
      controller.removeListener(_scheduleAutoSave);
      controller.dispose();
    }
    _suspendAutoSave = true;
    setState(() {
      _selectedFiles
        ..clear()
        ..addAll(files);
      _altTextControllers
        ..clear()
        ..addEntries(files.map((file) => MapEntry(file.path, _newAltTextController(altTexts[file.path] ?? ''))));
      _captionController.text = draft['caption'] as String? ?? '';
      _locationController.text = draft['location'] as String? ?? '';
      _activeDraftId = draft['id'] as String?;
      _showAltText = altTexts.values.any((text) => text.isNotEmpty);
    });
    _suspendAutoSave = false;
    _draftSaveTimer?.cancel();
    if (files.length < media.length && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Some draft media is missing and was skipped')),
      );
    }
  }

  Future<bool> _confirmDeleteDraft() async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Delete draft?'),
            content: const Text('This removes the draft and its copied media from this device.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Keep')),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text('Delete', style: TextStyle(color: SparrowColors.error)),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<bool> _confirmReplaceDraft() async {
    if (_activeDraftId == null &&
        _captionController.text.trim().isEmpty &&
        _locationController.text.trim().isEmpty &&
        _selectedFiles.isEmpty) {
      return true;
    }
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Replace current composition?'),
            content: const Text('Your current composition will be saved as a draft before opening the selected one.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Stay here')),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Open draft'),
              ),
            ],
          ),
        ) ??
        false;
  }

  void _showDraftPicker() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(sheetContext).size.height * 0.55,
          child: _drafts.isEmpty
              ? const Center(child: Text('No saved drafts yet'))
              : ListView.builder(
                  itemCount: _drafts.length,
                  itemBuilder: (context, index) {
                    final draft = _drafts[index];
                    final id = draft['id'] as String;
                    final caption = (draft['caption'] as String? ?? '').trim();
                    final savedAt = DateTime.tryParse(draft['updated_at'] as String? ?? '');
                    final mediaCount = (draft['media'] as List? ?? const []).length;
                    return ListTile(
                      leading: const Icon(Icons.edit_note),
                      title: Text(caption.isEmpty ? 'Untitled draft' : caption, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        '${mediaCount == 0 ? 'No media' : '$mediaCount media item${mediaCount == 1 ? '' : 's'}'}'
                        '${savedAt == null ? '' : ' · ${savedAt.toLocal()}'}',
                      ),
                      onTap: () async {
                        Navigator.pop(sheetContext);
                        if (!await _confirmReplaceDraft()) return;
                        await _saveDraft(silent: true);
                        await _restoreDraft(draft);
                      },
                      trailing: IconButton(
                        tooltip: 'Delete draft',
                        icon: const SparrowIcon('delete'),
                        onPressed: () async {
                          if (!await _confirmDeleteDraft()) return;
                          await ChirpDraftService.instance.deleteDraft(id);
                          if (_activeDraftId == id) _activeDraftId = null;
                          await _loadDrafts();
                          if (sheetContext.mounted) Navigator.pop(sheetContext);
                        },
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }

  Future<void> _chirp() async {
    if (_selectedFiles.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Please select at least one photo or video'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    _draftSaveTimer?.cancel();
    setState(() {
      _isPosting = true;
      _uploadProgress = 0;
    });

    final uploaded = <UploadedMedia>[];
    var parentCreated = false;
    var parentWriteAttempted = false;
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) {
        throw StateError('Sign in before sharing a chirp.');
      }
      final postId = const Uuid().v4();
      final mediaList = <Map<String, dynamic>>[];
      for (int i = 0; i < _selectedFiles.length; i++) {
        final file = _selectedFiles[i];
        final bytes = await file.readAsBytes();
        final item = await SupabaseService().uploadMedia(
          bucket: SparrowConstants.bucketChirps,
          path: '$currentUserId/$postId/${const Uuid().v4()}',
          bytes: bytes,
        );
        uploaded.add(item);
        mediaList.add({
          'url': item.reference,
          'type': item.spec.typeName,
          'order': i,
          if (_altTextControllers[file.path]?.text.trim().isNotEmpty == true)
            'alt_text': _altTextControllers[file.path]!.text.trim(),
        });
        if (mounted) setState(() => _uploadProgress = (i + 1) / _selectedFiles.length);
      }

      // Once the write is attempted, an error can be ambiguous: the server may
      // have committed before a response was lost. Retain media in that case;
      // cleanup is safe only for failures before this boundary.
      parentWriteAttempted = true;
      final postRow = {
        'id': postId,
        'user_id': currentUserId,
        'caption': _captionController.text.trim(),
        'location': _locationController.text.trim().isEmpty
            ? null
            : _locationController.text.trim(),
        'media': mediaList,
        'post_type': mediaList.length > 1 ? 'carousel' : mediaList.first['type'],
        'audience': _audience,
        'created_at': DateTime.now().toIso8601String(),
      };
      try {
        await SupabaseService()
            .client
            .from(SparrowConstants.tableChirps)
            .insert(postRow);
      } on Object catch (error) {
        // A deployed database that predates per-post audiences rejects the
        // `audience` column; publishing must still work, so retry as public.
        if (!isMissingSchemaError(error)) rethrow;
        postRow.remove('audience');
        await SupabaseService()
            .client
            .from(SparrowConstants.tableChirps)
            .insert(postRow);
      }
      parentCreated = true;

      // Tags are saved after the post exists. A failure here is reported but
      // must not delete the published post: the caption and media are already
      // live, so the composer says so instead of pretending nothing happened.
      var tagsSaved = true;
      if (_taggedPeople.isNotEmpty) {
        try {
          await SupabaseService().setPostTags(
            postId,
            _taggedPeople.map((person) => person.id).toList(),
          );
        } catch (_) {
          tagsSaved = false;
        }
      }

      // Cross-posting is best effort: the post is already live, so a failure
      // must not delete it or block the composer from closing.
      var storyShared = false;
      if (_shareToStory) {
        try {
          final storyId = await SupabaseService().sharePostToStory(
            postId,
            caption: _captionController.text.trim(),
            closeFriendsOnly: _storyCloseFriends,
          );
          storyShared = storyId != null;
        } catch (_) {
          storyShared = false;
        }
      }

      final publishedDraftId = _activeDraftId;
      if (publishedDraftId != null) {
        await ChirpDraftService.instance.deleteDraft(publishedDraftId);
        _activeDraftId = null;
      }
      await _loadDrafts();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tagsSaved
                  ? (_shareToStory && storyShared
                      ? 'Chirp shared and added to your story!'
                      : 'Chirp shared successfully!')
                  : 'Chirp shared, but the tags could not be saved. Edit the post to tag people.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
        context.pop();
      }
    } catch (e) {
      var message = parentCreated
          ? 'Chirp was shared, but local draft cleanup needs attention: $e'
          : 'Failed to chirp: $e';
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
        if (parentCreated) context.pop();
      }
    } finally {
      if (mounted) {
        setState(() => _isPosting = false);
        if (_draftRevision != _savedDraftRevision) _scheduleAutoSave();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: const Text('New Chirp', style: TextStyle(fontWeight: FontWeight.w600)),
        leading: IconButton(
          icon: SvgPicture.asset(
            'assets/icons/close.svg',
            width: 26,
            height: 26,
            colorFilter: ColorFilter.mode(SparrowColors.textPrimary, BlendMode.srcIn),
          ),
          onPressed: _isPosting || _isSavingDraft ? null : _closeComposer,
        ),
        actions: [
          IconButton(
            tooltip: 'Saved drafts',
            onPressed: _isPosting || _isSavingDraft ? null : _showDraftPicker,
            icon: Badge(
              isLabelVisible: _drafts.isNotEmpty,
              label: Text('${_drafts.length}'),
              child: const Icon(Icons.drafts_outlined),
            ),
          ),
          TextButton(
            onPressed: _isPosting || _isSavingDraft ? null : _saveDraft,
            child: _isSavingDraft
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(
                    _activeDraftId != null && _draftRevision == _savedDraftRevision
                        ? 'Saved'
                        : 'Save',
                  ),
          ),
          TextButton(
            onPressed: _isPosting || _selectedFiles.isEmpty ? null : _chirp,
            child: _isPosting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text(
                    'Share',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                  ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_isPosting) ...[
            LinearProgressIndicator(value: _uploadProgress),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Text(
                'Uploading media ${(100 * _uploadProgress).round()}%',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
          // Media preview
          if (_selectedFiles.isNotEmpty)
            SizedBox(
              height: 200,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.all(16),
                itemCount: _selectedFiles.length + 1,
                itemBuilder: (context, index) {
                  if (index == _selectedFiles.length) {
                    // Add more button
                    return _AddMediaButton(onTap: _pickMedia);
                  }
                  return _MediaPreviewItem(
                    key: ValueKey(_selectedFiles[index].path),
                    file: _selectedFiles[index],
                    index: index,
                    onRemove: _removeMedia,
                    onMove: _moveMedia,
                    canMoveLater: index < _selectedFiles.length - 1,
                  );
                },
              ),
            )
          else
            _EmptyMediaPlaceholder(onTap: _pickMedia),

          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _selectedFiles.length >= 10 ? null : _pickVideo,
              icon: const Icon(Icons.video_library_outlined),
              label: const Text('Add video'),
            ),
          ),

          if (_selectedFiles.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  const Icon(Icons.accessibility_new, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text('Accessibility descriptions', style: TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _showAltText = !_showAltText),
                    child: Text(_showAltText ? 'Hide' : 'Add'),
                  ),
                ],
              ),
            ),
            if (_showAltText)
              ..._selectedFiles.asMap().entries.map((entry) {
                final file = entry.value;
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: TextField(
                    controller: _altTextControllers[file.path],
                    maxLength: 250,
                    maxLines: 2,
                    decoration: InputDecoration(
                      labelText: 'Description for item ${entry.key + 1}',
                      hintText: 'Describe this media for people using screen readers',
                      border: const OutlineInputBorder(),
                      counterText: '',
                    ),
                  ),
                );
              }),
          ],

          const Divider(height: 1, color: SparrowColors.divider),

          // Caption and location
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Caption
                  TextField(
                    controller: _captionController,
                    maxLines: 8,
                    maxLength: 2200,
                    style: const TextStyle(color: SparrowColors.textPrimary, fontSize: 16),
                    decoration: InputDecoration(
                      hintText: 'Write a caption...',
                      hintStyle: TextStyle(color: SparrowColors.textTertiary),
                      border: InputBorder.none,
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Location
                  TextField(
                    controller: _locationController,
                    style: const TextStyle(color: SparrowColors.textPrimary, fontSize: 16),
                    decoration: InputDecoration(
                      hintText: 'Add location...',
                      hintStyle: TextStyle(color: SparrowColors.textTertiary),
                      border: InputBorder.none,
                      prefixIcon: SvgPicture.asset(
                        'assets/icons/location.svg',
                        width: 20,
                        height: 20,
                        colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),

                  // People tags
                  InkWell(
                    onTap: _isPosting ? null : _pickTaggedPeople,
                    borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        children: [
                          SvgPicture.asset(
                            'assets/icons/tag.svg',
                            width: 20,
                            height: 20,
                            colorFilter: ColorFilter.mode(
                              SparrowColors.textTertiary,
                              BlendMode.srcIn,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Text(
                              _taggedPeople.isEmpty
                                  ? 'Tag people'
                                  : _taggedPeople
                                      .map((person) => '@${person.username}')
                                      .join(', '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _taggedPeople.isEmpty
                                    ? SparrowColors.textTertiary
                                    : SparrowColors.textPrimary,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          if (_taggedPeople.isNotEmpty)
                            Text(
                              '${_taggedPeople.length}/$maxPostTags',
                              style: const TextStyle(
                                color: SparrowColors.textTertiary,
                                fontSize: 12,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),

                  // Audience
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: AudiencePicker(
                      value: _audience,
                      enabled: !_isPosting,
                      onChanged: (next) => setState(() => _audience = next),
                    ),
                  ),
                  const SizedBox(height: 8),

                  if (_selectedFiles.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SwitchListTile(
                            value: _shareToStory,
                            onChanged: _isPosting
                                ? null
                                : (value) => setState(() => _shareToStory = value),
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: const Text(
                              'Also add to your story',
                              style: TextStyle(fontSize: 16),
                            ),
                            subtitle: const Text(
                              'Your story keeps the first photo or video for 24 hours.',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                          if (_shareToStory)
                            Padding(
                              padding: const EdgeInsets.only(left: 16),
                              child: Row(
                                children: [
                                  const Text(
                                    'Close friends only',
                                    style: TextStyle(fontSize: 14),
                                  ),
                                  const Spacer(),
                                  Switch(
                                    value: _storyCloseFriends,
                                    onChanged: _isPosting
                                        ? null
                                        : (value) => setState(
                                            () => _storyCloseFriends = value,
                                          ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 8),

                  // Hashtag suggestions
                  _buildHashtagSuggestions(),

                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickTaggedPeople() async {
    final selected = await showModalBottomSheet<List<TaggedPerson>>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => TagPeopleSheet(
        selected: _taggedPeople,
        onDone: (people) => Navigator.of(context).pop(people),
      ),
    );
    if (selected == null || !mounted) return;
    setState(() => _taggedPeople
      ..clear()
      ..addAll(selected));
    _scheduleAutoSave();
  }

  Widget _buildHashtagSuggestions() {
    final hashtags = ['#photography', '#instagood', '#photooftheday', '#love', '#nature'];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: hashtags.map((tag) => ActionChip(
        label: Text(tag, style: const TextStyle(color: SparrowColors.primary)),
        backgroundColor: SparrowColors.primary.withValues(alpha: 0.1),
        side: BorderSide(color: SparrowColors.primary.withValues(alpha: 0.3)),
        onPressed: () {
          final text = _captionController.text;
          final newText = text.isEmpty ? tag : '$text $tag';
          _captionController.text = newText;
          _captionController.selection = TextSelection.collapsed(offset: newText.length);
        },
      )).toList(),
    );
  }

}

class _MediaPreviewItem extends StatefulWidget {
  final XFile file;
  final int index;
  final Function(int) onRemove;
  final void Function(int, int) onMove;
  final bool canMoveLater;

  const _MediaPreviewItem({
    super.key,
    required this.canMoveLater,
    required this.file,
    required this.index,
    required this.onRemove,
    required this.onMove,
  });

  @override
  State<_MediaPreviewItem> createState() => _MediaPreviewItemState();
}

class _MediaPreviewItemState extends State<_MediaPreviewItem> {
  late VideoPlayerController _controller;
  bool _isVideo = false;
  bool _isInitialized = false;

  @override
  void initState() {
    super.initState();
    _checkIfVideo();
  }

  void _checkIfVideo() {
    final extension = widget.file.path.split('.').last.toLowerCase();
    _isVideo = ['mp4', 'mov', 'avi', 'mkv'].contains(extension);

    if (_isVideo) {
      _controller = VideoPlayerController.file(File(widget.file.path))
        ..initialize().then((_) {
          if (mounted) {
            setState(() => _isInitialized = true);
            _controller.setLooping(true);
            _controller.play();
          }
        });
    }
  }

  @override
  void dispose() {
    if (_isVideo) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Container(
          width: 160,
          height: 160,
          margin: const EdgeInsets.only(right: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
            color: SparrowColors.surfaceVariant,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
            child: _isVideo
                ? _isInitialized
                    ? VideoPlayer(_controller)
                    : Center(child: CircularProgressIndicator(color: SparrowColors.primary))
                : Image.file(
                    File(widget.file.path),
                    fit: BoxFit.cover,
                    width: double.infinity,
                    height: double.infinity,
                  ),
          ),
        ),
        Positioned(
          top: 4,
          right: 4,
          child: GestureDetector(
            onTap: () => widget.onRemove(widget.index),
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: SparrowColors.error,
                shape: BoxShape.circle,
              ),
              child: SvgPicture.asset(
                'assets/icons/close.svg',
                width: 16,
                height: 16,
                colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
              ),
            ),
          ),
        ),
        Positioned(
          bottom: 2,
          left: 2,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Move media earlier',
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.index == 0 ? null : () => widget.onMove(widget.index, -1),
                  icon: const SparrowIcon('arrow_back', size: 16, color: Colors.white),
                ),
                IconButton(
                  tooltip: 'Move media later',
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.canMoveLater ? () => widget.onMove(widget.index, 1) : null,
                  icon: const Icon(Icons.arrow_forward, size: 16, color: Colors.white),
                ),
              ],
            ),
          ),
        ),
        if (_isVideo)
          Positioned(
            bottom: 4,
            right: 4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(4),
              ),
              child: SvgPicture.asset(
                'assets/icons/video.svg',
                width: 12,
                height: 12,
                colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
              ),
            ),
          ),
      ],
    );
  }
}

class _AddMediaButton extends StatelessWidget {
  final VoidCallback onTap;

  const _AddMediaButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 160,
        height: 160,
        margin: const EdgeInsets.only(right: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
          border: Border.all(
            color: SparrowColors.border,
            width: 1,
            strokeAlign: BorderSide.strokeAlignInside,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: SparrowColors.primary.withValues(alpha: 0.15),
                shape: BoxShape.circle,
              ),
              child: SvgPicture.asset(
                'assets/icons/plus.svg',
                width: 28,
                height: 28,
                colorFilter: ColorFilter.mode(SparrowColors.primary, BlendMode.srcIn),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Add Media',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: SparrowColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyMediaPlaceholder extends StatelessWidget {
  final VoidCallback onTap;

  const _EmptyMediaPlaceholder({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
            border: Border.all(
              color: SparrowColors.border,
              width: 1,
              strokeAlign: BorderSide.strokeAlignInside,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: SparrowColors.primary.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: SvgPicture.asset(
                  'assets/icons/photo_library.svg',
                  width: 40,
                  height: 40,
                  colorFilter: ColorFilter.mode(SparrowColors.primary, BlendMode.srcIn),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Add Photos or Videos',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Select up to 10 photos or videos to share',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: SparrowColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}