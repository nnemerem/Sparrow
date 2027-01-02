/// Per-post audience helpers (`posts.audience` in
/// `20261218000017_post_audience.sql`).
///
/// The audience narrows who may read a post inside the account's existing
/// audience: `public` is everyone who can view the profile, `followers` only
/// accepted followers, and `close_friends` only the owner's close friends.

const String postAudiencePublic = 'public';
const String postAudienceFollowers = 'followers';
const String postAudienceCloseFriends = 'close_friends';

/// Selectable audiences in the order the composer shows them.
const List<String> postAudienceOptions = [
  postAudiencePublic,
  postAudienceFollowers,
  postAudienceCloseFriends,
];

/// True when [audience] is one the database accepts.
bool isPostAudience(String? audience) =>
    audience == postAudiencePublic ||
    audience == postAudienceFollowers ||
    audience == postAudienceCloseFriends;

/// Human label; unknown or missing values fall back to "Public" so a legacy row
/// never renders as a blank or misleading badge.
String postAudienceLabel(String? audience) {
  if (audience == postAudienceFollowers) return 'Followers';
  if (audience == postAudienceCloseFriends) return 'Close friends';
  return 'Public';
}

/// One-line explanation shown under the picker.
String postAudienceDescription(String? audience) {
  if (audience == postAudienceFollowers) {
    return 'Only people who follow you can see this post.';
  }
  if (audience == postAudienceCloseFriends) {
    return 'Only your close friends can see this post.';
  }
  return 'Anyone who can see your profile can see this post.';
}

/// Badge text for a post, or null for public posts (no badge noise).
String? postAudienceBadge(String? audience) {
  if (!isPostAudience(audience) || audience == postAudiencePublic) return null;
  return postAudienceLabel(audience);
}