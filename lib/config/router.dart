import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:sparrow/core/utils/guest_mode.dart';
import 'package:sparrow/core/utils/deep_link_router.dart';
import 'package:sparrow/presentation/screens/auth/login_screen.dart';
import 'package:sparrow/presentation/screens/auth/register_screen.dart';
import 'package:sparrow/presentation/screens/auth/verify_email_screen.dart';
import 'package:sparrow/presentation/screens/auth/splash_screen.dart';
import 'package:sparrow/presentation/screens/feed/feed_screen.dart';
import 'package:sparrow/presentation/screens/reels/reels_screen.dart';
import 'package:sparrow/presentation/screens/explore/explore_screen.dart';
import 'package:sparrow/presentation/screens/dms/dms_list_screen.dart';
import 'package:sparrow/presentation/screens/profile/profile_screen.dart';
import 'package:sparrow/presentation/screens/create/create_chirp_screen.dart';
import 'package:sparrow/presentation/screens/create/create_reel_screen.dart';
import 'package:sparrow/presentation/screens/create/create_story_screen.dart';
import 'package:sparrow/presentation/screens/audio/audio_studio_screen.dart';
import 'package:sparrow/presentation/screens/chirp/chirp_detail_screen.dart';
import 'package:sparrow/presentation/screens/reels/reel_detail_screen.dart';
import 'package:sparrow/presentation/screens/profile/user_profile_screen.dart';
import 'package:sparrow/presentation/screens/chat/chat_screen.dart';
import 'package:sparrow/presentation/screens/search/search_screen.dart';
import 'package:sparrow/presentation/screens/search/search_result_screen.dart';
import 'package:sparrow/core/utils/search_results.dart';
import 'package:sparrow/presentation/screens/profile/hidden_words_screen.dart';
import 'package:sparrow/presentation/screens/profile/comment_filters_screen.dart';
import 'package:sparrow/presentation/screens/profile/app_preferences_screen.dart';
import 'package:sparrow/presentation/screens/profile/typing_indicator_settings_screen.dart';
import 'package:sparrow/presentation/screens/profile/story_viewers_screen.dart';
import 'package:sparrow/presentation/screens/moderation/report_screen.dart';
import 'package:sparrow/presentation/screens/moderation/appeals_screen.dart';
import 'package:sparrow/presentation/screens/moderation/moderation_queue_screen.dart';
import 'package:sparrow/presentation/screens/creator/creator_dashboard_screen.dart';
import 'package:sparrow/presentation/screens/creator/creator_insights_screen.dart';
import 'package:sparrow/presentation/screens/profile/legal_policies_screen.dart';
import 'package:sparrow/presentation/screens/profile/legal_policy_detail_screen.dart';
import 'package:sparrow/presentation/screens/notifications/notifications_screen.dart';
import 'package:sparrow/presentation/screens/profile/settings_screen.dart';
import 'package:sparrow/presentation/screens/profile/edit_profile_screen.dart';
import 'package:sparrow/presentation/screens/profile/blocked_accounts_screen.dart';
import 'package:sparrow/presentation/screens/profile/restricted_accounts_screen.dart';
import 'package:sparrow/presentation/screens/profile/follow_requests_screen.dart';
import 'package:sparrow/presentation/screens/profile/close_friends_screen.dart';
import 'package:sparrow/presentation/screens/profile/favorite_accounts_screen.dart';
import 'package:sparrow/presentation/screens/notifications/notification_preferences_screen.dart';
import 'package:sparrow/presentation/components/sparrow_bottom_nav.dart';
import 'package:sparrow/config/constants.dart';

final RouteObserver<ModalRoute<void>> routeObserver = RouteObserver<ModalRoute<void>>();

