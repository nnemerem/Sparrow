import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:sparrow/services/supabase_service.dart';

/// Keeps the signed-in user's activity timestamp fresh while the app is in the
/// foreground, so other people see "Active now" instead of a stale time.
///
/// The heartbeat is best-effort: it never throws into the app, stops while the
/// app is backgrounded, and does nothing when there is no session.
class ActivityService with WidgetsBindingObserver {
  ActivityService._();

  static final ActivityService instance = ActivityService._();

  static const Duration heartbeat = Duration(minutes: 1);

  Timer? _timer;
  bool _started = false;

  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _schedule();
    unawaited(touch());
  }

  void stop() {
    if (!_started) return;
    _started = false;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _schedule();
      unawaited(touch());
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer.periodic(heartbeat, (_) => unawaited(touch()));
  }

  /// One heartbeat. Public so tests and callers can force a refresh.
  Future<void> touch() async {
    final service = SupabaseService();
    if (!service.isConfigured || !service.isAuthenticated) return;
    try {
      await service.touchActivity();
    } catch (_) {
      // Offline or signed out mid-flight: the next heartbeat retries.
    }
  }
}