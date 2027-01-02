import 'package:flutter/material.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/core/utils/message_forward.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/config/theme.dart';

/// Sheet that picks one or more conversations to forward a text message into.
///
/// [loadConversations] and [forward] are injectable so widget tests can drive
/// the sheet without a Supabase project; production uses the defaults.
class ForwardMessageSheet extends StatefulWidget {
  const ForwardMessageSheet({
    super.key,
    required this.messageId,
    required this.currentConversationId,
    required this.onForwarded,
    this.currentUserId,
    this.loadConversations,
    this.forward,
  });

  final String messageId;
  final String currentConversationId;
  final ValueChanged<int> onForwarded;

  /// Overrides the signed-in user; tests inject one so the sheet never needs a
  /// Supabase project.
  final String? currentUserId;
  final Future<List<Map<String, dynamic>>> Function()? loadConversations;
  final Future<int> Function(String messageId, List<String> conversationIds)?
      forward;

  @override
  State<ForwardMessageSheet> createState() => _ForwardMessageSheetState();
}

class _ForwardMessageSheetState extends State<ForwardMessageSheet> {
  final Set<String> _selected = {};
  List<ForwardDestination> _destinations = const [];
  bool _isLoading = true;
  bool _isSending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final currentUserId = widget.currentUserId ?? SupabaseService().currentUser?.id;
    if (currentUserId == null) {
      setState(() {
        _isLoading = false;
        _error = 'Sign in to forward messages.';
      });
      return;
    }
    try {
      final loader = widget.loadConversations ?? _loadConversations;
      final conversations = await loader();
      if (!mounted) return;
      setState(() {
        _destinations = forwardDestinationCandidates(
          conversations,
          currentUserId: currentUserId,
          excludeConversationId: widget.currentConversationId,
        );
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'Could not load your conversations.';
      });
    }
  }

  Future<List<Map<String, dynamic>>> _loadConversations() async {
    final response = await SupabaseService()
        .client
        .from(SparrowConstants.tableConversations)
        .select('''
            id,
            is_group,
            group_name,
            group_avatar_url,
            participants:conversation_participants!inner (
              user_id,
              request_status,
              profiles:user_id (id, username, display_name, avatar_url)
            )
          ''')
        .order('updated_at', ascending: false)
        .limit(50);
    return List<Map<String, dynamic>>.from(response);
  }

  Future<void> _send() async {
    if (_selected.isEmpty || _isSending) return;
    setState(() => _isSending = true);
    try {
      final ids = _selected.toList()..sort();
      final forward = widget.forward ?? _forward;
      final count = await forward(widget.messageId, ids);
      if (!mounted) return;
      Navigator.of(context).pop();
      widget.onForwarded(count);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSending = false;
        _error = 'Could not forward the message. Try again.';
      });
    }
  }

  Future<int> _forward(String messageId, List<String> conversationIds) =>
      SupabaseService().forwardMessage(messageId, conversationIds);

  @override
  Widget build(BuildContext context) {
    // Material (not a decorated Container) so ListTile ink and backgrounds
    // paint on this surface instead of being hidden behind it.
    return Material(
      color: SparrowColors.surface,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(SparrowConstants.borderRadiusXLarge),
      ),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: SparrowColors.divider,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 4),
              child: Text(
                'Forward to…',
                style: TextStyle(
                  color: SparrowColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  _error!,
                  style: const TextStyle(color: SparrowColors.error, fontSize: 13),
                ),
              ),
            Flexible(
              child: _isLoading
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: CircularProgressIndicator(color: SparrowColors.primary),
                    )
                  : _destinations.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'No other conversations to forward to',
                            style: TextStyle(color: SparrowColors.textSecondary),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: _destinations.length,
                          itemBuilder: (context, index) {
                            final destination = _destinations[index];
                            return CheckboxListTile(
                              value: _selected.contains(destination.id),
                              onChanged: _isSending
                                  ? null
                                  : (checked) => setState(() {
                                        if (checked == true) {
                                          _selected.add(destination.id);
                                        } else {
                                          _selected.remove(destination.id);
                                        }
                                      }),
                              title: Text(
                                destination.label,
                                style: const TextStyle(
                                  color: SparrowColors.textPrimary,
                                ),
                              ),
                              controlAffinity: ListTileControlAffinity.trailing,
                              activeColor: SparrowColors.primary,
                            );
                          },
                        ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _selected.isEmpty || _isSending ? null : _send,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: SparrowColors.primary,
                    foregroundColor: SparrowColors.textOnPrimary,
                  ),
                  child: _isSending
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: SparrowColors.textOnPrimary,
                          ),
                        )
                      : Text(
                          _selected.isEmpty
                              ? 'Send'
                              : 'Send to ${_selected.length}',
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}