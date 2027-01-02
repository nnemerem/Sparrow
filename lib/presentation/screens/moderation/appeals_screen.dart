import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// File a real moderation appeal and view the signed-in user's appeal history.
class AppealsScreen extends StatefulWidget {
  const AppealsScreen({super.key});

  @override
  State<AppealsScreen> createState() => _AppealsScreenState();
}

class _AppealsScreenState extends State<AppealsScreen> {
  List<Map<String, dynamic>> _appeals = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadAppeals();
  }

  Future<void> _loadAppeals() async {
    final user = SupabaseService().currentUser;
    if (user == null || user.isAnonymous) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final appeals = await SupabaseService().getMyAppeals();
      if (!mounted) return;
      setState(() {
        _appeals = appeals;
        _isLoading = false;
      });
    } catch (error) {
      debugPrint('Appeals load failed: $error');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your appeals. '
            'Check your connection and try again.';
        _isLoading = false;
      });
    }
  }

  Future<void> _showFileAppealDialog() async {
    final explanationController = TextEditingController();
    String? selectedType;
    var isSubmitting = false;

    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final explanation = explanationController.text.trim();
          final canSubmit = selectedType != null &&
              explanation.isNotEmpty &&
              explanation.length <= 1000 &&
              !isSubmitting;
          return AlertDialog(
            backgroundColor: SparrowColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius:
                  BorderRadius.circular(SparrowConstants.borderRadiusXLarge),
            ),
            title: const Text(
              'File an Appeal',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'What are you appealing?',
                      style: TextStyle(
                        color: SparrowColors.textPrimary,
                        fontSize: 14,
                      ),
                    ),
                    for (final type in const [
                      ('content_removal', 'Content removal'),
                      ('account_suspension', 'Account suspension'),
                      ('account_termination', 'Account termination'),
                    ])
                      RadioListTile<String>(
                        title: Text(type.$2),
                        value: type.$1,
                        groupValue: selectedType,
                        onChanged: isSubmitting
                            ? null
                            : (value) => setDialogState(
                                  () => selectedType = value,
                                ),
                        activeColor: SparrowColors.primary,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: explanationController,
                      enabled: !isSubmitting,
                      onChanged: (_) => setDialogState(() {}),
                      maxLines: 4,
                      maxLength: 1000,
                      style: const TextStyle(color: SparrowColors.textPrimary),
                      decoration: InputDecoration(
                        hintText: 'Explain why the action was incorrect',
                        hintStyle:
                            const TextStyle(color: SparrowColors.textTertiary),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            SparrowConstants.borderRadiusMedium,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSubmitting
                    ? null
                    : () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: canSubmit
                    ? () async {
                        setDialogState(() => isSubmitting = true);
                        try {
                          await SupabaseService().createAppeal(
                            appealType: selectedType!,
                            explanation: explanation,
                          );
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext, true);
                          }
                        } catch (error) {
                          debugPrint('Appeal submission failed: $error');
                          if (dialogContext.mounted) {
                            setDialogState(() => isSubmitting = false);
                          }
                          if (mounted) {
                            ScaffoldMessenger.of(this.context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Could not submit the appeal. Please try again.',
                                ),
                                backgroundColor: SparrowColors.error,
                              ),
                            );
                          }
                        }
                      }
                    : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: SparrowColors.primary,
                ),
                child: isSubmitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Submit'),
              ),
            ],
          );
        },
      ),
    );
    explanationController.dispose();

    if (saved == true && mounted) {
      await _loadAppeals();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Appeal submitted for moderator review.'),
            backgroundColor: SparrowColors.primary,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _openSignIn() async {
    final user = SupabaseService().currentUser;
    if (user?.isAnonymous ?? false) {
      await SupabaseService().signOut();
    }
    if (mounted) context.go(SparrowConstants.routeLogin);
  }

  @override
  Widget build(BuildContext context) {
    final user = SupabaseService().currentUser;
    final requiresAuth = user == null || user.isAnonymous;

    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: const Text(
          'Appeals',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        actions: [
          if (!requiresAuth)
            IconButton(
              tooltip: 'File an appeal',
              icon: const SparrowIcon('plus', color: SparrowColors.primary),
              onPressed: _showFileAppealDialog,
            ),
        ],
      ),
      body: requiresAuth
          ? _AppealsMessage(
              icon: Icons.gavel,
              title: 'Sign in to file appeals',
              message: 'You need an account to submit and view appeals.',
              actionLabel: 'Sign In',
              onAction: _openSignIn,
            )
          : _isLoading
              ? const Center(
                  child: CircularProgressIndicator(color: SparrowColors.primary),
                )
              : _error != null
                  ? _AppealsMessage(
                      icon: Icons.cloud_off_outlined,
                      title: 'Appeals unavailable',
                      message: _error!,
                      actionLabel: 'Retry',
                      onAction: _loadAppeals,
                    )
                  : RefreshIndicator(
                      onRefresh: _loadAppeals,
                      color: SparrowColors.primary,
                      backgroundColor: SparrowColors.surface,
                      child: _appeals.isEmpty
                          ? ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.all(32),
                              children: [
                                const SizedBox(height: 80),
                                const Icon(
                                  Icons.gavel,
                                  size: 56,
                                  color: SparrowColors.textTertiary,
                                ),
                                const SizedBox(height: 20),
                                Text(
                                  'No appeals yet',
                                  textAlign: TextAlign.center,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.headlineSmall?.copyWith(
                                        color: SparrowColors.textPrimary,
                                      ),
                                ),
                                const SizedBox(height: 8),
                                const Text(
                                  'If a moderator took action on your content or '
                                  'account, you can submit an appeal here.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: SparrowColors.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 24),
                                Center(
                                  child: ElevatedButton(
                                    onPressed: _showFileAppealDialog,
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: SparrowColors.primary,
                                    ),
                                    child: const Text('File an Appeal'),
                                  ),
                                ),
                              ],
                            )
                          : ListView.builder(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.all(16),
                              itemCount: _appeals.length,
                              itemBuilder: (context, index) => _AppealTile(
                                appeal: _appeals[index],
                              ),
                            ),
                    ),
    );
  }
}

