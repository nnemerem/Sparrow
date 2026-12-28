import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sparrow/services/audio/audio_download_models.dart';
import 'package:sparrow/services/audio/audio_export_saver_io.dart';

import 'audio_test_fixtures.dart';

class StubStreamClient extends http.BaseClient {
  final http.StreamedResponse Function() response;

  StubStreamClient(this.response);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async => response();

  @override
  void close() {}
}

class FakeSavePlatform extends FilePickerPlatform {
  final Directory temporaryDirectory;
  final List<String> events;
  int saveCalls = 0;
  String? savedTemporaryPath;
  Uint8List? savedBytes;
  bool cancel = false;

  FakeSavePlatform(this.temporaryDirectory, this.events);

  @override
  bool get supportsSaveFileFromStream => true;

  @override
  Future<Uri?> saveFileFromStream({
    required String fileName,
    required Stream<Uint8List> data,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    saveCalls++;
    events.add('save:$fileName:$mimeType');
    if (cancel) return null;

    final files = await Directory('${temporaryDirectory.path}/sparrow-audio')
        .list()
        .toList();
    expect(files, hasLength(1));
    savedTemporaryPath = (files.single as File).path;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in data) {
      builder.add(chunk);
    }
    savedBytes = builder.takeBytes();
    return Uri.parse('content://saved/render.wav');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory temporaryDirectory;
  late FilePickerPlatform previousPicker;
  late FakeSavePlatform picker;
  late List<String> events;
  late StubStreamClient client;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp('sparrow-save-test-');
    events = [];
    picker = FakeSavePlatform(temporaryDirectory, events);
    previousPicker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
      if (call.method == 'getTemporaryDirectory') return temporaryDirectory.path;
      return null;
    });
  });

  tearDown(() async {
    client.close();
    FilePickerPlatform.instance = previousPicker;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  test('save stream opens only after all bytes and SHA-256 verify', () async {
    client = StubStreamClient(() {
      Stream<List<int>> chunks() async* {
        events.add('chunk:te');
        yield utf8.encode('te');
        events.add('chunk:st');
        yield utf8.encode('st');
      }

      return http.StreamedResponse(chunks(), 200, contentLength: 4);
    });

    final result = await saveVerifiedWavWithStream(
      playback: makeAudioPlayback(makeAudioAsset()),
      fileName: 'render.wav',
      maxBytes: 1024,
      client: client,
    );

    expect(result, Uri.parse('content://saved/render.wav'));
    expect(events, ['chunk:te', 'chunk:st', 'save:render.wav:audio/wav']);
    expect(picker.saveCalls, 1);
    expect(utf8.decode(picker.savedBytes!), 'test');
    expect(await File(picker.savedTemporaryPath!).exists(), isFalse);
  });

  test('checksum failure never opens the destination save stream', () async {
    client = StubStreamClient(
      () => http.StreamedResponse(
        Stream<List<int>>.value(utf8.encode('test')),
        200,
        contentLength: 4,
      ),
    );
    final asset = makeAudioAsset(sha256: List.filled(64, '0').join());

    await expectLater(
      saveVerifiedWavWithStream(
        playback: makeAudioPlayback(asset),
        fileName: 'render.wav',
        maxBytes: 1024,
        client: client,
      ),
      throwsA(
        isA<AudioDownloadException>()
            .having((error) => error.statusCode, 'status', 409),
      ),
    );
    expect(picker.saveCalls, 0);
    final remaining = await Directory('${temporaryDirectory.path}/sparrow-audio')
        .list()
        .toList();
    expect(remaining, isEmpty);
  });

  test('cancelling the save dialog still removes verified temporary bytes', () async {
    picker.cancel = true;
    client = StubStreamClient(
      () => http.StreamedResponse(
        Stream<List<int>>.value(utf8.encode('test')),
        200,
        contentLength: 4,
      ),
    );

    final result = await saveVerifiedWavWithStream(
      playback: makeAudioPlayback(makeAudioAsset()),
      fileName: 'render.wav',
      maxBytes: 1024,
      client: client,
    );
    expect(result, isNull);
    expect(picker.saveCalls, 1);
    final remaining = await Directory('${temporaryDirectory.path}/sparrow-audio')
        .list()
        .toList();
    expect(remaining, isEmpty);
  });
}
