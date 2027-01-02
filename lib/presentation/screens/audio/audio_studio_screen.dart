import 'dart:async';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/models/audio/audio_asset.dart';
import '../../../core/services/audio_project_store.dart';
import '../../../features/audio/audio_catalog_store.dart';
import '../../../features/editor/audio_player_widget.dart';
import '../../../services/audio_api_service.dart';
import '../../../services/supabase_service.dart';

class AudioStudioScreen extends StatefulWidget {
  final bool pickerMode;

  const AudioStudioScreen({super.key, this.pickerMode = false});

  @override
  State<AudioStudioScreen> createState() => _AudioStudioScreenState();
}

class _AudioStudioScreenState extends State<AudioStudioScreen> {
  late final AudioApiService _api;
  late final AudioCatalogStore _catalog;
  late final AudioProjectStore _projectStore;
  late final AudioPlayerController _player;
  final _searchController = TextEditingController();

  String? _userId;
  Map<String, dynamic>? _currentProfile;
  List<AudioAsset> _assets = const [];
  bool _loadingAssets = false;
  int _libraryGeneration = 0;
  bool _uploading = false;
  double? _uploadProgress;
  String? _libraryError;
  String? _openingId;
  final Set<String> _sharingIds = {};
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _userId = SupabaseService().currentUser?.id;
    _api = AudioApiService();
    _catalog = AudioCatalogStore(_api);
    _projectStore = AudioProjectStore();
    _player = AudioPlayerController(
      api: _api,
      projectStore: _projectStore,
      userId: _userId,
    );
    _player.addListener(_onPlayerChanged);
    _catalog.addListener(_onPlayerChanged);
    unawaited(_initialize());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _player.removeListener(_onPlayerChanged);
    _catalog.removeListener(_onPlayerChanged);
    _player.dispose();
    _catalog.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onPlayerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _initialize() async {
    await _projectStore.init();
    if (!mounted) return;
    final userId = _userId;
    if (userId != null) {
      try {
        _currentProfile = await SupabaseService().getProfile(userId);
      } catch (_) {
        // Display-name fallbacks remain usable if the profile request fails.
      }
    }
    if (!mounted) return;
    await Future.wait([
      _refreshAssets(),
      _catalog.refresh(),
    ]);
    if (!mounted || userId == null) return;
    final preferences = await _projectStore.getPreferences(userId);
    if (!mounted || !preferences.reloadLastSong) return;
    final lastAssetId = await _projectStore.getLastAssetId(userId);
    if (!mounted || lastAssetId == null) return;
    for (final asset in _assets) {
      if (asset.id == lastAssetId && asset.isReady) {
        await _player.openAsset(asset);
        break;
      }
    }
  }

  Future<void> _refreshAssets() async {
    if (!mounted) return;
    final generation = ++_libraryGeneration;
    setState(() {
      _loadingAssets = true;
      _libraryError = null;
    });
    try {
      final assets = await _api.listMyAssets();
      if (!mounted || generation != _libraryGeneration) return;
      setState(() {
        _assets = assets.where((asset) => asset.status != AudioAssetStatus.deleted).toList();
      });
    } catch (error) {
      debugPrint('Could not refresh audio library: $error');
      if (mounted && generation == _libraryGeneration) {
        setState(() => _libraryError = 'Could not load your sounds. Pull to retry.');
      }
    } finally {
      if (mounted && generation == _libraryGeneration) {
        setState(() => _loadingAssets = false);
      }
    }
  }

