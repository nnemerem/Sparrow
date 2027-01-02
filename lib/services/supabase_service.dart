import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/utils/relation_count.dart';
import 'package:sparrow/core/utils/creator_analytics.dart';
import 'package:sparrow/core/utils/user_like_filter.dart';
import 'package:sparrow/core/utils/for_you_post_mapper.dart';
import 'package:sparrow/core/utils/media_upload.dart';
import 'package:sparrow/core/utils/group_conversation.dart';
import 'package:sparrow/services/media_service.dart';
import 'package:sparrow/core/services/app_preferences_service.dart';

/// Raised when the app is built without valid Supabase configuration
/// (missing/placeholder SUPABASE_URL or SUPABASE_ANON_KEY at build time).
class ConfigurationException implements Exception {
  final String message;
  const ConfigurationException(this.message);

  @override
  String toString() => 'ConfigurationException: $message';
}

class SupabaseService {
  SupabaseService._internal();
  static final SupabaseService _instance = SupabaseService._internal();
  factory SupabaseService() => _instance;

  bool _initialized = false;

  /// Whether the app was built with a usable Supabase configuration.
  bool get isConfigured {
    final url = SparrowConstants.supabaseUrl;
    final key = SparrowConstants.supabaseAnonKey;
    return url.isNotEmpty &&
        key.isNotEmpty &&
        !url.contains('your-project') &&
        !key.contains('your-anon-key');
  }

  Future<void> initialize() async {
    if (_initialized) return;

    if (!isConfigured) {
      throw ConfigurationException(
        'Sparrow is not configured: the app was built without a valid '
        'SUPABASE_URL or SUPABASE_ANON_KEY. Rebuild with those dart-defines, '
        'or ask the repo maintainer to add them.',
      );
    }

    // Defaults: auto-refresh token, persist session, detect session in URL
    await Supabase.initialize(
      url: SparrowConstants.supabaseUrl,
      publishableKey: SparrowConstants.supabaseAnonKey,
      realtimeClientOptions: const RealtimeClientOptions(
        eventsPerSecond: 10,
      ),
    );

    _initialized = true;
  }

  SupabaseClient get client => Supabase.instance.client;
  // Explicit type depends on the supabase_flutter version; keep it dynamic.
  dynamic get auth => Supabase.instance.client.auth;
  RealtimeClient get realtime => Supabase.instance.client.realtime;

  // Auth helpers
  User? get currentUser => auth.currentUser;
  Session? get currentSession => auth.currentSession;
  bool get isAuthenticated => currentUser != null;

  // Stream of auth state changes
  Stream<dynamic> get authStateChanges => auth.onAuthStateChange;

