import 'package:flutter/material.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/schema_drift.dart';

/// Full-screen failure state for a screen whose initial load failed.
///
/// Without this, a failed load fell through to the "empty" branch and the
/// screen looked like an empty account instead of a broken one.
class SparrowLoadError extends StatelessWidget {
  const SparrowLoadError({
    super.key,
    required this.onRetry,
    this.title = 'Couldn’t load this',
    this.error,
    this.message,
    this.icon = Icons.cloud_off_outlined,
  });

  final VoidCallback onRetry;

  /// Headline shown above the explanation.
  final String title;

  /// The raw error, used to pick friendlier copy for schema drift.
  final Object? error;

  /// Overrides the explanation when a screen needs its own wording.
  final String? message;

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final failure = error;
    final explanation = message ??
        (failure == null
            ? 'Something went wrong. Check your connection and try again.'
            : loadErrorMessage(failure));
    return Center(
      child: Padding(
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
              child: Icon(icon, size: 36, color: SparrowColors.textTertiary),
            ),
            const SizedBox(height: 24),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .headlineSmall
                  ?.copyWith(color: SparrowColors.textPrimary),
            ),
            const SizedBox(height: 8),
            Text(
              explanation,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: SparrowColors.textSecondary),
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Try again'),
              style: ElevatedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                      SparrowConstants.borderRadiusFull),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}