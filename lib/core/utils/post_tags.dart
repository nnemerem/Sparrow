/// Pure helpers for people tagging on posts (`post_tags` in
/// `20261218000015_post_tags.sql`).
///
/// Queries embed tags as `post_tags(user_id, profiles:user_id(username,
/// display_name, avatar_url))`; a flat `{user_id, username}` shape is also
/// accepted so older or hand-built maps still render.

/// Most people one post may tag (mirrors the database ceiling).
const int maxPostTags = 20;

/// A person that can be tagged in a post.
class TaggedPerson {
  const TaggedPerson({
    required this.id,
    required this.username,
    this.displayName,
    this.avatarUrl,
  });

  final String id;
  final String username;
  final String? displayName;
  final String? avatarUrl;

  String get label {
    final name = displayName?.trim() ?? '';
    return name.isNotEmpty ? name : username;
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'username': username,
        if (displayName != null) 'display_name': displayName,
        if (avatarUrl != null) 'avatar_url': avatarUrl,
      };
}

List<Map<String, dynamic>> _tagRows(Map<String, dynamic> post) {
  final tags = post['post_tags'];
  if (tags is! List) return const [];
  return tags.whereType<Map>().map(Map<String, dynamic>.from).toList();
}

Map<String, dynamic>? _profileOf(Map<String, dynamic> tag) {
  final profile = tag['profiles'];
  if (profile is Map) return Map<String, dynamic>.from(profile);
  // Flat shape: the tag row itself carries the profile fields.
  if (tag['username'] != null || tag['display_name'] != null) return tag;
  return null;
}

/// User ids tagged on [post], in embed order.
List<String> taggedUserIds(Map<String, dynamic> post) {
  final ids = <String>[];
  for (final tag in _tagRows(post)) {
    final id = tag['user_id'];
    if (id is String && id.isNotEmpty && !ids.contains(id)) ids.add(id);
  }
  return ids;
}

/// People tagged on [post], skipping rows without a usable username.
List<TaggedPerson> taggedPeople(Map<String, dynamic> post) {
  final people = <TaggedPerson>[];
  final seen = <String>{};
  for (final tag in _tagRows(post)) {
    final id = tag['user_id'];
    final profile = _profileOf(tag);
    final username = profile?['username']?.toString().trim() ?? '';
    if (id is! String || id.isEmpty || username.isEmpty || seen.contains(id)) {
      continue;
    }
    seen.add(id);
    people.add(
      TaggedPerson(
        id: id,
        username: username,
        displayName: profile?['display_name']?.toString(),
        avatarUrl: profile?['avatar_url']?.toString(),
      ),
    );
  }
  return people;
}

/// "with @alice and @bob", "with @alice, @bob and 3 others", or null when the
/// post tags nobody.
String? tagSummary(Map<String, dynamic> post, {int maxNames = 2}) {
  final people = taggedPeople(post);
  if (people.isEmpty) return null;
  final names = people.take(maxNames).map((person) => '@${person.username}').toList();
  final remaining = people.length - names.length;
  if (remaining > 0) {
    return 'with ${names.join(', ')} and $remaining other${remaining == 1 ? '' : 's'}';
  }
  if (names.length == 1) return 'with ${names.first}';
  return 'with ${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
}

/// Whether [currentUserId] may change this post's tags.
bool canEditPostTags(Map<String, dynamic> post, String? currentUserId) =>
    currentUserId != null && post['user_id'] == currentUserId;

/// Whether [currentUserId] may remove [taggedUserId] from [post]: the author
/// can remove anyone, and a tagged person can always remove themselves.
bool canRemoveTag(
  Map<String, dynamic> post,
  String? currentUserId,
  String taggedUserId,
) {
  if (currentUserId == null || taggedUserId.isEmpty) return false;
  return post['user_id'] == currentUserId || taggedUserId == currentUserId;
}