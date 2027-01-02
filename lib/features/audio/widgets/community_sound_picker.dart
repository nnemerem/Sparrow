import 'dart:async';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

import 'package:flutter/material.dart';

import '../../../core/models/audio/audio_asset.dart';
import '../../editor/audio_player_widget.dart';
import '../audio_catalog_store.dart';

Future<AudioLibraryEntry?> showCommunitySoundPicker({
  required BuildContext context,
  required AudioCatalogStore store,
  required AudioPlayerController playerController,
  AudioLibraryEntry? selected,
  VoidCallback? onUpload,
}) {
  return showModalBottomSheet<AudioLibraryEntry>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    builder: (sheetContext) => CommunitySoundPickerSheet(
      store: store,
      playerController: playerController,
      initialSelected: selected,
      onUpload: onUpload,
    ),
  );
}

class CommunitySoundPickerSheet extends StatefulWidget {
  final AudioCatalogStore store;
  final AudioPlayerController playerController;
  final AudioLibraryEntry? initialSelected;
  final VoidCallback? onUpload;

  const CommunitySoundPickerSheet({
    super.key,
    required this.store,
    required this.playerController,
    this.initialSelected,
    this.onUpload,
  });

  @override
  State<CommunitySoundPickerSheet> createState() =>
      _CommunitySoundPickerSheetState();
}

