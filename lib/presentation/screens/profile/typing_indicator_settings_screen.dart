import 'dart:math';

import 'package:flutter/material.dart';
import 'package:sparrow/config/animated_emoji.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/services/app_preferences_service.dart';
import 'package:sparrow/presentation/components/animated_emoji_picker.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class TypingIndicatorSettingsScreen extends StatefulWidget {
  const TypingIndicatorSettingsScreen({super.key});

  @override
  State<TypingIndicatorSettingsScreen> createState() =>
      _TypingIndicatorSettingsScreenState();
}

class _TypingIndicatorSettingsScreenState
    extends State<TypingIndicatorSettingsScreen>
    with SingleTickerProviderStateMixin {
  final _preferences = AppPreferencesService();
  late final TextEditingController _textController;
  late String _emoji;
  late String _animation;
  late String _colorHex;
  late final AnimationController _previewController;

  static const _colors = ['#FF6B35', '#3A86FF', '#8338EC', '#FF006E', '#22C55E', '#F4B400'];
  static const _ideas = [
    'is typing...',
    'is crafting a reply...',
    'is finding the right words...',
    'is sending good vibes...',
    'is thinking...',
  ];

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(
      text: _preferences.typingIndicatorText,
    );
    _emoji = _preferences.typingIndicatorEmoji;
    _animation = _preferences.typingIndicatorAnimation;
    _colorHex = _preferences.typingIndicatorColor;
    _previewController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 850),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _textController.dispose();
    _previewController.dispose();
    super.dispose();
  }

  Future<void> _saveText(String value) async {
    final text = value.trim().isEmpty ? 'is typing...' : value.trim();
    if (text.length > 40) return;
    await _preferences.setTypingIndicatorText(text);
    if (mounted) setState(() {});
  }

  Future<void> _setEmoji(String emoji) async {
    setState(() => _emoji = emoji);
    await _preferences.setTypingIndicatorEmoji(emoji);
  }

  Future<void> _setAnimation(String animation) async {
    setState(() => _animation = animation);
    if (animation == 'none') {
      _previewController.stop();
      _previewController.value = 1;
    } else {
      _previewController.repeat(reverse: true);
    }
    await _preferences.setTypingIndicatorAnimation(animation);
  }

  Color get _indicatorColor => Color(
        int.parse(_colorHex.substring(1), radix: 16) | 0xFF000000,
      );

  Future<void> _setColor(String colorHex) async {
    setState(() => _colorHex = colorHex);
    await _preferences.setTypingIndicatorColor(colorHex);
  }

  Future<void> _showEmojiPicker() async {
    final selected = await showAnimatedEmojiPicker(context);
    if (selected != null) await _setEmoji(selected);
  }

  Future<void> _surpriseMe() async {
    final random = Random();
    final text = _ideas[random.nextInt(_ideas.length)];
    final emoji = const ['✨', '💬', '👀', '🫶'][random.nextInt(4)];
    final animation = const ['dots', 'pulse', 'none'][random.nextInt(3)];
    final color = _colors[random.nextInt(_colors.length)];
    _textController.text = text;
    setState(() {
      _emoji = emoji;
      _animation = animation;
      _colorHex = color;
    });
    if (animation == 'none') {
      _previewController.stop();
    } else {
      _previewController.repeat(reverse: true);
    }
    await Future.wait([
      _preferences.setTypingIndicatorText(text),
      _preferences.setTypingIndicatorEmoji(emoji),
      _preferences.setTypingIndicatorAnimation(animation),
      _preferences.setTypingIndicatorColor(color),
    ]);
  }

  Future<void> _reset() async {
    _textController.text = 'is typing...';
    setState(() {
      _emoji = '';
      _animation = 'dots';
      _colorHex = '#FF6B35';
    });
    _previewController.repeat(reverse: true);
    await Future.wait([
      _preferences.setTypingIndicatorText('is typing...'),
      _preferences.setTypingIndicatorEmoji(''),
      _preferences.setTypingIndicatorAnimation('dots'),
      _preferences.setTypingIndicatorColor('#FF6B35'),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final preview = _textController.text.trim().isEmpty
        ? 'N.O ${_preferences.typingIndicatorText}'
        : 'N.O ${_textController.text.trim()}';
    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(title: const Text('Typing Indicator')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
        children: [
          Container(
            height: 220,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: SparrowColors.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: SparrowColors.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_animation != 'none') ...[
                  AnimatedBuilder(
                    animation: _previewController,
                    builder: (context, child) => Opacity(
                      opacity: _animation == 'none'
                          ? 1
                          : _animation == 'pulse'
                              ? 0.4 + (_previewController.value * 0.6)
                              : 0.6 + (_previewController.value * 0.4),
                      child: Transform.scale(
                        scale: _animation == 'pulse'
                            ? 0.9 + (_previewController.value * 0.12)
                            : 1,
                        child: SparrowIcon('more_horiz', color: _indicatorColor, size: 28),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                if (_emoji.isNotEmpty) ...[
                  AnimatedEmojiInline(glyph: _emoji, size: 24),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(
                    preview,
                    style: TextStyle(
                      color: _indicatorColor,
                      fontSize: 16,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          Text('Emojis', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          Row(
            children: [
              _EmojiOption(emoji: '✨', selected: _emoji == '✨', onTap: () => _setEmoji(_emoji == '✨' ? '' : '✨')),
              const SizedBox(width: 10),
              _EmojiOption(emoji: '💬', selected: _emoji == '💬', onTap: () => _setEmoji(_emoji == '💬' ? '' : '💬')),
              const SizedBox(width: 10),
              _EmojiOption(emoji: '👀', selected: _emoji == '👀', onTap: () => _setEmoji(_emoji == '👀' ? '' : '👀')),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  onTap: _showEmojiPicker,
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    height: 76,
                    decoration: BoxDecoration(
                      color: SparrowColors.surfaceVariant,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: SparrowColors.border),
                    ),
                    alignment: Alignment.center,
                    child: Icon(Icons.add_reaction_outlined, color: SparrowColors.textSecondary),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Text('Animation', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'dots', label: Text('Dots')),
              ButtonSegment(value: 'pulse', label: Text('Pulse')),
              ButtonSegment(value: 'none', label: Text('None')),
            ],
            selected: {_animation},
            onSelectionChanged: (values) => _setAnimation(values.first),
          ),
          const SizedBox(height: 24),
          Text('Indicator Color', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            children: _colors.map((hex) {
              final value = Color(int.parse(hex.substring(1), radix: 16) | 0xFF000000);
              return InkWell(
                onTap: () => _setColor(hex),
                borderRadius: BorderRadius.circular(24),
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: value,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: _colorHex == hex ? Colors.white : Colors.transparent,
                      width: 3,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 24),
          Text('Styling', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          TextField(
            controller: _textController,
            maxLength: 40,
            decoration: const InputDecoration(
              labelText: 'Text others see',
              hintText: 'is typing...',
              border: OutlineInputBorder(),
            ),
            onChanged: (value) {
              setState(() {});
              _saveText(value);
            },
          ),
          const SizedBox(height: 8),
          Text(
            "When you're typing, people in the conversation will see this instead of the default typing indicator.",
            style: TextStyle(color: SparrowColors.textTertiary, height: 1.4),
          ),
          const SizedBox(height: 24),
          OutlinedButton.icon(
            onPressed: _surpriseMe,
            icon: const Icon(Icons.casino_outlined),
            label: const Text('Surprise Me'),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _reset,
            icon: const Icon(Icons.restart_alt),
            label: const Text('Reset'),
          ),
        ],
      ),
    );
  }
}

class _EmojiOption extends StatelessWidget {
  const _EmojiOption({required this.emoji, required this.selected, required this.onTap});

  final String emoji;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          height: 76,
          decoration: BoxDecoration(
            color: selected ? SparrowColors.primary.withValues(alpha: 0.15) : SparrowColors.surfaceVariant,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? SparrowColors.primary : SparrowColors.border,
            ),
          ),
          alignment: Alignment.center,
          child: AnimatedEmojiInline(glyph: emoji, size: 30),
        ),
      ),
    );
  }
}
