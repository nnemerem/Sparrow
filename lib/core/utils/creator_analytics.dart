/// Pure creator-analytics models and period aggregation.
///
/// These types contain only rows returned by Supabase. Mutable interaction
/// tables are not an append-only event ledger. The models deliberately do not
/// invent reach, impressions, demographics, or deleted-interaction history.

enum CreatorContentType {
  chirp,
  reel,
  story;

  String get label => switch (this) {
        CreatorContentType.chirp => 'Chirp',
        CreatorContentType.reel => 'Reel',
        CreatorContentType.story => 'Story',
      };
}

DateTime _utcDate(Object? value, String field) {
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('Missing $field timestamp.');
  }
  try {
    return DateTime.parse(value).toUtc();
  } on FormatException {
    throw FormatException('Invalid $field timestamp: $value');
  }
}

String _requiredId(Map<String, dynamic> row) {
  final id = row['id'];
  if (id is! String || id.isEmpty) {
    throw const FormatException('Creator content is missing its ID.');
  }
  return id;
}

List<DateTime> _eventDates(
  List<Map<String, dynamic>> rows,
  String dateColumn,
) {
  return List<DateTime>.unmodifiable(
    rows.map((row) => _utcDate(row[dateColumn], dateColumn)),
  );
}

Map<String, List<Map<String, dynamic>>> _groupedEvents(
  List<Map<String, dynamic>> rows,
  String contentColumn,
) {
  final grouped = <String, List<Map<String, dynamic>>>{};
  for (final row in rows) {
    final id = row[contentColumn];
    if (id is! String || id.isEmpty) {
      throw FormatException('Event is missing $contentColumn.');
    }
    grouped.putIfAbsent(id, () => []).add(row);
  }
  return grouped;
}

/// One item of creator-owned content and its real interaction timestamps.
class CreatorContentAnalytics {
  const CreatorContentAnalytics({
    required this.id,
    required this.type,
    required this.caption,
    required this.publishedAt,
    this.likeDates = const [],
    this.commentDates = const [],
    this.rechirpDates = const [],
    this.storyViewDates = const [],
    this.storyReactionDates = const [],
  });

  final String id;
  final CreatorContentType type;
  final String caption;
  final DateTime publishedAt;
  final List<DateTime> likeDates;
  final List<DateTime> commentDates;
  final List<DateTime> rechirpDates;
  final List<DateTime> storyViewDates;
  final List<DateTime> storyReactionDates;

  String get displayTitle {
    final trimmed = caption.trim();
    return trimmed.isEmpty ? type.label : trimmed;
  }

  factory CreatorContentAnalytics.fromRow(
    Map<String, dynamic> row,
    CreatorContentType type, {
    List<Map<String, dynamic>> likes = const [],
    List<Map<String, dynamic>> comments = const [],
    List<Map<String, dynamic>> rechirps = const [],
    List<Map<String, dynamic>> views = const [],
    List<Map<String, dynamic>> reactions = const [],
  }) {
    return CreatorContentAnalytics(
      id: _requiredId(row),
      type: type,
      caption: row['caption']?.toString() ?? '',
      publishedAt: _utcDate(row['created_at'], 'created_at'),
      likeDates: _eventDates(likes, 'created_at'),
      commentDates: _eventDates(comments, 'created_at'),
      rechirpDates: _eventDates(rechirps, 'created_at'),
      storyViewDates: _eventDates(views, 'viewed_at'),
      storyReactionDates: _eventDates(reactions, 'created_at'),
    );
  }
}

/// A snapshot of all creator-owned rows returned by the data service.
class CreatorAnalyticsData {
  const CreatorAnalyticsData._({
    required this.items,
    required this.followerDates,
  });

  final List<CreatorContentAnalytics> items;

  /// Creation dates for current follower relationships. Deleted follows are
  /// not present and therefore cannot be reconstructed as historical growth.
  final List<DateTime> followerDates;

