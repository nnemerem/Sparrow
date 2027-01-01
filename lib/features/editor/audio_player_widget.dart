import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/models/audio/audio_project.dart';
import '../../core/models/audio/audio_render.dart';
import 'audio_player_controller.dart';
import 'widgets/audio_visualization.dart';

export 'audio_player_controller.dart';

class AudioPlayerWidget extends StatefulWidget {
  final AudioPlayerController controller;
  final bool compact;
  final bool showExport;

  const AudioPlayerWidget({
    super.key,
    required this.controller,
    this.compact = false,
    this.showExport = true,
  });

  @override
  State<AudioPlayerWidget> createState() => _AudioPlayerWidgetState();
}

class _AudioPlayerWidgetState extends State<AudioPlayerWidget> {
  StreamSubscription<AudioVisualizationData>? _visualizationSubscription;
  Stream<AudioVisualizationData>? _subscribedStream;
  Float32List? _wave;
  Float32List? _fft;
  DateTime _lastVisualizationFrame = DateTime.fromMillisecondsSinceEpoch(0);
  bool _wakelockHeld = false;
  bool _lastWakePreference = false;
  int _wakeGeneration = 0;
  bool _draggingWaveform = false;

  AudioPlayerController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_handleControllerChange);
    _lastWakePreference = controller.preferences.disableScreenAutoLock;
    _listenToVisualization();
    if (!widget.compact && _lastWakePreference) {
      unawaited(_applyWakeLock(true));
    }
  }

  @override
  void didUpdateWidget(covariant AudioPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_handleControllerChange);
      controller.addListener(_handleControllerChange);
      _listenToVisualization();
    }
  }

  @override
  void dispose() {
    _wakeGeneration++;
    controller.removeListener(_handleControllerChange);
    unawaited(_visualizationSubscription?.cancel());
    if (_wakelockHeld) unawaited(WakelockPlus.disable());
    super.dispose();
  }

  void _handleControllerChange() {
    if (!mounted) return;
    setState(() {});
    _listenToVisualization();
    if (!widget.compact) {
      final desired = controller.preferences.disableScreenAutoLock;
      if (desired != _lastWakePreference) {
        _lastWakePreference = desired;
        unawaited(_applyWakeLock(desired));
      }
    }
  }

  void _listenToVisualization() {
    final stream = controller.visualizationEvents;
    if (identical(stream, _subscribedStream)) return;
    unawaited(_visualizationSubscription?.cancel());
    _subscribedStream = stream;
    _visualizationSubscription = stream?.listen((data) {
      final now = DateTime.now();
      if (now.difference(_lastVisualizationFrame).inMilliseconds < 32) return;
      _lastVisualizationFrame = now;
      if (!mounted) return;
      setState(() {
        _wave = data.waveData;
        _fft = data.fftData;
      });
    });
  }

  Future<void> _applyWakeLock(bool enable) async {
    final generation = ++_wakeGeneration;
    try {
      await WakelockPlus.toggle(enable: enable);
      if (generation != _wakeGeneration) {
        if (enable) await WakelockPlus.disable();
        return;
      }
      _wakelockHeld = enable;
    } catch (error) {
      debugPrint('Could not change screen wake lock: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Screen wake lock is unavailable on this device.')),
        );
      }
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> _addMarker() async {
    final text = TextEditingController();
    final label = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Mark this moment'),
        content: TextField(
          controller: text,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(labelText: 'Marker label (optional)'),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(text.text),
            child: const Text('Add marker'),
          ),
        ],
      ),
    );
    text.dispose();
    if (label != null) await _run(() => controller.addMarker(label));
  }

  Future<void> _saveRender(AudioRenderJob job) async {
    final saved = await controller.saveRenderResult(job);
    if (saved && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('WAV saved after size and SHA-256 verification.')),
      );
    }
  }

  Future<void> _showPreferences() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final preferences = controller.preferences;
          Widget toggle(
            String title,
            String subtitle,
            bool value,
            Future<void> Function(bool) onChanged,
          ) {
            return SwitchListTile(
              title: Text(title),
              subtitle: Text(subtitle),
              value: value,
              onChanged: (changed) {
                setSheetState(() {});
                unawaited(_run(() => onChanged(changed)));
              },
            );
          }

          Future<void> savePreferences(AudioStudioPreferences value) =>
              controller.updatePreferences(value);

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.82,
            maxChildSize: 0.94,
            builder: (context, scrollController) => ListView(
              controller: scrollController,
              padding: const EdgeInsets.all(20),
              children: [
                Text('Audio Studio preferences', style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 8),
                Text(
                  'Recall choices are stored on this device for your account. Signed URLs and audio bytes are never saved.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                toggle('Recall position', 'Resume where you stopped.', preferences.recallPosition,
                    (value) => savePreferences(preferences.copyWith(recallPosition: value))),
                toggle('Recall speed', 'Keep the last speed for each project.', preferences.recallSpeed,
                    (value) => savePreferences(preferences.copyWith(recallSpeed: value))),
                toggle('Recall pitch', 'Keep the last pitch for each project.', preferences.recallPitch,
                    (value) => savePreferences(preferences.copyWith(recallPitch: value))),
                toggle('Recall A/B loop', 'Restore loop points and enabled state.', preferences.recallLoop,
                    (value) => savePreferences(preferences.copyWith(recallLoop: value))),
                toggle('Recall markers', 'Restore up to 100 markers per project.', preferences.recallMarkers,
                    (value) => savePreferences(preferences.copyWith(recallMarkers: value))),
                toggle('Reload last song', 'Offer the last opened sound next time.', preferences.reloadLastSong,
                    (value) => savePreferences(preferences.copyWith(reloadLastSong: value))),
                toggle('WAV export', 'Show high-quality offline WAV render controls.', preferences.exportAsWav,
                    (value) => savePreferences(preferences.copyWith(exportAsWav: value))),
                toggle('Tap waveform to play/pause', 'Tapping also seeks to that position.', preferences.tapWaveformToPlayPause,
                    (value) => savePreferences(preferences.copyWith(tapWaveformToPlayPause: value))),
                toggle('Limit jumps to 15 seconds', 'Cap transport skip buttons at 15 seconds.', preferences.limitJumpTo15Seconds,
                    (value) => savePreferences(preferences.copyWith(limitJumpTo15Seconds: value))),
                toggle('Enable loop after A/B', 'Turn on looping when both points become valid.', preferences.autoEnableLoopOnAb,
                    (value) => savePreferences(preferences.copyWith(autoEnableLoopOnAb: value))),
                toggle('Piano keys and spectrum', 'Show live FFT above a piano keyboard.', preferences.showKeyboardAndSpectrum,
                    (value) => savePreferences(preferences.copyWith(showKeyboardAndSpectrum: value))),
                toggle('High-precision time', 'Show milliseconds in the transport.', preferences.highPrecisionTime,
                    (value) => savePreferences(preferences.copyWith(highPrecisionTime: value))),
                toggle('Keep screen awake', 'Prevent auto-lock while this editor is open.', preferences.disableScreenAutoLock,
                    (value) => savePreferences(preferences.copyWith(disableScreenAutoLock: value))),
                const SizedBox(height: 12),
                DropdownButtonFormField<AudioChannelMode>(
                  initialValue: preferences.channelMode,
                  decoration: const InputDecoration(labelText: 'Default channel mode'),
                  items: AudioChannelMode.values.map((mode) =>
                    DropdownMenuItem(value: mode, child: Text(mode.label))).toList(),
                  onChanged: (mode) {
                    if (mode == null) return;
                    setSheetState(() {});
                    unawaited(_run(() => savePreferences(preferences.copyWith(channelMode: mode))));
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.compact && !controller.hasAudio && !controller.isLoading && controller.error == null) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsets.all(widget.compact ? 12 : 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (controller.asset != null)
            Text(
              controller.asset!.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
            ),
          if (controller.isLoading) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            const Text('Authorizing and loading private audio…'),
          ],
          if (controller.error != null) ...[
            const SizedBox(height: 8),
            Text(
              controller.error!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
          if (controller.hasAudio) ...[
            const SizedBox(height: 12),
            _buildWaveform(theme),
            if (!widget.compact && controller.preferences.showKeyboardAndSpectrum) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 76,
                child: CustomPaint(
                  painter: PianoSpectrumPainter(fft: _fft, color: theme.colorScheme.primary),
                  child: const SizedBox.expand(),
                ),
              ),
            ],
            const SizedBox(height: 8),
            _buildTransport(theme),
            if (!widget.compact) ...[
              const SizedBox(height: 12),
              _buildLoopControls(theme),
              const SizedBox(height: 12),
              _buildSpeedAndPitch(theme),
              const SizedBox(height: 12),
              _buildChannelMode(theme),
              const SizedBox(height: 12),
              _buildMarkers(theme),
              if (widget.showExport && controller.canEdit && controller.preferences.exportAsWav) ...[
                const SizedBox(height: 12),
                _buildExport(theme),
              ],
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => unawaited(_showPreferences()),
                  icon: const Icon(Icons.tune),
                  label: const Text('Preferences'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildWaveform(ThemeData theme) {
    final duration = controller.durationMs;
    final progress = duration > 0 ? controller.positionMs / duration : 0.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        void seek(Offset position) {
          if (constraints.maxWidth <= 0 || duration <= 0) return;
          final ratio = (position.dx / constraints.maxWidth).clamp(0.0, 1.0);
          unawaited(_run(() => controller.seekTo(
            (ratio * duration).round(),
            persist: !_draggingWaveform,
          )));
        }

        return Semantics(
          container: true,
          slider: true,
          label: 'Audio waveform and playback position',
          value: formatAudioTime(
            controller.positionMs,
            highPrecision: controller.preferences.highPrecisionTime,
          ),
          onIncrease: () => unawaited(_run(() => controller.nudge(5000))),
          onDecrease: () => unawaited(_run(() => controller.nudge(-5000))),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: (_) => _draggingWaveform = true,
            onHorizontalDragUpdate: (details) => seek(details.localPosition),
            onHorizontalDragEnd: (_) {
              _draggingWaveform = false;
              unawaited(_run(() => controller.seekTo(controller.positionMs)));
            },
            onTapDown: (details) => seek(details.localPosition),
            onTapUp: (_) {
              if (controller.preferences.tapWaveformToPlayPause) {
                unawaited(_run(controller.togglePlayPause));
              }
            },
            child: SizedBox(
              height: widget.compact ? 58 : 132,
              child: CustomPaint(
                painter: AudioWaveformPainter(
                  waveform: controller.asset?.waveform,
                  liveWave: _wave,
                  progress: progress,
                  markers: controller.markers,
                  loopStartMs: controller.loopStartMs,
                  loopEndMs: controller.loopEndMs,
                  durationMs: duration,
                  color: theme.colorScheme.outline,
                  playedColor: theme.colorScheme.primary,
                  markerColor: theme.colorScheme.tertiary,
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTransport(ThemeData theme) {
    final jump = jumpDeltaMs(controller.preferences.limitJumpTo15Seconds);
    return Row(
      children: [
        IconButton(
          tooltip: 'Back ${jump ~/ 1000} seconds',
          onPressed: () => unawaited(_run(() => controller.nudge(-jump))),
          icon: const Icon(Icons.replay),
        ),
        IconButton.filled(
          tooltip: controller.isPlaying ? 'Pause' : 'Play',
          onPressed: () => unawaited(_run(controller.togglePlayPause)),
          icon: Icon(controller.isPlaying ? Icons.pause : Icons.play_arrow),
        ),
        IconButton(
          tooltip: 'Forward ${jump ~/ 1000} seconds',
          onPressed: () => unawaited(_run(() => controller.nudge(jump))),
          icon: const Icon(Icons.forward),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '${formatAudioTime(controller.positionMs, highPrecision: controller.preferences.highPrecisionTime)} / '
            '${formatAudioTime(controller.durationMs, highPrecision: controller.preferences.highPrecisionTime)}',
            textAlign: TextAlign.right,
            style: theme.textTheme.bodySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ),
      ],
    );
  }

  Widget _buildLoopControls(ThemeData theme) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        OutlinedButton(
          onPressed: () => unawaited(_run(() => controller.setLoopStart(controller.positionMs))),
          child: Text('Set A${controller.loopStartMs != null ? ' · ${formatAudioTime(controller.loopStartMs!, highPrecision: false)}' : ''}'),
        ),
        OutlinedButton(
          onPressed: () => unawaited(_run(() => controller.setLoopEnd(controller.positionMs))),
          child: Text('Set B${controller.loopEndMs != null ? ' · ${formatAudioTime(controller.loopEndMs!, highPrecision: false)}' : ''}'),
        ),
        IconButton(
          tooltip: controller.loopEnabled ? 'Disable A/B loop' : 'Enable A/B loop',
          onPressed: () => unawaited(_run(() => controller.setLoopEnabled(!controller.loopEnabled))),
          icon: Icon(controller.loopEnabled ? Icons.repeat_one : Icons.repeat),
          color: controller.loopEnabled ? theme.colorScheme.primary : null,
        ),
        TextButton(
          onPressed: controller.loopStartMs == null && controller.loopEndMs == null
              ? null
              : () => unawaited(_run(controller.clearLoop)),
          child: const Text('Clear A/B'),
        ),
      ],
    );
  }

  Widget _buildSpeedAndPitch(ThemeData theme) {
    return Column(
      children: [
        Text('Speed · ${controller.speed.toStringAsFixed(2)}×'),
        Slider(
          value: controller.speed,
          min: 0.5,
          max: 2,
          divisions: 30,
          label: '${controller.speed.toStringAsFixed(2)}×',
          onChanged: (value) => unawaited(_run(() => controller.setSpeed(value, persist: false))),
          onChangeEnd: (value) => unawaited(_run(() => controller.setSpeed(value))),
        ),
        Text(
          controller.supportsIndependentLivePitch
              ? 'Pitch · ${controller.pitchSemitones.toStringAsFixed(2)} semitones'
              : 'Independent pitch · WAV export on web',
        ),
        Slider(
          value: controller.pitchSemitones,
          min: -12,
          max: 12,
          divisions: 48,
          label: '${controller.pitchSemitones.toStringAsFixed(2)} st',
          onChanged: controller.supportsIndependentLivePitch
              ? (value) => unawaited(_run(() => controller.setPitch(value, persist: false)))
              : null,
          onChangeEnd: controller.supportsIndependentLivePitch
              ? (value) => unawaited(_run(() => controller.setPitch(value)))
              : null,
        ),
      ],
    );
  }

  Widget _buildChannelMode(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<AudioChannelMode>(
          initialValue: controller.channelMode,
          decoration: const InputDecoration(labelText: 'Channel mode'),
          items: AudioChannelMode.values.map((mode) =>
            DropdownMenuItem(value: mode, child: Text(mode.label))).toList(),
          onChanged: (mode) {
            if (mode != null) unawaited(_run(() => controller.setChannelMode(mode)));
          },
        ),
        const SizedBox(height: 4),
        Text(
          controller.channelPreviewExplanation,
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _buildMarkers(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('Markers · ${controller.markers.length}/100')),
            TextButton.icon(
              onPressed: controller.markers.length >= 100 ? null : () => unawaited(_addMarker()),
              icon: const Icon(Icons.add_location_alt_outlined),
              label: const Text('Mark position'),
            ),
          ],
        ),
        if (controller.markers.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: controller.markers.map((marker) => InputChip(
              label: Text(
                '${marker.label.isEmpty ? 'Marker' : marker.label} · '
                '${formatAudioTime(marker.positionMs, highPrecision: false)}',
              ),
              onPressed: () => unawaited(_run(() => controller.seekTo(marker.positionMs))),
              onDeleted: () => unawaited(_run(() => controller.removeMarker(marker.id))),
            )).toList(),
          ),
      ],
    );
  }

  Widget _buildExport(ThemeData theme) {
    final job = controller.renderJob;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('High-quality WAV export', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: controller.isRendering ? null : () => unawaited(_run(() async {
                await controller.exportWav(useLoopRange: false);
              })),
              icon: const Icon(Icons.download),
              label: const Text('Render full WAV'),
            ),
            OutlinedButton.icon(
              onPressed: controller.isRendering || controller.loopStartMs == null || controller.loopEndMs == null
                  ? null
                  : () => unawaited(_run(() async {
                      await controller.exportWav(useLoopRange: true);
                    })),
              icon: const Icon(Icons.repeat),
              label: const Text('Render A/B WAV'),
            ),
          ],
        ),
        if (controller.isRendering) ...[
          const SizedBox(height: 8),
          const LinearProgressIndicator(),
          Text('Render ${job?.status.wireName ?? 'queued'} · you can keep this screen open or cancel polling.'),
          TextButton(
            onPressed: controller.cancelRender,
            child: const Text('Cancel status polling'),
          ),
        ],
        if (controller.isSaving) ...[
          const SizedBox(height: 8),
          const LinearProgressIndicator(),
          const Text('Downloading and verifying the private WAV…'),
        ],
        if (job?.status == AudioRenderStatus.ready && job?.resultAssetId != null) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              TextButton.icon(
                onPressed: controller.isSaving
                    ? null
                    : () => unawaited(_run(() => controller.playRenderResult(job!))),
                icon: const Icon(Icons.play_circle_outline),
                label: const Text('Play rendered WAV'),
              ),
              FilledButton.tonalIcon(
                onPressed: controller.isSaving
                    ? null
                    : () => unawaited(_run(() => _saveRender(job!))),
                icon: const Icon(Icons.save_alt),
                label: const Text('Save WAV'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
