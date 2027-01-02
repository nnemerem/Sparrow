import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/creator_analytics.dart';
import 'package:sparrow/presentation/screens/creator/creator_analytics_widgets.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// Period and content-type insights computed from real Supabase events.
class CreatorInsightsScreen extends StatefulWidget {
  const CreatorInsightsScreen({super.key});

  @override
  State<CreatorInsightsScreen> createState() => _CreatorInsightsScreenState();
}

class _CreatorInsightsScreenState extends State<CreatorInsightsScreen> {
  int _periodDays = 7;
  CreatorContentType? _contentType;
  CreatorAnalyticsSnapshot? _snapshot;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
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

    final until = DateTime.now().toUtc();
    final since = until.subtract(Duration(days: _periodDays));
    try {
      final data = await SupabaseService().getCreatorAnalytics(since: since);
      if (!mounted) return;
      setState(() {
        _snapshot = summarizeCreatorAnalytics(
          data,
          since: since,
          until: until,
        );
        _isLoading = false;
      });
    } catch (error) {
      debugPrint('Creator insights load failed: $error');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your insights. '
            'Check your connection and try again.';
        _isLoading = false;
      });
    }
  }

  Future<void> _openSignIn() async {
    final user = SupabaseService().currentUser;
    if (user?.isAnonymous ?? false) {
      await SupabaseService().signOut();
    }
    if (mounted) context.go(SparrowConstants.routeLogin);
  }

  void _leave() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(SparrowConstants.routeCreatorDashboard);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = SupabaseService().currentUser;
    final requiresAuth = user == null || user.isAnonymous;
    final snapshot = _snapshot;

    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back',
          icon: const SparrowIcon('arrow_back'),
          onPressed: _leave,
        ),
        title: const Text(
          'Insights',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      body: requiresAuth
          ? CreatorStateMessage(
              icon: Icons.analytics_outlined,
              title: 'Insights require an account',
              message: 'Sign in to see your actual content activity.',
              actionLabel: 'Sign In',
              onAction: _openSignIn,
            )
          : _isLoading
              ? const Center(
                  child: CircularProgressIndicator(color: SparrowColors.primary),
                )
              : _error != null
                  ? CreatorStateMessage(
                      icon: Icons.cloud_off_outlined,
                      title: 'Insights unavailable',
                      message: _error!,
                      actionLabel: 'Retry',
                      onAction: _load,
                    )
                  : snapshot == null
                      ? const SizedBox.shrink()
                      : RefreshIndicator(
                          onRefresh: _load,
                          color: SparrowColors.primary,
                          backgroundColor: SparrowColors.surface,
                          child: ListView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.all(16),
                            children: [
                              CreatorPeriodSelector(
                                days: _periodDays,
                                onChanged: (days) {
                                  if (days == _periodDays) return;
                                  setState(() => _periodDays = days);
                                  _load();
                                },
                              ),
                              const SizedBox(height: 20),
                              _buildKeyMetrics(snapshot),
                              const SizedBox(height: 24),
                              _buildFollowerSummary(snapshot),
                              const SizedBox(height: 24),
                              _buildContentTypeFilter(),
                              const SizedBox(height: 12),
                              _buildContentActivity(snapshot),
                              const SizedBox(height: 16),
                              const Text(
                                'Counts use rows timestamped during the selected period. '
                                'Content published earlier appears when it has recorded '
                                'activity in this period. Likes, rechirps, follows, and story '
                                'reactions are mutable current rows, not a complete historical '
                                'event ledger. Story views count unique viewer/story rows, not '
                                'repeat views. No reach, impression, demographic, or '
                                'posting-time values are inferred.',
                                style: TextStyle(
                                  color: SparrowColors.textTertiary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
    );
  }

  Widget _buildKeyMetrics(CreatorAnalyticsSnapshot snapshot) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Last $_periodDays days',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: SparrowColors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: CreatorStatCard(
                title: 'Published',
                value: snapshot.publishedCount,
                subtitle: 'Content created in this period',
                icon: Icons.post_add,
                color: SparrowColors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: CreatorStatCard(
                title: 'Engagements',
                value: snapshot.engagementCount,
                subtitle: '${snapshot.storyReactionCount} story reactions included',
                icon: Icons.favorite_outline,
                color: SparrowColors.error,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: CreatorStatCard(
                title: 'Flutters',
                value: snapshot.likeCount,
                subtitle: 'Chirp and reel likes',
                icon: Icons.flutter_dash,
                color: SparrowColors.secondary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: CreatorStatCard(
                title: 'Comments',
                value: snapshot.commentCount,
                subtitle: 'Chirp and reel comments',
                icon: Icons.comment_outlined,
                color: SparrowColors.success,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: CreatorStatCard(
                title: 'Rechirps',
                value: snapshot.rechirpCount,
                subtitle: 'Chirp and reel reposts',
                icon: Icons.repeat,
                color: SparrowColors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: CreatorStatCard(
                title: 'Story views',
                value: snapshot.storyViewCount,
                subtitle: 'Unique current view rows in period',
                icon: Icons.visibility_outlined,
                color: SparrowColors.secondary,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildFollowerSummary(CreatorAnalyticsSnapshot snapshot) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SparrowColors.surface,
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
        border: Border.all(color: SparrowColors.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Followers',
            style: TextStyle(
              color: SparrowColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '${snapshot.followerCount} current • '
            '${snapshot.newCurrentFollowerCount} started in this period',
            style: const TextStyle(
              color: SparrowColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'The period count includes current follower relationships created '
            ' during this period. Unfollows delete their rows, so Sparrow cannot '
            'reconstruct a complete historical gain/loss chart.',
            style: TextStyle(
              color: SparrowColors.textTertiary,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContentTypeFilter() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ChoiceChip(
          label: const Text('All'),
          selected: _contentType == null,
          onSelected: (_) => setState(() => _contentType = null),
        ),
        for (final type in CreatorContentType.values)
          ChoiceChip(
            label: Text('${type.label}s'),
            selected: _contentType == type,
            onSelected: (_) => setState(() => _contentType = type),
          ),
      ],
    );
  }

  Widget _buildContentActivity(CreatorAnalyticsSnapshot snapshot) {
    final items = snapshot.items.where((stats) {
      final filter = _contentType;
      return filter == null || stats.content.type == filter;
    }).toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Content Activity (${items.length})',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: SparrowColors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
        ),
        const SizedBox(height: 12),
        if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: Text(
                'No matching content activity in this period.',
                style: TextStyle(color: SparrowColors.textTertiary),
              ),
            ),
          )
        else
          for (final stats in items) CreatorContentActivityRow(stats: stats),
      ],
    );
  }
}
