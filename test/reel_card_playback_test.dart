import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/presentation/components/reel_card.dart';
import 'package:sparrow/services/reel_playback_controller.dart';

class RecordingPlaybackController extends ReelPlaybackController {
  final List<String> calls = [];

  @override
  Future<void> load({
    required String reelId,
    required String? videoUrl,
    String? audioAssetId,
  }) async {
    calls.add('load:$reelId:$videoUrl:$audioAssetId');
  }

  @override
  void setCurrent(bool value) => calls.add('current:$value');

  @override
  void setRouteActive(bool value) => calls.add('route:$value');

  @override
  void setAppActive(bool value) => calls.add('app:$value');

  @override
  void setPlaybackSpeed(double speed) => calls.add('speed:$speed');

  @override
  Future<T> runOverlay<T>(Future<T> Function() show) async {
    calls.add('overlay:start');
    try {
      return await show();
    } finally {
      calls.add('overlay:end');
    }
  }

  @override
  Future<void> dispose() async => calls.add('dispose');
}

ReelCard cardFor(
  RecordingPlaybackController controller, {
  bool isCurrent = true,
  bool isRouteActive = true,
  bool isAppActive = true,
  String audioAssetId = 'asset-1',
  String? musicTitle,
  String? musicArtist,
}) {
  return ReelCard(
    reel: {
      'id': 'reel-1',
      'video_url': 'private-video',
      'audio_asset_id': audioAssetId,
      'music_title': musicTitle,
      'music_artist': musicArtist,
      'profiles': <String, dynamic>{},
    },
    isCurrent: isCurrent,
    isRouteActive: isRouteActive,
    isAppActive: isAppActive,
    playbackController: controller,
    onFlutter: (_, __) {},
    onSave: (_) {},
    onShare: (_) {},
    onComment: (_) {},
    onProfileTap: (_) {},
    onSearch: (_) {},
    onWatched: (_) {},
  );
}

Widget host(Widget child) => MaterialApp(
      home: Scaffold(
        body: SizedBox(width: 400, height: 800, child: child),
      ),
    );

/// Host with a router, for tests that follow a music chip to its destination.
Widget routedHost(Widget child) => MaterialApp.router(
      routerConfig: GoRouter(
        initialLocation: '/reels',
        routes: [
          GoRoute(
            path: '/reels',
            builder: (context, state) => Scaffold(
              body: SizedBox(width: 400, height: 800, child: child),
            ),
          ),
          GoRoute(
            path: '/search/audio/:audioId',
            builder: (context, state) => Scaffold(
              body: Text('audio:${state.pathParameters['audioId']}'),
            ),
          ),
        ],
      ),
    );

void main() {
  testWidgets('ReelCard wires visibility speed attachment changes and disposal',
      (tester) async {
    final controller = RecordingPlaybackController();
    await tester.pumpWidget(host(cardFor(controller)));
    await tester.pump(const Duration(milliseconds: 100));

    expect(controller.calls, [
      'current:true',
      'route:true',
      'app:true',
      'load:reel-1:private-video:asset-1',
    ]);

    await tester.pumpWidget(host(cardFor(
      controller,
      isCurrent: false,
      isRouteActive: false,
      isAppActive: false,
    )));
    await tester.pump();
    expect(controller.calls.sublist(4), [
      'current:false',
      'route:false',
      'app:false',
    ]);
    expect(controller.calls.where((call) => call.startsWith('load:')), hasLength(1));

    await tester.tap(find.text('1.0×'));
    // The card also handles double-tap, so single-tap callbacks resolve after
    // the platform double-tap window rather than on a zero-duration pump.
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.calls.last, 'speed:1.25');

    await tester.pumpWidget(host(cardFor(
      controller,
      isCurrent: false,
      isRouteActive: false,
      isAppActive: false,
      audioAssetId: 'asset-2',
    )));
    await tester.pump();
    expect(controller.calls.last, 'load:reel-1:private-video:asset-2');

    await tester.pumpWidget(host(const SizedBox()));
    await tester.pump();
    expect(controller.calls.last, 'dispose');
  });

  testWidgets('ReelCard music chip opens the audio result page', (tester) async {
    final controller = RecordingPlaybackController();
    await tester.pumpWidget(routedHost(cardFor(
      controller,
      musicTitle: 'Original sound',
      musicArtist: 'Creator',
    )));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('reel-music-button')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('audio:asset-1'), findsOneWidget);
    // Playback stays gated for as long as the destination is open.
    expect(controller.calls.where((call) => call == 'overlay:start'), hasLength(1));
    expect(controller.calls, isNot(contains('overlay:end')));

    Navigator.of(tester.element(find.text('audio:asset-1'))).pop();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.calls.where((call) => call == 'overlay:end'), hasLength(1));

    await tester.pumpWidget(host(const SizedBox()));
    await tester.pump();
  });

  testWidgets('ReelCard music info is inside the playback overlay gate',
      (tester) async {
    final controller = RecordingPlaybackController();
    await tester.pumpWidget(host(cardFor(
      controller,
      audioAssetId: '',
      musicTitle: 'Original sound',
      musicArtist: 'Creator',
    )));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('reel-music-button')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(controller.calls.where((call) => call == 'overlay:start'), hasLength(1));
    expect(controller.calls, isNot(contains('overlay:end')));

    Navigator.of(tester.element(find.byType(AlertDialog))).pop();
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.calls.where((call) => call == 'overlay:end'), hasLength(1));

    await tester.pumpWidget(host(const SizedBox()));
    await tester.pump();
  });

  testWidgets('ReelCard disposes a replaced controller before using its successor',
      (tester) async {
    final first = RecordingPlaybackController();
    final second = RecordingPlaybackController();
    await tester.pumpWidget(host(cardFor(first)));
    await tester.pump();

    await tester.pumpWidget(host(cardFor(second)));
    await tester.pump();

    expect(first.calls.last, 'dispose');
    expect(second.calls, [
      'current:true',
      'route:true',
      'app:true',
      'load:reel-1:private-video:asset-1',
    ]);

    await tester.pumpWidget(host(const SizedBox()));
    await tester.pump();
    expect(second.calls.last, 'dispose');
  });
}
