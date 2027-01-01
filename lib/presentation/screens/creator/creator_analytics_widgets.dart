import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/creator_analytics.dart';

class CreatorStatCard extends StatelessWidget {
  const CreatorStatCard({
    super.key,
    required this.title,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.color,
  });

  final String title;
  final int value;
  final String subtitle;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SparrowColors.surface,
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
        border: Border.all(color: SparrowColors.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(height: 12),
          Text(
            NumberFormat.compact().format(value),
            style: const TextStyle(
              color: SparrowColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 22,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            title,
            style: const TextStyle(
              color: SparrowColors.textPrimary,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: const TextStyle(
              color: SparrowColors.textTertiary,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

class CreatorContentActivityRow extends StatelessWidget {
  const CreatorContentActivityRow({super.key, required this.stats});

  final CreatorContentPeriodStats stats;

  @override
  Widget build(BuildContext context) {
    final content = stats.content;
    final icon = switch (content.type) {
      CreatorContentType.chirp => Icons.article_outlined,
      CreatorContentType.reel => Icons.play_circle_outline,
      CreatorContentType.story => Icons.auto_stories_outlined,
    };
    final activity = switch (content.type) {
      CreatorContentType.story =>
        '${stats.storyViews} views • ${stats.storyReactions} reactions',
      _ => '${stats.likes} flutters • ${stats.comments} comments • '
          '${stats.rechirps} rechirps',
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SparrowColors.surface,
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
        border: Border.all(color: SparrowColors.border, width: 0.5),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: SparrowColors.primary.withValues(alpha: 0.12),
              borderRadius:
                  BorderRadius.circular(SparrowConstants.borderRadiusMedium),
            ),
            child: Icon(icon, color: SparrowColors.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  content.displayTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SparrowColors.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${content.type.label} • '
                  '${DateFormat.yMMMd().format(content.publishedAt.toLocal())}',
                  style: const TextStyle(
                    color: SparrowColors.textTertiary,
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  activity,
                  style: const TextStyle(
                    color: SparrowColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  stats.publishedInPeriod
                      ? 'Published and recorded in this period'
                      : 'Recorded in this period',
                  style: const TextStyle(
                    color: SparrowColors.textTertiary,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CreatorPeriodSelector extends StatelessWidget {
  const CreatorPeriodSelector({
    super.key,
    required this.days,
    required this.onChanged,
  });

  final int days;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Padding(
          padding: EdgeInsets.only(right: 4),
          child: Text(
            'Period',
            style: TextStyle(
              color: SparrowColors.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        for (final option in const [7, 30, 90])
          ChoiceChip(
            label: Text('${option}d'),
            selected: days == option,
            onSelected: (_) => onChanged(option),
            selectedColor: SparrowColors.primary.withValues(alpha: 0.2),
            labelStyle: TextStyle(
              color: days == option
                  ? SparrowColors.primary
                  : SparrowColors.textSecondary,
              fontWeight: days == option ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
      ],
    );
  }
}

class CreatorStateMessage extends StatelessWidget {
  const CreatorStateMessage({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 80,
              height: 80,
              decoration: const BoxDecoration(
                color: SparrowColors.surfaceVariant,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 40, color: SparrowColors.textTertiary),
            ),
            const SizedBox(height: 24),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: SparrowColors.textPrimary,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: SparrowColors.textSecondary,
                  ),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: onAction,
                style: ElevatedButton.styleFrom(
                  backgroundColor: SparrowColors.primary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 32, vertical: 14),
                ),
                child: Text(
                  actionLabel!,
                  style: const TextStyle(
                    color: SparrowColors.textOnPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
