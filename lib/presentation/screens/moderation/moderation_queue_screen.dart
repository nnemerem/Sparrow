import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// Moderator-only queue backed by reports and content_flags in Supabase.
class ModerationQueueScreen extends StatefulWidget {
  const ModerationQueueScreen({super.key});

  @override
  State<ModerationQueueScreen> createState() => _ModerationQueueScreenState();
}

class _ModerationQueueScreenState extends State<ModerationQueueScreen> {
  List<Map<String, dynamic>> _reports = [];
  List<Map<String, dynamic>> _flags = [];
  final Set<String> _resolvingFlagIds = {};
  bool _isLoading = true;
  bool _isModerator = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadQueue();
  }

  Future<void> _loadQueue() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final service = SupabaseService();
      final isModerator = await service.isModerator();
      if (!isModerator) {
        if (!mounted) return;
        setState(() {
          _isModerator = false;
          _isLoading = false;
        });
        return;
      }

      final results = await Future.wait<List<Map<String, dynamic>>>([
        service.getReports(status: 'pending', limit: 50),
        service.getUnresolvedFlags(limit: 50),
      ]);
      if (!mounted) return;
      setState(() {
        _isModerator = true;
        _reports = results[0];
        _flags = results[1];
        _isLoading = false;
      });
    } catch (error) {
      debugPrint('Moderation queue load failed: $error');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load the moderation queue. '
            'Check your connection and moderator access, then try again.';
        _isLoading = false;
      });
    }
  }

  Future<void> _showReviewDialog(Map<String, dynamic> report) async {
    final reportId = report['id'] as String?;
    if (reportId == null) return;
    final notesController = TextEditingController();
    var selectedStatus = 'resolved';
    var isSubmitting = false;

    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: SparrowColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              SparrowConstants.borderRadiusXLarge,
            ),
          ),
          title: const Text(
            'Review Report',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Reported ${report['target_type'] ?? 'content'}',
                    style: const TextStyle(
                      color: SparrowColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Reason: ${_reasonLabel(report['reason']?.toString() ?? '')}',
                    style: const TextStyle(
                      color: SparrowColors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if ((report['description']?.toString() ?? '')
                      .trim()
                      .isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      report['description'].toString(),
                      style: const TextStyle(
                        color: SparrowColors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  const Text(
                    'Review decision',
                    style: TextStyle(
                      color: SparrowColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  RadioListTile<String>(
                    title: const Text('Resolve report'),
                    value: 'resolved',
                    groupValue: selectedStatus,
                    onChanged: isSubmitting
                        ? null
                        : (value) => setDialogState(
                              () => selectedStatus = value ?? 'resolved',
                            ),
                    activeColor: SparrowColors.primary,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                  ),
                  RadioListTile<String>(
                    title: const Text('Dismiss report'),
                    value: 'dismissed',
                    groupValue: selectedStatus,
                    onChanged: isSubmitting
                        ? null
                        : (value) => setDialogState(
                              () => selectedStatus = value ?? 'dismissed',
                            ),
                    activeColor: SparrowColors.primary,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: notesController,
                    enabled: !isSubmitting,
                    maxLines: 3,
                    maxLength: 1000,
                    style: const TextStyle(color: SparrowColors.textPrimary),
                    decoration: InputDecoration(
                      hintText: 'Moderator notes (optional)',
                      hintStyle:
                          const TextStyle(color: SparrowColors.textTertiary),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                          SparrowConstants.borderRadiusMedium,
                        ),
                      ),
                    ),
                  ),
                  const Text(
                    'This saves the decision and notes only. It does not remove '
                    'content, warn users, or suspend accounts.',
                    style: TextStyle(
                      color: SparrowColors.textTertiary,
                      fontSize: 11,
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
              onPressed: isSubmitting
                  ? null
                  : () async {
                      setDialogState(() => isSubmitting = true);
                      try {
                        await SupabaseService().reviewReport(
                          reportId: reportId,
                          status: selectedStatus,
                          moderatorNotes: notesController.text.trim().isEmpty
                              ? null
                              : notesController.text.trim(),
                        );
                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext, true);
                        }
                      } catch (error) {
                        debugPrint('Report review failed: $error');
                        if (dialogContext.mounted) {
                          setDialogState(() => isSubmitting = false);
                        }
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Could not save the review. The report was not changed.',
                              ),
                              backgroundColor: SparrowColors.error,
                            ),
                          );
                        }
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: SparrowColors.primary,
              ),
              child: isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save decision'),
            ),
          ],
        ),
      ),
    );
    notesController.dispose();

    if (saved == true && mounted) {
      await _loadQueue();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Review decision saved.'),
            backgroundColor: SparrowColors.primary,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _resolveFlag(String flagId) async {
    if (_resolvingFlagIds.contains(flagId)) return;
    setState(() => _resolvingFlagIds.add(flagId));
    try {
      await SupabaseService().resolveFlag(flagId);
      await _loadQueue();
      if (mounted) {
        setState(() => _resolvingFlagIds.remove(flagId));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Content flag resolved.'),
            backgroundColor: SparrowColors.primary,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (error) {
      debugPrint('Flag resolution failed: $error');
      if (mounted) {
        setState(() => _resolvingFlagIds.remove(flagId));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not resolve the flag. It was not changed.'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: const Text(
          'Moderation Queue',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      body: _isLoading
          ? const Center(
              child: CircularProgressIndicator(color: SparrowColors.primary),
            )
          : _error != null
              ? _ModerationState(
                  icon: Icons.cloud_off_outlined,
                  title: 'Queue unavailable',
                  message: _error!,
                  actionLabel: 'Retry',
                  onAction: _loadQueue,
                )
              : !_isModerator
                  ? _ModerationState(
                      icon: Icons.security_outlined,
                      title: 'Moderator access required',
                      message: 'Your account does not have an explicit '
                          'moderator assignment.',
                      actionLabel: 'Back to Settings',
                      onAction: () =>
                          context.go(SparrowConstants.routeSettings),
                    )
                  : RefreshIndicator(
                      onRefresh: _loadQueue,
                      color: SparrowColors.primary,
                      backgroundColor: SparrowColors.surface,
                      child: ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.all(16),
                        children: [
                          const Text(
                            'Review decisions and flag resolution are saved to '
                            'Supabase. This queue does not perform content or '
                            'account enforcement.',
                            style: TextStyle(
                              color: SparrowColors.textTertiary,
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(height: 16),
                          _buildSectionHeader(
                            'Pending Reports (${_reports.length})',
                          ),
                          if (_reports.isEmpty)
                            _buildEmptySection('No pending reports.')
                          else
                            for (final report in _reports)
                              _ReportTile(
                                report: report,
                                onReview: () => _showReviewDialog(report),
                              ),
                          const SizedBox(height: 28),
                          _buildSectionHeader(
                            'Content Flags (${_flags.length})',
                          ),
                          if (_flags.isEmpty)
                            _buildEmptySection('No unresolved flags.')
                          else
                            for (final flag in _flags)
                              _FlagTile(
                                flag: flag,
                                isResolving: _resolvingFlagIds
                                    .contains(flag['id'] as String?),
                                onResolve: () =>
                                    _resolveFlag(flag['id'] as String),
                              ),
                        ],
                      ),
                    ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 12),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: SparrowColors.textSecondary,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }

  Widget _buildEmptySection(String message) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text(
          message,
          style: const TextStyle(
            color: SparrowColors.textTertiary,
            fontSize: 13,
          ),
        ),
      ),
    );
  }
}

class _ModerationState extends StatelessWidget {
  const _ModerationState({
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

class _ReportTile extends StatelessWidget {
  const _ReportTile({required this.report, required this.onReview});

  final Map<String, dynamic> report;
  final VoidCallback onReview;

  @override
  Widget build(BuildContext context) {
    final reporter = report['reporter'] as Map<String, dynamic>?;
    final username = reporter?['username']?.toString() ?? 'Unknown';
    final avatarUrl = reporter?['avatar_url']?.toString();
    final createdAt = report['created_at']?.toString();

    return Card(
      color: SparrowColors.surface,
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: SparrowColors.surfaceVariant,
          backgroundImage: avatarUrl == null || avatarUrl.isEmpty
              ? null
              : CachedNetworkImageProvider(avatarUrl),
          child: avatarUrl == null || avatarUrl.isEmpty
              ? Text(
                  username.isEmpty ? '?' : username[0].toUpperCase(),
                  style: const TextStyle(color: SparrowColors.textPrimary),
                )
              : null,
        ),
        title: Text(
          username,
          style: const TextStyle(
            color: SparrowColors.textPrimary,
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Reported ${report['target_type'] ?? 'content'} — '
              '${_reasonLabel(report['reason']?.toString() ?? '')}',
              style: const TextStyle(
                color: SparrowColors.textSecondary,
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
        trailing: IconButton(
          tooltip: 'Review report',
          icon: const Icon(Icons.gavel, color: SparrowColors.primary),
          onPressed: onReview,
        ),
      ),
    );
  }
}

class _FlagTile extends StatelessWidget {
  const _FlagTile({
    required this.flag,
    required this.isResolving,
    required this.onResolve,
  });

  final Map<String, dynamic> flag;
  final bool isResolving;
  final VoidCallback onResolve;

  @override
  Widget build(BuildContext context) {
    final createdAt = flag['created_at']?.toString();
    return Card(
      color: SparrowColors.surface,
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: const Icon(Icons.warning, color: SparrowColors.error),
        title: Text(
          'Flagged ${flag['target_type'] ?? 'content'}',
          style: const TextStyle(
            color: SparrowColors.textPrimary,
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Flag type: ${_flagTypeLabel(flag['flag_type']?.toString() ?? '')}',
              style: const TextStyle(
                color: SparrowColors.textSecondary,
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
        trailing: isResolving
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : IconButton(
                tooltip: 'Resolve flag',
                icon: const SparrowIcon('check', color: SparrowColors.success),
                onPressed: onResolve,
              ),
      ),
    );
  }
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

String _reasonLabel(String reason) {
  return switch (reason) {
    'spam' => 'Spam',
    'harassment' => 'Harassment or bullying',
    'hate_speech' => 'Hate speech',
    'violence' => 'Violence or physical harm',
    'nudity' => 'Nudity or sexual content',
    'copyright' => 'Copyright infringement',
    'self_harm' => 'Self-harm',
    'misinformation' => 'Misinformation',
    'impersonation' => 'Impersonation',
    'other' => 'Other',
    _ => reason.isEmpty ? 'Unknown reason' : reason,
  };
}

String _flagTypeLabel(String type) {
  return switch (type) {
    'spam' => 'Spam',
    'duplicate' => 'Duplicate content',
    'rapid_posting' => 'Rapid posting',
    'suspicious' => 'Suspicious activity',
    _ => type.isEmpty ? 'Unknown flag' : type,
  };
}
