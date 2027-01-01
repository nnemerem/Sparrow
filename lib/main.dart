import 'package:flutter/material.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/router.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/services/activity_service.dart';
import 'package:sparrow/core/services/app_preferences_service.dart';
import 'package:sparrow/core/services/audio_project_store.dart';
import 'package:sparrow/core/services/connectivity_service.dart';
import 'package:sparrow/core/services/offline_database.dart';
import 'package:sparrow/core/services/offline_queue.dart';
import 'package:sparrow/services/supabase_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize app preferences (theme, data usage, content prefs, etc.)
  // before building the UI so the theme is applied on first frame.
  await AppPreferencesService().init();

  // Initialize offline services (connectivity, local cache, sync queue).
  await _initOfflineServices();

  // Initialize Supabase. If the app was built without a valid
  // SUPABASE_URL / SUPABASE_ANON_KEY, show a clear error screen instead of
  // crashing or surfacing raw network errors later.
  Object? initError;
  try {
    await SupabaseService().initialize();
  } on ConfigurationException catch (e) {
    initError = e;
  } catch (_) {
    initError = ConfigurationException('Sparrow failed to start.');
  }

  if (initError != null) {
    runApp(SparrowConfigErrorApp(message: initError.toString()));
    return;
  }

  // Presence heartbeat: keeps "Active now" fresh while the app is in the
  // foreground. Best-effort — a failure here must never block startup.
  try {
    ActivityService.instance.start();
  } catch (_) {
    // Ignore: activity status is a nicety, not a startup requirement.
  }

  runApp(const SparrowApp());
}

/// Initialise connectivity monitoring, the offline database, and the sync queue.
Future<void> _initOfflineServices() async {
  await ConnectivityService().init();
  await OfflineDatabase().init();
  await AudioProjectStore().init();
  await OfflineQueue().init();

  // When coming back online, replay any queued offline actions.
  ConnectivityService().onConnectivityChanged.listen((isOnline) async {
    if (!isOnline) return;
    try {
      final synced = await OfflineQueue().replay(SupabaseService());
      if (synced > 0) {
        // ignore: avoid_print
        print('Sparrow: synced $synced offline action(s)');
      }
    } catch (_) {
      // Replay failures are non-fatal; actions remain queued.
    }
  });
}

class SparrowApp extends StatelessWidget {
  const SparrowApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: SparrowConstants.appName,
      debugShowCheckedModeBanner: false,
      theme: SparrowTheme.lightTheme,
      darkTheme: SparrowTheme.darkTheme,
      themeMode: storedThemeMode(),
      routerConfig: appRouter,
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.0),
          ),
          child: child!,
        );
      },
    );
  }
}

/// Shown when the app was built without valid Supabase configuration.
class SparrowConfigErrorApp extends StatelessWidget {
  final String message;

  const SparrowConfigErrorApp({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: SparrowTheme.darkTheme,
      home: Scaffold(
        backgroundColor: SparrowColors.background,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: SparrowColors.error.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.build_circle_outlined,
                      size: 44,
                      color: SparrowColors.error,
                    ),
                  ),
                  const SizedBox(height: 28),
                  Text(
                    'Sparrow is misconfigured',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          color: SparrowColors.textPrimary,
                        ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'This build is missing a valid Supabase configuration '
                    '(SUPABASE_URL / SUPABASE_ANON_KEY). Ask the repo '
                    'maintainer to add those secrets, then rebuild or '
                    're-download Sparrow.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: SparrowColors.textSecondary,
                        ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: SparrowColors.textTertiary,
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
