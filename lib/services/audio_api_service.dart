import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/constants.dart';
import '../core/models/audio/audio_asset.dart';
import '../core/models/audio/audio_project.dart';
import '../core/models/audio/audio_render.dart';
import '../core/models/reel_trim.dart';
import '../core/utils/feed_pagination.dart';
import '../features/audio/audio_catalog_page.dart';
import '../features/audio/audio_catalog_pagination.dart';
import 'audio/audio_export_saver.dart';
import 'audio/audio_sha256.dart';
import 'media_service.dart';

class AudioApiException implements Exception {
  final int statusCode;
  final String code;
  final String message;

  const AudioApiException(this.statusCode, this.code, this.message);

  @override
  String toString() => message;
}

@immutable
class AudioLocalUpload {
  final PlatformFile file;
  final int byteSize;
  final String sha256;
  final String contentType;

  const AudioLocalUpload({
    required this.file,
    required this.byteSize,
    required this.sha256,
    required this.contentType,
  });
}

/// Authenticated client for the private Node/FFmpeg service and Supabase
/// metadata. R2 credentials and the service-role key never enter this class.
class AudioApiService {
  static const int maxImportBytes = 200 * 1024 * 1024;
  static const int maxExportBytes = 2 * 1024 * 1024 * 1024;
  static const int maxLegacyWebExportBytes = 64 * 1024 * 1024;
  static const int maxLegacyNativeExportBytes = 256 * 1024 * 1024;
  static const Duration signedUrlRefreshSkew = Duration(seconds: 30);
  static final String listColumns = [
    'id', 'owner_id', 'source_asset_id', 'kind', 'original_name', 'title',
    'mime_type', 'byte_size', 'sha256', 'duration_ms', 'sample_rate',
    'channels', 'waveform', 'edit_settings', 'status', 'visibility',
    'created_at', 'updated_at',
  ].join(',');

  static final AudioApiService _instance = AudioApiService._internal();
  factory AudioApiService() => _instance;

  final String? _baseUrlOverride;
  final Future<String> Function()? _tokenOverride;
  final String? Function()? _userIdOverride;
  final SupabaseClient? _supabaseOverride;
  final DateTime Function()? _clock;
  final http.Client _client;
  final Map<String, _PlaybackCacheEntry> _playbackCache = {};
  int _cacheGeneration = 0;
  String? _cacheAccount;

  AudioApiService._internal()
      : _baseUrlOverride = null,
        _tokenOverride = null,
        _userIdOverride = null,
        _supabaseOverride = null,
        _clock = null,
        _client = http.Client();

  @visibleForTesting
  AudioApiService.withDependencies({
    required String baseUrl,
    required Future<String> Function() accessToken,
    String? Function()? currentUserId,
    SupabaseClient? supabase,
    http.Client? client,
    DateTime Function()? clock,
  })  : _baseUrlOverride = baseUrl,
        _tokenOverride = accessToken,
        _userIdOverride = currentUserId,
        _supabaseOverride = supabase,
        _clock = clock,
        _client = client ?? http.Client();

  DateTime get _now => _clock?.call() ?? DateTime.now().toUtc();

  String? get _configuredBaseUrl => _normalizeBaseUrl(
    _baseUrlOverride ?? SparrowConstants.audioApiUrl,
  );

  bool get isConfigured => _configuredBaseUrl != null;

  SupabaseClient get _supabase {
    final override = _supabaseOverride;
    if (override != null) return override;
    return Supabase.instance.client;
  }

  String? get _userId {
    final override = _userIdOverride;
    if (override != null) return override();
    try {
      return Supabase.instance.client.auth.currentUser?.id;
    } on AssertionError {
      return null;
    }
  }