  // Sign up with email and password
  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String username,
    String? displayName,
  }) async {
    final response = await auth.signUp(
      email: email.trim().toLowerCase(),
      password: password,
      data: {
        'username': username,
        'display_name': displayName ?? username,
      },
    );

    // Email confirmation is commonly enabled. In that case Supabase returns a
    // user but no session, so an RLS-protected profile insert cannot succeed
    // until the user confirms and signs in.
    if (response.user != null && response.session != null) {
      await createProfile(
        userId: response.user!.id,
        username: username,
        displayName: displayName ?? username,
      );
    }

    return response;
  }

  Future<void> resendSignUpConfirmation(String email) async {
    await auth.resend(type: OtpType.signup, email: email.trim().toLowerCase());
  }

  // Sign in with email and password
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    final response = await auth.signInWithPassword(
      email: email.trim().toLowerCase(),
      password: password,
    );

    // Complete profile creation after email-confirmed registrations, which
    // have no authenticated session during the initial sign-up request.
    final user = response.user;
    final metadata = user?.userMetadata;
    final username = metadata?['username']?.toString().trim();
    if (user != null && username != null && username.isNotEmpty) {
      final profile = await getProfile(user.id);
      if (profile == null) {
        await createProfile(
          userId: user.id,
          username: username,
          displayName: metadata?['display_name']?.toString() ?? username,
        );
      }
    }

    return response;
  }

  // Sign out
  Future<void> signOut() async {
    try {
      await auth.signOut();
    } finally {
      // A failed network sign-out must not leave signed bearer URLs cached for
      // the next local user or an unauthenticated screen.
      MediaService().clearCache();
    }
  }

  // Reset password
  Future<void> resetPassword(String email) async {
    await auth.resetPasswordForEmail(email.trim().toLowerCase());
  }

  // Update password
  Future<UserResponse> updatePassword(String newPassword) async {
    return await auth.updateUser(UserAttributes(password: newPassword));
  }

  // Create user profile
  Future<void> createProfile({
    required String userId,
    required String username,
    required String displayName,
    String? bio,
    String? avatarUrl,
  }) async {
    await client.from(SparrowConstants.tableProfiles).upsert({
      'id': userId,
      'username': username,
      'display_name': displayName,
      'bio': bio ?? '',
      'avatar_url': avatarUrl,
      'followers_count': 0,
      'following_count': 0,
      'posts_count': 0,
      'created_at': DateTime.now().toIso8601String(),
      'updated_at': DateTime.now().toIso8601String(),
    });
  }

  // Get user profile
  Future<Map<String, dynamic>?> getProfile(String userId) async {
    final response = await client
        .from(SparrowConstants.tableProfiles)
        .select()
        .eq('id', userId)
        .maybeSingle();

    if (response == null || currentUser?.id != userId) return response;

    // Personal contact/demographic fields live in an owner-only table. Fetch
    // them only for the signed-in user's own profile; public profile reads
    // never request those columns.
    try {
      final privateFields = await client
          .from(SparrowConstants.tableProfilePrivate)
          .select('email, phone_number, date_of_birth, gender')
          .eq('user_id', userId)
          .maybeSingle();
      return {...response, ...?privateFields};
    } catch (_) {
      // Older projects may not have applied the migration yet. Public profile
      // functionality remains available; private fields stay unavailable.
      return response;
    }
  }

  // Get profile by username
  Future<Map<String, dynamic>?> getProfileByUsername(String username) async {
    final response = await client
        .from(SparrowConstants.tableProfiles)
        .select()
        .eq('username', username)
        .maybeSingle();

    return response;
  }

  Future<List<Map<String, dynamic>>> getProfileReviews(String profileId) async {
    final userId = currentUser?.id;
    final response = await client
        .from(SparrowConstants.tableProfileReviews)
        .select('''
          *,
          reviewer:profiles!profile_reviews_reviewer_id_fkey(id, username, display_name, avatar_url),
          helpful_votes:profile_review_helpful_votes(user_id)
        ''')
        .eq('profile_id', profileId)
        .order('created_at', ascending: false);
    return (response as List).map((row) {
      final review = Map<String, dynamic>.from(row);
      final votes = List<Map<String, dynamic>>.from(
        (review['helpful_votes'] as List? ?? const []).map(
          (vote) => Map<String, dynamic>.from(vote as Map),
        ),
      );
      review['helpful_count'] = votes.length;
      review['has_voted'] = userId != null && votes.any((vote) => vote['user_id'] == userId);
      return review;
    }).toList();
  }

  Future<void> submitProfileReview({
    required String profileId,
    required int rating,
    required String body,
  }) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to review profiles.');
    if (userId == profileId) throw ArgumentError('You cannot review your own profile.');
    if (rating < 1 || rating > 5) throw ArgumentError('Rating must be from one to five stars.');
    final existing = await client
        .from(SparrowConstants.tableProfileReviews)
        .select('id')
        .eq('profile_id', profileId)
        .eq('reviewer_id', userId)
        .maybeSingle();
    await client.from(SparrowConstants.tableProfileReviews).upsert({
      'profile_id': profileId,
      'reviewer_id': userId,
      'rating': rating,
      'body': body.trim(),
      'updated_at': DateTime.now().toIso8601String(),
    }, onConflict: 'profile_id,reviewer_id');

    if (existing == null) {
      try {
        final reviewer = await getProfile(userId);
        final username = reviewer?['username'] as String?;
        if (username != null) {
          await createNotification(
            targetUserId: profileId,
            type: 'profile_review',
            title: '@$username',
            body: 'left you a $rating-star profile review',
            data: {'actor_id': userId, 'target_username': username},
          );
        }
      } catch (_) {
        // Review submission already succeeded.
      }
    }
  }

  Future<void> deleteProfileReview(String reviewId) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to manage your review.');
    await client.from(SparrowConstants.tableProfileReviews)
        .delete().eq('id', reviewId).eq('reviewer_id', userId);
  }

  Future<void> toggleProfileReviewHelpful({
    required String reviewId,
    required bool currentlyHelpful,
  }) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to vote on reviews.');
    final query = client.from(SparrowConstants.tableProfileReviewHelpfulVotes);
    if (currentlyHelpful) {
      await query.delete().eq('review_id', reviewId).eq('user_id', userId);
    } else {
      await query.insert({'review_id': reviewId, 'user_id': userId});
    }
  }

  // Update profile
  Future<void> updateProfile({
    required String userId,
    String? username,
    String? displayName,
    String? bio,
    String? avatarUrl,
    String? website,
    bool clearAvatar = false,
    bool clearWebsite = false,
  }) async {
    final updates = <String, dynamic>{
      'updated_at': DateTime.now().toIso8601String(),
    };

    if (username != null) updates['username'] = username;
    if (displayName != null) updates['display_name'] = displayName;
    if (bio != null) updates['bio'] = bio;
    if (avatarUrl != null) {
      updates['avatar_url'] = avatarUrl;
    } else if (clearAvatar) {
      updates['avatar_url'] = null;
    }
    if (website != null) {
      updates['website'] = website;
    } else if (clearWebsite) {
      updates['website'] = null;
    }

    final response = await client
        .from(SparrowConstants.tableProfiles)
        .update(updates)
        .eq('id', userId)
        .select('id')
        .maybeSingle();
    if (response == null) {
      throw StateError('The profile was not found or could not be updated.');
    }
  }

  /// Validates and uploads an immutable object, then returns its stored reference.
  /// Private buckets return supabase:// references, never public URLs.
  Future<UploadedMedia> uploadMedia({
    required String bucket,
    required String path,
    required List<int> bytes,
    void Function()? onUploadAttempt,
  }) async {
    final ownerId = currentUser?.id;
    if (ownerId == null) {
      throw StateError('Sign in before uploading media.');
    }
    MediaService.validateUploadPath(
      bucket: bucket,
      path: path,
      ownerId: ownerId,
    );
    final spec = inspectMediaUpload(bucket: bucket, bytes: bytes);
    // Construct the reference before the network mutation. A client-side
    // reference error must not happen after Storage has accepted the object.
    final reference = MediaService.getMediaReference(
      bucket: bucket,
      path: path,
    );

    // Journal the exact validated path only after every local check and
    // immediately before Storage can commit the object.
    onUploadAttempt?.call();
    await client.storage.from(bucket).uploadBinary(
      path,
      Uint8List.fromList(bytes),
      fileOptions: FileOptions(
        contentType: spec.mimeType,
        upsert: false,
      ),
    );
    return UploadedMedia(
      bucket: bucket,
      path: path,
      reference: reference,
      spec: spec,
    );
  }

  // Delete file from storage. RLS-denied removes may return HTTP success with
  // an empty list, so an empty result must not be reported as a deleted object.
  Future<void> deleteFile(String bucket, String path) async {
    final removed = await client.storage.from(bucket).remove([path]);
    if (removed.isEmpty) {
      throw StateError('Storage did not remove the requested object.');
    }
  }

  /// Attempts every cleanup and returns a user-safe error when any object remains.
  Future<String?> cleanupUploadedMedia(Iterable<UploadedMedia> uploaded) async {
    var failed = 0;
    for (final item in uploaded) {
      try {
        await deleteFile(item.bucket, item.path);
      } catch (_) {
        failed++;
      }
    }
    if (failed == 0) return null;
    return '$failed uploaded file(s) could not be cleaned up. Retry or contact support.';
  }

  // Get a public avatar URL. Private media uses MediaService.resolveUrl.
  String getPublicUrl(String bucket, String path) {
    return MediaService.getPublicUrl(bucket: bucket, path: path);
  }

  // Follow a public account immediately; private accounts receive a request.
  // Returns true when a follow is active and false when it is pending.
  Future<bool> followUser(String targetUserId) async {
    final currentUserId = currentUser?.id;
    if (currentUserId == null) throw StateError('Sign in to follow accounts.');
    if (currentUserId == targetUserId) {
      throw ArgumentError('You cannot follow your own account.');
    }

    final target = await client
        .from(SparrowConstants.tableProfiles)
        .select('is_private')
        .eq('id', targetUserId)
        .maybeSingle();
    if (target == null) throw StateError('That account could not be found.');

    if (target['is_private'] == true) {
      final existingRequest = await client
          .from(SparrowConstants.tableFollowRequests)
          .select('requester_id')
          .eq('requester_id', currentUserId)
          .eq('target_id', targetUserId)
          .maybeSingle();
      await client.from(SparrowConstants.tableFollowRequests).upsert(
        {
          'requester_id': currentUserId,
          'target_id': targetUserId,
          'created_at': DateTime.now().toIso8601String(),
        },
        onConflict: 'requester_id,target_id',
        ignoreDuplicates: true,
      );
      if (existingRequest == null) {
        try {
          final myProfile = await getProfile(currentUserId);
          final myUsername = myProfile?['username'] as String?;
          if (myUsername != null) {
            await createNotification(
              targetUserId: targetUserId,
              type: 'follow_request',
              title: '@$myUsername',
              body: 'requested to follow you',
              data: {
                'actor_id': currentUserId,
                'target_username': myUsername,
              },
            );
          }
        } catch (_) {
          // Notification delivery is best effort.
        }
      }
      return false;
    }

    await client.from(SparrowConstants.tableFollows).upsert({
      'follower_id': currentUserId,
      'following_id': targetUserId,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: 'follower_id,following_id');

    try {
      final myProfile = await getProfile(currentUserId);
      final myUsername = myProfile?['username'] as String?;
      if (myUsername != null) {
        await createNotification(
          targetUserId: targetUserId,
          type: 'follow',
          title: '@$myUsername',
          body: 'started following you',
          data: {'actor_id': currentUserId, 'target_username': myUsername},
        );
      }
    } catch (_) {
      // Notification failures are non-fatal.
    }
    return true;
  }

  Future<String> getFollowStatus(String targetUserId) async {
    final userId = currentUser?.id;
    if (userId == null) return 'none';
    if (await isFollowing(targetUserId)) return 'following';
    final request = await client
        .from(SparrowConstants.tableFollowRequests)
        .select('requester_id')
        .eq('requester_id', userId)
        .eq('target_id', targetUserId)
        .maybeSingle();
    return request == null ? 'none' : 'requested';
  }

  Future<void> cancelFollowRequest(String targetUserId) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to manage follow requests.');
    await client
        .from(SparrowConstants.tableFollowRequests)
        .delete()
        .eq('requester_id', userId)
        .eq('target_id', targetUserId);
  }

  Future<List<Map<String, dynamic>>> getIncomingFollowRequests() async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to view follow requests.');
    final rows = await client
        .from(SparrowConstants.tableFollowRequests)
        .select('requester_id, created_at, requester:profiles!follow_requests_requester_id_fkey(id, username, display_name, avatar_url)')
        .eq('target_id', userId)
        .order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> acceptFollowRequest(String requesterId) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to manage follow requests.');
    await client.rpc(
      'accept_follow_request',
      params: {'p_requester_id': requesterId},
    );

    try {
      final profile = await getProfile(userId);
      final username = profile?['username'] as String?;
      if (username != null) {
        await createNotification(
          targetUserId: requesterId,
          type: 'follow_request_accepted',
          title: '@$username',
          body: 'accepted your follow request',
          data: {'actor_id': userId, 'target_username': username},
        );
      }
    } catch (_) {
      // The request acceptance already succeeded; notification is best effort.
    }
  }

  Future<void> rejectFollowRequest(String requesterId) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to manage follow requests.');
    await client
        .from(SparrowConstants.tableFollowRequests)
        .delete()
        .eq('requester_id', requesterId)
        .eq('target_id', userId);
  }

  Future<List<String>> getFavoriteAccountIds() async {
    final userId = currentUser?.id;
    if (userId == null) return const [];
    final rows = await client
        .from(SparrowConstants.tableFavoriteAccounts)
        .select('favorite_id')
        .eq('user_id', userId);
    return (rows as List)
        .map((row) => row['favorite_id'] as String?)
        .whereType<String>()
        .toList();
  }

  Future<void> setFavoriteAccount(String accountId, bool isFavorite) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to manage Favorites.');
    if (accountId == userId) throw ArgumentError('You cannot favorite yourself.');
    if (isFavorite) {
      await client.from(SparrowConstants.tableFavoriteAccounts).upsert({
        'user_id': userId,
        'favorite_id': accountId,
      }, onConflict: 'user_id,favorite_id', ignoreDuplicates: true);
    } else {
      await client.from(SparrowConstants.tableFavoriteAccounts)
          .delete().eq('user_id', userId).eq('favorite_id', accountId);
    }
  }

  Future<List<String>> getCloseFriendIds() async {
    final userId = currentUser?.id;
    if (userId == null) return const [];
    final rows = await client
        .from(SparrowConstants.tableCloseFriends)
        .select('friend_id')
        .eq('user_id', userId);
    return (rows as List)
        .map((row) => row['friend_id'] as String?)
        .whereType<String>()
        .toList();
  }

  Future<List<Map<String, dynamic>>> getFollowingProfiles() async {
    final userId = currentUser?.id;
    if (userId == null) return const [];
    final rows = await client
        .from(SparrowConstants.tableFollows)
        .select('following:profiles!follows_following_id_fkey(id, username, display_name, avatar_url)')
        .eq('follower_id', userId)
        .order('created_at', ascending: false);
    return (rows as List)
        .map((row) => row['following'])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<void> setCloseFriend(String friendId, bool isCloseFriend) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to manage Close Friends.');
    if (friendId == userId) throw ArgumentError('You cannot add yourself.');
    if (isCloseFriend) {
      await client.from(SparrowConstants.tableCloseFriends).upsert({
        'user_id': userId,
        'friend_id': friendId,
      }, onConflict: 'user_id,friend_id', ignoreDuplicates: true);
    } else {
      await client.from(SparrowConstants.tableCloseFriends)
          .delete().eq('user_id', userId).eq('friend_id', friendId);
    }
  }

  Future<void> removeFollower(String followerId) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to manage followers.');
    await client
        .from(SparrowConstants.tableFollows)
        .delete()
        .eq('follower_id', followerId)
        .eq('following_id', userId);
  }

  Future<void> unfollowUser(String targetUserId) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableFollows)
        .delete()
        .eq('follower_id', currentUserId)
        .eq('following_id', targetUserId);
  }

  // Insert a notification (best effort, never throws)
  Future<void> createNotification({
    required String targetUserId,
    required String type,
    String? title,
    String? body,
    Map<String, dynamic>? data,
  }) async {
    try {
      await client.from(SparrowConstants.tableNotifications).insert({
        'user_id': targetUserId,
        'actor_id': currentUser?.id,
        'type': type,
        'title': title,
        'body': body,
        'data': data,
        'is_read': false,
        'created_at': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      // Notification creation must not break the action
    }
  }

  // Check if following
  Future<bool> isFollowing(String targetUserId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableFollows)
        .select()
        .eq('follower_id', currentUserId)
        .eq('following_id', targetUserId)
        .maybeSingle();

    return response != null;
  }

  // Get followers count
  Future<int> getFollowersCount(String userId) async {
    final response = await client
        .from(SparrowConstants.tableFollows)
        .select('follower_id')
        .eq('following_id', userId)
        .count(CountOption.exact);

    return response.count;
  }

  // Get following count
  Future<int> getFollowingCount(String userId) async {
    final response = await client
        .from(SparrowConstants.tableFollows)
        .select('following_id')
        .eq('follower_id', userId)
        .count(CountOption.exact);

    return response.count;
  }

  // ---------------------------------------------------------------------------
  // Comment replies (threaded comments)
  // ---------------------------------------------------------------------------

  /// Fetch comments for a chirp.
  ///
  /// When [parentId] is null only top-level comments are returned.
  /// When [parentId] is set only the replies to that comment are returned.
  Future<List<Map<String, dynamic>>> getPostComments(
    String chirpId, {
    String? parentId,
  }) async {
    final response = await client
        .from(SparrowConstants.tableChirpComments)
        .select('*, user:profiles(username, display_name, avatar_url)')
        .eq('post_id', chirpId)
        .order('created_at', ascending: false);

    final all = List<Map<String, dynamic>>.from(response);
    if (parentId == null) {
      return all.where((c) => c['parent_id'] == null).toList();
    }
    return all.where((c) => c['parent_id'] == parentId).toList();
  }

  /// Create a comment on a chirp, optionally as a reply to [parentId].
  Future<void> createPostComment({
    required String chirpId,
    required String content,
    String? parentId,
  }) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableChirpComments).insert({
      'post_id': chirpId,
      'user_id': currentUserId,
      'content': content,
      'parent_id': parentId,
      'created_at': DateTime.now().toIso8601String(),
    });

    // Notify the chirp owner (and the parent comment author for replies)
    // best effort — never breaks the action
    try {
      final chirp = await client
          .from(SparrowConstants.tableChirps)
          .select('user_id')
          .eq('id', chirpId)
          .maybeSingle();
      final postOwnerId = chirp?['user_id'] as String?;
      if (postOwnerId != null && postOwnerId != currentUserId) {
        final myProfile = await getProfile(currentUserId);
        final myUsername = myProfile?['username'] as String?;
        if (myUsername != null) {
          await createNotification(
            targetUserId: postOwnerId,
            type: 'post_comment',
            title: '@$myUsername',
            body: parentId == null
                ? 'commented on your chirp'
                : 'replied to your comment',
            data: {
              'actor_id': currentUserId,
              'post_id': chirpId,
              'parent_id': parentId,
            },
          );
        }
      }
      if (parentId != null && parentId != currentUserId) {
        final parent = await client
            .from(SparrowConstants.tableChirpComments)
            .select('user_id')
            .eq('id', parentId)
            .maybeSingle();
        final parentAuthorId = parent?['user_id'] as String?;
        if (parentAuthorId != null && parentAuthorId != currentUserId &&
            parentAuthorId != postOwnerId) {
          final myProfile = await getProfile(currentUserId);
          final myUsername = myProfile?['username'] as String?;
          if (myUsername != null) {
            await createNotification(
              targetUserId: parentAuthorId,
              type: 'post_comment',
              title: '@$myUsername',
              body: 'replied to your comment',
              data: {
                'actor_id': currentUserId,
                'post_id': chirpId,
                'parent_id': parentId,
              },
            );
          }
        }
      }
    } catch (e) {
      // Notification failures are non-fatal
    }
  }

  /// Fetch comments for a reel.
  ///
  /// When [parentId] is null only top-level comments are returned.
  /// When [parentId] is set only the replies to that comment are returned.
  Future<List<Map<String, dynamic>>> getReelComments(
    String reelId, {
    String? parentId,
  }) async {
    final response = await client
        .from(SparrowConstants.tableReelComments)
        .select('*, user:profiles(username, display_name, avatar_url)')
        .eq('reel_id', reelId)
        .order('created_at', ascending: false);

    final all = List<Map<String, dynamic>>.from(response);
    if (parentId == null) {
      return all.where((c) => c['parent_id'] == null).toList();
    }
    return all.where((c) => c['parent_id'] == parentId).toList();
  }

  /// Create a comment on a reel, optionally as a reply to [parentId].
  Future<void> createReelComment({
    required String reelId,
    required String content,
    String? parentId,
  }) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableReelComments).insert({
      'reel_id': reelId,
      'user_id': currentUserId,
      'content': content,
      'parent_id': parentId,
      'created_at': DateTime.now().toIso8601String(),
    });

    try {
      final reel = await client
          .from(SparrowConstants.tableReels)
          .select('user_id')
          .eq('id', reelId)
          .maybeSingle();
      final reelOwnerId = reel?['user_id'] as String?;
      if (reelOwnerId != null && reelOwnerId != currentUserId) {
        final myProfile = await getProfile(currentUserId);
        final myUsername = myProfile?['username'] as String?;
        if (myUsername != null) {
          await createNotification(
            targetUserId: reelOwnerId,
            type: 'reel_comment',
            title: '@$myUsername',
            body: parentId == null
                ? 'commented on your reel'
                : 'replied to your comment',
            data: {
              'actor_id': currentUserId,
              'reel_id': reelId,
              'parent_id': parentId,
            },
          );
        }
      }
      if (parentId != null && parentId != currentUserId) {
        final parent = await client
            .from(SparrowConstants.tableReelComments)
            .select('user_id')
            .eq('id', parentId)
            .maybeSingle();
        final parentAuthorId = parent?['user_id'] as String?;
        if (parentAuthorId != null && parentAuthorId != currentUserId &&
            parentAuthorId != reelOwnerId) {
          final myProfile = await getProfile(currentUserId);
          final myUsername = myProfile?['username'] as String?;
          if (myUsername != null) {
            await createNotification(
              targetUserId: parentAuthorId,
              type: 'reel_comment',
              title: '@$myUsername',
              body: 'replied to your comment',
              data: {
                'actor_id': currentUserId,
                'reel_id': reelId,
                'parent_id': parentId,
              },
            );
          }
        }
      }
    } catch (e) {
      // Notification failures are non-fatal
    }
  }

  // ---------------------------------------------------------------------------
  // Saved collections
  // ---------------------------------------------------------------------------

  /// Create a named collection for the current user.
  Future<String?> createCollection(String name) async {
    final currentUserId = currentUser!.id;
    try {
      final response = await client
          .from(SparrowConstants.tableSavedCollections)
          .insert({
            'user_id': currentUserId,
            'name': name,
            'created_at': DateTime.now().toIso8601String(),
            'updated_at': DateTime.now().toIso8601String(),
          })
          .select('id')
          .single();
      return response['id'] as String?;
    } catch (e) {
      return null;
    }
  }

  /// List the current user's collections.
  Future<List<Map<String, dynamic>>> getCollections() async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableSavedCollections)
        .select()
        .eq('user_id', currentUserId)
        .order('updated_at', ascending: false);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Add a chirp or reel to a collection.
  Future<void> addToCollection({
    required String collectionId,
    String? chirpId,
    String? reelId,
  }) async {
    if ((chirpId == null) == (reelId == null)) {
      throw ArgumentError('Provide exactly one of chirpId or reelId.');
    }
    final conflictTarget = chirpId != null
        ? 'collection_id,post_id'
        : 'collection_id,reel_id';
    await client.from(SparrowConstants.tableSavedCollectionItems).upsert({
      'collection_id': collectionId,
      'post_id': chirpId,
      'reel_id': reelId,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: conflictTarget);

    // Touch the collection's updated_at.
    await client
        .from(SparrowConstants.tableSavedCollections)
        .update({'updated_at': DateTime.now().toIso8601String()})
        .eq('id', collectionId);
  }

  /// Remove a chirp or reel from a collection.
  Future<void> removeFromCollection({
    required String collectionId,
    String? chirpId,
    String? reelId,
  }) async {
    if ((chirpId == null) == (reelId == null)) {
      throw ArgumentError('Provide exactly one of chirpId or reelId.');
    }
    final query = client
        .from(SparrowConstants.tableSavedCollectionItems)
        .delete()
        .eq('collection_id', collectionId);

    if (chirpId != null) {
      query.eq('post_id', chirpId);
    }
    if (reelId != null) {
      query.eq('reel_id', reelId);
    }

    await query;
  }

  /// List items in a collection as flat media maps consumed by profile grids.
  Future<List<Map<String, dynamic>>> getCollectionItems(String collectionId) async {
    final response = await client
        .from(SparrowConstants.tableSavedCollectionItems)
        .select('''
          id,
          created_at,
          chirp:posts(id, user_id, caption, media, post_type, location, created_at, pinned_at),
          reel:reels(id, user_id, caption, video_url, thumbnail_url, created_at)
        ''')
        .eq('collection_id', collectionId)
        .order('created_at', ascending: false);

    final items = <Map<String, dynamic>>[];
    for (final row in List<Map<String, dynamic>>.from(response)) {
      final reel = row['reel'];
      final chirp = row['chirp'];
      if (reel is Map) {
        items.add({
          ...Map<String, dynamic>.from(reel),
          '_isReel': true,
          'collection_item_id': row['id'],
        });
      } else if (chirp is Map) {
        items.add({
          ...Map<String, dynamic>.from(chirp),
          'collection_item_id': row['id'],
        });
      }
    }
    return items;
  }

  // ---------------------------------------------------------------------------
  // Comment flutters
  // ---------------------------------------------------------------------------

  /// Flutter a chirp comment. No-op if already fluttered.
  Future<void> likePostComment(String commentId) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableChirpCommentFlutters).insert({
      'post_comment_id': commentId,
      'user_id': currentUserId,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  /// Unlike a chirp comment. No-op if not fluttered.
  Future<void> unlikePostComment(String commentId) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableChirpCommentFlutters)
        .delete()
        .eq('post_comment_id', commentId)
        .eq('user_id', currentUserId);
  }

  /// Whether the current user has fluttered a chirp comment.
  Future<bool> isPostCommentLiked(String commentId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableChirpCommentFlutters)
        .select('post_comment_id')
        .eq('post_comment_id', commentId)
        .eq('user_id', currentUserId)
        .maybeSingle();
    return response != null;
  }

  /// Flutter count for a chirp comment.
  Future<int> getPostCommentLikesCount(String commentId) async {
    final response = await client
        .from(SparrowConstants.tableChirpCommentFlutters)
        .select('post_comment_id')
        .eq('post_comment_id', commentId)
        .count(CountOption.exact);
    return response.count;
  }

  /// Flutter a reel comment. No-op if already fluttered.
  Future<void> likeReelComment(String commentId) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableReelCommentFlutters).insert({
      'reel_comment_id': commentId,
      'user_id': currentUserId,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  /// Unlike a reel comment. No-op if not fluttered.
  Future<void> unlikeReelComment(String commentId) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableReelCommentFlutters)
        .delete()
        .eq('reel_comment_id', commentId)
        .eq('user_id', currentUserId);
  }

  /// Whether the current user has fluttered a reel comment.
  Future<bool> isReelCommentLiked(String commentId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableReelCommentFlutters)
        .select('reel_comment_id')
        .eq('reel_comment_id', commentId)
        .eq('user_id', currentUserId)
        .maybeSingle();
    return response != null;
  }

  /// Flutter count for a reel comment.
  Future<int> getReelCommentLikesCount(String commentId) async {
    final response = await client
        .from(SparrowConstants.tableReelCommentFlutters)
        .select('reel_comment_id')
        .eq('reel_comment_id', commentId)
        .count(CountOption.exact);
    return response.count;
  }

  // ---------------------------------------------------------------------------
  // Mentions (@username)
  // ---------------------------------------------------------------------------

  /// Extract @usernames from text (e.g. "hello @alice @bob" → ["alice", "bob"]).
  ///
  /// Usernames are matched as @ followed by word characters (letters, digits,
  /// underscore, period). Case-insensitive matching against stored usernames
  /// happens at lookup time.
  static List<String> parseMentions(String text) {
    final RegExp mentionRegex = RegExp(r'@(\w[\w\.]*)');
    final matches = mentionRegex.allMatches(text);
    return matches.map((m) => m.group(1)!).toSet().toList();
  }

  /// Look up mentioned users and create a mention notification for each.
  ///
  /// [actorId] is the user who wrote the mention. [contextData] is extra data
  /// stored on the notification (e.g. chirp_id, reel_id, comment_id).
  /// [mentionedIn] is a human-readable description of where the mention
  /// appeared (e.g. "commented on your chirp").
  Future<void> notifyMentions({
    required String actorId,
    required String text,
    required Map<String, dynamic> contextData,
    required String mentionedIn,
  }) async {
    final usernames = parseMentions(text);
    if (usernames.isEmpty) return;

    for (final username in usernames) {
      try {
        final mentioned = await getProfileByUsername(username);
        if (mentioned == null) continue; // No such user — skip silently
        final mentionedId = mentioned['id'] as String?;
        if (mentionedId == null || mentionedId == actorId) continue;

        await createNotification(
          targetUserId: mentionedId,
          type: 'mention',
          title: '@$username',
          body: mentionedIn,
          data: contextData,
        );
      } catch (_) {
        // Mention notification failures are non-fatal
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Comment pinning
  // ---------------------------------------------------------------------------

  /// Pin a chirp comment (unpins any other pinned comment on the same chirp).
  /// Allowed for the comment author or the chirp owner.
  Future<void> pinPostComment(String commentId, String chirpId) async {
    final currentUserId = currentUser!.id;

    // Verify the current user may pin: comment author or chirp owner
    final comment = await client
        .from(SparrowConstants.tableChirpComments)
        .select('user_id')
        .eq('id', commentId)
        .maybeSingle();
    final commentAuthorId = comment?['user_id'] as String?;
    final chirp = await client
        .from(SparrowConstants.tableChirps)
        .select('user_id')
        .eq('id', chirpId)
        .maybeSingle();
    final postOwnerId = chirp?['user_id'] as String?;

    if (commentAuthorId != currentUserId && postOwnerId != currentUserId) {
      return; // Not authorized to pin
    }

    // Unpin all other comments on this chirp
    await client
        .from(SparrowConstants.tableChirpComments)
        .update({'is_pinned': false})
        .eq('post_id', chirpId)
        .eq('is_pinned', true);

    // Pin this comment
    await client
        .from(SparrowConstants.tableChirpComments)
        .update({'is_pinned': true})
        .eq('id', commentId);
  }

  /// Unpin a chirp comment. Allowed for the comment author or the chirp owner.
  Future<void> unpinPostComment(String commentId, String chirpId) async {
    final currentUserId = currentUser!.id;

    final comment = await client
        .from(SparrowConstants.tableChirpComments)
        .select('user_id')
        .eq('id', commentId)
        .maybeSingle();
    final commentAuthorId = comment?['user_id'] as String?;
    final chirp = await client
        .from(SparrowConstants.tableChirps)
        .select('user_id')
        .eq('id', chirpId)
        .maybeSingle();
    final postOwnerId = chirp?['user_id'] as String?;

    if (commentAuthorId != currentUserId && postOwnerId != currentUserId) {
      return; // Not authorized to unpin
    }

    await client
        .from(SparrowConstants.tableChirpComments)
        .update({'is_pinned': false})
        .eq('id', commentId);
  }

  /// Whether a chirp comment is pinned.
  Future<bool> isPostCommentPinned(String commentId) async {
    final response = await client
        .from(SparrowConstants.tableChirpComments)
        .select('is_pinned')
        .eq('id', commentId)
        .maybeSingle();
    return response?['is_pinned'] == true;
  }

  /// Pin a reel comment (unpins any other pinned comment on the same reel).
  /// Allowed for the comment author or the reel owner.
  Future<void> pinReelComment(String commentId, String reelId) async {
    final currentUserId = currentUser!.id;

    final comment = await client
        .from(SparrowConstants.tableReelComments)
        .select('user_id')
        .eq('id', commentId)
        .maybeSingle();
    final commentAuthorId = comment?['user_id'] as String?;
    final reel = await client
        .from(SparrowConstants.tableReels)
        .select('user_id')
        .eq('id', reelId)
        .maybeSingle();
    final reelOwnerId = reel?['user_id'] as String?;

    if (commentAuthorId != currentUserId && reelOwnerId != currentUserId) {
      return; // Not authorized to pin
    }

    await client
        .from(SparrowConstants.tableReelComments)
        .update({'is_pinned': false})
        .eq('reel_id', reelId)
        .eq('is_pinned', true);

    await client
        .from(SparrowConstants.tableReelComments)
        .update({'is_pinned': true})
        .eq('id', commentId);
  }

  /// Unpin a reel comment. Allowed for the comment author or the reel owner.
  Future<void> unpinReelComment(String commentId, String reelId) async {
    final currentUserId = currentUser!.id;

    final comment = await client
        .from(SparrowConstants.tableReelComments)
        .select('user_id')
        .eq('id', commentId)
        .maybeSingle();
    final commentAuthorId = comment?['user_id'] as String?;
    final reel = await client
        .from(SparrowConstants.tableReels)
        .select('user_id')
        .eq('id', reelId)
        .maybeSingle();
    final reelOwnerId = reel?['user_id'] as String?;

    if (commentAuthorId != currentUserId && reelOwnerId != currentUserId) {
      return; // Not authorized to unpin
    }

    await client
        .from(SparrowConstants.tableReelComments)
        .update({'is_pinned': false})
        .eq('id', commentId);
  }

  /// Whether a reel comment is pinned.
  Future<bool> isReelCommentPinned(String commentId) async {
    final response = await client
        .from(SparrowConstants.tableReelComments)
        .select('is_pinned')
        .eq('id', commentId)
        .maybeSingle();
    return response?['is_pinned'] == true;
  }

  // ---------------------------------------------------------------------------
  // Reposts
  // ---------------------------------------------------------------------------

  /// Rechirp a chirp. No-op if already reposted.
  Future<void> repostPost(String chirpId) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableChirpRechirps).insert({
      'post_id': chirpId,
      'user_id': currentUserId,
      'created_at': DateTime.now().toIso8601String(),
    });

    // Notify the chirp owner (skip self-reposts)
    final postOwnerId = await _getPostOwnerId(chirpId);
    if (postOwnerId != null && postOwnerId != currentUserId) {
      try {
        final myProfile = await getProfile(currentUserId);
        final myUsername = myProfile?['username'] as String?;
        if (myUsername != null) {
          await createNotification(
            targetUserId: postOwnerId,
            type: 'rechirp',
            title: '@$myUsername',
            body: 'reposted your chirp',
            data: {
              'actor_id': currentUserId,
              'post_id': chirpId,
            },
          );
        }
      } catch (_) {
        // Notification failures are non-fatal
      }
    }
  }

  /// Unrepost a chirp. No-op if not reposted.
  Future<void> unrepostPost(String chirpId) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableChirpRechirps)
        .delete()
        .eq('post_id', chirpId)
        .eq('user_id', currentUserId);
  }

  /// Whether the current user has reposted a chirp.
  Future<bool> isPostReposted(String chirpId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableChirpRechirps)
        .select('post_id')
        .eq('post_id', chirpId)
        .eq('user_id', currentUserId)
        .maybeSingle();
    return response != null;
  }

  /// Rechirp count for a chirp.
  Future<int> getPostRepostCount(String chirpId) async {
    final response = await client
        .from(SparrowConstants.tableChirpRechirps)
        .select('post_id')
        .eq('post_id', chirpId)
        .count(CountOption.exact);
    return response.count;
  }

  /// Rechirp a reel. No-op if already reposted.
  Future<void> repostReel(String reelId) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableReelRechirps).insert({
      'reel_id': reelId,
      'user_id': currentUserId,
      'created_at': DateTime.now().toIso8601String(),
    });

    // Notify the reel owner (skip self-reposts)
    final reelOwnerId = await _getReelOwnerId(reelId);
    if (reelOwnerId != null && reelOwnerId != currentUserId) {
      try {
        final myProfile = await getProfile(currentUserId);
        final myUsername = myProfile?['username'] as String?;
        if (myUsername != null) {
          await createNotification(
            targetUserId: reelOwnerId,
            type: 'rechirp',
            title: '@$myUsername',
            body: 'reposted your reel',
            data: {
              'actor_id': currentUserId,
              'reel_id': reelId,
            },
          );
        }
      } catch (_) {
        // Notification failures are non-fatal
      }
    }
  }

  /// Unrepost a reel. No-op if not reposted.
  Future<void> unrepostReel(String reelId) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableReelRechirps)
        .delete()
        .eq('reel_id', reelId)
        .eq('user_id', currentUserId);
  }

  /// Whether the current user has reposted a reel.
  Future<bool> isReelReposted(String reelId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableReelRechirps)
        .select('reel_id')
        .eq('reel_id', reelId)
        .eq('user_id', currentUserId)
        .maybeSingle();
    return response != null;
  }

  /// Rechirp count for a reel.
  Future<int> getReelRepostCount(String reelId) async {
    final response = await client
        .from(SparrowConstants.tableReelRechirps)
        .select('reel_id')
        .eq('reel_id', reelId)
        .count(CountOption.exact);
    return response.count;
  }

  /// Helper: get the owner id of a chirp.
  Future<String?> _getPostOwnerId(String chirpId) async {
    final response = await client
        .from(SparrowConstants.tableChirps)
        .select('user_id')
        .eq('id', chirpId)
        .maybeSingle();
    return response?['user_id'] as String?;
  }

  /// Helper: get the owner id of a reel.
  Future<String?> _getReelOwnerId(String reelId) async {
    final response = await client
        .from(SparrowConstants.tableReels)
        .select('user_id')
        .eq('id', reelId)
        .maybeSingle();
    return response?['user_id'] as String?;
  }

  // ---------------------------------------------------------------------------
  // Emoji reactions — chirp comments
  // ---------------------------------------------------------------------------

  /// Add or replace the current user's emoji reaction on a chirp comment.
  /// Notifies the comment author (skips self-reactions).
  Future<void> addPostCommentReaction(String commentId, String emoji) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableChirpCommentReactions)
        .upsert({
      'comment_id': commentId,
      'user_id': currentUserId,
      'emoji': emoji,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: 'comment_id, user_id');

    // Notify the comment owner (skip self-reactions)
    final commentOwnerId = await _getPostCommentOwnerId(commentId);
    if (commentOwnerId != null && commentOwnerId != currentUserId) {
      final myProfile = await getProfile(currentUserId);
      final myUsername = myProfile?['username'] as String?;
      if (myUsername != null) {
        try {
          await createNotification(
            targetUserId: commentOwnerId,
            type: 'comment_reaction',
            title: '@$myUsername',
            body: 'reacted with $emoji to your comment',
            data: {
              'actor_id': currentUserId,
              'comment_id': commentId,
              'emoji': emoji,
              'post_comment': true,
            },
          );
        } catch (_) {
          // Notification failures are non-fatal
        }
      }
    }
  }

  /// Remove the current user's reaction from a chirp comment.
  Future<void> removePostCommentReaction(String commentId) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableChirpCommentReactions)
        .delete()
        .eq('comment_id', commentId)
        .eq('user_id', currentUserId);
  }

  /// Reactions for a chirp comment: {'reactions': {emoji: count}, 'userReaction': String?}
  Future<Map<String, dynamic>> getPostCommentReactions(String commentId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableChirpCommentReactions)
        .select('emoji, user_id')
        .eq('comment_id', commentId);

    final reactions = <String, int>{};
    String? userReaction;
    for (final row in (response as List)) {
      final emoji = row['emoji'] as String;
      reactions[emoji] = (reactions[emoji] ?? 0) + 1;
      if (row['user_id'] == currentUserId) {
        userReaction = emoji;
      }
    }
    return {'reactions': reactions, 'userReaction': userReaction};
  }

  // ---------------------------------------------------------------------------
  // Emoji reactions — reel comments
  // ---------------------------------------------------------------------------

  /// Add or replace the current user's emoji reaction on a reel comment.
  /// Notifies the comment author (skips self-reactions).
  Future<void> addReelCommentReaction(String commentId, String emoji) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableReelCommentReactions)
        .upsert({
      'comment_id': commentId,
      'user_id': currentUserId,
      'emoji': emoji,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: 'comment_id, user_id');

    // Notify the comment owner (skip self-reactions)
    final commentOwnerId = await _getReelCommentOwnerId(commentId);
    if (commentOwnerId != null && commentOwnerId != currentUserId) {
      final myProfile = await getProfile(currentUserId);
      final myUsername = myProfile?['username'] as String?;
      if (myUsername != null) {
        try {
          await createNotification(
            targetUserId: commentOwnerId,
            type: 'comment_reaction',
            title: '@$myUsername',
            body: 'reacted with $emoji to your comment',
            data: {
              'actor_id': currentUserId,
              'comment_id': commentId,
              'emoji': emoji,
              'post_comment': false,
            },
          );
        } catch (_) {
          // Notification failures are non-fatal
        }
      }
    }
  }

  /// Remove the current user's reaction from a reel comment.
  Future<void> removeReelCommentReaction(String commentId) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableReelCommentReactions)
        .delete()
        .eq('comment_id', commentId)
        .eq('user_id', currentUserId);
  }

  /// Reactions for a reel comment: {'reactions': {emoji: count}, 'userReaction': String?}
  Future<Map<String, dynamic>> getReelCommentReactions(String commentId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableReelCommentReactions)
        .select('emoji, user_id')
        .eq('comment_id', commentId);

    final reactions = <String, int>{};
    String? userReaction;
    for (final row in (response as List)) {
      final emoji = row['emoji'] as String;
      reactions[emoji] = (reactions[emoji] ?? 0) + 1;
      if (row['user_id'] == currentUserId) {
        userReaction = emoji;
      }
    }
    return {'reactions': reactions, 'userReaction': userReaction};
  }

  /// Helper: get the owner id of a chirp comment.
  Future<String?> _getPostCommentOwnerId(String commentId) async {
    final response = await client
        .from(SparrowConstants.tableChirpComments)
        .select('user_id')
        .eq('id', commentId)
        .maybeSingle();
    return response?['user_id'] as String?;
  }

  /// Helper: get the owner id of a reel comment.
  Future<String?> _getReelCommentOwnerId(String commentId) async {
    final response = await client
        .from(SparrowConstants.tableReelComments)
        .select('user_id')
        .eq('id', commentId)
        .maybeSingle();
    return response?['user_id'] as String?;
  }

  // ---------------------------------------------------------------------------
  // Discovery & Creators — search / suggested / trending
  // ---------------------------------------------------------------------------

  /// Search posts by hashtag. Matches captions containing `#$hashtag`.
  Future<List<Map<String, dynamic>>> searchByHashtag(String hashtag) async {
    final clean = hashtag.trim().replaceFirst(RegExp(r'^#'), '');
    final response = await client
        .from(SparrowConstants.tableChirps)
        .select('''
          *,
          profiles:user_id (id, username, display_name, avatar_url),
          flutters:post_likes (count),
          comments:post_comments (count)
        ''')
        .ilike('caption', '%#$clean%')
        .order('created_at', ascending: false)
        .limit(50);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Search posts by location. Matches the chirp's `location` field.
  Future<List<Map<String, dynamic>>> searchByLocation(String location) async {
    final response = await client
        .from(SparrowConstants.tableChirps)
        .select('''
          *,
          profiles:user_id (id, username, display_name, avatar_url),
          flutters:post_likes (count),
          comments:post_comments (count)
        ''')
        .ilike('location', '%$location%')
        .order('created_at', ascending: false)
        .limit(50);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Reels that use a specific library audio asset, newest first.
  ///
  /// Backs the dedicated audio result page reached from a Reel's music chip.
  /// RLS still decides which of those reels the caller may see.
  Future<List<Map<String, dynamic>>> searchReelsByAudioAsset(
    String audioAssetId,
  ) async {
    final response = await client
        .from(SparrowConstants.tableReels)
        .select('''
          *,
          profiles:user_id (id, username, display_name, avatar_url),
          flutters:reel_likes (count),
          comments:reel_comments (count)
        ''')
        .eq('audio_asset_id', audioAssetId)
        .order('created_at', ascending: false)
        .limit(50);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Metadata for the dedicated audio result page, including its owner.
  ///
  /// Returns null when the asset does not exist or the caller may not see it.
  Future<Map<String, dynamic>?> getAudioAssetDetail(String audioAssetId) async {
    final response = await client
        .from(SparrowConstants.tableAudioAssets)
        .select('''
          id, title, original_name, owner_id, visibility, status,
          profiles:owner_id (id, username, display_name, avatar_url)
        ''')
        .eq('id', audioAssetId)
        .maybeSingle();
    return response;
  }

  /// Search reels by audio (music title or artist).
  Future<List<Map<String, dynamic>>> searchReelsByAudio(String query) async {
    final response = await client
        .from(SparrowConstants.tableReels)
        .select('''
          *,
          profiles:user_id (id, username, display_name, avatar_url),
          flutters:reel_likes (count),
          comments:reel_comments (count)
        ''')
        .or('music_title.ilike.%$query%,music_artist.ilike.%$query%')
        .order('created_at', ascending: false)
        .limit(50);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Suggested accounts: profiles the current user doesn't follow yet,
  /// ordered by follower count (popular first). Excludes the current user.
  Future<List<Map<String, dynamic>>> getSuggestedAccounts({int limit = 20}) async {
    final currentUserId = currentUser?.id;
    if (currentUserId == null) return [];

    final followsResponse = await client
        .from(SparrowConstants.tableFollows)
        .select('following_id')
        .eq('follower_id', currentUserId);
    final followedIds = <String>{};
    for (final row in (followsResponse as List)) {
      final id = row['following_id'] as String?;
      if (id != null) followedIds.add(id);
    }
    followedIds.add(currentUserId);

    final profilesResponse = await client
        .from(SparrowConstants.tableProfiles)
        .select('id, username, display_name, avatar_url, followers_count, bio')
        .order('followers_count', ascending: false)
        .limit(limit * 3);

    final candidates = List<Map<String, dynamic>>.from(profilesResponse);
    final suggested = candidates
        .where((p) => !followedIds.contains(p['id'] as String?))
        .take(limit)
        .toList();
    return suggested;
  }

  /// Records a short-lived, account-scoped recommendation signal. Search and
  /// watched/saved/shared content captions provide weak text-intent signals;
  /// failures must never block the primary user action.
  Future<void> recordRecommendationSignal(
    String text, {
    required String signalType,
  }) async {
    const allowedTypes = {'search', 'watch', 'save', 'share'};
    final userId = currentUser?.id;
    final normalized = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final boundedText = normalized.runes.take(120).toList().join();
    if (userId == null ||
        !allowedTypes.contains(signalType) ||
        boundedText.runes.length < 2) {
      return;
    }
    final events = client.from(SparrowConstants.tableSearchIntentEvents);
    await events.delete().eq('user_id', userId).lt(
          'created_at',
          DateTime.now().subtract(const Duration(hours: 48)).toUtc().toIso8601String(),
        );
    await events.insert({
      'user_id': userId,
      'query_text': boundedText,
      'signal_type': signalType,
    });
  }

  /// Loads the server-ranked For You page. The RPC applies audience visibility
  /// rules and creator diversity before offset pagination.
  Future<List<Map<String, dynamic>>> getForYouPosts({
    int limit = 11,
    int offset = 0,
  }) async {
    final response = await client.rpc(
      'get_for_you_posts',
      params: {'p_limit': limit, 'p_offset': offset},
    );
    return mapForYouPostRows(response, viewerId: currentUser?.id);
  }

  /// Stores account-level "not interested" feedback for future For You pages.
  Future<void> markPostNotInterested(String postId) async {
    final userId = currentUser?.id;
    if (userId == null) return;
    await client.from(SparrowConstants.tablePostFeedback).upsert(
      {
        'user_id': userId,
        'post_id': postId,
        'feedback_type': 'not_interested',
      },
      onConflict: 'user_id,post_id',
      ignoreDuplicates: true,
    );
  }

  /// Removes the account-level "not interested" feedback (Undo).
  Future<void> undoPostNotInterested(String postId) async {
    final userId = currentUser?.id;
    if (userId == null) return;
    await client
        .from(SparrowConstants.tablePostFeedback)
        .delete()
        .eq('user_id', userId)
        .eq('post_id', postId);
  }

  /// Trending posts: recent posts ranked by flutter count (most fluttered first).
  Future<List<Map<String, dynamic>>> getTrendingPosts({int limit = 20}) async {
    final response = await client
        .from(SparrowConstants.tableChirps)
        .select('''
          *,
          profiles:user_id (id, username, display_name, avatar_url),
          flutters:post_likes (count),
          comments:post_comments (count),
          is_liked:post_likes (user_id)
        ''')
        .order('created_at', ascending: false)
        .limit(100);

    final posts = List<Map<String, dynamic>>.from(response);
    final currentUserId = currentUser?.id;
    for (final post in posts) {
      post['is_liked'] = filterLikesForUser(
        post['is_liked'],
        userId: currentUserId,
      );
    }
    posts.sort((a, b) {
      final aFlutters = relationCount(a['likes'] ?? a['flutters']);
      final bFlutters = relationCount(b['likes'] ?? b['flutters']);
      return bFlutters.compareTo(aFlutters);
    });
    return posts.take(limit).toList();
  }

  // ---------------------------------------------------------------------------
  // Privacy & Safety — private account, blocked / restricted accounts
  // ---------------------------------------------------------------------------

  /// Toggle the current user's private account setting.
  ///
  /// When private, new followers must be approved before they can follow.
  /// Returns the new `is_private` value.
  Future<bool> togglePrivateAccount(bool isPrivate) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableProfiles)
        .update({'is_private': isPrivate})
        .eq('id', currentUserId);
    return isPrivate;
  }

  /// Whether the current user's account is private.
  Future<bool> isPrivateAccount() async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableProfiles)
        .select('is_private')
        .eq('id', currentUserId)
        .maybeSingle();
    return response?['is_private'] == true;
  }

  /// Block a user. Removes any existing follow relationship in both directions.
  Future<void> blockUser(String targetUserId) async {
    final currentUserId = currentUser!.id;
    if (currentUserId == targetUserId) return;

    await client.from(SparrowConstants.tableBlockedAccounts).upsert({
      'blocker_id': currentUserId,
      'blocked_id': targetUserId,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: 'blocker_id, blocked_id');

    // Remove mutual follows
    await client
        .from(SparrowConstants.tableFollows)
        .delete()
        .eq('follower_id', currentUserId)
        .eq('following_id', targetUserId);
    await client
        .from(SparrowConstants.tableFollows)
        .delete()
        .eq('follower_id', targetUserId)
        .eq('following_id', currentUserId);
  }

  /// Unblock a user.
  Future<void> unblockUser(String targetUserId) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableBlockedAccounts)
        .delete()
        .eq('blocker_id', currentUserId)
        .eq('blocked_id', targetUserId);
  }

  /// List of accounts the current user has blocked.
  Future<List<Map<String, dynamic>>> getBlockedAccounts() async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableBlockedAccounts)
        .select('''
          blocked_id,
          created_at,
          blocked:profiles!blocked_accounts_blocked_id_fkey (
            id, username, display_name, avatar_url
          )
        ''')
        .eq('blocker_id', currentUserId)
        .order('created_at', ascending: false);

    return List<Map<String, dynamic>>.from(response);
  }

  /// Restrict a user. Their comments and messages are limited.
  Future<void> restrictUser(String targetUserId) async {
    final currentUserId = currentUser!.id;
    if (currentUserId == targetUserId) return;

    await client.from(SparrowConstants.tableRestrictedAccounts).upsert({
      'restricter_id': currentUserId,
      'restricted_id': targetUserId,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: 'restricter_id, restricted_id');
  }

  /// Unrestrict a user.
  Future<void> unrestrictUser(String targetUserId) async {
    final currentUserId = currentUser!.id;
    await client
        .from(SparrowConstants.tableRestrictedAccounts)
        .delete()
        .eq('restricter_id', currentUserId)
        .eq('restricted_id', targetUserId);
  }

  /// List of accounts the current user has restricted.
  Future<List<Map<String, dynamic>>> getRestrictedAccounts() async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableRestrictedAccounts)
        .select('''
          restricted_id,
          created_at,
          restricted:profiles!restricted_accounts_restricted_id_fkey (
            id, username, display_name, avatar_url
          )
        ''')
        .eq('restricter_id', currentUserId)
        .order('created_at', ascending: false);

    return List<Map<String, dynamic>>.from(response);
  }

  /// Whether the current user has blocked a given account.
  Future<bool> isBlocked(String targetUserId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableBlockedAccounts)
        .select('blocker_id')
        .eq('blocker_id', currentUserId)
        .eq('blocked_id', targetUserId)
        .maybeSingle();
    return response != null;
  }

  /// Whether the current user has restricted a given account.
  Future<bool> isRestricted(String targetUserId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableRestrictedAccounts)
        .select('restricter_id')
        .eq('restricter_id', currentUserId)
        .eq('restricted_id', targetUserId)
        .maybeSingle();
    return response != null;
  }

  // ---------------------------------------------------------------------------
  // Privacy & Safety — Hidden Words
  // ---------------------------------------------------------------------------

  /// Add a word/phrase to the current user's hidden words list.
  Future<void> addHiddenWord(String word) async {
    final currentUserId = currentUser!.id;
    final clean = word.trim().toLowerCase();
    if (clean.isEmpty) return;
    await client.from(SparrowConstants.tableHiddenWords).upsert({
      'user_id': currentUserId,
      'word': clean,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: 'user_id, word');
  }

  /// Remove a word/phrase from the current user's hidden words list.
  Future<void> removeHiddenWord(String word) async {
    final currentUserId = currentUser!.id;
    final clean = word.trim().toLowerCase();
    await client
        .from(SparrowConstants.tableHiddenWords)
        .delete()
        .eq('user_id', currentUserId)
        .eq('word', clean);
  }

  /// List of hidden words for the current user.
  Future<List<String>> getHiddenWords() async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableHiddenWords)
        .select('word')
        .eq('user_id', currentUserId)
        .order('created_at', ascending: false);
    return (response as List).map((r) => r['word'] as String).toList();
  }

  /// Check whether a given text contains any of the current user's hidden words.
  Future<bool> containsHiddenWord(String text) async {
    final words = await getHiddenWords();
    if (words.isEmpty) return false;
    final lower = text.toLowerCase();
    return words.any((w) => lower.contains(w));
  }

  // ---------------------------------------------------------------------------
  // Privacy & Safety — Comment Filters
  // ---------------------------------------------------------------------------

  /// Set who can comment on the current user's posts and reels.
  /// [filterType] must be one of: 'everyone', 'people_you_follow', 'followers_only'.
  Future<void> setCommentFilter(String filterType) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableCommentFilters).upsert({
      'user_id': currentUserId,
      'filter_type': filterType,
      'updated_at': DateTime.now().toIso8601String(),
    }, onConflict: 'user_id');
    // Also denormalize onto profiles for fast reads
    await client
        .from(SparrowConstants.tableProfiles)
        .update({'comment_filter_type': filterType})
        .eq('id', currentUserId);
  }

  /// Get the current user's comment filter setting.
  Future<String> getCommentFilter() async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableCommentFilters)
        .select('filter_type')
        .eq('user_id', currentUserId)
        .maybeSingle();
    return response?['filter_type'] as String? ?? 'everyone';
  }

  /// Check whether a given user is allowed to comment on the current user's
  /// posts/reels, based on the comment filter setting.
  Future<bool> canCommentOnMyContent(String targetUserId) async {
    final filter = await getCommentFilter();
    if (filter == 'everyone') return true;
    if (filter == 'followers_only') {
      final isFollower = await client
          .from(SparrowConstants.tableFollows)
          .select('follower_id')
          .eq('follower_id', targetUserId)
          .eq('following_id', currentUser!.id)
          .maybeSingle();
      return isFollower != null;
    }
    if (filter == 'people_you_follow') {
      final isFollowing = await client
          .from(SparrowConstants.tableFollows)
          .select('following_id')
          .eq('follower_id', currentUser!.id)
          .eq('following_id', targetUserId)
          .maybeSingle();
      return isFollowing != null;
    }
    return true;
  }

  // ---------------------------------------------------------------------------
  // Stories — views and replies
  // ---------------------------------------------------------------------------

  /// List of profiles who viewed a given story (most recent first).
  Future<List<Map<String, dynamic>>> getStoryViews(String storyId) async {
    final response = await client
        .from(SparrowConstants.tableStoryViews)
        .select('''
          user_id,
          viewed_at,
          viewer:profiles!story_views_user_id_fkey (
            id, username, display_name, avatar_url
          )
        ''')
        .eq('story_id', storyId)
        .order('viewed_at', ascending: false);

    return List<Map<String, dynamic>>.from(response);
  }

  Future<List<Map<String, dynamic>>> getStoryPollVotes(
    String storyId,
    int elementIndex,
  ) async {
    final rows = await client
        .from(SparrowConstants.tableStoryPollVotes)
        .select('user_id, option_index')
        .eq('story_id', storyId)
        .eq('element_index', elementIndex);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> castStoryPollVote({
    required String storyId,
    required int elementIndex,
    required int optionIndex,
  }) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to vote on story polls.');
    await client.from(SparrowConstants.tableStoryPollVotes).upsert({
      'story_id': storyId,
      'element_index': elementIndex,
      'user_id': userId,
      'option_index': optionIndex,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: 'story_id,element_index,user_id');
  }

  Future<List<Map<String, dynamic>>> getStoryQuestionResponses(
    String storyId,
    int elementIndex,
  ) async {
    final rows = await client
        .from(SparrowConstants.tableStoryQuestionResponses)
        .select('''
          id, user_id, response, created_at,
          responder:profiles!story_question_responses_user_id_fkey(id, username, display_name, avatar_url)
        ''')
        .eq('story_id', storyId)
        .eq('element_index', elementIndex)
        .order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> submitStoryQuestionResponse({
    required String storyId,
    required int elementIndex,
    required String ownerId,
    required String response,
  }) async {
    final userId = currentUser?.id;
    final answer = response.trim();
    if (userId == null) throw StateError('Sign in to answer story questions.');
    if (userId == ownerId) throw ArgumentError('You cannot answer your own question.');
    if (answer.isEmpty || answer.length > 500) {
      throw ArgumentError('Answer must be between 1 and 500 characters.');
    }
    await client.from(SparrowConstants.tableStoryQuestionResponses).insert({
      'story_id': storyId,
      'element_index': elementIndex,
      'user_id': userId,
      'response': answer,
    });
    try {
      final profile = await getProfile(userId);
      final username = profile?['username'] as String?;
      if (username != null) {
        await createNotification(
          targetUserId: ownerId,
          type: 'story_question_response',
          title: '@$username',
          body: 'answered your story question',
          data: {'actor_id': userId, 'story_id': storyId},
        );
      }
    } catch (_) {
      // Persisted response is the source of truth; notification is best effort.
    }
  }

  /// Send a quick emoji reaction to a story and notify its owner.
  Future<void> reactToStory({
    required String storyId,
    required String ownerId,
    required String emoji,
  }) async {
    final userId = currentUser?.id;
    if (userId == null) throw StateError('Sign in to react to stories.');
    if (userId == ownerId) return;
    await client.from(SparrowConstants.tableStoryReactions).upsert({
      'story_id': storyId,
      'user_id': userId,
      'emoji': emoji,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: 'story_id,user_id');

    try {
      final profile = await getProfile(userId);
      final username = profile?['username'] as String?;
      if (username != null) {
        await createNotification(
          targetUserId: ownerId,
          type: 'story_reaction',
          title: '@$username',
          body: 'reacted $emoji to your story',
          data: {'actor_id': userId, 'story_id': storyId, 'emoji': emoji},
        );
      }
    } catch (_) {
      // Reaction is persisted; notification is best effort.
    }
  }

  /// Reply to a story by sending it to the owner's DM inbox.
  Future<void> createStoryReply({
    required String storyId,
    required String content,
    required String ownerId,
  }) async {
    final currentUserId = currentUser!.id;
    if (currentUserId == ownerId) return; // Can't reply to your own story

    // Find or create a direct conversation between the two users
    final conversationId = await _getOrCreateDirectConversation(
      currentUserId,
      ownerId,
    );

    // Send the reply message with a story reference
    await client.from(SparrowConstants.tableMessages).insert({
      'conversation_id': conversationId,
      'sender_id': currentUserId,
      'content': content,
      'message_type': 'story_reply',
      'story_id': storyId,
      'is_read': false,
      'created_at': DateTime.now().toIso8601String(),
    });

    // Notify the story owner
    final myProfile = await getProfile(currentUserId);
    final myUsername = myProfile?['username'] as String?;
    if (myUsername != null) {
      await createNotification(
        targetUserId: ownerId,
        type: 'story_reply',
        title: '@$myUsername',
        body: 'replied to your story',
        data: {
          'actor_id': currentUserId,
          'story_id': storyId,
          'conversation_id': conversationId,
        },
      );
    }
  }

  /// Replies to a story (as DM conversations), most recent first.
  Future<List<Map<String, dynamic>>> getStoryReplies(String storyId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableMessages)
        .select('''
          *,
          sender:profiles!messages_sender_id_fkey (
            id, username, display_name, avatar_url
          )
        ''')
        .eq('story_id', storyId)
        .eq('sender_id', currentUserId)
        .neq('message_type', 'story_reply') // stories' own replies are sent by owner
        .order('created_at', ascending: false);

    return List<Map<String, dynamic>>.from(response);
  }

  /// Find an existing direct conversation between two users, or create one
  /// atomically. The RPC derives the caller from the verified Auth JWT.
  Future<String> _getOrCreateDirectConversation(
    String userA,
    String userB,
  ) async {
    final user = currentUser;
    if (user == null ||
        user.isAnonymous ||
        user.id != userA ||
        userA == userB) {
      throw StateError('A valid sender and different recipient are required.');
    }
    final response = await client.rpc(
      'get_or_create_sparrow_direct_conversation',
      params: {'p_target_id': userB},
    );
    if (response is! String || response.isEmpty) {
      throw StateError('The conversation RPC returned an invalid ID.');
    }
    return response;
  }

  // ---------------------------------------------------------------------------
  // Messages — reactions
  // ---------------------------------------------------------------------------

  /// Add or replace the current user's emoji reaction on a message.
  Future<void> addMessageReaction(String messageId, String emoji) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableMessageReactions).upsert({
      'message_id': messageId,
      'user_id': currentUserId,
      'emoji': emoji,
      'created_at': DateTime.now().toIso8601String(),
    }, onConflict: 'message_id, user_id, emoji');
  }

  /// Remove the current user's reaction from a message.
  Future<void> removeMessageReaction(String messageId, String emoji) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableMessageReactions).delete()
        .eq('message_id', messageId)
        .eq('user_id', currentUserId)
        .eq('emoji', emoji);
  }

  /// Reactions for a message: {'reactions': {emoji: count}, 'userReactions': Set<String>}
  Future<Map<String, dynamic>> getMessageReactions(String messageId) async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableMessageReactions)
        .select('emoji, user_id')
        .eq('message_id', messageId);

    final reactions = <String, int>{};
    final userReactions = <String>{};
    for (final row in (response as List)) {
      final emoji = row['emoji'] as String;
      reactions[emoji] = (reactions[emoji] ?? 0) + 1;
      if (row['user_id'] == currentUserId) {
        userReactions.add(emoji);
      }
    }
    return {'reactions': reactions, 'userReactions': userReactions};
  }

  // ---------------------------------------------------------------------------
  // Messages — typing indicators
  // ---------------------------------------------------------------------------

  /// Mark the current user as typing in a conversation.
  /// Clients should call this on each keystroke and stopTyping when idle.
  Future<void> setTyping(String conversationId, bool isTyping) async {
    final currentUserId = currentUser!.id;
    if (isTyping) {
      final preferences = AppPreferencesService();
      await client.from(SparrowConstants.tableTypingIndicators).upsert({
        'conversation_id': conversationId,
        'user_id': currentUserId,
        'updated_at': DateTime.now().toIso8601String(),
        'indicator_text': preferences.typingIndicatorText,
        'indicator_emoji': preferences.typingIndicatorEmoji,
        'indicator_animation': preferences.typingIndicatorAnimation,
        'indicator_color': preferences.typingIndicatorColor,
      }, onConflict: 'conversation_id, user_id');
    } else {
      await client.from(SparrowConstants.tableTypingIndicators).delete()
        .eq('conversation_id', conversationId)
        .eq('user_id', currentUserId);
    }
  }

  Future<void> setCommentTyping({
    required String contentType,
    required String contentId,
    required bool isTyping,
  }) async {
    final userId = currentUser?.id;
    if (userId == null) return;
    final query = client.from(SparrowConstants.tableCommentTypingIndicators);
    if (!isTyping) {
      await query
          .delete()
          .eq('content_type', contentType)
          .eq('content_id', contentId)
          .eq('user_id', userId);
      return;
    }

    final preferences = AppPreferencesService();
    await query.upsert({
      'content_type': contentType,
      'content_id': contentId,
      'user_id': userId,
      'updated_at': DateTime.now().toIso8601String(),
      'indicator_text': preferences.typingIndicatorText,
      'indicator_emoji': preferences.typingIndicatorEmoji,
      'indicator_animation': preferences.typingIndicatorAnimation,
      'indicator_color': preferences.typingIndicatorColor,
    }, onConflict: 'content_type,content_id,user_id');
  }

  /// Get users currently typing in a conversation (within the last 3 seconds).
  Future<List<String>> getTypingUsers(String conversationId) async {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 3));
    final response = await client
        .from(SparrowConstants.tableTypingIndicators)
        .select('user_id')
        .eq('conversation_id', conversationId)
        .gte('updated_at', cutoff.toIso8601String());

    return (response as List)
        .map((r) => r['user_id'] as String?)
        .whereType<String>()
        .toList();
  }

  // ---------------------------------------------------------------------------
  // Messages — edit / delete
  // ---------------------------------------------------------------------------

  /// Edit a message's content. Only the sender can edit.
  Future<void> editMessage(String messageId, String newContent) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableMessages).update({
      'content': newContent,
      'edited_at': DateTime.now().toIso8601String(),
    }).eq('id', messageId).eq('sender_id', currentUserId);
  }

  /// Delete a message. Only the sender can delete.
  Future<void> deleteMessage(String messageId) async {
    final currentUserId = currentUser!.id;
    await client.from(SparrowConstants.tableMessages).delete()
        .eq('id', messageId)
        .eq('sender_id', currentUserId);
  }

  // ---------------------------------------------------------------------------
  // Conversations — group chats
  // ---------------------------------------------------------------------------

  /// Create a group and all of its participants in one atomic RPC.
  /// [name] is the group name, [avatarUrl] is an optional group avatar.
  Future<String> createGroupConversation({
    required List<String> participantIds,
    required String name,
    String? avatarUrl,
  }) async {
    final user = currentUser;
    if (user == null || user.isAnonymous) {
      throw StateError('Sign in to create a group conversation.');
    }
    final trimmedName = name.trim();
    if (trimmedName.isEmpty || trimmedName.length > 80) {
      throw ArgumentError('Group names must contain 1–80 characters.');
    }
    final distinctParticipants = participantIds.toSet().toList();
    if (distinctParticipants.any((id) => id.trim().isEmpty)) {
      throw ArgumentError('Participant IDs cannot be empty.');
    }

    final response = await client.rpc(
      'create_sparrow_group_conversation',
      params: {
        'p_name': trimmedName,
        'p_avatar_url': avatarUrl,
        'p_participant_ids': distinctParticipants,
      },
    );
    if (response is! String || response.isEmpty) {
      throw StateError('The group conversation RPC returned an invalid ID.');
    }
    return response;
  }

  /// Load a group's participants with their roles, owner first.
  Future<List<Map<String, dynamic>>> getGroupMembers(
    String conversationId,
  ) async {
    final response = await client
        .from(SparrowConstants.tableConversationParticipants)
        .select('''
          user_id,
          member_role,
          created_at,
          profiles:user_id (id, username, display_name, avatar_url)
        ''')
        .eq('conversation_id', conversationId)
        .order('created_at', ascending: true);

    final members = List<Map<String, dynamic>>.from(response as List);
    members.sort(compareGroupMembers);
    return members;
  }

  /// Update group conversation metadata (name, avatar) through the
  /// owner/admin RPC.
  Future<void> updateGroupConversation({
    required String conversationId,
    required String name,
    String? avatarUrl,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty || trimmedName.length > 80) {
      throw ArgumentError('Group names must contain 1–80 characters.');
    }
    if (avatarUrl != null && avatarUrl.length > 2048) {
      throw ArgumentError('Group avatar URL is too long.');
    }
    await client.rpc('update_sparrow_group_details', params: {
      'p_conversation_id': conversationId,
      'p_name': trimmedName,
      'p_avatar_url': avatarUrl,
    });
  }

  /// Add participants to a group (owner or admin). Returns how many new rows
  /// were created; the RPC ignores members who are already in the group.
  Future<int> addGroupParticipants({
    required String conversationId,
    required List<String> participantIds,
  }) async {
    final distinct = participantIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (distinct.isEmpty || distinct.length > 100) {
      throw ArgumentError('Provide between 1 and 100 distinct participant IDs.');
    }
    final response = await client.rpc(
      'add_sparrow_group_participants',
      params: {
        'p_conversation_id': conversationId,
        'p_user_ids': distinct,
      },
    );
    if (response is! int) {
      throw StateError('The group participant RPC returned an invalid count.');
    }
    return response;
  }

  /// Remove a participant. Owners and admins may remove members; any
  /// participant may remove themselves to leave the group.
  Future<void> removeGroupParticipant({
    required String conversationId,
    required String userId,
  }) async {
    await client.rpc('remove_sparrow_group_participant', params: {
      'p_conversation_id': conversationId,
      'p_user_id': userId,
    });
  }

  /// Leave a group conversation. When the owner leaves, the RPC transfers
  /// ownership to the earliest admin (or earliest member) first.
  Future<void> leaveGroupConversation(String conversationId) async {
    final userId = currentUser?.id;
    if (userId == null) {
      throw StateError('Sign in to leave a group conversation.');
    }
    await removeGroupParticipant(
      conversationId: conversationId,
      userId: userId,
    );
  }

  /// Promote a member to admin or demote an admin to member (owner only).
  Future<void> setGroupMemberRole({
    required String conversationId,
    required String userId,
    required String role,
  }) async {
    if (role != groupRoleAdmin && role != groupRoleMember) {
      throw ArgumentError('Roles must be admin or member.');
    }
    await client.rpc('set_sparrow_group_role', params: {
      'p_conversation_id': conversationId,
      'p_user_id': userId,
      'p_role': role,
    });
  }

  // ---------------------------------------------------------------------------
  // Conversations — message requests
  // ---------------------------------------------------------------------------

  /// Accept a pending message request so the conversation moves to the inbox.
  Future<void> acceptMessageRequest(String conversationId) async {
    await client.rpc('accept_sparrow_message_request', params: {
      'p_conversation_id': conversationId,
    });
  }

  /// Delete a pending message request. The recipient leaves the conversation;
  /// the sender keeps their copy and a later message starts a new request.
  Future<void> deleteMessageRequest(String conversationId) async {
    await client.rpc('delete_sparrow_message_request', params: {
      'p_conversation_id': conversationId,
    });
  }

  /// Pin or unpin a conversation for the signed-in user only.
  Future<void> setConversationPinned(String conversationId, bool pinned) async {
    await client.rpc('set_sparrow_conversation_pin', params: {
      'p_conversation_id': conversationId,
      'p_pinned': pinned,
    });
  }

  /// Adds [postId] to the caller's story. Returns the new story id, or null
  /// when the post has no media or is already in the caller's story.
  Future<String?> sharePostToStory(
    String postId, {
    String caption = '',
    bool closeFriendsOnly = false,
  }) async {
    final response = await client.rpc(
      'share_sparrow_post_to_story',
      params: {
        'p_post_id': postId,
        'p_caption': caption,
        'p_audience': closeFriendsOnly ? 'close_friends' : 'everyone',
      },
    );
    final value = response is List ? response.first : response;
    if (value is Map && value['share_sparrow_post_to_story'] is String) {
      return value['share_sparrow_post_to_story'] as String;
    }
    if (value is String) return value;
    if (value is Map && value['result'] is String) return value['result'] as String;
    return null;
  }

  /// Stores the resolved @-mentions of [storyId], replacing the previous set.
  Future<int> setStoryMentions(String storyId, List<String> userIds) async {
    final response = await client.rpc(
      'set_sparrow_story_mentions',
      params: {
        'p_story_id': storyId,
        'p_user_ids': userIds,
      },
    );
    final value = response is List ? response.first : response;
    if (value is Map && value['set_sparrow_story_mentions'] is int) {
      return value['set_sparrow_story_mentions'] as int;
    }
    if (value is int) return value;
    if (value is Map && value['result'] is int) return value['result'] as int;
    return 0;
  }

  /// Profiles mentioned in [storyId], newest first. Empty when the caller
  /// cannot see the story.
  Future<List<Map<String, dynamic>>> fetchStoryMentions(String storyId) async {
    final response = await client
        .from('story_mentions')
        .select('''
          mentioned_user_id,
          created_at,
          profile:mentioned_user_id (id, username, display_name, avatar_url)
        ''')
        .eq('story_id', storyId)
        .order('created_at', ascending: true);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Turns the disappearing-message timer on or off for [conversationId].
  /// Returns the stored timer (null when off).
  Future<int?> setConversationDisappearing(
    String conversationId,
    int seconds,
  ) async {
    final response = await client.rpc(
      'set_sparrow_disappearing_messages',
      params: {
        'p_conversation_id': conversationId,
        'p_seconds': seconds,
      },
    );
    final value = response is List ? response.first : response;
    if (value is Map && value['set_sparrow_disappearing_messages'] is int) {
      return value['set_sparrow_disappearing_messages'] as int;
    }
    if (value is int) return value;
    if (value is Map && value['result'] is int) return value['result'] as int;
    return null;
  }

  /// Deletes expired messages for the caller's conversations and returns how
  /// many rows were removed.
  Future<int> purgeExpiredMessages() async {
    final response = await client.rpc('purge_sparrow_expired_messages');
    final value = response is List ? response.first : response;
    if (value is Map && value['purge_sparrow_expired_messages'] is int) {
      return value['purge_sparrow_expired_messages'] as int;
    }
    if (value is int) return value;
    if (value is Map && value['result'] is int) return value['result'] as int;
    return 0;
  }

  /// Highlights belonging to [userId], newest first, with the cover story.
  Future<List<Map<String, dynamic>>> fetchHighlights(String userId) async {
    final response = await client
        .from('story_highlights')
        .select('''
          *,
          cover:cover_story_id (id, media_url, thumbnail_url, media_type)
        ''')
        .eq('user_id', userId)
        .order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Stories inside a highlight, in highlight order.
  Future<List<Map<String, dynamic>>> fetchHighlightStories(String highlightId) async {
    final response = await client
        .from('highlight_stories')
        .select('''
          position,
          story:story_id (*)
        ''')
        .eq('highlight_id', highlightId)
        .order('position', ascending: true);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Stories the signed-in user can highlight (their own, newest first).
  Future<List<Map<String, dynamic>>> fetchOwnHighlightableStories() async {
    final currentUserId = currentUser?.id;
    if (currentUserId == null) return [];
    final response = await client
        .from(SparrowConstants.tableStories)
        .select('id, media_url, thumbnail_url, media_type, caption, created_at')
        .eq('user_id', currentUserId)
        .order('created_at', ascending: false)
        .limit(60);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Create a highlight titled [title] containing [storyIds]; returns its id.
  Future<String> createHighlight(String title, List<String> storyIds) async {
    final response = await client.rpc('create_sparrow_highlight', params: {
      'p_title': title,
      'p_story_ids': storyIds,
    });
    return '$response';
  }

  /// Append stories to a highlight; returns how many were added.
  Future<int> addHighlightStories(String highlightId, List<String> storyIds) async {
    final response = await client.rpc('add_sparrow_highlight_stories', params: {
      'p_highlight_id': highlightId,
      'p_story_ids': storyIds,
    });
    return response is int ? response : int.tryParse('$response') ?? 0;
  }

  Future<void> removeHighlightStory(String highlightId, String storyId) async {
    await client.rpc('remove_sparrow_highlight_story', params: {
      'p_highlight_id': highlightId,
      'p_story_id': storyId,
    });
  }

  Future<void> setHighlightCover(String highlightId, String storyId) async {
    await client.rpc('set_sparrow_highlight_cover', params: {
      'p_highlight_id': highlightId,
      'p_story_id': storyId,
    });
  }

  Future<void> renameHighlight(String highlightId, String title) async {
    await client.rpc('rename_sparrow_highlight', params: {
      'p_highlight_id': highlightId,
      'p_title': title,
    });
  }

  Future<void> deleteHighlight(String highlightId) async {
    await client.rpc('delete_sparrow_highlight', params: {
      'p_highlight_id': highlightId,
    });
  }

  /// Replace the set of people tagged on one of your posts. Returns how many
  /// tags were stored.
  Future<int> setPostTags(String postId, List<String> userIds) async {
    final response = await client.rpc('set_sparrow_post_tags', params: {
      'p_post_id': postId,
      'p_user_ids': userIds,
    });
    return response is int ? response : int.tryParse('$response') ?? 0;
  }

  /// Remove one tag: the post author, or the tagged person themselves.
  Future<void> removePostTag(String postId, String userId) async {
    await client.rpc('remove_sparrow_post_tag', params: {
      'p_post_id': postId,
      'p_user_id': userId,
    });
  }

  /// Turn sharing of your activity status on or off for everyone else.
  Future<void> setActivityVisibility(bool visible) async {
    await client.rpc('set_sparrow_activity_visibility', params: {
      'p_visible': visible,
    });
  }

  /// Record that the signed-in user is active right now.
  Future<void> touchActivity() async {
    await client.rpc('touch_sparrow_activity');
  }

  /// Last-seen timestamps for [userIds], keyed by user id. Users who opted out
  /// are absent, and your own row is always included.
  Future<Map<String, String>> fetchActivity(List<String> userIds) async {
    if (userIds.isEmpty) return {};
    final response = await client.rpc('get_sparrow_activity', params: {
      'p_user_ids': userIds,
    });
    final result = <String, String>{};
    for (final row in response as List) {
      if (row is! Map) continue;
      final id = row['user_id'];
      final lastSeen = row['last_seen'];
      if (id is String && lastSeen is String) {
        result[id] = lastSeen;
      }
    }
    return result;
  }

  /// Whether the signed-in user shares their activity status. Null when there
  /// is no stored row yet, which means the default (visible).
  Future<bool?> fetchOwnActivityVisibility() async {
    final currentUserId = currentUser?.id;
    if (currentUserId == null) return null;
    final response = await client.rpc('get_sparrow_activity', params: {
      'p_user_ids': [currentUserId],
    });
    for (final row in response as List) {
      if (row is Map && row['user_id'] == currentUserId) {
        return row['show_activity'] == true;
      }
    }
    return null;
  }

  /// Copy a text message into other conversations the caller participates in.
  /// Returns how many conversations received a copy.
  Future<int> forwardMessage(
    String messageId,
    List<String> conversationIds,
  ) async {
    final response = await client.rpc('forward_sparrow_message', params: {
      'p_message_id': messageId,
      'p_destination_conversation_ids': conversationIds,
    });
    return response is int ? response : int.tryParse('$response') ?? 0;
  }

  // ---------------------------------------------------------------------------
  // Content Moderation — Reports
  // ---------------------------------------------------------------------------

  /// Report content (chirp, reel, comment, story, or profile).
  Future<void> reportContent({
    required String targetType,
    required String targetId,
    required String reason,
    String? description,
  }) async {
    final user = currentUser;
    if (user == null || user.isAnonymous) {
      throw StateError('Authentication required to report content.');
    }
    await client.from(SparrowConstants.tableReports).insert({
      'reporter_id': user.id,
      'target_type': targetType,
      'target_id': targetId,
      'reason': reason,
      'description': description,
      'status': 'pending',
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  /// Whether the signed-in user has an explicit moderator assignment.
  Future<bool> isModerator() async {
    final user = currentUser;
    if (user == null || user.isAnonymous) return false;
    final response = await client.rpc('is_sparrow_moderator');
    if (response is! bool) {
      throw StateError('Moderator verification returned an invalid response.');
    }
    return response;
  }

  /// List reports (moderator view). Optionally filter by status in PostgREST.
  Future<List<Map<String, dynamic>>> getReports({
    String? status,
    int limit = 50,
  }) async {
    if (limit <= 0) throw ArgumentError.value(limit, 'limit');
    if (!await isModerator()) {
      throw StateError('Moderator access is required.');
    }
    var query = client.from(SparrowConstants.tableReports).select('''
      *,
      reporter:profiles!reports_reporter_id_fkey(
        id, username, display_name, avatar_url
      )
    ''');
    if (status != null) query = query.eq('status', status);

    final response = await query
        .order('created_at', ascending: false)
        .limit(limit);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Get reports filed by the current user.
  Future<List<Map<String, dynamic>>> getMyReports() async {
    final currentUserId = currentUser!.id;
    final response = await client
        .from(SparrowConstants.tableReports)
        .select('*')
        .eq('reporter_id', currentUserId)
        .order('created_at', ascending: false);

    return List<Map<String, dynamic>>.from(response);
  }

  /// Record a moderator's review decision without claiming unsupported
  /// enforcement. Content removal and account enforcement need separate,
  /// authorized backend workflows and are not simulated here.
  Future<void> reviewReport({
    required String reportId,
    required String status,
    String? moderatorNotes,
  }) async {
    if (status != 'resolved' && status != 'dismissed') {
      throw ArgumentError.value(status, 'status');
    }
    final user = currentUser;
    if (user == null || user.isAnonymous || !await isModerator()) {
      throw StateError('Moderator access is required.');
    }
    final response = await client
        .from(SparrowConstants.tableReports)
        .update({
          'status': status,
          'reviewed_by': user.id,
          'reviewed_at': DateTime.now().toUtc().toIso8601String(),
          'action_taken': 'none',
          'moderator_notes': moderatorNotes,
        })
        .eq('id', reportId)
        .eq('status', 'pending')
        .select('id')
        .maybeSingle();
    if (response == null) {
      throw StateError('The report was not found or was already reviewed.');
    }
  }

  // ---------------------------------------------------------------------------
  // Content Moderation — Appeals
  // ---------------------------------------------------------------------------

  /// File an appeal against content removal or account action.
  Future<void> createAppeal({
    required String appealType,
    required String explanation,
    String? reportId,
  }) async {
    const allowedTypes = {
      'content_removal',
      'account_suspension',
      'account_termination',
    };
    if (!allowedTypes.contains(appealType)) {
      throw ArgumentError.value(appealType, 'appealType');
    }
    final trimmedExplanation = explanation.trim();
    if (trimmedExplanation.isEmpty || trimmedExplanation.length > 1000) {
      throw ArgumentError('Appeal explanations must contain 1–1000 characters.');
    }
    final user = currentUser;
    if (user == null || user.isAnonymous) {
      throw StateError('Sign in to file an appeal.');
    }
    final response = await client
        .from(SparrowConstants.tableAppeals)
        .insert({
          'appellant_id': user.id,
          'appeal_type': appealType,
          'report_id': reportId,
          'explanation': trimmedExplanation,
          'status': 'pending',
        })
        .select('id')
        .maybeSingle();
    if (response == null) {
      throw StateError('The appeal could not be saved. Please try again.');
    }
  }

  /// List appeals (moderator view), with filtering performed by PostgREST.
  Future<List<Map<String, dynamic>>> getAppeals({
    String? status,
    int limit = 50,
  }) async {
    if (limit <= 0) throw ArgumentError.value(limit, 'limit');
    if (!await isModerator()) {
      throw StateError('Moderator access is required.');
    }
    var query = client.from(SparrowConstants.tableAppeals).select('*');
    if (status != null) query = query.eq('status', status);
    final response = await query
        .order('created_at', ascending: false)
        .limit(limit);
    return List<Map<String, dynamic>>.from(response);
  }

  /// Get appeals filed by the current user.
  Future<List<Map<String, dynamic>>> getMyAppeals() async {
    final user = currentUser;
    if (user == null || user.isAnonymous) {
      throw StateError('Sign in to view your appeals.');
    }
    final response = await client
        .from(SparrowConstants.tableAppeals)
        .select('*')
        .eq('appellant_id', user.id)
        .order('created_at', ascending: false);

    return List<Map<String, dynamic>>.from(response);
  }

  /// Review an appeal (moderator action).
  Future<void> reviewAppeal({
    required String appealId,
    required String status,
    String? moderatorNotes,
  }) async {
    if (status != 'granted' && status != 'denied') {
      throw ArgumentError.value(status, 'status');
    }
    final user = currentUser;
    if (user == null || user.isAnonymous || !await isModerator()) {
      throw StateError('Moderator access is required.');
    }
    final response = await client
        .from(SparrowConstants.tableAppeals)
        .update({
          'status': status,
          'reviewed_by': user.id,
          'reviewed_at': DateTime.now().toUtc().toIso8601String(),
          'moderator_notes': moderatorNotes,
        })
        .eq('id', appealId)
        .eq('status', 'pending')
        .select('id')
        .maybeSingle();
    if (response == null) {
      throw StateError('The appeal was not found or was already reviewed.');
    }
  }

  // ---------------------------------------------------------------------------
  // Content Moderation — Content Flags
  // ---------------------------------------------------------------------------

  /// List unresolved content flags for an assigned moderator.
  Future<List<Map<String, dynamic>>> getUnresolvedFlags({
    int limit = 50,
  }) async {
    if (limit <= 0) throw ArgumentError.value(limit, 'limit');
    if (!await isModerator()) {
      throw StateError('Moderator access is required.');
    }
    final response = await client
        .from(SparrowConstants.tableContentFlags)
        .select('*')
        .eq('resolved', false)
        .order('created_at', ascending: false)
        .limit(limit);

    return List<Map<String, dynamic>>.from(response);
  }

  /// Mark a content flag as resolved and verify that a row changed.
  Future<void> resolveFlag(String flagId) async {
    if (!await isModerator()) {
      throw StateError('Moderator access is required.');
    }
    final response = await client
        .from(SparrowConstants.tableContentFlags)
        .update({'resolved': true})
        .eq('id', flagId)
        .eq('resolved', false)
        .select('id')
        .maybeSingle();
    if (response == null) {
      throw StateError('The flag was not found or was already resolved.');
    }
  }

  // ---------------------------------------------------------------------------
  // Creator Tools
  // ---------------------------------------------------------------------------

  /// Fetch creator-owned content and real interactions for analytics.
  ///
  /// Interaction queries are limited to [since] to bound their size. Content
  /// and current follows are still fetched in full so older content with new
  /// activity and the current follower total remain accurate.
  Future<CreatorAnalyticsData> getCreatorAnalytics({
    required DateTime since,
  }) async {
    final user = currentUser;
    if (user == null || user.isAnonymous) {
      throw StateError('Sign in to view creator analytics.');
    }
    final utcSince = since.toUtc();

    final initial = await Future.wait<List<Map<String, dynamic>>>([
      _fetchCreatorRows(
        table: SparrowConstants.tableChirps,
        select: 'id, user_id, caption, created_at',
        ownerColumn: 'user_id',
        ownerId: user.id,
      ),
      _fetchCreatorRows(
        table: SparrowConstants.tableReels,
        select: 'id, user_id, caption, created_at',
        ownerColumn: 'user_id',
        ownerId: user.id,
      ),
      _fetchCreatorRows(
        table: SparrowConstants.tableStories,
        select: 'id, user_id, caption, created_at',
        ownerColumn: 'user_id',
        ownerId: user.id,
      ),
      _fetchCreatorRows(
        table: SparrowConstants.tableFollows,
        select: 'follower_id, following_id, created_at',
        ownerColumn: 'following_id',
        ownerId: user.id,
      ),
    ]);

    final posts = initial[0];
    final reels = initial[1];
    final stories = initial[2];
    final follows = initial[3];
    final postIds = _creatorContentIds(posts);
    final reelIds = _creatorContentIds(reels);
    final storyIds = _creatorContentIds(stories);

    final interactions = await Future.wait<List<Map<String, dynamic>>>([
      _fetchCreatorRows(
        table: 'post_likes',
        select: 'post_id, user_id, created_at',
        contentColumn: 'post_id',
        contentIds: postIds,
        since: utcSince,
      ),
      _fetchCreatorRows(
        table: SparrowConstants.tableChirpComments,
        select: 'id, post_id, user_id, created_at',
        contentColumn: 'post_id',
        contentIds: postIds,
        since: utcSince,
      ),
      _fetchCreatorRows(
        table: SparrowConstants.tableChirpRechirps,
        select: 'post_id, user_id, created_at',
        contentColumn: 'post_id',
        contentIds: postIds,
        since: utcSince,
      ),
      _fetchCreatorRows(
        table: 'reel_likes',
        select: 'reel_id, user_id, created_at',
        contentColumn: 'reel_id',
        contentIds: reelIds,
        since: utcSince,
      ),
      _fetchCreatorRows(
        table: SparrowConstants.tableReelComments,
        select: 'id, reel_id, user_id, created_at',
        contentColumn: 'reel_id',
        contentIds: reelIds,
        since: utcSince,
      ),
      _fetchCreatorRows(
        table: SparrowConstants.tableReelRechirps,
        select: 'reel_id, user_id, created_at',
        contentColumn: 'reel_id',
        contentIds: reelIds,
        since: utcSince,
      ),
      _fetchCreatorRows(
        table: SparrowConstants.tableStoryViews,
        select: 'story_id, user_id, viewed_at',
        contentColumn: 'story_id',
        contentIds: storyIds,
        orderColumn: 'viewed_at',
        since: utcSince,
      ),
      _fetchCreatorRows(
        table: SparrowConstants.tableStoryReactions,
        select: 'story_id, user_id, emoji, created_at',
        contentColumn: 'story_id',
        contentIds: storyIds,
        since: utcSince,
      ),
    ]);

    return CreatorAnalyticsData.fromRows(
      posts: posts,
      reels: reels,
      stories: stories,
      postLikes: interactions[0],
      postComments: interactions[1],
      postRechirps: interactions[2],
      reelLikes: interactions[3],
      reelComments: interactions[4],
      reelRechirps: interactions[5],
      storyViews: interactions[6],
      storyReactions: interactions[7],
      follows: follows,
    );
  }

  List<String> _creatorContentIds(List<Map<String, dynamic>> rows) {
    return rows
        .map((row) => row['id'] as String?)
        .whereType<String>()
        .toList(growable: false);
  }

  /// Fetch available pages, chunking `IN` filters to keep URLs bounded.
  /// Stop at Supabase's 10,000-row window instead of presenting a potentially
  /// truncated analytics total as complete. Server-side aggregates are needed
  /// for creators whose owned data exceeds that direct Data API window.
  Future<List<Map<String, dynamic>>> _fetchCreatorRows({
    required String table,
    required String select,
    String? ownerColumn,
    String? ownerId,
    String? contentColumn,
    List<String>? contentIds,
    String orderColumn = 'created_at',
    DateTime? since,
  }) async {
    if (ownerColumn != null && ownerId == null) {
      throw ArgumentError('ownerId is required with ownerColumn.');
    }
    if (contentIds != null && contentColumn == null) {
      throw ArgumentError('contentColumn is required with contentIds.');
    }

    const pageSize = 500;
    const idChunkSize = 40;
    // Every caller selects these columns. Interaction/follow relations use
    // their composite unique keys because they do not have an id column.
    const compositeKeys = <String, List<String>>{
      'follows': ['follower_id', 'following_id'],
      'post_likes': ['post_id', 'user_id'],
      'post_reposts': ['post_id', 'user_id'],
      'reel_likes': ['reel_id', 'user_id'],
      'reel_reposts': ['reel_id', 'user_id'],
      'story_views': ['story_id', 'user_id'],
      'story_reactions': ['story_id', 'user_id'],
    };
    final tieBreakers = compositeKeys[table] ?? const ['id'];
    final chunks = <List<String>>[];
    if (contentIds == null) {
      chunks.add(const []);
    } else {
      for (var start = 0; start < contentIds.length; start += idChunkSize) {
        final end = start + idChunkSize < contentIds.length
            ? start + idChunkSize
            : contentIds.length;
        chunks.add(contentIds.sublist(start, end));
      }
    }

    final rows = <Map<String, dynamic>>[];
    for (final chunk in chunks) {
      var offset = 0;
      while (true) {
        dynamic query = client.from(table).select(select);
        if (ownerColumn != null) query = query.eq(ownerColumn, ownerId);
        if (contentIds != null) {
          query = query.inFilter(contentColumn!, chunk);
        }
        if (since != null) {
          query = query.gte(orderColumn, since.toIso8601String());
        }
        query = query.order(orderColumn, ascending: true);
        for (final column in tieBreakers) {
          query = query.order(column, ascending: true);
        }
        final response = await query.range(offset, offset + pageSize - 1);
        final page = List<Map<String, dynamic>>.from(response as List);
        rows.addAll(page);
        if (page.length < pageSize) break;

        offset += pageSize;
        if (offset >= 10000) {
          throw StateError(
            'Analytics for $table reached Supabase\'s 10,000-row direct '
            'paging window. A complete total cannot be verified with this '
            'query; use a server-side aggregate for this data set.',
          );
        }
      }
    }
    return rows;
  }
}