  factory CreatorAnalyticsData.fromRows({
    List<Map<String, dynamic>> posts = const [],
    List<Map<String, dynamic>> reels = const [],
    List<Map<String, dynamic>> stories = const [],
    List<Map<String, dynamic>> postLikes = const [],
    List<Map<String, dynamic>> postComments = const [],
    List<Map<String, dynamic>> postRechirps = const [],
    List<Map<String, dynamic>> reelLikes = const [],
    List<Map<String, dynamic>> reelComments = const [],
    List<Map<String, dynamic>> reelRechirps = const [],
    List<Map<String, dynamic>> storyViews = const [],
    List<Map<String, dynamic>> storyReactions = const [],
    List<Map<String, dynamic>> follows = const [],
  }) {
    final postLikesById = _groupedEvents(postLikes, 'post_id');
    final postCommentsById = _groupedEvents(postComments, 'post_id');
    final postRechirpsById = _groupedEvents(postRechirps, 'post_id');
    final reelLikesById = _groupedEvents(reelLikes, 'reel_id');
    final reelCommentsById = _groupedEvents(reelComments, 'reel_id');
    final reelRechirpsById = _groupedEvents(reelRechirps, 'reel_id');
    final storyViewsById = _groupedEvents(storyViews, 'story_id');
    final storyReactionsById = _groupedEvents(storyReactions, 'story_id');

    List<CreatorContentAnalytics> contentFor(
      List<Map<String, dynamic>> rows,
      CreatorContentType type,
      Map<String, List<Map<String, dynamic>>> likes,
      Map<String, List<Map<String, dynamic>>> comments,
      Map<String, List<Map<String, dynamic>>> rechirps,
      Map<String, List<Map<String, dynamic>>> views,
      Map<String, List<Map<String, dynamic>>> reactions,
    ) {
      return rows.map((row) {
        final id = _requiredId(row);
        return CreatorContentAnalytics.fromRow(
          row,
          type,
          likes: likes[id] ?? const [],
          comments: comments[id] ?? const [],
          rechirps: rechirps[id] ?? const [],
          views: views[id] ?? const [],
          reactions: reactions[id] ?? const [],
        );
      }).toList(growable: false);
    }

    final empty = <String, List<Map<String, dynamic>>>{};
    final items = <CreatorContentAnalytics>[
      ...contentFor(posts, CreatorContentType.chirp, postLikesById,
          postCommentsById, postRechirpsById, empty, empty),
      ...contentFor(reels, CreatorContentType.reel, reelLikesById,
          reelCommentsById, reelRechirpsById, empty, empty),
      ...contentFor(stories, CreatorContentType.story, empty, empty, empty,
          storyViewsById, storyReactionsById),
    ];

    return CreatorAnalyticsData._(
      items: List.unmodifiable(items),
      followerDates: List.unmodifiable(
        follows.map((row) => _utcDate(row['created_at'], 'created_at')),
      ),
    );
  }
}

/// Real interaction totals for one content row inside a selected period.
class CreatorContentPeriodStats {
  const CreatorContentPeriodStats({
    required this.content,
    required this.publishedInPeriod,
    required this.likes,
    required this.comments,
    required this.rechirps,
    required this.storyViews,
    required this.storyReactions,
  });

  final CreatorContentAnalytics content;
  final bool publishedInPeriod;
  final int likes;
  final int comments;
  final int rechirps;
  final int storyViews;
  final int storyReactions;

  int get engagements => likes + comments + rechirps + storyReactions;
  bool get hasActivity => publishedInPeriod || engagements > 0 || storyViews > 0;
}

/// Aggregated values shown by the dashboard and insights screens.
class CreatorAnalyticsSnapshot {
  const CreatorAnalyticsSnapshot({
    required this.since,
    required this.until,
    required this.items,
    required this.publishedCount,
    required this.engagementCount,
    required this.storyViewCount,
    required this.followerCount,
    required this.newCurrentFollowerCount,
    required this.likeCount,
    required this.commentCount,
    required this.rechirpCount,
    required this.storyReactionCount,
  });

  final DateTime since;
  final DateTime until;
  final List<CreatorContentPeriodStats> items;
  final int publishedCount;
  final int engagementCount;
  final int storyViewCount;
  final int followerCount;
  final int newCurrentFollowerCount;
  final int likeCount;
  final int commentCount;
  final int rechirpCount;
  final int storyReactionCount;
}

int _inPeriod(Iterable<DateTime> dates, DateTime since, DateTime until) {
  return dates.where((date) {
    final utc = date.toUtc();
    return !utc.isBefore(since) && utc.isBefore(until);
  }).length;
}

CreatorAnalyticsSnapshot summarizeCreatorAnalytics(
  CreatorAnalyticsData data, {
  required DateTime since,
  required DateTime until,
}) {
  final start = since.toUtc();
  final end = until.toUtc();
  if (!start.isBefore(end)) {
    throw ArgumentError('The analytics period must have a positive duration.');
  }

  final allStats = data.items.map((content) {
    return CreatorContentPeriodStats(
      content: content,
      publishedInPeriod: _inPeriod([content.publishedAt], start, end) == 1,
      likes: _inPeriod(content.likeDates, start, end),
      comments: _inPeriod(content.commentDates, start, end),
      rechirps: _inPeriod(content.rechirpDates, start, end),
      storyViews: _inPeriod(content.storyViewDates, start, end),
      storyReactions: _inPeriod(content.storyReactionDates, start, end),
    );
  }).toList(growable: false);

  final active = allStats.where((stats) => stats.hasActivity).toList()
    ..sort((a, b) {
      final byDate = b.content.publishedAt.compareTo(a.content.publishedAt);
      return byDate != 0 ? byDate : a.content.id.compareTo(b.content.id);
    });

  int total(int Function(CreatorContentPeriodStats stats) value) {
    return allStats.fold(0, (sum, stats) => sum + value(stats));
  }

  return CreatorAnalyticsSnapshot(
    since: start,
    until: end,
    items: List.unmodifiable(active),
    publishedCount: allStats.where((stats) => stats.publishedInPeriod).length,
    engagementCount: total((stats) => stats.engagements),
    storyViewCount: total((stats) => stats.storyViews),
    followerCount: data.followerDates.length,
    newCurrentFollowerCount: _inPeriod(data.followerDates, start, end),
    likeCount: total((stats) => stats.likes),
    commentCount: total((stats) => stats.comments),
    rechirpCount: total((stats) => stats.rechirps),
    storyReactionCount: total((stats) => stats.storyReactions),
  );
}
