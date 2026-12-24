import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/creator_analytics.dart';

Map<String, dynamic> content(String id, DateTime publishedAt, String caption) => {
      'id': id,
      'caption': caption,
      'created_at': publishedAt.toIso8601String(),
    };

Map<String, dynamic> event(
  String contentColumn,
  String contentId,
  DateTime createdAt, {
  String dateColumn = 'created_at',
}) =>
    {
      contentColumn: contentId,
      dateColumn: createdAt.toIso8601String(),
    };

void main() {
  final now = DateTime.utc(2026, 12, 18, 12);
  final weekAgo = now.subtract(const Duration(days: 7));

  test('aggregates only real rows inside the selected period', () {
    final data = CreatorAnalyticsData.fromRows(
      posts: [
        content('old-post', now.subtract(const Duration(days: 20)), 'Old post'),
        content('new-post', now.subtract(const Duration(days: 1)), 'New post'),
      ],
      reels: [
        content('quiet-reel', now.subtract(const Duration(days: 30)), 'Quiet reel'),
      ],
      stories: [
        content('story', now.subtract(const Duration(hours: 2)), 'Story caption'),
      ],
      postLikes: [
        event('post_id', 'old-post', now.subtract(const Duration(hours: 1))),
        event('post_id', 'old-post', now.subtract(const Duration(days: 10))),
      ],
      postComments: [
        event('post_id', 'old-post', now.subtract(const Duration(days: 10))),
      ],
      postRechirps: [
        event('post_id', 'old-post', now.subtract(const Duration(hours: 2))),
      ],
      storyViews: [
        event('story_id', 'story', now.subtract(const Duration(hours: 1)),
            dateColumn: 'viewed_at'),
        event('story_id', 'story', now.subtract(const Duration(days: 8)),
            dateColumn: 'viewed_at'),
      ],
      storyReactions: [
        event('story_id', 'story', now.subtract(const Duration(minutes: 30))),
      ],
      follows: [
        {'created_at': now.subtract(const Duration(days: 1)).toIso8601String()},
        {'created_at': now.subtract(const Duration(days: 60)).toIso8601String()},
      ],
    );

    final snapshot = summarizeCreatorAnalytics(
      data,
      since: weekAgo,
      until: now,
    );

    expect(snapshot.publishedCount, 2); // new-post and story
    expect(snapshot.likeCount, 1);
    expect(snapshot.commentCount, 0);
    expect(snapshot.rechirpCount, 1);
    expect(snapshot.storyReactionCount, 1);
    expect(snapshot.engagementCount, 3);
    expect(snapshot.storyViewCount, 1);
    expect(snapshot.followerCount, 2);
    expect(snapshot.newCurrentFollowerCount, 1);
    expect(
      snapshot.items.map((stats) => stats.content.id),
      containsAll(['old-post', 'new-post', 'story']),
    );
    expect(
      snapshot.items.map((stats) => stats.content.id),
      isNot(contains('quiet-reel')),
    );

    final oldPost = snapshot.items.singleWhere(
      (stats) => stats.content.id == 'old-post',
    );
    expect(oldPost.publishedInPeriod, isFalse);
    expect(oldPost.engagements, 2);
  });

  test('uses an inclusive start and exclusive end', () {
    final data = CreatorAnalyticsData.fromRows(
      posts: [content('post', weekAgo, 'Boundary')],
      postLikes: [
        event('post_id', 'post', weekAgo),
        event('post_id', 'post', now),
      ],
    );

    final snapshot = summarizeCreatorAnalytics(
      data,
      since: weekAgo,
      until: now,
    );
    expect(snapshot.publishedCount, 1);
    expect(snapshot.likeCount, 1);
  });

  test('empty accounts produce zeroes rather than demo values', () {
    final snapshot = summarizeCreatorAnalytics(
      CreatorAnalyticsData.fromRows(),
      since: weekAgo,
      until: now,
    );

    expect(snapshot.items, isEmpty);
    expect(snapshot.publishedCount, 0);
    expect(snapshot.engagementCount, 0);
    expect(snapshot.storyViewCount, 0);
    expect(snapshot.followerCount, 0);
    expect(snapshot.newCurrentFollowerCount, 0);
  });

  test('rejects an invalid period and malformed backend rows', () {
    final data = CreatorAnalyticsData.fromRows();
    expect(
      () => summarizeCreatorAnalytics(data, since: now, until: weekAgo),
      throwsArgumentError,
    );
    expect(
      () => CreatorAnalyticsData.fromRows(
        posts: [
          {'id': 'broken', 'created_at': 'not-a-date'},
        ],
      ),
      throwsFormatException,
    );
    expect(
      () => CreatorAnalyticsData.fromRows(
        postLikes: [
          {'post_id': 'missing-content', 'created_at': now.toIso8601String()},
        ],
      ),
      returnsNormally,
    );
  });

  test('empty captions use only a content-type label', () {
    final data = CreatorAnalyticsData.fromRows(
      reels: [content('reel', now, '   ')],
    );
    expect(data.items.single.displayTitle, 'Reel');
    expect(data.items.single.id, 'reel');
  });
}
