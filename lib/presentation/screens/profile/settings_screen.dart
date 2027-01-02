import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/core/utils/guest_mode.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Map<String, dynamic>? _profile;
  bool _isLoading = true;
  bool _isPrivate = false;
  bool _isLoadingPrivate = false;
  bool _showActivity = true;
  bool _isLoadingActivity = false;
  bool _isModerator = false;

  @override
  void initState() {
    super.initState();
    _loadProfile();
    _loadPrivateStatus();
    _loadActivityStatus();
    _loadModeratorStatus();
  }

  Future<void> _loadModeratorStatus() async {
    try {
      final isModerator = await SupabaseService().isModerator();
      if (mounted) setState(() => _isModerator = isModerator);
    } catch (error) {
      // Fail closed: an unavailable role check must not expose staff links.
      debugPrint('Moderator status check failed: $error');
      if (mounted) setState(() => _isModerator = false);
    }
  }

  Future<void> _loadProfile() async {
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) return;

      final profile = await SupabaseService().getProfile(currentUserId);
      if (mounted) {
        setState(() {
          _profile = profile;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _loadPrivateStatus() async {
    try {
      final isPrivate = await SupabaseService().isPrivateAccount();
      if (mounted) {
        setState(() {
          _isPrivate = isPrivate;
          _isLoadingPrivate = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingPrivate = false);
    }
  }

  Future<void> _loadActivityStatus() async {
    try {
      final visible = await SupabaseService().fetchOwnActivityVisibility();
      if (mounted && visible != null) setState(() => _showActivity = visible);
    } catch (_) {
      // Keep the default (visible) when the setting cannot be read.
    }
  }

  Future<void> _toggleActivityStatus() async {
    final next = !_showActivity;
    setState(() => _isLoadingActivity = true);
    try {
      await SupabaseService().setActivityVisibility(next);
      if (mounted) {
        setState(() {
          _showActivity = next;
          _isLoadingActivity = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingActivity = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to update activity status'),
            backgroundColor: SparrowColors.error,
          ),
        );
      }
    }
  }

  Future<void> _togglePrivateAccount() async {
    setState(() => _isLoadingPrivate = true);
    try {
      final newValue = await SupabaseService().togglePrivateAccount(_isPrivate);
      if (mounted) {
        setState(() {
          _isPrivate = newValue;
          _isLoadingPrivate = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingPrivate = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to update privacy setting'),
            backgroundColor: SparrowColors.error,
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
        title: const Text('Settings', style: TextStyle(fontWeight: FontWeight.w600)),
      ),
      body: _isLoading
          ? Center(child: CircularProgressIndicator(color: SparrowColors.primary))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // Account & profile
                _buildSectionHeader('Account'),
                _SettingsTile(
                  iconAsset: 'assets/icons/person_outline.svg',
                  title: 'Edit Profile',
                  subtitle: _profile?['display_name'] != null
                      ? '@${_profile?['username']}'
                      : 'Change name, username, bio, photo',
                  onTap: () => context.go(SparrowConstants.routeEditProfile),
                ),
                _SettingsSwitchTile(
                  iconAsset: 'assets/icons/lock.svg',
                  title: 'Private Account',
                  subtitle: 'Only approved followers can see your chirps and reels',
                  value: _isPrivate,
                  loading: _isLoadingPrivate,
                  onChanged: (_) => _togglePrivateAccount(),
                ),
                _SettingsSwitchTile(
                  iconAsset: 'assets/icons/visibility.svg',
                  title: 'Activity Status',
                  subtitle: 'Let people see when you were last active',
                  value: _showActivity,
                  loading: _isLoadingActivity,
                  onChanged: (_) => _toggleActivityStatus(),
                ),
                _SettingsTile(
                  iconAsset: 'assets/icons/flag.svg',
                  title: 'Appeals',
                  subtitle: 'Submit an appeal and view moderator responses',
                  onTap: () => context.go(SparrowConstants.routeAppeals),
                ),

                const SizedBox(height: 24),
                // Privacy & Safety
                _buildSectionHeader('Privacy & Safety'),
                _SettingsTile(
                  iconAsset: 'assets/icons/block.svg',
                  title: 'Blocked Accounts',
                  subtitle: 'Accounts you have blocked',
                  onTap: () => context.go(SparrowConstants.routeBlockedAccounts),
                ),
                _SettingsTile(
                  iconAsset: 'assets/icons/heart_filled.svg',
                  title: 'Close Friends',
                  subtitle: 'Choose who can see your private stories',
                  onTap: () => context.go(SparrowConstants.routeCloseFriends),
                ),
                _SettingsTile(
                  iconAsset: 'assets/icons/star.svg',
                  title: 'Favorites',
                  subtitle: 'Prioritize posts from selected accounts',
                  onTap: () => context.go(SparrowConstants.routeFavorites),
                ),
                _SettingsTile(
                  iconAsset: 'assets/icons/person_remove.svg',
                  title: 'Restricted Accounts',
                  subtitle: 'Accounts you have restricted',
                  onTap: () => context.go(SparrowConstants.routeRestrictedAccounts),
                ),
                _SettingsTile(
                  iconAsset: 'assets/icons/person_add.svg',
                  title: 'Follow Requests',
                  subtitle: 'Review requests to follow your private account',
                  onTap: () => context.go(SparrowConstants.routeFollowRequests),
                ),
                _SettingsTile(
                  iconAsset: 'assets/icons/privacy.svg',
                  title: 'Hidden Words',
                  subtitle: 'Filter comments and messages containing certain words',
                  onTap: () => context.go(SparrowConstants.routeHiddenWords),
                ),
                _SettingsTile(
                  iconAsset: 'assets/icons/mute.svg',
                  title: 'Comment Filters',
                  subtitle: 'Control who can comment on your chirps and reels',
                  onTap: () => context.go(SparrowConstants.routeCommentFilters),
                ),

                if (_isModerator) ...[
                  const SizedBox(height: 24),
                  _buildSectionHeader('Moderation'),
                  _SettingsTile(
                    iconAsset: 'assets/icons/flag.svg',
                    title: 'Moderation Queue',
                    subtitle: 'Review pending reports and content flags',
                    onTap: () =>
                        context.go(SparrowConstants.routeModerationQueue),
                  ),
                ],

                const SizedBox(height: 24),
                // Creator Tools
                _buildSectionHeader('Creator Tools'),
                _SettingsTile(
                  iconAsset: 'assets/icons/info.svg',
                  title: 'Creator Dashboard',
                  subtitle: 'Real content activity, engagement, story views, and followers',
                  onTap: () => context.go(SparrowConstants.routeCreatorDashboard),
                ),

                const SizedBox(height: 24),
                // Preferences
                _buildSectionHeader('Preferences'),
                _SettingsTile(
                  iconAsset: 'assets/icons/color_palette.svg',
                  title: 'Preferences',
                  subtitle: 'Theme, data usage, content, language, accessibility, and push',
                  onTap: () => context.go(SparrowConstants.routeAppPreferences),
                ),
                _SettingsTile(
                  iconAsset: 'assets/icons/notification.svg',
                  title: 'Notification Preferences',
                  subtitle: 'Choose which notifications you receive',
                  onTap: () => context.go(SparrowConstants.routeNotificationPreferences),
                ),

                const SizedBox(height: 24),
                // App
                _buildSectionHeader('App'),
                _SettingsTile(
                  iconAsset: 'assets/icons/info.svg',
                  title: 'About',
                  subtitle: 'Version ${SparrowConstants.appVersion}',
                  onTap: () => _showAboutDialog(),
                ),

                const SizedBox(height: 32),
                // Switch to Real Account (Guest mode only)
                if (GuestMode.isGuestMode)
                  SizedBox(
                    width: double.infinity,
                    child: Semantics(
                      label: 'Switch to Real Account',
                      hint: 'Double tap to exit guest mode and sign in.',
                      button: true,
                      child: OutlinedButton.icon(
                        onPressed: () {
                          GuestMode.exitGuestMode(context);
                        },
                        icon: SvgPicture.asset('assets/icons/person_add.svg', width: 20, height: 20, colorFilter: ColorFilter.mode(SparrowColors.primary, BlendMode.srcIn)),
                        label: const Text(
                          'Switch to Real Account',
                          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: SparrowColors.primary,
                          side: BorderSide(color: SparrowColors.primary, width: 1),
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
                          ),
                        ),
                      ),
                    ),
                  ),
                // Log out button
                if (!GuestMode.isGuestMode)
                  SizedBox(
                    width: double.infinity,
                    child: Semantics(
                      label: 'Log Out',
                      hint: 'Double tap to sign out of your account.',
                      button: true,
                      child: OutlinedButton(
                        onPressed: _showLogoutConfirmation,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: SparrowColors.error,
                          side: BorderSide(color: SparrowColors.error, width: 1),
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
                          ),
                        ),
                        child: const Text(
                          'Log Out',
                          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                        ),
                      ),
                    ),
                  ),
              ],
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
        ),
      ),
    );
  }

  void _showAboutDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusXLarge),
        ),
        title: ShaderMask(
          shaderCallback: (bounds) => LinearGradient(
            colors: SparrowColors.brandGradient,
          ).createShader(bounds),
          child: Text(
            SparrowConstants.appName,
            style: const TextStyle(
              fontSize: 36,
              fontWeight: FontWeight.w400,
              color: Colors.white,
            ),
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Version ${SparrowConstants.appVersion}',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SparrowColors.textSecondary,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Your Visual Social World',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: SparrowColors.surfaceVariant,
                borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusLarge),
              ),
              child: Column(
                children: [
                  Text(
                    'Built with Flutter & Supabase',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: SparrowColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '© 2024 Sparrow. All rights reserved.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: SparrowColors.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              context.go(SparrowConstants.routeLegalPolicies);
            },
            child: const Text('Legal'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _showLogoutConfirmation() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusXLarge),
        ),
        title: const Text('Log Out?'),
        content: const Text('Are you sure you want to log out of your account?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(context);
              await SupabaseService().signOut();
              if (mounted) {
                context.go(SparrowConstants.routeLogin);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: SparrowColors.error,
            ),
            child: const Text('Log Out'),
          ),
        ],
      ),
    );
  }
}

