import 'package:flutter/material.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/core/utils/guest_mode.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// Report content screen.
///
/// Users report chirps, reels, comments, stories, or profiles. A reason is
/// required; an optional description gives moderators more context.
class ReportScreen extends StatefulWidget {
  final String targetType; // 'chirp', 'reel', 'comment', 'story', 'profile'
  final String targetId;

  const ReportScreen({
    super.key,
    required this.targetType,
    required this.targetId,
  });

  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  String? _selectedReason;
  final TextEditingController _descriptionController = TextEditingController();
  bool _isSubmitting = false;

  // (reason, label)
  static const List<(String, String)> _reasons = [
    ('spam', 'Spam'),
    ('harassment', 'Harassment or bullying'),
    ('hate_speech', 'Hate speech'),
    ('violence', 'Violence or physical harm'),
    ('nudity', 'Nudity or sexual content'),
    ('copyright', 'Copyright infringement'),
    ('self_harm', 'Self-harm'),
    ('misinformation', 'Misinformation'),
    ('impersonation', 'Impersonation'),
    ('other', 'Other'),
  ];

  @override
  void dispose() {
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_selectedReason == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select a reason'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);

    try {
      if (GuestMode.isGuestMode || SupabaseService().currentUser == null) {
        if (mounted) {
          GuestMode.showAuthRequired(context, 'report content');
        }
        return;
      }

      await SupabaseService().reportContent(
        targetType: widget.targetType,
        targetId: widget.targetId,
        reason: _selectedReason!,
        description: _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Report submitted. Our team will review it.'),
            backgroundColor: SparrowColors.primary,
            behavior: SnackBarBehavior.floating,
          ),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to submit report: $e'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isGuest = GuestMode.isGuestMode || SupabaseService().currentUser == null;

    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: const Text('Report', style: TextStyle(fontWeight: FontWeight.w600)),
      ),
      body: isGuest
          ? _buildGuestState()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const SizedBox(height: 8),
                Text(
                  'Report this content',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: SparrowColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Help us keep Sparrow safe. Select the reason that best '
                  'describes why this content should be reviewed.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: SparrowColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 24),
                ..._reasons.map((reason) => _ReasonTile(
                  reason: reason.$1,
                  label: reason.$2,
                  isSelected: _selectedReason == reason.$1,
                  onTap: () => setState(() => _selectedReason = reason.$1),
                )),
                const SizedBox(height: 24),
                _buildDescriptionField(),
                const SizedBox(height: 32),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _isSubmitting || _selectedReason == null ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: SparrowColors.primary,
                      foregroundColor: SparrowColors.textOnPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
                      ),
                    ),
                    child: _isSubmitting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: SparrowColors.textOnPrimary,
                            ),
                          )
                        : const Text(
                            'Submit Report',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 16,
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 16),
              ],
            ),
    );
  }

  Widget _buildGuestState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              color: SparrowColors.surfaceVariant,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.flag,
              size: 40,
              color: SparrowColors.textTertiary,
            ),
          ),
          const SizedBox(height: 24),
          Text(
            'Sign in to report',
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              color: SparrowColors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'You need to sign in before you can report content.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SparrowColors.textSecondary,
            ),
          ),
          const SizedBox(height: 24),
          ElevatedButton(
            onPressed: () => GuestMode.showAuthRequired(context, 'report content'),
            style: ElevatedButton.styleFrom(
              backgroundColor: SparrowColors.primary,
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 14),
            ),
            child: const Text(
              'Sign In',
              style: TextStyle(
                color: SparrowColors.textOnPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDescriptionField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Description (optional)',
          style: TextStyle(
            color: SparrowColors.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _descriptionController,
          maxLines: 4,
          maxLength: 500,
          style: const TextStyle(color: SparrowColors.textPrimary),
          decoration: InputDecoration(
            hintText: 'Provide more details for our moderation team...',
            hintStyle: TextStyle(color: SparrowColors.textTertiary),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
              borderSide: BorderSide(color: SparrowColors.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
              borderSide: BorderSide(color: SparrowColors.primary),
            ),
            counterStyle: TextStyle(color: SparrowColors.textTertiary, fontSize: 11),
          ),
        ),
      ],
    );
  }
}

/// A single report reason option.
class _ReasonTile extends StatelessWidget {
  final String reason;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _ReasonTile({
    required this.reason,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: isSelected
                ? SparrowColors.primary.withValues(alpha: 0.1)
                : SparrowColors.surfaceVariant,
            border: Border.all(
              color: isSelected
                  ? SparrowColors.primary
                  : SparrowColors.border,
              width: 1,
            ),
            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
          ),
          child: Row(
            children: [
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isSelected ? SparrowColors.primary : Colors.transparent,
                  border: Border.all(
                    color: isSelected ? SparrowColors.primary : SparrowColors.textTertiary,
                    width: 2,
                  ),
                ),
                child: isSelected
                    ? const SparrowIcon('check', size: 12, color: SparrowColors.textOnPrimary)
                    : null,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: SparrowColors.textPrimary,
                    fontSize: 14,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