final GoRouter appRouter = GoRouter(
  initialLocation: SparrowConstants.routeSplash,
  redirect: _redirect,
  observers: [routeObserver],
  routes: [
    // Auth routes (no bottom nav)
    GoRoute(
      path: SparrowConstants.routeSplash,
      name: 'splash',
      builder: (context, state) => const SplashScreen(),
    ),
    GoRoute(
      path: SparrowConstants.routeLogin,
      name: 'login',
      builder: (context, state) => const LoginScreen(),
    ),
    GoRoute(
      path: SparrowConstants.routeRegister,
      name: 'register',
      builder: (context, state) => const RegisterScreen(),
    ),
    GoRoute(
      path: SparrowConstants.routeVerifyEmail,
      name: 'verify-email',
      builder: (context, state) => VerifyEmailScreen(
        email: state.extra as String? ?? '',
      ),
    ),

    // Main shell with bottom navigation
    StatefulShellRoute.indexedStack(
      builder: (context, state, navigationShell) {
        return SparrowBottomNav(navigationShell: navigationShell);
      },
      branches: [
        // Feed branch (Home)
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: SparrowConstants.routeFeed,
              name: 'feed',
              builder: (context, state) => const FeedScreen(),
              routes: [
                GoRoute(
                  path: 'chirp/:chirpId',
                  name: 'chirp-detail',
                  builder: (context, state) => ChirpDetailScreen(
                    chirpId: state.pathParameters['chirpId']!,
                  ),
                ),
              ],
            ),
            GoRoute(
              path: SparrowConstants.routeNotifications,
              name: 'notifications',
              builder: (context, state) => const NotificationsScreen(),
            ),
            GoRoute(
              path: SparrowConstants.routeUserProfile,
              name: 'public-user-profile',
              builder: (context, state) => UserProfileScreen(
                username: state.pathParameters['username']!,
              ),
            ),
          ],
        ),

        // Explore branch. Search stays in the shell so the bottom navigation
        // remains visible, matching the main social navigation behavior.
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: SparrowConstants.routeExplore,
              name: 'explore',
              builder: (context, state) => const ExploreScreen(),
            ),
            GoRoute(
              path: SparrowConstants.routeSearch,
              name: 'search',
              builder: (context, state) => SearchScreen(
                initialQuery: state.uri.queryParameters['q'] ?? '',
              ),
              // Dedicated result destinations. They stay nested under /search
              // so guest browsing, deep links and the bottom navigation shell
              // all treat them like the search screen itself.
              routes: [
                GoRoute(
                  path: SparrowConstants.searchHashtagRoute,
                  name: 'search-hashtag',
                  builder: (context, state) => SearchResultScreen(
                    kind: SearchResultKind.hashtag,
                    value: state.pathParameters['tag'] ?? '',
                  ),
                ),
                GoRoute(
                  path: SparrowConstants.searchLocationRoute,
                  name: 'search-location',
                  builder: (context, state) => SearchResultScreen(
                    kind: SearchResultKind.location,
                    value: state.pathParameters['name'] ?? '',
                  ),
                ),
                GoRoute(
                  path: SparrowConstants.searchAudioRoute,
                  name: 'search-audio',
                  builder: (context, state) => SearchResultScreen(
                    kind: SearchResultKind.audio,
                    value: state.pathParameters['audioId'] ?? '',
                  ),
                ),
              ],
            ),
          ],
        ),

        // Reels branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: SparrowConstants.routeReels,
              name: 'reels',
              builder: (context, state) => const ReelsScreen(),
              routes: [
                GoRoute(
                  path: 'reel/:reelId',
                  name: 'reel-detail',
                  builder: (context, state) => ReelDetailScreen(
                    reelId: state.pathParameters['reelId']!,
                  ),
                ),
              ],
            ),
          ],
        ),

        // DMs branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: SparrowConstants.routeDms,
              name: 'dms',
              builder: (context, state) => const DmsListScreen(),
              routes: [
                GoRoute(
                  path: 'chat/:conversationId',
                  name: 'chat',
                  builder: (context, state) => ChatScreen(
                    conversationId: state.pathParameters['conversationId']!,
                  ),
                ),
              ],
            ),
          ],
        ),

        // Profile branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: SparrowConstants.routeProfile,
              name: 'profile',
              builder: (context, state) => const ProfileScreen(),
              routes: [
                GoRoute(
                  path: 'user/:username',
                  name: 'user-profile',
                  builder: (context, state) => UserProfileScreen(
                    username: state.pathParameters['username']!,
                  ),
                ),
                GoRoute(
                  path: 'settings',
                  name: 'settings',
                  builder: (context, state) => const SettingsScreen(),
                ),
                GoRoute(
                  path: 'edit-profile',
                  name: 'edit-profile',
                  builder: (context, state) => const EditProfileScreen(),
                ),
                GoRoute(
                  path: 'blocked-accounts',
                  name: 'blocked-accounts',
                  builder: (context, state) => const BlockedAccountsScreen(),
                ),
                GoRoute(
                  path: 'restricted-accounts',
                  name: 'restricted-accounts',
                  builder: (context, state) => const RestrictedAccountsScreen(),
                ),
                GoRoute(
                  path: 'follow-requests',
                  name: 'follow-requests',
                  builder: (context, state) => const FollowRequestsScreen(),
                ),
                GoRoute(
                  path: 'close-friends',
                  name: 'close-friends',
                  builder: (context, state) => const CloseFriendsScreen(),
                ),
                GoRoute(
                  path: 'favorites',
                  name: 'favorites',
                  builder: (context, state) => const FavoriteAccountsScreen(),
                ),
                GoRoute(
                  path: 'notification-preferences',
                  name: 'notification-preferences',
                  builder: (context, state) =>
                      const NotificationPreferencesScreen(),
                ),
                GoRoute(
                  path: 'hidden-words',
                  name: 'hidden-words',
                  builder: (context, state) => const HiddenWordsScreen(),
                ),
                GoRoute(
                  path: 'comment-filters',
                  name: 'comment-filters',
                  builder: (context, state) => const CommentFiltersScreen(),
                ),
                GoRoute(
                  path: 'preferences',
                  name: 'app-preferences',
                  builder: (context, state) => const AppPreferencesScreen(),
                ),
                GoRoute(
                  path: 'typing-indicator',
                  name: 'typing-indicator',
                  builder: (context, state) => const TypingIndicatorSettingsScreen(),
                ),
                GoRoute(
                  path: 'story-viewers/:storyId',
                  name: 'story-viewers',
                  builder: (context, state) => StoryViewersScreen(
                    storyId: state.pathParameters['storyId']!,
                  ),
                ),
                GoRoute(
                  path: 'appeals',
                  name: 'appeals',
                  builder: (context, state) => const AppealsScreen(),
                ),
                GoRoute(
                  path: 'creator/dashboard',
                  name: 'creator-dashboard',
                  builder: (context, state) => const CreatorDashboardScreen(),
                ),
                GoRoute(
                  path: 'creator/insights',
                  name: 'creator-insights',
                  builder: (context, state) => const CreatorInsightsScreen(),
                ),
                GoRoute(
                  path: 'report/:targetType/:targetId',
                  name: 'profile-report',
                  builder: (context, state) => ReportScreen(
                    targetType: state.pathParameters['targetType']!,
                    targetId: state.pathParameters['targetId']!,
                  ),
                ),
                GoRoute(
                  path: 'legal',
                  name: 'legal-policies',
                  builder: (context, state) => const LegalPoliciesScreen(),
                ),
                GoRoute(
                  path: 'legal/:policy',
                  name: 'legal-policy',
                  builder: (context, state) => LegalPolicyDetailScreen(
                    policyKey: state.pathParameters['policy']!,
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    ),

    // Create routes (modal/full screen, no bottom nav)
    GoRoute(
      path: SparrowConstants.routeCreateChirp,
      name: 'create-chirp',
      builder: (context, state) => const CreateChirpScreen(),
    ),
    GoRoute(
      path: SparrowConstants.routeCreateReel,
      name: 'create-reel',
      builder: (context, state) => const CreateReelScreen(),
    ),
    GoRoute(
      path: SparrowConstants.routeCreateStory,
      name: 'create-story',
      builder: (context, state) => const CreateStoryScreen(),
    ),
    GoRoute(
      path: SparrowConstants.routeAudioStudio,
      name: 'audio-studio',
      builder: (context, state) => AudioStudioScreen(
        pickerMode: state.uri.queryParameters['select'] == 'true',
      ),
    ),

    // Report route (top-level, accessible from anywhere)
    GoRoute(
      path: SparrowConstants.routeReport,
      name: 'report',
      builder: (context, state) => ReportScreen(
        targetType: state.pathParameters['targetType']!,
        targetId: state.pathParameters['targetId']!,
      ),
    ),

    // Moderation queue (staff)
    GoRoute(
      path: SparrowConstants.routeModerationQueue,
      name: 'moderation-queue',
      builder: (context, state) => const ModerationQueueScreen(),
    ),

  ],
);

