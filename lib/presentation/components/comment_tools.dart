import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/presentation/components/animated_typing_dots.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class CommentTypingIndicator extends StatelessWidget {
  const CommentTypingIndicator({super.key, required this.typers});

  final List<Map<String, dynamic>> typers;

  @override
  Widget build(BuildContext context) {
    if (typers.isEmpty) return const SizedBox.shrink();
    final style = typers.first;
    final animation = style['indicator_animation'] as String? ?? 'dots';
    final emoji = style['indicator_emoji'] as String? ?? '';
    final text = style['indicator_text'] as String? ?? 'is typing...';
    final colorValue = style['indicator_color'] as String? ?? '#FF6B35';
    final color = RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(colorValue)
        ? Color(int.parse(colorValue.substring(1), radix: 16) | 0xFF000000)
        : SparrowColors.primary;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 7, 16, 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (animation != 'none') ...[
            AnimatedTypingDots(color: color, pulse: animation == 'pulse'),
            const SizedBox(width: 5),
          ],
          if (emoji.isNotEmpty) ...[
            Text(emoji, style: const TextStyle(fontSize: 13)),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              typers.length > 1 ? '${typers.length} people are typing…' : 'Someone $text',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color, fontSize: 12, fontStyle: FontStyle.italic),
            ),
          ),
        ],
      ),
    );
  }
}

class RelatedCommentSearches extends StatelessWidget {
  const RelatedCommentSearches({super.key, required this.queries});

  final List<String> queries;

  @override
  Widget build(BuildContext context) {
    final usable = queries.where((query) => query.trim().isNotEmpty).take(3).toList();
    if (usable.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 38,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        scrollDirection: Axis.horizontal,
        itemCount: usable.length,
        separatorBuilder: (context, index) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final query = usable[index];
          return ActionChip(
            visualDensity: VisualDensity.compact,
            avatar: const SparrowIcon('search', size: 15),
            label: Text(query, maxLines: 1, overflow: TextOverflow.ellipsis),
            onPressed: () => context.go(
              '${SparrowConstants.routeSearch}?q=${Uri.encodeQueryComponent(query)}',
            ),
          );
        },
      ),
    );
  }
}
