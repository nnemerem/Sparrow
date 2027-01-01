/// Formatting and parsing for activity status ("Active now", "Active 5m ago").
///
/// The server only returns a last-seen timestamp for users who opted in
/// (`get_sparrow_activity` in `20261218000014_activity_status.sql`), so a null
/// timestamp here means "this person hides their activity" and no label is
/// shown.

/// A user seen within this window counts as active right now.
const Duration activeNowWindow = Duration(minutes: 5);

/// Human label for a last-seen timestamp, or null when activity is hidden or
/// the timestamp is missing/malformed.
String? activityLabel(String? lastSeenIso, {DateTime? now}) {
  if (lastSeenIso == null || lastSeenIso.trim().isEmpty) return null;
  final lastSeen = DateTime.tryParse(lastSeenIso.trim());
  if (lastSeen == null) return null;

  final reference = now ?? DateTime.now();
  final elapsed = reference.difference(lastSeen.toLocal());

  // Clock skew or a future timestamp: treat as active now rather than
  // inventing a negative age.
  if (elapsed <= activeNowWindow) return 'Active now';
  if (elapsed < const Duration(hours: 1)) {
    return 'Active ${elapsed.inMinutes}m ago';
  }
  if (elapsed < const Duration(days: 1)) {
    return 'Active ${elapsed.inHours}h ago';
  }
  if (elapsed < const Duration(days: 2)) return 'Active yesterday';
  return 'Active ${elapsed.inDays}d ago';
}

/// Indexes `get_sparrow_activity` rows by user id for O(1) lookups in the UI.
Map<String, String> activityByUser(List<dynamic> rows) {
  final result = <String, String>{};
  for (final row in rows) {
    if (row is! Map) continue;
    final id = row['user_id'];
    final lastSeen = row['last_seen'];
    if (id is String && id.isNotEmpty && lastSeen is String && lastSeen.isNotEmpty) {
      result[id] = lastSeen;
    }
  }
  return result;
}