import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/creator_analytics.dart';
import 'package:sparrow/presentation/screens/creator/creator_analytics_widgets.dart';
import 'package:sparrow/services/supabase_service.dart';

/// Creator overview computed from the signed-in user's Supabase activity.
class CreatorDashboardScreen extends StatefulWidget {
  const CreatorDashboardScreen({super.key});

  @override
  State<CreatorDashboardScreen> createState() => _CreatorDashboardScreenState();
}

class _CreatorDashboardScreenState extends State<CreatorDashboardScreen> {
  static const _periodDays = 7;

  CreatorAnalyticsSnapshot? _snapshot;
  Map<String, dynamic>? _profile;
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
    final since = until.subtract(const Duration(days: _periodDays));
    try {
      final results = await Future.wait<
          Object?>([
        SupabaseService().getCreatorAnalytics(since: since),
        SupabaseService().getProfile(user.id),
      ]);
      final data = results[0] as CreatorAnalyticsData;
      if (!mounted) return;
      setState(() {
        _snapshot = summarizeCreatorAnalytics(
          data,
          since: since,
          until: until,
        );
        _profile = results[1] as Map<String, dynamic>?;
        _isLoading = false;
      });
    } catch (error) {
      debugPrint('Creator dashboard load failed: $error');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your creator activity. '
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

  @override
  Widget build(BuildContext context) {
    final user = SupabaseService().currentUser;
    final requiresAuth = user == null || user.isAnonymous;
    final snapshot = _snapshot;

    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: const Text(
          'Creator Dashboard',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            tooltip: 'Open insights',
            icon: const Icon(Icons.analytics, color: SparrowColors.primary),
            onPressed: () => context.go(SparrowConstants.routeCreatorInsights),
          ),
        ],
      ),
      body: requiresAuth
          ? CreatorStateMessage(
              icon: Icons.workspace_premium,
              title: 'Creator tools require an account',
              message: 'Sign in to see your real content activity and followers.',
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
                      title: 'Analytics unavailable',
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
                              _buildWelcomeHeader(),
                              const SizedBox(height: 24),
                              _buildStats(snapshot),
                              const SizedBox(height: 24),
                              _buildQuickActions(),
                              const SizedBox(height: 24),
                              _buildRecentActivity(snapshot),
                              const SizedBox(height: 16),
                              const Text(
                                'Engagements count comments plus current flutter, rechirp, '
                                'and story-reaction rows timestamped in the last 7 days. '
                                'Deleted or changed interactions are not retained, so this '
                                'is not a complete historical event ledger. Story views count '
                                'unique viewer/story rows, not repeat views. Reach and '
                                'impressions are not shown because Sparrow does not collect '
                                'those events.',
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

  Widget _buildWelcomeHeader() {
    final displayName = _profile?['display_name']?.toString().trim();
    final username = _profile?['username']?.toString().trim();
    final name = displayName?.isNotEmpty == true
        ? displayName!
        : (username?.isNotEmpty == true ? '@$username' : 'Creator');

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Welcome back, $name',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: SparrowColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Your actual Supabase activity for the last 7 days.',
                style: TextStyle(
                  color: SparrowColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            color: SparrowColors.surfaceVariant,
            borderRadius:
                BorderRadius.circular(SparrowConstants.borderRadiusLarge),
          ),
          child: const Icon(
            Icons.person,
            color: SparrowColors.textSecondary,
            size: 28,
          ),
        ),
      ],
    );
  }

  Widget _buildStats(CreatorAnalyticsSnapshot snapshot) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('Overview'),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: CreatorStatCard(
                title: 'Published',
                value: snapshot.publishedCount,
                subtitle: 'Chirps, reels, and stories',
                icon: Icons.post_add,
                color: SparrowColors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: CreatorStatCard(
                title: 'Engagements',
                value: snapshot.engagementCount,
                subtitle: 'Interactions in this period',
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
                title: 'Story views',
                value: snapshot.storyViewCount,
                subtitle: 'Recorded in this period',
                icon: Icons.visibility_outlined,
                color: SparrowColors.secondary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: CreatorStatCard(
                title: 'Followers',
                value: snapshot.followerCount,
                subtitle: 'Current follower relationships',
                icon: Icons.people_outline,
                color: SparrowColors.success,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildQuickActions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('Quick Actions'),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _CreatorAction(
                icon: Icons.edit_outlined,
                title: 'Create Chirp',
                subtitle: 'Publish a new chirp',
                onTap: () => context.go(SparrowConstants.routeCreateChirp),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _CreatorAction(
                icon: Icons.play_circle_outline,
                title: 'Create Reel',
                subtitle: 'Publish a new reel',
                onTap: () => context.go(SparrowConstants.routeCreateReel),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _CreatorAction(
          icon: Icons.analytics_outlined,
          title: 'View Insights',
          subtitle: 'Choose a period and filter content activity',
          onTap: () => context.go(SparrowConstants.routeCreatorInsights),
        ),
      ],
    );
  }

  Widget _buildRecentActivity(CreatorAnalyticsSnapshot snapshot) {
    final recent = snapshot.items.take(5).toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const _SectionTitle('Content Activity'),
            TextButton(
              onPressed: () => context.go(SparrowConstants.routeCreatorInsights),
              child: const Text('View all'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (recent.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: Text(
                'No content activity in the last 7 days.',
                style: TextStyle(color: SparrowColors.textTertiary),
              ),
            ),
          )
        else
          for (final stats in recent) CreatorContentActivityRow(stats: stats),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: SparrowColors.textPrimary,
            fontWeight: FontWeight.w600,
          ),
    );
  }
}

class _CreatorAction extends StatelessWidget {
  const _CreatorAction({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SparrowColors.surfaceVariant,
      borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(icon, color: SparrowColors.primary, size: 25),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: SparrowColors.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: SparrowColors.textTertiary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