class _CommunitySoundPickerSheetState extends State<CommunitySoundPickerSheet> {
  final _searchController = TextEditingController();
  Timer? _debounce;
  AudioLibraryEntry? _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.initialSelected;
    _searchController.text = widget.store.query;
    widget.store.addListener(_onStoreChanged);
    widget.playerController.addListener(_onStoreChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.store.refresh();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.store.removeListener(_onStoreChanged);
    widget.playerController.removeListener(_onStoreChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      widget.store.refresh(query: value);
    });
  }

  String _duration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = widget.store.entries;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.88,
      minChildSize: 0.45,
      maxChildSize: 0.96,
      builder: (context, scrollController) => Column(
        children: [
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(top: 12, bottom: 12),
            decoration: BoxDecoration(
              color: theme.colorScheme.outlineVariant,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          Text('Choose a sound', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(
            'Reusable uploads from the Sparrow community',
            style: theme.textTheme.bodySmall,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: TextField(
              controller: _searchController,
              onChanged: _onSearchChanged,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search sound title or file name',
                prefixIcon: const SparrowIcon('search'),
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _searchController.clear();
                          _onSearchChanged('');
                          setState(() {});
                        },
                        icon: const Icon(Icons.clear),
                      ),
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          if (widget.store.error != null && entries.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.store.error!,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  TextButton(
                    onPressed: () => widget.store.refresh(),
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          if ((widget.store.isLoading || widget.store.isLoadingMore) &&
              entries.isNotEmpty)
            const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: _buildResults(theme, entries, scrollController),
          ),
          if (widget.playerController.hasAudio ||
              widget.playerController.isLoading ||
              widget.playerController.error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: AudioPlayerWidget(
                controller: widget.playerController,
                compact: true,
                showExport: false,
              ),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton.icon(
                onPressed: _selected == null
                    ? null
                    : () => Navigator.of(context).pop(_selected),
                icon: const SparrowIcon('plus'),
                label: Flexible(
                  child: Text(
                    _selected == null
                        ? 'Select a sound'
                        : 'Use ${_selected!.asset.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResults(
    ThemeData theme,
    List<AudioLibraryEntry> entries,
    ScrollController scrollController,
  ) {
    if ((widget.store.isLoading || widget.store.isLoadingMore) &&
        entries.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (widget.store.error != null && entries.isEmpty) {
      return _CatalogMessage(
        icon: Icons.cloud_off_outlined,
        title: 'Sounds are unavailable',
        message: widget.store.error!,
        actionLabel: 'Try again',
        onAction: () => widget.store.refresh(),
      );
    }
    if (widget.store.loadMoreError != null && entries.isEmpty) {
      return _CatalogMessage(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load more sounds',
        message: widget.store.loadMoreError!,
        actionLabel: 'Try again',
        onAction: () => widget.store.loadMore(),
      );
    }
    if (entries.isEmpty && widget.store.hasMore) {
      return _CatalogMessage(
        icon: Icons.library_music_outlined,
        title: 'More sounds may be available',
        message: 'The last raw page had no displayable sounds. Continue to check the next page.',
        actionLabel: 'Load more',
        onAction: () => widget.store.loadMore(),
      );
    }
    if (entries.isEmpty) {
      return _CatalogMessage(
        icon: Icons.library_music_outlined,
        title: widget.store.query.isEmpty
            ? 'No community sounds yet'
            : 'No sounds match “${widget.store.query}”',
        message: widget.store.query.isEmpty
            ? 'Upload a sound from Audio Studio and choose “Allow reuse” to share it here. Private uploads stay visible only to you and their authorized content audience.'
            : 'Try a different sound title or file name.',
        actionLabel: widget.store.query.isEmpty
            ? (widget.onUpload != null ? 'Upload a sound' : 'Refresh')
            : 'Clear search',
        onAction: widget.store.query.isEmpty
            ? () {
                final onUpload = widget.onUpload;
                if (onUpload != null) {
                  Navigator.of(context).pop();
                  onUpload();
                } else {
                  widget.store.refresh();
                }
              }
            : () {
                _searchController.clear();
                widget.store.refresh(query: '');
              },
      );
    }
    final hasFooter = widget.store.hasMore ||
        widget.store.isLoadingMore ||
        widget.store.loadMoreError != null;
    return RefreshIndicator(
      onRefresh: () => widget.store.refresh(),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.pixels >=
              notification.metrics.maxScrollExtent - 240) {
            unawaited(widget.store.loadMore());
          }
          return false;
        },
        child: ListView.separated(
          controller: scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: entries.length + (hasFooter ? 1 : 0),
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (context, index) {
            if (index == entries.length) return _buildLoadMoreFooter();
            final entry = entries[index];
            final checked = _selected?.asset.id == entry.asset.id;
            final previewing =
                widget.playerController.currentAssetId == entry.asset.id &&
                    widget.playerController.isPlaying;
            return ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              selected: checked,
              leading: CircleAvatar(
                child: Text(
                  entry.creatorDisplayName.characters.first.toUpperCase(),
                ),
              ),
              title: Text(
                entry.asset.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${entry.creatorDisplayName} · '
                '${_duration(Duration(milliseconds: entry.asset.durationMs ?? 0))}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: previewing ? 'Pause preview' : 'Preview sound',
                    icon: Icon(previewing ? Icons.pause : Icons.play_arrow),
                    onPressed: () => unawaited(
                      widget.playerController.preview(entry.asset),
                    ),
                  ),
                  Icon(
                    checked
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    color: checked ? theme.colorScheme.primary : null,
                  ),
                ],
              ),
              onTap: () => setState(() => _selected = entry),
            );
          },
        ),
      ),
    );
  }

  Widget _buildLoadMoreFooter() {
    final error = widget.store.loadMoreError;
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(error, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () => widget.store.loadMore(),
              child: const Text('Retry loading sounds'),
            ),
          ],
        ),
      );
    }
    if (widget.store.isLoadingMore) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (!widget.store.hasMore) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: OutlinedButton.icon(
          onPressed: () => widget.store.loadMore(),
          icon: const Icon(Icons.expand_more),
          label: const Text('Load more sounds'),
        ),
      ),
    );
  }
}

class _CatalogMessage extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  const _CatalogMessage({
    required this.icon,
    required this.title,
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
            Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 16),
            Text(title, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: onAction, child: Text(actionLabel)),
          ],
        ),
      ),
    );
  }
}
