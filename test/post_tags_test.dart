import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/post_tags.dart';

Map<String, dynamic> postWithTags(List<dynamic> tags) => {
      'id': 'p1',
      'user_id': 'author',
      'post_tags': tags,
    };

Map<String, dynamic> embedTag(String id, String username, {String? displayName}) => {
      'user_id': id,
      'profiles': {
        'username': username,
        if (displayName != null) 'display_name': displayName,
      },
    };

void main() {
  group('taggedUserIds / taggedPeople', () {
    test('reads the embedded profile shape', () {
      final post = postWithTags([
        embedTag('a', 'alice', displayName: 'Alice A'),
        embedTag('b', 'bob'),
      ]);
      expect(taggedUserIds(post), ['a', 'b']);
      final people = taggedPeople(post);
      expect(people.map((p) => p.username), ['alice', 'bob']);
      expect(people.first.label, 'Alice A');
      expect(people.last.label, 'bob');
    });

    test('accepts a flat tag row and skips unusable ones', () {
      final post = postWithTags([
        {'user_id': 'a', 'username': 'alice'},
        {'user_id': 'b'},
        {'user_id': '', 'username': 'ghost'},
        {'user_id': 'c', 'profiles': {'username': '   '}},
        {'user_id': 'a', 'username': 'alice-again'},
        'nope',
      ]);
      expect(taggedUserIds(post), ['a', 'b', 'c']);
      expect(taggedPeople(post).map((p) => p.username), ['alice']);
    });

    test('a post without tags yields nothing', () {
      expect(taggedUserIds({'id': 'p'}), isEmpty);
      expect(taggedPeople({'id': 'p'}), isEmpty);
      expect(taggedPeople({'post_tags': 'nope'}), isEmpty);
    });
  });

  group('tagSummary', () {
    test('one and two names', () {
      expect(
        tagSummary(postWithTags([embedTag('a', 'alice')])),
        'with @alice',
      );
      expect(
        tagSummary(postWithTags([embedTag('a', 'alice'), embedTag('b', 'bob')])),
        'with @alice and @bob',
      );
    });

    test('truncates with an "others" count', () {
      final post = postWithTags([
        embedTag('a', 'alice'),
        embedTag('b', 'bob'),
        embedTag('c', 'cara'),
      ]);
      expect(tagSummary(post), 'with @alice, @bob and 1 other');
      expect(tagSummary(post, maxNames: 3), 'with @alice, @bob and @cara');
    });

    test('no tags means no summary', () {
      expect(tagSummary({'id': 'p'}), isNull);
    });
  });

  group('canEditPostTags', () {
    test('only the author may change tags', () {
      final post = {'user_id': 'author'};
      expect(canEditPostTags(post, 'author'), isTrue);
      expect(canEditPostTags(post, 'someone-else'), isFalse);
      expect(canEditPostTags(post, null), isFalse);
    });
  });

  group('canRemoveTag', () {
    test('the author can remove any tag, a tagged person only their own', () {
      final post = {'user_id': 'author'};
      expect(canRemoveTag(post, 'author', 'someone'), isTrue);
      expect(canRemoveTag(post, 'someone', 'someone'), isTrue);
      expect(canRemoveTag(post, 'someone', 'other'), isFalse);
      expect(canRemoveTag(post, null, 'someone'), isFalse);
      expect(canRemoveTag(post, 'author', ''), isFalse);
    });
  });

  test('the client ceiling matches the database rule', () {
    expect(maxPostTags, 20);
  });
}