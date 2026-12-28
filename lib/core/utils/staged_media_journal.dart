import 'package:sparrow/services/media_service.dart';

typedef StagedMediaDeleter = Future<void> Function(String bucket, String path);

/// Exact Storage objects whose network mutation may have committed.
///
/// Call [stage] immediately before an upload/trim request, not after its
/// response arrives. A lost response can then still clean up the caller-generated
/// path without trusting response metadata. Once a parent row write is attempted,
/// [cleanup] refuses every deletion because that row may reference the objects.
class StagedMediaJournal {
  final List<MediaObjectReference> _objects = <MediaObjectReference>[];

  MediaObjectReference stage({
    required String bucket,
    required String path,
    required String ownerId,
  }) {
    MediaService.validateUploadPath(
      bucket: bucket,
      path: path,
      ownerId: ownerId,
    );
    final object = MediaObjectReference(bucket: bucket, path: path);
    if (_objects.contains(object)) {
      throw StateError('This exact Storage object is already staged.');
    }
    _objects.add(object);
    return object;
  }

  /// Forgets an object only after Storage confirmed its deletion.
  void confirmDeleted(MediaObjectReference object) {
    _objects.remove(object);
  }

  /// Attempts every still-staged object and returns the number left behind.
  ///
  /// The parent-write barrier lives here as well as in the caller so a future
  /// UI refactor cannot accidentally delete media referenced by an insert whose
  /// response was lost.
  Future<int> cleanup({
    required bool parentWriteAttempted,
    required StagedMediaDeleter delete,
  }) async {
    if (parentWriteAttempted) return 0;
    var failed = 0;
    for (final object in List<MediaObjectReference>.of(_objects)) {
      try {
        await delete(object.bucket, object.path);
      } catch (_) {
        failed++;
      }
    }
    return failed;
  }
}
