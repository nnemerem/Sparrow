class SparrowConstants {
  // App info
  static const String appName = 'Sparrow';
  static const String appVersion = '1.0.0';
  static const String appBundleId = 'com.n.o_group.sparrow';

  // These must be const so String.fromEnvironment is evaluated by the
  // compiler and the --dart-define values are embedded in the release binary.
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://your-project.supabase.co',
  );

  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'your-anon-key-here',
  );

  // HTTPS origin of the always-on private Node/FFmpeg service. No R2 or
  // service-role credential is ever embedded in the Flutter application.
  static const String audioApiUrl = String.fromEnvironment('AUDIO_API_URL');

  // Route names
  static const String routeSplash = '/splash';
  static const String routeLogin = '/login';
  static const String routeRegister = '/register';
  static const String routeVerifyEmail = '/verify-email';
  static const String routeHome = '/';
  static const String routeFeed = '/feed';
  static const String routeReels = '/reels';
  static const String routeExplore = '/explore';
  static const String routeDms = '/dms';
  static const String routeProfile = '/profile';
  static const String routeCreateChirp = '/create/chirp';
  static const String routeCreateReel = '/create/reel';
  static const String routeCreateStory = '/create/story';
  static const String routeAudioStudio = '/audio/studio';
  static const String routeAudioSettings = '/audio/settings';
  static const String routeChirpDetail = '/chirp/:id';
  static const String routeReelDetail = '/reel/:id';
  static const String routeUserProfile = '/user/:username';
  static const String routeChat = '/chat/:id';
  static const String routeSearch = '/search';
  // Search result destinations, nested under /search so guest browsing and
  // the bottom navigation shell both keep working for them.
  static const String searchHashtagRoute = 'hashtag/:tag';
  static const String searchLocationRoute = 'location/:name';
  static const String searchAudioRoute = 'audio/:audioId';
  static const String routeSettings = '/profile/settings';
  static const String routeEditProfile = '/profile/edit-profile';
  static const String routeNotifications = '/notifications';
  static const String routeBlockedAccounts = '/profile/blocked-accounts';
  static const String routeRestrictedAccounts = '/profile/restricted-accounts';
  static const String routeFollowRequests = '/profile/follow-requests';
  static const String routeNotificationPreferences =
      '/profile/notification-preferences';
  static const String routeHiddenWords = '/profile/hidden-words';
  static const String routeCommentFilters = '/profile/comment-filters';
  static const String routeAppPreferences = '/profile/preferences';
  static const String routeTypingIndicator = '/profile/typing-indicator';

  // Legal routes (Settings → About → Legal)
  static const String routeLegalPolicies = '/profile/legal';
  static const String routeLegalPolicy = '/profile/legal/:policy';
  static const String routeStoryViewers = '/profile/story-viewers/:storyId';

  // Moderation routes
  static const String routeReport = '/report/:targetType/:targetId';
  static const String routeAppeals = '/profile/appeals';
  static const String routeModerationQueue = '/moderation/queue';

  // Storage buckets
  static const String bucketAvatars = 'avatars';
  static const String bucketChirps = 'posts';
  static const String bucketReels = 'reels';
  static const String bucketStories = 'stories';
  static const String bucketChat = 'chat';

  // Database tables
  static const String tableProfiles = 'profiles';
  static const String tableProfilePrivate = 'profile_private';
  static const String tablePostFeedback = 'post_feedback';
  static const String tableSearchIntentEvents = 'search_intent_events';
  static const String tableChirps = 'posts';
  static const String tableReels = 'reels';
  static const String tableStories = 'stories';
  static const String tableStoryReactions = 'story_reactions';
  static const String tableStoryPollVotes = 'story_poll_votes';
  static const String tableStoryQuestionResponses = 'story_question_responses';
  static const String tableProfileReviews = 'profile_reviews';
  static const String tableProfileReviewHelpfulVotes = 'profile_review_helpful_votes';
  static const String tableFollows = 'follows';
  static const String tableFollowRequests = 'follow_requests';
  static const String tableCloseFriends = 'close_friends';
  static const String tableFavoriteAccounts = 'favorite_accounts';
  static const String routeFavorites = '/profile/favorites';
  static const String routeCloseFriends = '/profile/close-friends';
  static const String tableChirpComments = 'post_comments';
  static const String tableReelComments = 'reel_comments';
  static const String tableMessages = 'messages';
  static const String tableConversations = 'conversations';
  static const String tableConversationParticipants = 'conversation_participants';
  static const String tableSavedChirps = 'saved_posts';
  static const String tableNotifications = 'notifications';
  static const String tableStoryViews = 'story_views';
  static const String tableSavedCollections = 'saved_collections';
  static const String tableSavedCollectionItems = 'saved_collection_items';
  static const String tableChirpCommentFlutters = 'post_comment_likes';
  static const String tableReelCommentFlutters = 'reel_comment_likes';
  static const String tableChirpCommentReactions = 'post_comment_reactions';
  static const String tableReelCommentReactions = 'reel_comment_reactions';
  static const String tableChirpRechirps = 'post_reposts';
  static const String tableReelRechirps = 'reel_reposts';
  static const String tableBlockedAccounts = 'blocked_accounts';
  static const String tableRestrictedAccounts = 'restricted_accounts';
  static const String tableHiddenWords = 'hidden_words';
  static const String tableCommentFilters = 'comment_filters';
  static const String tableMessageReactions = 'message_reactions';
  static const String tableTypingIndicators = 'typing_indicators';
  static const String tableCommentTypingIndicators = 'comment_typing_indicators';
  static const String tableReports = 'reports';
  static const String tableAppeals = 'appeals';
  static const String tableContentFlags = 'content_flags';
  static const String tableAudioAssets = 'audio_assets';
  static const String tableAudioReports = 'audio_reports';
  static const String tableAudioRenderJobs = 'audio_render_jobs';

  // Chirp types
  static const String chirpTypeImage = 'image';
  static const String chirpTypeCarousel = 'carousel';
  static const String chirpTypeVideo = 'video';

  // Reel settings. Longer sources may be trimmed, but published output and
  // the private FFmpeg route independently enforce the 90-second limit.
  static const int maxReelDurationSeconds = 90;
  static const int maxReelSourceDurationSeconds = 600;
  static const int maxStoryDurationSeconds = 15;

  // Pagination
  static const int defaultPageSize = 20;
  static const int maxPageSize = 50;

  // UI constants
  static const double storyRingSize = 68;
  static const double storyRingStrokeWidth = 2;
  static const double avatarSizeSmall = 32;
  static const double avatarSizeMedium = 32;
  static const double avatarSizeLarge = 80;
  static const double avatarSizeXLarge = 120;
  static const double bottomNavHeight = 52;
  static const double topNavHeight = 52;
  static const double maxContentWidth = 470;
  static const double borderRadiusSmall = 8;
  static const double borderRadiusMedium = 12;
  static const double borderRadiusLarge = 16;
  static const double borderRadiusXLarge = 20;
  static const double borderRadiusFull = 999;

  // Animation durations
  static const Duration animationFast = Duration(milliseconds: 150);
  static const Duration animationNormal = Duration(milliseconds: 250);
  static const Duration animationSlow = Duration(milliseconds: 350);

  // Regex patterns
  static final RegExp usernameRegex = RegExp(r'^[a-zA-Z0-9._]{1,30}$');
  static final RegExp emailRegex = RegExp(r'^[\w.+-]+@([\w-]+\.)+[\w-]{2,}$');
  static final RegExp hashtagRegex = RegExp(r'#(\w+)');
  static final RegExp mentionRegex = RegExp(r'@(\w+)');

  // Feature flags
  static const bool enableReels = true;
  static const bool enableStories = true;
  static const bool enableDms = true;
  static const bool enableSearch = true;
  static const bool enableSaveChirps = true;

  // Creator tools routes
  static const String routeCreatorDashboard = '/profile/creator/dashboard';
  static const String routeCreatorInsights = '/profile/creator/insights';
}