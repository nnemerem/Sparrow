import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../core/models/audio/audio_asset.dart';
import '../../../core/models/audio/audio_project.dart';

class AudioWaveformPainter extends CustomPainter {
  final AudioWaveform? waveform;
  final Float32List? liveWave;
  final double progress;
  final List<AudioMarker> markers;
  final int? loopStartMs;
  final int? loopEndMs;
  final int durationMs;
  final Color color;
  final Color playedColor;
  final Color markerColor;

  const AudioWaveformPainter({
    required this.waveform,
    required this.liveWave,
    required this.progress,
    required this.markers,
    required this.loopStartMs,
    required this.loopEndMs,
    required this.durationMs,
    required this.color,
    required this.playedColor,
    required this.markerColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final middle = size.height / 2;
    final start = loopStartMs;
    final end = loopEndMs;
    if (start != null && end != null && durationMs > 0 && end > start) {
      final left = (start / durationMs * size.width).clamp(0.0, size.width);
      final right = (end / durationMs * size.width).clamp(0.0, size.width);
      canvas.drawRect(
        Rect.fromLTRB(left, 0, right, size.height),
        Paint()..color = playedColor.withValues(alpha: 0.10),
      );
    }

    final channels = waveform?.channels ?? const <AudioWaveformChannel>[];
    if (channels.isNotEmpty) {
      final buckets = waveform!.bucketCount;
      final channelHeight = size.height / channels.length;
      for (var channelIndex = 0; channelIndex < channels.length; channelIndex++) {
        final channel = channels[channelIndex];
        final center = channelHeight * (channelIndex + 0.5);
        final amplitude = channelHeight * 0.43;
        final path = Path();
        for (var x = 0; x < size.width.ceil(); x++) {
          final bucket = (x / size.width * buckets).floor().clamp(0, buckets - 1);
          final minimum = channel.min[bucket].clamp(-1.0, 1.0);
          final maximum = channel.max[bucket].clamp(-1.0, 1.0);
          path.moveTo(x.toDouble(), center - maximum * amplitude);
          path.lineTo(x.toDouble(), center - minimum * amplitude);
        }
        canvas.drawPath(path, Paint()
          ..color = color
          ..strokeWidth = 1
          ..style = PaintingStyle.stroke);
      }
    } else {
      final samples = liveWave;
      if (samples != null && samples.isNotEmpty) {
        final path = Path();
        for (var x = 0; x < size.width.ceil(); x++) {
          final index = (x / size.width * samples.length).floor().clamp(0, samples.length - 1);
          final y = middle - samples[index].clamp(-1.0, 1.0) * size.height * 0.44;
          if (x == 0) path.moveTo(x.toDouble(), y);
          else path.lineTo(x.toDouble(), y);
        }
        canvas.drawPath(path, Paint()
          ..color = color
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke);
      } else {
        canvas.drawLine(
          Offset(0, middle),
          Offset(size.width, middle),
          Paint()..color = color.withValues(alpha: 0.35),
        );
      }
    }

    if (progress > 0) {
      final x = (progress.clamp(0.0, 1.0) * size.width).toDouble();
      canvas.drawRect(
        Rect.fromLTRB(0, 0, x, size.height),
        Paint()..color = playedColor.withValues(alpha: 0.08),
      );
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..color = playedColor
          ..strokeWidth = 2,
      );
    }

    if (start != null && end != null && durationMs > 0) {
      for (final entry in [(start, 'A'), (end, 'B')]) {
        final x = entry.$1 / durationMs * size.width;
        canvas.drawLine(
          Offset(x, 0),
          Offset(x, size.height),
          Paint()
            ..color = markerColor
            ..strokeWidth = 2,
        );
        final painter = TextPainter(
          text: TextSpan(
            text: entry.$2,
            style: TextStyle(color: markerColor, fontSize: 10, fontWeight: FontWeight.bold),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        painter.paint(canvas, Offset((x + 3).clamp(0.0, math.max(0.0, size.width - 12)), 2));
      }
    }

    for (final marker in markers) {
      if (durationMs <= 0) continue;
      final x = marker.positionMs / durationMs * size.width;
      canvas.drawLine(
        Offset(x, size.height * 0.60),
        Offset(x, size.height),
        Paint()
          ..color = markerColor.withValues(alpha: 0.85)
          ..strokeWidth = 1,
      );
      canvas.drawCircle(Offset(x, size.height * 0.60), 2.5, Paint()..color = markerColor);
    }
  }

  @override
  bool shouldRepaint(covariant AudioWaveformPainter oldDelegate) {
    return oldDelegate.waveform != waveform ||
        oldDelegate.liveWave != liveWave ||
        oldDelegate.progress != progress ||
        oldDelegate.markers != markers ||
        oldDelegate.loopStartMs != loopStartMs ||
        oldDelegate.loopEndMs != loopEndMs ||
        oldDelegate.durationMs != durationMs;
  }
}

class PianoSpectrumPainter extends CustomPainter {
  final Float32List? fft;
  final Color color;

  const PianoSpectrumPainter({required this.fft, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    const keyCount = 36;
    final keyboardHeight = math.min(22.0, size.height * 0.28);
    final spectrumHeight = size.height - keyboardHeight;
    final keyWidth = size.width / keyCount;
    final samples = fft;
    for (var index = 0; index < keyCount; index++) {
      final left = index * keyWidth;
      final blackKey = _isBlackKey(index);
      final sample = samples == null || samples.isEmpty
          ? 0.0
          : samples[(index / keyCount * samples.length).floor().clamp(0, samples.length - 1)];
      final normalized = sample.isFinite ? sample.clamp(0.0, 1.0) : 0.0;
      final magnitude = math.pow(normalized, 0.45).toDouble();
      final barHeight = spectrumHeight * magnitude;
      canvas.drawRect(
        Rect.fromLTRB(left + 1, spectrumHeight - barHeight, left + keyWidth - 1, spectrumHeight),
        Paint()..color = (blackKey ? color : color.withValues(alpha: 0.55)).withValues(alpha: 0.30 + magnitude * 0.70),
      );
      canvas.drawRect(
        Rect.fromLTRB(left, spectrumHeight, left + keyWidth, size.height),
        Paint()
          ..color = blackKey ? const Color(0xFF17171C) : const Color(0xFFE8E8ED)
          ..style = PaintingStyle.fill,
      );
      canvas.drawRect(
        Rect.fromLTRB(left, spectrumHeight, left + keyWidth, size.height),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5,
      );
    }
  }

  bool _isBlackKey(int index) {
    switch (index % 12) {
      case 1:
      case 3:
      case 6:
      case 8:
      case 10:
        return true;
      default:
        return false;
    }
  }

  @override
  bool shouldRepaint(covariant PianoSpectrumPainter oldDelegate) {
    return oldDelegate.fft != fft || oldDelegate.color != color;
  }
}
