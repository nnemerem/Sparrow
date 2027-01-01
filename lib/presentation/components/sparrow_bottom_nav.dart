import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/core/utils/guest_mode.dart';
import 'package:sparrow/services/supabase_service.dart';

/// Main social navigation shell.
///
/// The five destinations mirror the familiar mobile social layout: Home,
/// Search, Reels, Create and Profile. Direct messages remain available from
/// the Home header instead of occupying a bottom-navigation destination.
class SparrowBottomNav extends StatefulWidget {
  final StatefulNavigationShell navigationShell;

  const SparrowBottomNav({
    super.key,
    required this.navigationShell,
  });

  static void showCreateOptions(BuildContext context) {
    if (GuestMode.isGuestMode) {
      GuestMode.showAuthRequired(context, 'create posts or upload audio');
      return;
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => _CreateOptionsSheet(
        onCreateChirp: () {
          context.pop();
          context.go(SparrowConstants.routeCreateChirp);
        },
        onCreateReel: () {
          context.pop();
          context.go(SparrowConstants.routeCreateReel);
        },
        onCreateStory: () {
          context.pop();
          context.go(SparrowConstants.routeCreateStory);
        },
        onCreateAudio: () {
          context.pop();
          context.go(SparrowConstants.routeAudioStudio);
        },
      ),
    );
  }

  @override
  State<SparrowBottomNav> createState() => _SparrowBottomNavState();
}

class _SparrowBottomNavState extends State<SparrowBottomNav> {
  String? _avatarUrl;

  @override
  void initState() {
    super.initState();
    _loadAvatar();
  }

  Future<void> _loadAvatar() async {
    final userId = SupabaseService().currentUser?.id;
    if (userId == null) return;
    try {
      final profile = await SupabaseService().getProfile(userId);
      final avatarUrl = profile?['avatar_url'] as String?;
      if (mounted) setState(() => _avatarUrl = avatarUrl);
    } catch (_) {
      // The generic profile icon remains usable if the profile cannot load.
    }
  }

