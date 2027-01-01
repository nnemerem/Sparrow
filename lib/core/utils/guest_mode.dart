import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/config/theme.dart';

class GuestMode {
  /// Check if current session is in guest mode (anonymous auth)
  static bool get isGuestMode {
    final session = Supabase.instance.client.auth.currentSession;
    if (session == null) return false;
    return session.user.isAnonymous;
  }

  /// Create a persistent, anonymous Supabase Auth session for guest browsing.
  static Future<void> enterGuestMode(BuildContext context) async {
    try {
      // Anonymous Auth is a real Supabase session. Router and RLS checks use
      // User.isAnonymous to keep creation and other member actions restricted.
      await Supabase.instance.client.auth.signInAnonymously();
      
      // Navigate to feed directly
      if (context.mounted) {
        context.go(SparrowConstants.routeFeed);
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to enter guest mode. Please try again.'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  /// Check if action requires authentication (guest can view but not create)
  static bool requiresAuth(String action) {
    final authRequiredActions = [
      'create_post',
      'create_reel',
      'create_story',
      'flutter',
      'comment',
      'save',
      'follow',
      'message',
      'react',
      'edit_profile',
      'delete',
    ];
    return authRequiredActions.contains(action);
  }

  /// Show auth required dialog for guest users
  static void showAuthRequired(BuildContext context, String feature) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusXLarge),
        ),
        title: const Text('Sign In Required'),
        content: Text(
          'To $feature, you\'ll need to create an account. '
          'You can continue browsing as a guest!',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Continue as Guest'),
          ),
          ElevatedButton(
            onPressed: () async {
              final navigator = Navigator.of(context);
              final router = GoRouter.of(context);
              try {
                // An anonymous session otherwise redirects /register back to
                // the feed before the person can create a full account.
                await Supabase.instance.client.auth.signOut();
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Could not open sign up. Please try again.'),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
                return;
              }
              if (!context.mounted) return;
              navigator.pop();
              router.go(SparrowConstants.routeRegister);
            },
            style: ElevatedButton.styleFrom(backgroundColor: SparrowColors.primary),
            child: const Text('Sign Up'),
          ),
        ],
      ),
    );
  }

  /// Guard for actions that require authentication
  static Future<bool> guardAction(BuildContext context, String action) async {
    if (isGuestMode && requiresAuth(action)) {
      showAuthRequired(context, action.split('_').join(' '));
      return false;
    }
    return true;
  }

  /// Clear guest mode and return to auth
  static Future<void> exitGuestMode(BuildContext context) async {
    await Supabase.instance.client.auth.signOut();
    if (context.mounted) {
      context.go(SparrowConstants.routeLogin);
    }
  }

  /// Sign out from guest mode (alias for exitGuestMode)
  static Future<void> signOutGuest(BuildContext context) async {
    await exitGuestMode(context);
  }
}