  static String? _normalizeBaseUrl(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) {
      return null;
    }
    final path = uri.path.endsWith('/') ? uri.path.substring(0, uri.path.length - 1) : uri.path;
    return uri.replace(path: path).toString();
  }

  Future<String> _accessToken() async {
    final override = _tokenOverride;
    if (override != null) return override();
    final auth = _supabase.auth;
    var session = auth.currentSession;
    final expiresAt = session?.expiresAt;
    if (session != null && expiresAt != null &&
        expiresAt <= _now.add(const Duration(seconds: 30)).millisecondsSinceEpoch ~/ 1000) {
      final refreshed = await auth.refreshSession();
      session = refreshed.session;
    }
    final token = session?.accessToken;
    if (token == null || token.isEmpty) {
      throw const AudioApiException(401, 'authentication_required', 'Sign in to use Audio Studio.');
    }
    return token;
  }

  Future<http.Response> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 30),
    List<int> expectedStatus = const [200, 201, 202, 204],
    void Function()? onRequestAttempt,
  }) async {
    final base = _configuredBaseUrl;
    if (base == null) {
      throw const AudioApiException(
        503,
        'audio_not_configured',
        'Audio Studio needs an HTTPS audio-service URL. Ask the maintainer to configure AUDIO_API_URL.',
      );
    }
    final token = await _accessToken();
    final uri = Uri.parse('$base$path');
    final request = http.Request(method, uri)
      ..headers.addAll({
        'Authorization': 'Bearer $token',
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json',
      });
    if (body != null) request.body = jsonEncode(body);
    // Configuration, auth and request construction have all succeeded. From
    // this point a lost response may hide a committed server-side mutation.
    onRequestAttempt?.call();
    final response = await _send(request, timeout);
    if (!expectedStatus.contains(response.statusCode)) {
      if (response.statusCode == 401) clearCache();
      throw _responseError(response);
    }
    return response;
  }

  Future<http.Response> _send(http.BaseRequest request, Duration timeout) async {
    final streamed = await _client.send(request).timeout(timeout);
    return http.Response.fromStream(streamed).timeout(timeout);
  }

  AudioApiException _responseError(http.Response response) {
    String code = 'audio_request_failed';
    String message = 'The audio service could not complete the request.';
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final error = decoded['error'];
        if (error is Map<String, dynamic>) {
          if (error['code'] is String) code = error['code'] as String;
          if (error['message'] is String) message = error['message'] as String;
        }
      }
    } on FormatException {
      // Keep the generic, non-sensitive fallback for proxies/HTML errors.
    }
    return AudioApiException(response.statusCode, code, message);
  }

  Map<String, dynamic> _jsonMap(http.Response response) {
    if (response.statusCode == 204 || response.body.isEmpty) return const {};
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid audio-service response.');
    }
    return decoded;
  }

  Future<AudioUploadTicket> createUpload({
    required String fileName,
    required String contentType,
    required int byteSize,
    String? title,
  }) async {
    final response = await _request('POST', '/v1/audio/uploads', body: {
      'fileName': fileName,
      'contentType': contentType,
      'byteSize': byteSize,
      if (title != null) 'title': title,
    });
    return AudioUploadTicket.fromJson(_jsonMap(response), _now);
  }

  Future<AudioLocalUpload> inspectLocalFile(PlatformFile file) async {
    final dot = file.name.lastIndexOf('.');
    final extension = (file.extension ??
            (dot >= 0 ? file.name.substring(dot + 1) : ''))
        .toLowerCase();
    final contentType = _contentTypes[extension];
    if (contentType == null) {
      throw const AudioApiException(
        415,
        'unsupported_audio_format',
        'Use an MP3, WAV, OGG, FLAC, M4A, or AAC audio file.',
      );
    }
    final reportedSize = file.lengthSync() ?? await file.length();
    final hash = AudioSha256();
    var counted = 0;
    try {
      await for (final List<int> chunk in file.readAsByteStream()) {
        counted += chunk.length;
        if (counted > maxImportBytes) {
          throw const AudioApiException(413, 'audio_too_large', 'Audio imports are limited to 200 MB.');
        }
        hash.add(chunk);
      }
    } catch (_) {
      try {
        await hash.close();
      } catch (_) {
        // Preserve the file-stream error.
      }
      rethrow;
    }
    final digest = await hash.close();
    final byteSize = reportedSize ?? counted;
    if (byteSize != counted || byteSize < 1) {
      throw const AudioApiException(409, 'file_changed', 'The selected file changed while it was being read.');
    }
    return AudioLocalUpload(
      file: file,
      byteSize: byteSize,
      sha256: digest,
      contentType: contentType,
    );
  }

  Future<AudioAsset> uploadLocalFile(
    PlatformFile file, {
    String? title,
    void Function(double progress)? onProgress,
  }) async {
    final local = await inspectLocalFile(file);
    final ticket = await createUpload(
      fileName: file.name,
      contentType: local.contentType,
      byteSize: local.byteSize,
      title: title,
    );
    var completionAttempted = false;
    try {
      // Only Content-Type goes to R2. In particular, the Supabase bearer token
      // from _request() is never copied onto this presigned upload request.
      final uploadRequest = http.StreamedRequest('PUT', Uri.parse(ticket.uploadUrl))
        ..headers['Content-Type'] = ticket.contentType
        ..contentLength = local.byteSize;
      final responseFuture = _client.send(uploadRequest);
      try {
        var sent = 0;
        await for (final chunk in local.file.readAsByteStream()) {
          sent += chunk.length;
          if (sent > local.byteSize) {
            throw const AudioApiException(409, 'file_changed', 'The selected file grew during upload.');
          }
          uploadRequest.sink.add(chunk);
          onProgress?.call(sent / local.byteSize);
        }
        if (sent != local.byteSize) {
          throw const AudioApiException(409, 'file_changed', 'The selected file changed during upload.');
        }
        await uploadRequest.sink.close();
      } catch (error) {
        await uploadRequest.sink.close().catchError((_) {});
        try {
          await responseFuture;
        } catch (_) {
          // Preserve the local file/stream error rather than a secondary HTTP error.
        }
        rethrow;
      }
      final streamed = await responseFuture.timeout(const Duration(minutes: 10));
      final response = await http.Response.fromStream(streamed);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw AudioApiException(
          response.statusCode,
          'upload_failed',
          'Cloudflare R2 did not accept the upload. Retry the import.',
        );
      }
      completionAttempted = true;
      final complete = await _request(
        'POST',
        '/v1/audio/uploads/${ticket.assetId}/complete',
        body: {'sha256': local.sha256, 'byteSize': local.byteSize},
        timeout: const Duration(minutes: 10),
      );
      final payload = _jsonMap(complete);
      final asset = payload['asset'];
      if (asset is! Map<String, dynamic>) throw const FormatException('Missing uploaded asset.');
      return AudioAsset.fromJson(asset);
    } catch (error) {
      // Before completion there is no ready asset whose committed response we
      // could accidentally delete. After completion is attempted, leave any
      // ambiguous result for explicit user cleanup instead.
      if (!completionAttempted) {
        try {
          await deleteAsset(ticket.assetId);
        } catch (cleanupError) {
          debugPrint('Partial audio upload cleanup failed: $cleanupError');
        }
      }
      rethrow;
    }
  }

  Future<AudioPlayback> getPlayback(
    String assetId, {
    AudioParentType? parentType,
    String? parentId,
    bool download = false,
    bool forceRefresh = false,
  }) async {
    if ((parentType == null) != (parentId == null)) {
      throw ArgumentError('parentType and parentId must be supplied together.');
    }
    final purpose = download ? 'download' : 'preview';
    final userId = _userId;
    if (_cacheAccount != userId) {
      _cacheAccount = userId;
      clearCache();
    }
    final key = '$userId|$assetId|${parentType?.wireName}|$parentId|$purpose';
    final cached = _playbackCache[key];
    if (!forceRefresh && cached != null && _now.add(signedUrlRefreshSkew).isBefore(cached.expiresAt)) {
      return cached.playback;
    }
    final generation = _cacheGeneration;
    final response = await _request('POST', '/v1/audio/assets/$assetId/playback', body: {
      if (parentType != null) 'parentType': parentType.wireName,
      if (parentId != null) 'parentId': parentId,
      'purpose': purpose,
    });
    final payload = _jsonMap(response);
    final url = payload['url'];
    final expiresIn = payload['expiresIn'];
    final rawAsset = payload['asset'];
    if (url is! String || url.isEmpty ||
        expiresIn is! num || !expiresIn.isFinite || expiresIn < 1 ||
        expiresIn > 604800 || expiresIn != expiresIn.truncateToDouble() ||
        rawAsset is! Map<String, dynamic>) {
      throw const FormatException('Invalid playback response.');
    }
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        uri.userInfo.isNotEmpty || uri.hasFragment) {
      throw const FormatException('Invalid signed playback URL.');
    }
    final asset = AudioAsset.fromJson(rawAsset);
    if (asset.id != assetId) {
      throw const FormatException('Playback asset does not match the request.');
    }
    final playback = AudioPlayback(
      url: url,
      expiresAt: _now.add(Duration(seconds: expiresIn.toInt())),
      asset: asset,
    );
    if (generation != _cacheGeneration) {
      throw const AudioApiException(409, 'authorization_changed', 'Account access changed; retry playback.');
    }
    if (userId != null && !download) _playbackCache[key] = _PlaybackCacheEntry(playback);
    return playback;
  }

  Future<AudioAsset> extractAudio(
    String mediaReference, {
    AudioParentType? parentType,
    String? parentId,
  }) async {
    if (!mediaReference.startsWith('supabase://')) {
      throw const AudioApiException(400, 'invalid_source', 'Choose a private Sparrow video reference.');
    }
    final response = await _request('POST', '/v1/audio/extractions', body: {
      'mediaReference': mediaReference,
      if (parentType != null) 'parentType': parentType.wireName,
      if (parentId != null) 'parentId': parentId,
    }, timeout: const Duration(minutes: 10));
    final asset = _jsonMap(response)['asset'];
    if (asset is! Map<String, dynamic>) throw const FormatException('Missing extracted asset.');
    return AudioAsset.fromJson(asset);
  }

  Future<AudioRenderJob> render(AudioProject project, {required bool useLoopRange}) async {
    final response = await _request(
      'POST',
      '/v1/audio/assets/${project.assetId}/render',
      body: {'settings': project.renderSettings(useLoopRange: useLoopRange)},
    );
    final job = _jsonMap(response)['job'];
    if (job is! Map<String, dynamic>) throw const FormatException('Missing render job.');
    return AudioRenderJob.fromJson(job);
  }

  Future<AudioRenderJob> getRenderJob(String jobId) async {
    final response = await _request('GET', '/v1/audio/render-jobs/$jobId');
    final job = _jsonMap(response)['job'];
    if (job is! Map<String, dynamic>) throw const FormatException('Missing render job.');
    return AudioRenderJob.fromJson(job);
  }

  Future<AudioRenderJob> waitForRender(
    String jobId, {
    void Function(AudioRenderJob job)? onUpdate,
    Duration timeout = const Duration(minutes: 15),
  }) async {
    final deadline = _now.add(timeout);
    while (_now.isBefore(deadline)) {
      final job = await getRenderJob(jobId);
      onUpdate?.call(job);
      if (job.status == AudioRenderStatus.ready) {
        if (job.resultAssetId == null) throw const FormatException('Render completed without an asset.');
        return job;
      }
      if (job.status == AudioRenderStatus.failed) {
        throw AudioApiException(
          409,
          job.errorCode ?? 'render_failed',
          'The high-quality render failed. Try a shorter A/B range or retry.',
        );
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    throw const AudioApiException(408, 'render_timeout', 'Render status timed out. Check the job again shortly.');
  }

  /// Trims an owner-staged private Reel through the authenticated FFmpeg
  /// service. The output path is caller-generated so cleanup never depends on
  /// an arbitrary URL or path returned by the service.
  Future<ReelTrimmedMedia> trimReelVideo({
    required String sourceReference,
    required String outputPath,
    required int startMs,
    required int endMs,
    void Function()? onRequestAttempt,
  }) async {
    final range = ReelTrimRange.milliseconds(startMs, endMs);
    final userId = _userId;
    if (userId == null) {
      throw const AudioApiException(
        401,
        'authentication_required',
        'Sign in to trim a Reel.',
      );
    }
    MediaService.validateUploadPath(
      bucket: SparrowConstants.bucketReels,
      path: outputPath,
      ownerId: userId,
    );
    final source = MediaService.parseObjectReference(sourceReference);
    final sourceParts = source?.path.split('/');
    final outputParts = outputPath.split('/');
    if (source == null || source.bucket != SparrowConstants.bucketReels ||
        sourceParts == null || sourceParts.length != 3 || sourceParts[0] != userId ||
        sourceParts[1] != outputParts[1] || source.path == outputPath) {
      throw ArgumentError('The source and trimmed output must belong to the same Reel.');
    }

    try {
      final response = await _request(
        'POST',
        '/v1/reels/trims',
        body: {
          'mediaReference': sourceReference,
          'outputObjectId': outputParts.last,
          'startMs': range.startMs,
          'endMs': range.endMs,
        },
        timeout: const Duration(minutes: 15),
        expectedStatus: const [201],
        onRequestAttempt: onRequestAttempt,
      );
      return ReelTrimmedMedia.fromJson(
        _jsonMap(response),
        expectedPath: outputPath,
      );
    } on AudioApiException catch (error) {
      if (error.code == 'audio_not_configured') {
        throw const AudioApiException(
          503,
          'media_not_configured',
          'Reel trimming needs an HTTPS media-service URL. Ask the maintainer to configure AUDIO_API_URL.',
        );
      }
      if (error.statusCode == 401 && error.code == 'authentication_required') {
        throw const AudioApiException(
          401,
          'authentication_required',
          'Sign in to trim a Reel.',
        );
      }
      rethrow;
    }
  }

  Future<List<AudioAsset>> listMyAssets({int limit = 100}) async {
    final userId = _userId;
    if (userId == null) throw const AudioApiException(401, 'authentication_required', 'Sign in to open your library.');
    final response = await _supabase.from(SparrowConstants.tableAudioAssets)
        .select(listColumns)
        .eq('owner_id', userId)
        .order('created_at', ascending: false)
        .limit(limit.clamp(1, 100));
    final assets = <AudioAsset>[];
    for (final row in response) {
      try {
        assets.add(AudioAsset.fromJson(Map<String, dynamic>.from(row)));
      } on FormatException catch (error) {
        debugPrint('Skipping malformed audio metadata: $error');
      } on TypeError catch (error) {
        debugPrint('Skipping malformed audio metadata: $error');
      }
    }
    return assets;
  }

  /// Browses ready uploads whose owners explicitly marked them reusable. RLS
  /// still applies profile privacy, blocks, and every other audience rule.
  /// The cursor belongs to the last consumed raw row, including rows rejected
  /// during metadata validation, so filtering cannot repeat or skip raw rows.
  Future<AudioCatalogPage> browseCommunityAudio({
    String query = '',
    int limit = 50,
    FeedPageCursor? after,
  }) async {
    // Remove PostgREST pattern/filter punctuation rather than interpolating
    // arbitrary user input into an .or() expression. Filters must be added
    // before order/limit transform the request builder type.
    final search = query.trim().replaceAll(RegExp(r'[%_,()\\.]'), ' ').trim();
    final assetPage = await paginateAudioCatalog(
      limit: limit,
      after: after,
      onMalformedRow: (error) {
        debugPrint('Skipping malformed community audio metadata: $error');
      },
      loader: (pageRequest) async {
        var queryBuilder = _supabase.from(SparrowConstants.tableAudioAssets)
            .select(listColumns)
            .eq('status', 'ready')
            .eq('visibility', 'everyone');
        if (search.isNotEmpty) {
          queryBuilder = queryBuilder.or(
            'title.ilike.%$search%,original_name.ilike.%$search%',
          );
        }
        final rawAfter = pageRequest.after;
        if (rawAfter != null) {
          queryBuilder = queryBuilder.or(feedKeysetFilter(rawAfter));
        }
        final response = await queryBuilder
            .order('created_at', ascending: false)
            .order('id', ascending: false)
            .limit(pageRequest.limit);
        return List<Map<String, dynamic>>.from(response);
      },
    );
    final assets = assetPage.assets;
    if (assets.isEmpty) {
      return AudioCatalogPage(
        entries: const [],
        hasMore: assetPage.hasMore,
        nextCursor: assetPage.nextCursor,
      );
    }
    final ownerIds = assets.map((asset) => asset.ownerId).toSet().toList();
    final profileRows = await _supabase.from(SparrowConstants.tableProfiles)
        .select('id,username,display_name,avatar_url')
        .inFilter('id', ownerIds);
    final profiles = <String, Map<String, dynamic>>{};
    for (final row in profileRows) {
      final map = Map<String, dynamic>.from(row);
      final id = map['id'];
      if (id is String) profiles[id] = map;
    }
    return AudioCatalogPage(
      entries: List<AudioLibraryEntry>.unmodifiable(assets.map((asset) =>
          AudioLibraryEntry.fromAsset(asset, profiles[asset.ownerId]))),
      hasMore: assetPage.hasMore,
      nextCursor: assetPage.nextCursor,
    );
  }

  Future<AudioAsset> setAudioReusable(
    String assetId, {
    required bool reusable,
    required bool rightsConfirmed,
  }) async {
    final response = await _request(
      'POST',
      '/v1/audio/assets/$assetId/sharing',
      body: {
        'reusable': reusable,
        'rightsConfirmed': rightsConfirmed,
      },
    );
    final asset = _jsonMap(response)['asset'];
    if (asset is! Map<String, dynamic>) {
      throw const FormatException('Missing shared audio asset.');
    }
    clearCache();
    return AudioAsset.fromJson(asset);
  }

  Future<void> renameAsset(String assetId, String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty || trimmed.length > 255) throw ArgumentError('Enter a title up to 255 characters.');
    final userId = _userId;
    if (userId == null) throw const AudioApiException(401, 'authentication_required', 'Sign in to edit your library.');
    await _supabase.from(SparrowConstants.tableAudioAssets)
        .update({'title': trimmed})
        .eq('id', assetId)
        .eq('owner_id', userId);
  }

  Future<void> attachAudio({
    required String assetId,
    required AudioParentType parentType,
    required String parentId,
    String role = 'soundtrack',
  }) async {
    await _supabase.rpc('sparrow_attach_audio', params: {
      'p_asset_id': assetId,
      'p_parent_type': parentType.wireName,
      'p_parent_id': parentId,
      'p_role': role,
    });
    clearCache();
  }

  Future<void> detachAudio({
    required String assetId,
    required AudioParentType parentType,
    required String parentId,
    required String role,
  }) async {
    await _supabase.rpc('sparrow_detach_audio', params: {
      'p_asset_id': assetId,
      'p_parent_type': parentType.wireName,
      'p_parent_id': parentId,
      'p_role': role,
    });
    clearCache();
  }

  Future<void> reportAsset({
    required String assetId,
    required String reason,
    String details = '',
  }) async {
    final userId = _userId;
    if (userId == null) throw const AudioApiException(401, 'authentication_required', 'Sign in to report audio.');
    await _supabase.from(SparrowConstants.tableAudioReports).insert({
      'asset_id': assetId,
      'reporter_id': userId,
      'reason': reason.trim(),
      'details': details.trim(),
    });
  }

  Future<void> deleteAsset(String assetId) async {
    await _request('DELETE', '/v1/audio/assets/$assetId');
    clearCache();
  }

  /// Saves a rendered WAV through the platform save dialog. Android receives
  /// a backpressure-aware stream; legacy platforms have an explicit memory cap.
  /// The returned null means the user cancelled the save dialog.
  Future<Uri?> savePlaybackToDevice(
    AudioPlayback playback, {
    String? fileName,
  }) async {
    final asset = playback.asset;
    if (!const {'audio/wav', 'audio/x-wav', 'audio/wave'}.contains(asset.mimeType)) {
      throw const AudioApiException(415, 'invalid_export', 'Only rendered WAV audio can be saved here.');
    }
    final expectedHash = asset.sha256;
    if (expectedHash == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedHash)) {
      throw const AudioApiException(409, 'missing_checksum', 'The rendered WAV has no verified SHA-256.');
    }
    if (asset.byteSize < 1 || asset.byteSize > maxExportBytes) {
      throw const AudioApiException(413, 'export_too_large', 'The rendered WAV exceeds the 2 GB save limit.');
    }
    final safeTitle = (fileName ?? asset.title)
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .trim();
    final baseName = safeTitle.isEmpty ? 'sparrow-render' : safeTitle;
    final normalizedFileName = baseName.toLowerCase().endsWith('.wav')
        ? baseName
        : '$baseName.wav';

    if (FilePicker.supportsSaveFileFromStream) {
      return saveVerifiedWavWithStream(
        playback: playback,
        fileName: normalizedFileName,
        maxBytes: maxExportBytes,
        client: _client,
      );
    }

    final legacyLimit = kIsWeb ? maxLegacyWebExportBytes : maxLegacyNativeExportBytes;
    if (asset.byteSize > legacyLimit) {
      throw AudioApiException(
        413,
        'export_memory_limit',
        'This save dialog requires the whole file in memory. The limit here is '
            '${legacyLimit ~/ (1024 * 1024)} MB; use Android streamed save or render a shorter A/B range.',
      );
    }
    final builder = BytesBuilder(copy: false);
    // Legacy save has no destination stream yet. Keep this buffer bounded and
    // do not open the dialog until size and SHA-256 verification has finished.
    await for (final chunk in _verifiedDownload(playback, maxBytes: legacyLimit)) {
      builder.add(chunk);
    }
    return FilePicker.saveFile(
      fileName: normalizedFileName,
      mimeType: 'audio/wav',
      dialogTitle: 'Save rendered WAV',
      bytes: builder.takeBytes(),
    );
  }

  @visibleForTesting
  Stream<Uint8List> verifiedDownloadForTest(
    AudioPlayback playback, {
    required int maxBytes,
  }) => _verifiedDownload(playback, maxBytes: maxBytes);

  Stream<Uint8List> _verifiedDownload(
    AudioPlayback playback, {
    required int maxBytes,
  }) async* {
    final asset = playback.asset;
    final expectedHash = asset.sha256!;
    final uri = Uri.tryParse(playback.url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        uri.userInfo.isNotEmpty || uri.hasFragment) {
      throw const AudioApiException(400, 'invalid_playback_url', 'The WAV download URL is invalid.');
    }
    final request = http.Request('GET', uri)
      ..headers['Accept'] = 'audio/wav,application/octet-stream';
    final response = await _client.send(request).timeout(const Duration(seconds: 60));
    if (response.statusCode != 200) {
      throw AudioApiException(
        response.statusCode,
        'download_denied',
        'The private WAV download was denied or expired. Retry the render download.',
      );
    }
    final declared = response.contentLength ?? -1;
    if (declared > maxBytes || (declared >= 0 && declared != asset.byteSize)) {
      throw const AudioApiException(409, 'size_mismatch', 'The WAV size did not match its render metadata.');
    }

    final hash = AudioSha256();
    var total = 0;
    try {
      await for (final List<int> chunk in response.stream) {
        total += chunk.length;
        if (total > maxBytes || total > asset.byteSize) {
          throw const AudioApiException(413, 'size_mismatch', 'The WAV exceeded its verified size limit.');
        }
        hash.add(chunk);
        yield chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
      }
      if (total != asset.byteSize) {
        throw const AudioApiException(409, 'incomplete_download', 'The WAV download was incomplete.');
      }
      final digest = await hash.close();
      if (digest != expectedHash) {
        throw const AudioApiException(409, 'checksum_mismatch', 'The WAV checksum did not match. Retry the download.');
      }
    } finally {
      try {
        await hash.close();
      } catch (_) {
        // Preserve a download, size, or checksum error from the try block.
      }
    }
  }

  String referenceFor({
    required String assetId,
    required AudioParentType parentType,
    required String parentId,
  }) {
    return Uri(
      scheme: 'sparrow-audio',
      host: assetId,
      queryParameters: {
        'parentType': parentType.wireName,
        'parentId': parentId,
      },
    ).toString();
  }

  void clearCache() {
    _cacheGeneration++;
    _playbackCache.clear();
  }

  static const Map<String, String> _contentTypes = {
    'mp3': 'audio/mpeg',
    'wav': 'audio/wav',
    'ogg': 'audio/ogg',
    'flac': 'audio/flac',
    'm4a': 'audio/mp4',
    'aac': 'audio/aac',
  };
}

@immutable
class _PlaybackCacheEntry {
  final AudioPlayback playback;
  DateTime get expiresAt => playback.expiresAt;
  const _PlaybackCacheEntry(this.playback);
}