  void _onTabTap(int index) {
    if (index == 3) {
      SparrowBottomNav.showCreateOptions(context);
      return;
    }

    final currentIndex = _getCurrentBranchIndex();
    widget.navigationShell.goBranch(
      index,
      initialLocation: index == currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentIndex = _getCurrentBranchIndex();
    final iconColor = context.socialText;

    return Scaffold(
      backgroundColor: context.socialBackground,
      body: widget.navigationShell,
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: context.socialBackground,
          border: Border(
            top: BorderSide(color: context.socialBorder, width: 0.5),
          ),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: SparrowConstants.bottomNavHeight,
            child: Row(
              children: [
                _NavItem(
                  index: 0,
                  currentIndex: currentIndex,
                  label: 'Home',
                  iconAsset: 'assets/icons/social_home.svg',
                  activeIconAsset: 'assets/icons/social_home_filled.svg',
                  color: iconColor,
                  onTap: () => _onTabTap(0),
                ),
                _NavItem(
                  index: 1,
                  currentIndex: currentIndex,
                  label: 'Search and explore',
                  iconAsset: 'assets/icons/search.svg',
                  activeIconAsset: 'assets/icons/search_filled.svg',
                  color: iconColor,
                  onTap: () => _onTabTap(1),
                ),
                _NavItem(
                  index: 2,
                  currentIndex: currentIndex,
                  label: 'Reels',
                  iconAsset: 'assets/icons/reels.svg',
                  activeIconAsset: 'assets/icons/reels_filled.svg',
                  color: iconColor,
                  onTap: () => _onTabTap(2),
                ),
                Expanded(
                  child: Tooltip(
                    message: 'Create',
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => _onTabTap(3),
                        borderRadius: BorderRadius.circular(12),
                        child: Semantics(
                          button: true,
                          label: 'Create a Chirp, Reel, story, or audio upload',
                          child: Center(
                            child: SvgPicture.asset(
                              'assets/icons/create.svg',
                              width: 27,
                              height: 27,
                              colorFilter: ColorFilter.mode(
                                iconColor,
                                BlendMode.srcIn,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                _NavItem(
                  index: 4,
                  currentIndex: currentIndex,
                  label: 'Profile',
                  iconAsset: 'assets/icons/profile.svg',
                  activeIconAsset: 'assets/icons/profile_filled.svg',
                  avatarUrl: _avatarUrl,
                  color: iconColor,
                  onTap: () => _onTabTap(4),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  int _getCurrentBranchIndex() {
    // Use the shell's actual branch so nested Search, Notifications, Reels and
    // profile routes cannot leave the wrong destination highlighted.
    return widget.navigationShell.currentIndex;
  }
}

class _NavItem extends StatelessWidget {
  final int index;
  final int currentIndex;
  final String label;
  final String iconAsset;
  final String activeIconAsset;
  final String? avatarUrl;
  final Color color;
  final VoidCallback onTap;

  const _NavItem({
    required this.index,
    required this.currentIndex,
    required this.label,
    required this.iconAsset,
    required this.activeIconAsset,
    required this.color,
    required this.onTap,
    this.avatarUrl,
  });

  @override
  Widget build(BuildContext context) {
    final isActive = index == currentIndex;
    final hasAvatar = index == 4 && avatarUrl != null && avatarUrl!.isNotEmpty;

    return Expanded(
      child: Tooltip(
        message: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Semantics(
              button: true,
              selected: isActive,
              label: label,
              child: Center(
                child: AnimatedSwitcher(
                  duration: SparrowConstants.animationFast,
                  transitionBuilder: (child, animation) => ScaleTransition(
                    scale: animation,
                    child: child,
                  ),
                  child: hasAvatar
                      ? Container(
                          key: ValueKey('avatar-$isActive'),
                          width: 30,
                          height: 30,
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isActive ? color : Colors.transparent,
                              width: 1.5,
                            ),
                          ),
                          child: CircleAvatar(
                            backgroundColor: context.socialSurface,
                            backgroundImage: CachedNetworkImageProvider(avatarUrl!),
                          ),
                        )
                      : SvgPicture.asset(
                          isActive ? activeIconAsset : iconAsset,
                          key: ValueKey('${label}-$isActive'),
                          width: 26,
                          height: 26,
                          colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CreateOptionsSheet extends StatelessWidget {
  final VoidCallback onCreateChirp;
  final VoidCallback onCreateReel;
  final VoidCallback onCreateStory;
  final VoidCallback onCreateAudio;

  const _CreateOptionsSheet({
    required this.onCreateChirp,
    required this.onCreateReel,
    required this.onCreateStory,
    required this.onCreateAudio,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.socialBackground,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: context.socialBorder,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Create',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: context.socialText,
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 8),
              _CreateOption(
                iconAsset: 'assets/icons/grid_on.svg',
                iconBgColor: SparrowColors.primary,
                title: 'Chirp',
                subtitle: 'Share photos and videos',
                onTap: onCreateChirp,
              ),
              const Divider(height: 1),
              _CreateOption(
                iconAsset: 'assets/icons/reels.svg',
                iconBgColor: SparrowColors.tertiary,
                title: 'Reel',
                subtitle: 'Create short videos',
                onTap: onCreateReel,
              ),
              const Divider(height: 1),
              _CreateOption(
                iconAsset: 'assets/icons/plus_circle.svg',
                iconBgColor: SparrowColors.quaternary,
                title: 'Story',
                subtitle: 'Share moments that disappear',
                onTap: onCreateStory,
              ),
              const Divider(height: 1),
              _CreateOption(
                iconAsset: 'assets/icons/music.svg',
                iconBgColor: SparrowColors.primary,
                title: 'Audio Studio',
                subtitle: 'Upload, reuse, edit, and export sounds',
                onTap: onCreateAudio,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CreateOption extends StatelessWidget {
  final String iconAsset;
  final Color iconBgColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _CreateOption({
    required this.iconAsset,
    required this.iconBgColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: iconBgColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: SvgPicture.asset(
                    iconAsset,
                    width: 24,
                    height: 24,
                    colorFilter: ColorFilter.mode(
                      iconBgColor,
                      BlendMode.srcIn,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                            color: context.socialText,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: context.socialSecondaryText,
                          ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SvgPicture.asset(
                'assets/icons/chevron_right.svg',
                width: 20,
                height: 20,
                colorFilter: ColorFilter.mode(
                  context.socialSecondaryText,
                  BlendMode.srcIn,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
