import 'package:sparrow/services/supabase_service.dart';

/// Finds or creates a 1:1 conversation through the atomic Supabase RPC.
class ConversationService {
  /// Start (or resume) a conversation with `targetUserId`.
  /// Returns null after a failed/rejected call so existing callers can show
  /// their error state; the RPC itself never leaves a partial conversation.
  static Future<String?> startConversation(String targetUserId) async {
    final user = SupabaseService().currentUser;
    if (user == null ||
        user.isAnonymous ||
        targetUserId.isEmpty ||
        user.id == targetUserId) {
      return null;
    }

    try {
      final response = await SupabaseService().client.rpc(
        'get_or_create_sparrow_direct_conversation',
        params: {'p_target_id': targetUserId},
      );
      if (response is! String || response.isEmpty) {
        throw StateError('The conversation RPC returned an invalid ID.');
      }
      return response;
    } catch (_) {
      return null;
    }
  }
}
