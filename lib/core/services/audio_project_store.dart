import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../models/audio/audio_project.dart';

/// Device-local project metadata. Only opaque asset IDs and edit settings are
/// stored: access tokens, R2 keys, signed URLs, and audio bytes are forbidden.
class AudioProjectStore {
  AudioProjectStore._internal();
  static final AudioProjectStore _instance = AudioProjectStore._internal();
  factory AudioProjectStore() => _instance;

  Box? _box;

  Future<void> init() async {
    _box ??= await Hive.openBox('audio_studio');
  }

  Future<void> close() async {
    await _box?.close();
    _box = null;
  }

  Future<AudioStudioPreferences> getPreferences(String userId) async {
    final raw = _box?.get(_preferencesKey(userId));
    if (raw is! Map) return const AudioStudioPreferences();
    try {
      return AudioStudioPreferences.fromJson(_deepStringMap(raw));
    } on FormatException {
      return const AudioStudioPreferences();
    } on TypeError {
      return const AudioStudioPreferences();
    }
  }

  Future<void> savePreferences(String userId, AudioStudioPreferences preferences) async {
    await _box?.put(_preferencesKey(userId), preferences.toJson());
  }

  Future<String?> getLastAssetId(String userId) async {
    final value = _box?.get(_lastKey(userId));
    return value is String && value.isNotEmpty ? value : null;
  }

  Future<void> setLastAssetId(String userId, String? assetId) async {
    if (assetId == null) {
      await _box?.delete(_lastKey(userId));
    } else {
      await _box?.put(_lastKey(userId), assetId);
    }
  }

  Future<AudioProject?> getProject({
    required String userId,
    required String assetId,
    required int durationMs,
    required AudioStudioPreferences preferences,
  }) async {
    final raw = _box?.get(_projectKey(userId, assetId));
    if (raw is! Map) return null;
    try {
      final project = AudioProject.fromJson(_deepStringMap(raw));
      // A copied/forwarded box entry must never cross local account boundaries.
      if (project.ownerId != userId || project.assetId != assetId) return null;
      return project.normalized(durationMs: durationMs, preferences: preferences);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<void> saveProject(String userId, AudioProject project) async {
    if (project.ownerId != userId) {
      throw ArgumentError('Cannot save another account\'s audio project.');
    }
    await _box?.put(
      _projectKey(userId, project.assetId),
      project.toJson(),
    );
  }

  Future<void> deleteProject(String userId, String assetId) async {
    await _box?.delete(_projectKey(userId, assetId));
    final last = await getLastAssetId(userId);
    if (last == assetId) await setLastAssetId(userId, null);
  }

  @visibleForTesting
  static String projectKey(String userId, String assetId) => _projectKey(userId, assetId);

  static Map<String, dynamic> _deepStringMap(Map raw) => raw.map(
    (key, value) => MapEntry(key.toString(), _deepValue(value)),
  );

  static dynamic _deepValue(dynamic value) {
    if (value is Map) return _deepStringMap(value);
    if (value is List) return value.map(_deepValue).toList();
    return value;
  }

  static String _projectKey(String userId, String assetId) => 'project:$userId:$assetId';
  static String _preferencesKey(String userId) => 'preferences:$userId';
  static String _lastKey(String userId) => 'last:$userId';
}
