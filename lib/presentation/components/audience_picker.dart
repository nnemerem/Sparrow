import 'package:flutter/material.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/post_audience.dart';

/// Compact three-way audience selector used by the composer.
class AudiencePicker extends StatelessWidget {
  const AudiencePicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String? value;
  final ValueChanged<String> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final current = isPostAudience(value) ? value! : postAudiencePublic;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.people_outline, size: 20, color: SparrowColors.textTertiary),
            const SizedBox(width: 16),
            Expanded(
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: current,
                  isExpanded: true,
                  dropdownColor: SparrowColors.surface,
                  style: const TextStyle(color: SparrowColors.textPrimary, fontSize: 16),
                  iconEnabledColor: SparrowColors.textTertiary,
                  onChanged: enabled
                      ? (next) {
                          if (next != null) onChanged(next);
                        }
                      : null,
                  items: [
                    for (final option in postAudienceOptions)
                      DropdownMenuItem(
                        value: option,
                        child: Text(postAudienceLabel(option)),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(left: 36, top: 4),
          child: Text(
            postAudienceDescription(current),
            style: const TextStyle(color: SparrowColors.textTertiary, fontSize: 12),
          ),
        ),
      ],
    );
  }
}