  Future<void> _pickUpload() async {
    if (_uploading) return;
    PlatformFile? file;
    try {
      file = await FilePicker.pickFile(
        dialogTitle: 'Upload a reusable sound',
        type: FileType.custom,
        allowedExtensions: const ['mp3', 'wav', 'ogg', 'flac', 'm4a', 'aac'],
      );
    } catch (error) {
      debugPrint('Audio file picker failed: $error');
      if (mounted) _showMessage('The audio file picker could not be opened. Try again.');
      return;
    }
    final selectedFile = file;
    if (selectedFile == null || !mounted) return;
    final reportedSize = selectedFile.lengthSync();
    if (reportedSize != null &&
        (reportedSize < 1 || reportedSize > AudioApiService.maxImportBytes)) {
      _showMessage('Choose an audio file from 1 byte to 200 MB.');
      return;
    }
    final request = await _askUploadDetails(selectedFile);
    if (request == null || !mounted) return;

    setState(() {
      _uploading = true;
      _uploadProgress = 0;
      _libraryError = null;
    });
    var sharingWarning = false;
    try {
      var asset = await _api.uploadLocalFile(
        selectedFile,
        title: request.title,
        onProgress: (progress) {
          if (mounted) setState(() => _uploadProgress = progress);
        },
      );
      if (mounted) setState(() => _uploadProgress = null);
      if (request.allowReuse) {
        try {
          asset = await _api.setAudioReusable(
            asset.id,
            reusable: true,
            rightsConfirmed: true,
          );
        } catch (error) {
          sharingWarning = true;
          debugPrint('Upload succeeded but sharing failed: $error');
        }
      }
      await _refreshAssets();
      unawaited(_catalog.refresh());
      if (!mounted) return;
      await _player.openAsset(asset);
      _showMessage(
        sharingWarning
            ? 'Uploaded privately, but “Allow reuse” could not be enabled. Retry sharing from My sounds.'
            : request.allowReuse
                ? 'Sound uploaded and added to the reusable community library.'
                : 'Sound saved privately. Enable “Allow reuse” when you want others to find it.',
      );
      if (widget.pickerMode) {
        _showMessage('Tap “Use” beside the uploaded sound to add it to your reel.');
      } else {
        await _showPlayer();
      }
    } catch (error) {
      debugPrint('Audio upload failed: $error');
      if (mounted) {
        _showMessage(
          error is AudioApiException
              ? error.toString()
              : 'The upload could not be completed. Check the file and your connection, then retry.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _uploading = false;
          _uploadProgress = null;
        });
      }
    }
  }

  Future<_UploadRequest?> _askUploadDetails(PlatformFile file) async {
    final title = TextEditingController(
      text: file.name.replaceAll(RegExp(r'\.[^.]+$'), ''),
    );
    var allowReuse = false;
    final request = await showDialog<_UploadRequest>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Upload sound'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: title,
                  maxLength: 255,
                  decoration: const InputDecoration(labelText: 'Sound title'),
                  onChanged: (_) => setDialogState(() {}),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Allow reuse'),
                  subtitle: const Text(
                    'Show this ready sound in other creators’ reel sound picker. '
                    'Only enable this if you own the audio or have permission to share it. '
                    'Leave off to keep the upload private.',
                  ),
                  value: allowReuse,
                  onChanged: (value) => setDialogState(() => allowReuse = value),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: title.text.trim().isEmpty
                  ? null
                  : () => Navigator.of(dialogContext).pop(_UploadRequest(
                      title: title.text.trim(),
                      allowReuse: allowReuse,
                    )),
              child: const Text('Upload'),
            ),
          ],
        ),
      ),
    );
    title.dispose();
    return request;
  }

  Future<void> _openAsset(AudioAsset asset) async {
    if (!asset.isReady) {
      _showMessage('This sound is not ready for playback.');
      return;
    }
    setState(() => _openingId = asset.id);
    try {
      await _player.openAsset(
        asset,
        persist: asset.ownerId == _userId,
      );
      if (mounted && _player.currentAssetId == asset.id && _player.hasAudio) {
        await _showPlayer();
      }
    } finally {
      if (mounted) setState(() => _openingId = null);
    }
  }

  Future<void> _showPlayer() async {
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.93,
        minChildSize: 0.5,
        maxChildSize: 0.98,
        builder: (context, scrollController) => SingleChildScrollView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          child: AudioPlayerWidget(controller: _player),
        ),
      ),
    );
  }

  Future<void> _toggleSharing(AudioAsset asset, bool reusable) async {
    if (reusable) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Allow other creators to reuse this sound?'),
          content: const Text(
            'It will appear immediately in the community sound picker. '
            'Confirm that you own this audio or have permission to share it. '
            'You can remove it from the catalog later; reels already using it keep their authorized playback link.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Keep private'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Allow reuse'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    if (!mounted) return;

    setState(() => _sharingIds.add(asset.id));
    try {
      final updated = await _api.setAudioReusable(
        asset.id,
        reusable: reusable,
        rightsConfirmed: reusable,
      );
      if (!mounted) return;
      setState(() {
        _assets = _assets.map((current) => current.id == asset.id ? updated : current).toList();
      });
      unawaited(_catalog.refresh());
      _showMessage(reusable
          ? 'Sound added to the reusable community library.'
          : 'Removed from the community catalog. Existing reel links are unchanged.');
    } catch (error) {
      debugPrint('Audio sharing change failed: $error');
      if (mounted) _showMessage('The sharing change could not be saved. Try again.');
    } finally {
      if (mounted) setState(() => _sharingIds.remove(asset.id));
    }
  }

  Future<void> _renameAsset(AudioAsset asset) async {
    final controller = TextEditingController(text: asset.title);
    final title = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Rename sound'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 255,
          decoration: const InputDecoration(labelText: 'Title'),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (title == null) return;
    try {
      await _api.renameAsset(asset.id, title);
      await _refreshAssets();
      unawaited(_catalog.refresh());
    } catch (error) {
      debugPrint('Audio rename failed: $error');
      if (mounted) _showMessage('The sound could not be renamed. Enter a title up to 255 characters.');
    }
  }

  Future<void> _deleteAsset(AudioAsset asset) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete this sound?'),
        content: const Text(
          'This removes the private bytes and metadata. Sounds attached to a reel, post, story, or message must be detached first.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(dialogContext).colorScheme.error),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _api.deleteAsset(asset.id);
      if (_player.currentAssetId == asset.id) await _player.stop();
      await _refreshAssets();
      unawaited(_catalog.refresh());
    } catch (error) {
      debugPrint('Audio delete failed: $error');
      if (mounted) {
        _showMessage('The sound could not be deleted. If it is in use, detach it from its content first.');
      }
    }
  }

  void _selectEntry(AudioLibraryEntry entry) {
    if (widget.pickerMode) {
      context.pop(entry);
    } else {
      unawaited(_openAsset(entry.asset));
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.pickerMode ? 'Add a sound to your reel' : 'Audio Studio'),
          bottom: const TabBar(
            tabs: [
              Tab(text: 'My sounds'),
              Tab(text: 'Community'),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'Refresh libraries',
              onPressed: _uploading
                  ? null
                  : () {
                      unawaited(_refreshAssets());
                      unawaited(_catalog.refresh());
                    },
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        floatingActionButton: _player.hasAudio
            ? FloatingActionButton.extended(
                onPressed: () => unawaited(_showPlayer()),
                icon: const Icon(Icons.graphic_eq),
                label: const Text('Full editor'),
              )
            : null,
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _uploading ? null : () => unawaited(_pickUpload()),
                    icon: const Icon(Icons.upload_file),
                    label: Text(_uploading ? 'Uploading and processing…' : 'Upload audio'),
                  ),
                  if (_uploading) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: _uploadProgress),
                    Text(
                      _uploadProgress == null
                          ? 'Verifying bytes, decoding audio, and generating waveform…'
                          : 'Uploading ${(100 * _uploadProgress!).clamp(0, 100).toStringAsFixed(0)}%',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildMySounds(),
                  _buildCommunity(),
                ],
              ),
            ),
            if (_player.hasAudio || _player.isLoading || _player.error != null)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 230),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  child: AudioPlayerWidget(
                    controller: _player,
                    compact: true,
                    showExport: false,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMySounds() {
    if (_loadingAssets && _assets.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_libraryError != null && _assets.isEmpty) {
      return _LibraryMessage(
        message: _libraryError!,
        actionLabel: 'Retry',
        onAction: () => unawaited(_refreshAssets()),
      );
    }
    if (_assets.isEmpty) {
      return _LibraryMessage(
        message: 'No uploads yet. Choose Upload audio to save your first sound. '
            'It stays private unless you explicitly enable Allow reuse.',
        actionLabel: 'Upload audio',
        onAction: () => unawaited(_pickUpload()),
      );
    }
    return RefreshIndicator(
      onRefresh: _refreshAssets,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _assets.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final asset = _assets[index];
          final entry = AudioLibraryEntry.fromAsset(asset, _currentProfile);
          final ready = asset.isReady;
          return ListTile(
            enabled: ready,
            leading: CircleAvatar(
              child: _openingId == asset.id
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(asset.kind == AudioAssetKind.render ? Icons.auto_awesome : Icons.music_note),
            ),
            title: Text(asset.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              '${asset.status.wireName} · ${asset.visibility == 'everyone' ? 'Reusable' : 'Private'}'
              '${ready ? '' : ' · unavailable'}',
            ),
            onTap: ready
                ? () => widget.pickerMode
                    ? unawaited(_openAsset(asset))
                    : _selectEntry(entry)
                : null,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.pickerMode && ready)
                  TextButton(onPressed: () => _selectEntry(entry), child: const Text('Use')),
                if (_sharingIds.contains(asset.id))
                  const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                else
                  Switch(
                    value: asset.visibility == 'everyone',
                    onChanged: ready ? (value) => unawaited(_toggleSharing(asset, value)) : null,
                  ),
                PopupMenuButton<String>(
                  tooltip: 'Sound actions',
                  onSelected: (action) {
                    if (action == 'rename') unawaited(_renameAsset(asset));
                    if (action == 'delete') unawaited(_deleteAsset(asset));
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'rename', child: Text('Rename')),
                    PopupMenuItem(value: 'delete', child: Text('Delete')),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildCommunity() {
    final entries = _catalog.entries;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(
            controller: _searchController,
            decoration: const InputDecoration(
              hintText: 'Search reusable sounds',
              prefixIcon: SparrowIcon('search'),
              border: OutlineInputBorder(),
            ),
            onChanged: (value) {
              _searchDebounce?.cancel();
              _searchDebounce = Timer(const Duration(milliseconds: 350), () {
                unawaited(_catalog.refresh(query: value));
              });
            },
          ),
        ),
        if (_catalog.isLoading) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: _buildCommunityResults(entries),
        ),
      ],
    );
  }

  Widget _buildCommunityResults(List<AudioLibraryEntry> entries) {
    if (_catalog.isLoading && entries.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_catalog.error != null && entries.isEmpty) {
      return _LibraryMessage(
        message: _catalog.error!,
        actionLabel: 'Retry',
        onAction: () => unawaited(_catalog.refresh()),
      );
    }
    if (entries.isEmpty) {
      return _LibraryMessage(
        message: _catalog.query.isEmpty
            ? 'No reusable community sounds yet. Upload a sound and enable Allow reuse to add the first one.'
            : 'No sounds match this search.',
        actionLabel: 'Upload audio',
        onAction: () => unawaited(_pickUpload()),
      );
    }
    return RefreshIndicator(
      onRefresh: () => _catalog.refresh(),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: entries.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final entry = entries[index];
          final ready = entry.asset.isReady;
          return ListTile(
            enabled: ready,
            leading: const CircleAvatar(child: Icon(Icons.library_music_outlined)),
            title: Text(entry.asset.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              '${entry.creatorDisplayName} · ${Duration(milliseconds: entry.asset.durationMs ?? 0).inSeconds}s',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: ready
                ? () => widget.pickerMode
                    ? unawaited(_openAsset(entry.asset))
                    : _selectEntry(entry)
                : null,
            trailing: widget.pickerMode && ready
                ? TextButton(onPressed: () => _selectEntry(entry), child: const Text('Use'))
                : const SparrowIcon('play'),
          );
        },
      ),
    );
  }
}

class _LibraryMessage extends StatelessWidget {
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  const _LibraryMessage({
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.library_music_outlined, size: 48),
            const SizedBox(height: 16),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: onAction, child: Text(actionLabel)),
          ],
        ),
      ),
    );
  }
}

class _UploadRequest {
  final String title;
  final bool allowReuse;

  const _UploadRequest({
    required this.title,
    required this.allowReuse,
  });
}