/// Settings row with an icon, title, subtitle, and chevron.
class _SettingsTile extends StatelessWidget {
  final String iconAsset;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _SettingsTile({
    required this.iconAsset,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Semantics(
        container: true,
        label: '$title. $subtitle',
        hint: 'Double tap to $title.',
        button: true,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: SparrowColors.divider, width: 0.5),
              ),
            ),
            child: Row(
              children: [
                SvgPicture.asset(
                  iconAsset,
                  width: 24,
                  height: 24,
                  colorFilter: ColorFilter.mode(
                    SparrowColors.textSecondary,
                    BlendMode.srcIn,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: SparrowColors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                SvgPicture.asset(
                  'assets/icons/chevron_right.svg',
                  width: 20,
                  height: 20,
                  colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Settings row with a switch (e.g. Private Account toggle).
class _SettingsSwitchTile extends StatelessWidget {
  final String iconAsset;
  final String title;
  final String subtitle;
  final bool value;
  final bool loading;
  final ValueChanged<bool> onChanged;

  const _SettingsSwitchTile({
    required this.iconAsset,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.loading,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Semantics(
        container: true,
        label: '$title. $subtitle. Switch is currently ${value ? 'on' : 'off'}.',
        hint: loading ? 'Switch is updating.' : 'Double tap to toggle $title.',
        button: true,
        child: InkWell(
          onTap: loading ? null : () => onChanged(!value),
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: SparrowColors.divider, width: 0.5),
              ),
            ),
            child: Row(
              children: [
                SvgPicture.asset(
                  iconAsset,
                  width: 24,
                  height: 24,
                  colorFilter: ColorFilter.mode(SparrowColors.textSecondary, BlendMode.srcIn),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: SparrowColors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (loading)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(SparrowColors.textSecondary),
                    ),
                  )
                else
                  Switch(
                    value: value,
                    onChanged: loading ? null : onChanged,
                    activeColor: SparrowColors.primary,
                    activeTrackColor: SparrowColors.primary.withValues(alpha: 0.3),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