class _AppealsMessage extends StatelessWidget {
  const _AppealsMessage({
    required this.icon,
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: SparrowColors.textTertiary),
            const SizedBox(height: 20),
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
              style: const TextStyle(color: SparrowColors.textSecondary),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: onAction,
              style: ElevatedButton.styleFrom(
                backgroundColor: SparrowColors.primary,
              ),
              child: Text(actionLabel),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppealTile extends StatelessWidget {
  const _AppealTile({required this.appeal});

  final Map<String, dynamic> appeal;

  @override
  Widget build(BuildContext context) {
    final type = appeal['appeal_type']?.toString() ?? '';
    final status = appeal['status']?.toString() ?? 'pending';
    final explanation = appeal['explanation']?.toString();
    final createdAt = appeal['created_at']?.toString();
    final moderatorNotes = appeal['moderator_notes']?.toString();
    final statusColor = switch (status) {
      'granted' => SparrowColors.success,
      'denied' => SparrowColors.error,
      _ => SparrowColors.warning,
    };

    return Card(
      color: SparrowColors.surface,
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _typeLabel(type),
              style: const TextStyle(
                color: SparrowColors.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 15,
              ),
            ),
            if (explanation != null && explanation.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                explanation,
                style: const TextStyle(
                  color: SparrowColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  _statusLabel(status),
                  style: TextStyle(
                    color: statusColor,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
                if (createdAt != null)
                  Text(
                    _formatDate(createdAt),
                    style: const TextStyle(
                      color: SparrowColors.textTertiary,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
            if (moderatorNotes != null && moderatorNotes.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Moderator response: $moderatorNotes',
                style: const TextStyle(
                  color: SparrowColors.textTertiary,
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _typeLabel(String type) {
  return switch (type) {
    'content_removal' => 'Content removal appeal',
    'account_suspension' => 'Account suspension appeal',
    'account_termination' => 'Account termination appeal',
    _ => 'Moderation appeal',
  };
}

String _statusLabel(String status) {
  return switch (status) {
    'pending' => 'Pending',
    'reviewing' => 'Under review',
    'granted' => 'Granted',
    'denied' => 'Denied',
    _ => status,
  };
}

String _formatDate(String timestamp) {
  try {
    return DateFormat.yMMMd().add_jm().format(
          DateTime.parse(timestamp).toLocal(),
        );
  } on FormatException {
    return 'Unknown date';
  }
}
