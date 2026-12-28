import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/staged_media_journal.dart';

const ownerId = '123e4567-e89b-42d3-a456-426614174000';
const reelId = '123e4567-e89b-42d3-a456-426614174001';
const sourceId = '123e4567-e89b-42d3-a456-426614174002';
const outputId = '123e4567-e89b-42d3-a456-426614174003';
const sourcePath = '$ownerId/$reelId/$sourceId';
const outputPath = '$ownerId/$reelId/$outputId';

void main() {
  group('StagedMediaJournal', () {
    test('cleans the exact source and output after a lost trim response', () async {
      final journal = StagedMediaJournal();
      journal.stage(bucket: 'reels', path: sourcePath, ownerId: ownerId);
      // This is the trim client's onRequestAttempt callback. No success
      // response or response-provided path is needed to make cleanup possible.
      journal.stage(bucket: 'reels', path: outputPath, ownerId: ownerId);
      final deleted = <String>[];

      final failures = await journal.cleanup(
        parentWriteAttempted: false,
        delete: (bucket, path) async => deleted.add('$bucket/$path'),
      );

      expect(failures, 0);
      expect(deleted, ['reels/$sourcePath', 'reels/$outputPath']);
    });

    test('does not delete the source again after confirmed deletion', () async {
      final journal = StagedMediaJournal();
      final source = journal.stage(
        bucket: 'reels',
        path: sourcePath,
        ownerId: ownerId,
      );
      journal.stage(bucket: 'reels', path: outputPath, ownerId: ownerId);
      journal.confirmDeleted(source);
      final deleted = <String>[];

      await journal.cleanup(
        parentWriteAttempted: false,
        delete: (bucket, path) async => deleted.add(path),
      );

      expect(deleted, [outputPath]);
    });

    test('refuses every deletion after an uncertain parent write', () async {
      final journal = StagedMediaJournal();
      journal.stage(bucket: 'reels', path: sourcePath, ownerId: ownerId);
      journal.stage(bucket: 'reels', path: outputPath, ownerId: ownerId);
      var deleteCalls = 0;

      final failures = await journal.cleanup(
        parentWriteAttempted: true,
        delete: (bucket, path) async {
          deleteCalls++;
        },
      );

      expect(failures, 0);
      expect(deleteCalls, 0);
    });

    test('attempts every exact object and reports cleanup failures', () async {
      final journal = StagedMediaJournal();
      journal.stage(bucket: 'reels', path: sourcePath, ownerId: ownerId);
      journal.stage(bucket: 'reels', path: outputPath, ownerId: ownerId);
      final deleted = <String>[];

      final failures = await journal.cleanup(
        parentWriteAttempted: false,
        delete: (bucket, path) async {
          deleted.add(path);
          if (path == sourcePath) throw StateError('Storage unavailable');
        },
      );

      expect(failures, 1);
      expect(deleted, [sourcePath, outputPath]);
    });

    test('rejects cross-owner, malformed, and duplicate cleanup targets', () async {
      final journal = StagedMediaJournal();
      expect(
        () => journal.stage(bucket: 'reels', path: sourcePath, ownerId: reelId),
        throwsArgumentError,
      );
      expect(
        () => journal.stage(
          bucket: 'reels',
          path: '$ownerId/$reelId/../$outputId',
          ownerId: ownerId,
        ),
        throwsArgumentError,
      );
      journal.stage(bucket: 'reels', path: sourcePath, ownerId: ownerId);
      expect(
        () => journal.stage(bucket: 'reels', path: sourcePath, ownerId: ownerId),
        throwsStateError,
      );

      var deleteCalls = 0;
      await journal.cleanup(
        parentWriteAttempted: false,
        delete: (bucket, path) async {
          deleteCalls++;
        },
      );
      expect(deleteCalls, 1);
    });
  });
}