String? _redirect(BuildContext context, GoRouterState state) {
  final deepLinkRoute = normalizeSparrowDeepLink(state.uri);
  if (deepLinkRoute != null) return deepLinkRoute;

  final session = Supabase.instance.client.auth.currentSession;
  final isLoggedIn = session != null && !session.user.isAnonymous;
  final isGuest = GuestMode.isGuestMode;
  final path = state.uri.path;

  bool isWithin(String root) => path == root || path.startsWith('$root/');
  bool isExact(String route) => path == route;

  // Public profile paths contain a real username, not the router's :username
  // placeholder. Both the top-level and nested profile routes remain viewable.
  final isPublicProfile = RegExp(r'^/user/[^/]+/?$').hasMatch(path) ||
      RegExp(r'^/profile/user/[^/]+/?$').hasMatch(path);
  const guestBrowseRoots = [
    SparrowConstants.routeFeed,
    SparrowConstants.routeReels,
    SparrowConstants.routeExplore,
    SparrowConstants.routeSearch,
  ];
  final isGuestAllowed = isPublicProfile ||
      guestBrowseRoots.any(isWithin);

  const authRoutes = [
    SparrowConstants.routeLogin,
    SparrowConstants.routeRegister,
  ];
  const alwaysAllowedRoutes = [
    SparrowConstants.routeSplash,
    SparrowConstants.routeVerifyEmail,
  ];

  if (path.isEmpty || path == SparrowConstants.routeHome) {
    return (isLoggedIn || isGuest)
        ? SparrowConstants.routeFeed
        : SparrowConstants.routeLogin;
  }

  if ((isLoggedIn || isGuest) && authRoutes.any(isExact)) {
    return SparrowConstants.routeFeed;
  }

  if (isGuestAllowed || alwaysAllowedRoutes.any(isExact)) return null;

  // Protected and unknown routes fail closed. This includes Create, DMs,
  // own-profile/settings, story viewers, reports, and moderation pages.
  if (!isLoggedIn) return SparrowConstants.routeLogin;
  return null;
}
