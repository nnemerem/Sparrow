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
  Future<void>? _initializing;

  Future<void> init() async {
    if (_box != null) return;
    final pending = _initializing;
    if (pending != null) {
      await pending;
      return;
    }
    final opening = Hive.openBox('audio_studio');
    _initializing = opening;
    try {
      _box = await opening;
    } finally {
      if (identical(_initializing, opening)) _initializing = null;
    }
  }

  Future<Box> _readyBox() async {
    await init();
    final box = _box;
    if (box == null) {
      throw StateError('Audio Studio local storage could not be opened.');
    }
    return box;
  }

  Future<void> close() async {
    final pending = _initializing;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {
        return;
      }
    }
    final box = _box;
    _box = null;
    await box?.close();
  }

  Future<AudioStudioPreferences> getPreferences(String userId) async {
    final box = await _readyBox();
    final raw = box.get(_preferencesKey(userId));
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
    final box = await _readyBox();
    await box.put(_preferencesKey(userId), preferences.toJson());
  }

  Future<String?> getLastAssetId(String userId) async {
    final box = await _readyBox();
    final value = box.get(_lastKey(userId));
    return value is String && value.isNotEmpty ? value : null;
  }

  Future<void> setLastAssetId(String userId, String? assetId) async {
    final box = await _readyBox();
    if (assetId == null) {
      await box.delete(_lastKey(userId));
    } else {
      await box.put(_lastKey(userId), assetId);
    }
  }

  Future<AudioProject?> getProject({
    required String userId,
    required String assetId,
    required int durationMs,
    required AudioStudioPreferences preferences,
  }) async {
    final box = await _readyBox();
    final raw = box.get(_projectKey(userId, assetId));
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
    final box = await _readyBox();
    await box.put(
      _projectKey(userId, project.assetId),
      project.toJson(),
    );
  }

  Future<void> deleteProject(String userId, String assetId) async {
    final box = await _readyBox();
    await box.delete(_projectKey(userId, assetId));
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
