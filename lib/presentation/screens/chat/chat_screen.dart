import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:image_picker/image_picker.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/config/constants.dart';
import 'package:sparrow/presentation/components/sparrow_media_image.dart';
import 'package:sparrow/config/animated_emoji.dart';
import 'package:sparrow/presentation/components/animated_emoji_picker.dart';
import 'package:sparrow/presentation/components/animated_typing_dots.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/core/utils/media_upload.dart';
import 'package:sparrow/core/utils/group_conversation.dart';
import 'package:sparrow/presentation/components/group_info_sheet.dart';
import 'package:sparrow/presentation/components/message_request_banner.dart';
import 'package:sparrow/presentation/components/sparrow_load_error.dart';
import 'package:sparrow/presentation/components/forward_message_sheet.dart';
import 'package:sparrow/core/utils/message_forward.dart';
import 'package:sparrow/core/utils/activity_status.dart';
import 'package:sparrow/core/utils/message_requests.dart';
import 'package:sparrow/core/utils/disappearing_messages.dart';
import 'package:sparrow/core/utils/schema_drift.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class ChatScreen extends StatefulWidget {
  final String conversationId;

  const ChatScreen({super.key, required this.conversationId});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final ImagePicker _picker = ImagePicker();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _messageController = TextEditingController();
  StreamSubscription<List<Map<String, dynamic>>>? _messagesSubscription;
  StreamSubscription<List<Map<String, dynamic>>>? _typingSubscription;
  List<Map<String, dynamic>> _messages = [];
  Map<String, dynamic>? _otherParticipant;
  Map<String, dynamic>? _conversation;
  List<Map<String, dynamic>> _groupMembers = [];
  bool _isPendingRequest = false;
  bool _requestBusy = false;
  bool _isLoading = true;
  Object? _loadError;
  bool _isSending = false;

  // Message reactions cache: messageId -> {emoji: count, userReactions: Set}
  final Map<String, Map<String, dynamic>> _messageReactions = {};

  // Typing indicator state
  final Set<String> _typingUsers = {};
  final Map<String, Map<String, dynamic>> _typingStyles = {};
  StreamSubscription<List<Map<String, dynamic>>>? _typingStreamSubscription;

  // Message being edited (null = not editing)
  String? _editingMessageId;
  final TextEditingController _editController = TextEditingController();

  // Original author names for forwarded messages, keyed by profile id.
  final Map<String, String> _forwardedNames = {};

  // Last-seen timestamp of the other participant, null when they hide it.
  String? _otherLastSeen;
  Timer? _activityTimer;

  // Reply target (null = not replying)
  Map<String, dynamic>? _replyTarget;

  @override
  void initState() {
    super.initState();
    _loadConversation();
    _subscribeToMessages();
    _subscribeToTyping();
    // Keep the presence subtitle honest as time passes ("Active now" becomes
    // "Active 12m ago" without reopening the chat).
    _activityTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      _loadOtherActivity();
    });
  }

  @override
  void dispose() {
    _activityTimer?.cancel();
    _messagesSubscription?.cancel();
    _typingSubscription?.cancel();
    _typingStreamSubscription?.cancel();
    _scrollController.dispose();
    _messageController.dispose();
    _editController.dispose();
    super.dispose();
  }

  Future<void> _loadConversation() async {
    try {
      final currentUserId = SupabaseService().currentUser?.id;
      if (currentUserId == null) return;

      // Get conversation details
      final convResponse = await _fetchConversation();

      final conversation = Map<String, dynamic>.from(convResponse);
      final isGroup = conversation['is_group'] == true;

      // Direct chats show the other participant; groups show their own name
      // and member list instead of whichever member happens to come first.
      final participants = convResponse['participants'] as List<dynamic>;
      final other = isGroup
          ? null
          : participants.firstWhere(
              (p) => p['user_id'] != currentUserId,
              orElse: () => null,
            );
      _otherParticipant = other?['profiles'] as Map<String, dynamic>?;
      _conversation = conversation;

      final pendingRequest =
          !isGroup && isPendingMessageRequest(conversation, currentUserId);

      List<Map<String, dynamic>> groupMembers = const [];
      if (isGroup) {
        try {
          groupMembers = await SupabaseService().getGroupMembers(
            widget.conversationId,
          );
        } catch (_) {
          groupMembers = const [];
        }
      }

      // Get messages
      final msgResponse = await SupabaseService().client
          .from(SparrowConstants.tableMessages)
          .select()
          .eq('conversation_id', widget.conversationId)
          .order('created_at', ascending: true)
          .limit(50);

      _loadForwardedNames(List<Map<String, dynamic>>.from(msgResponse));
      _loadOtherActivity();

      if (mounted) {
        setState(() {
          _messages = List<Map<String, dynamic>>.from(msgResponse);
          _groupMembers = List<Map<String, dynamic>>.from(groupMembers);
          _isPendingRequest = pendingRequest;
          _isLoading = false;
          _loadError = null;
        });
        _scrollToBottom();
        _markIncomingAsRead();
        _loadReactionsForVisibleMessages();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadError = e;
        });
      }
    }
  }

  /// Reads the conversation, falling back to the pre-migration participant
  /// shape when the deployed database predates message requests.
  Future<Map<String, dynamic>> _fetchConversation() async {
    const full = '''
            *,
            participants:conversation_participants!inner (
              user_id,
              request_status,
              profiles:user_id (id, username, display_name, avatar_url)
            )
          ''';
    const legacy = '''
            *,
            participants:conversation_participants!inner (
              user_id,
              profiles:user_id (id, username, display_name, avatar_url)
            )
          ''';
    try {
      return await SupabaseService()
          .client
          .from(SparrowConstants.tableConversations)
          .select(full)
          .eq('id', widget.conversationId)
          .single();
    } on Object catch (error) {
      if (!isMissingSchemaError(error)) rethrow;
      return SupabaseService()
          .client
          .from(SparrowConstants.tableConversations)
          .select(legacy)
          .eq('id', widget.conversationId)
          .single();
    }
  }

  void _retryLoad() {
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    _loadConversation();
  }

  void _subscribeToMessages() {
    _messagesSubscription = SupabaseService().client
        .from(SparrowConstants.tableMessages)
        .stream(primaryKey: ['id'])
        .eq('conversation_id', widget.conversationId)
        .listen((data) {
      if (!mounted) return;
      setState(() {
        // Merge by id: stream events may carry changed rows only, so
        // replacing the list would drop history.
        final incoming = List<Map<String, dynamic>>.from(data);
        _loadForwardedNames(incoming);
        for (final msg in incoming) {
          final idx = _messages.indexWhere((m) => m['id'] == msg['id']);
          if (idx == -1) {
            _messages.add(msg);
          } else {
            _messages[idx] = msg;
          }
        }
        _messages.sort((a, b) {
          final ac = a['created_at'] as String? ?? '';
          final bc = b['created_at'] as String? ?? '';
          return ac.compareTo(bc);
        });
      });
      _scrollToBottom();
      _markIncomingAsRead();
    });
  }

  void _markIncomingAsRead() {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    final unreadIds = _messages
        .where((m) => m['sender_id'] != currentUserId && m['is_read'] != true)
        .map((m) => m['id'] as String?)
        .whereType<String>()
        .toList();

    if (unreadIds.isEmpty) return;

    for (final id in unreadIds) {
      SupabaseService().client
          .from(SparrowConstants.tableMessages)
          .update({'is_read': true})
          .eq('id', id)
          .then((_) {})
          .catchError((_) {});
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: SparrowConstants.animationFast,
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _subscribeToTyping() {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    _typingStreamSubscription = SupabaseService().client
        .from(SparrowConstants.tableTypingIndicators)
        .stream(primaryKey: ['conversation_id', 'user_id'])
        .eq('conversation_id', widget.conversationId)
        .listen((data) {
      if (!mounted) return;
      setState(() {
        _typingUsers.clear();
        _typingStyles.clear();
        for (final row in data) {
          final userId = row['user_id'] as String?;
          if (userId != null && userId != currentUserId) {
            _typingUsers.add(userId);
            _typingStyles[userId] = row;
          }
        }
      });
    });
  }

  Future<void> _loadReactionsForVisibleMessages() async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    for (final message in _messages) {
      final messageId = message['id'] as String?;
      if (messageId == null || _messageReactions.containsKey(messageId)) continue;
      try {
        final reactions = await SupabaseService().getMessageReactions(messageId);
        if (mounted) {
          setState(() {
            _messageReactions[messageId] = reactions;
          });
        }
      } catch (_) {
        // Reactions are non-critical
      }
    }
  }

  Future<void> _toggleReaction(String messageId, String emoji) async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    final current = _messageReactions[messageId];
    final userReactions = current?['userReactions'] as Set<String>? ?? {};
    final hasReaction = userReactions.contains(emoji);

    try {
      if (hasReaction) {
        await SupabaseService().removeMessageReaction(messageId, emoji);
      } else {
        await SupabaseService().addMessageReaction(messageId, emoji);
      }

      // Optimistically update
      final reactions = Map<String, int>.from(current?['reactions'] ?? {});
      if (hasReaction) {
        reactions[emoji] = (reactions[emoji] ?? 1) - 1;
        if (reactions[emoji]! <= 0) reactions.remove(emoji);
        userReactions.remove(emoji);
      } else {
        reactions[emoji] = (reactions[emoji] ?? 0) + 1;
        userReactions.add(emoji);
      }

      if (mounted) {
        setState(() {
          _messageReactions[messageId] = {
            'reactions': reactions,
            'userReactions': Set<String>.from(userReactions),
          };
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to update reaction'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _reactWithCustomEmote(String messageId) async {
    final glyph = await showAnimatedEmojiPicker(context);
    if (glyph != null && mounted) await _toggleReaction(messageId, glyph);
  }

  void _showMessageOptions(Map<String, dynamic> message) {
    final isOwn = message['sender_id'] == SupabaseService().currentUser?.id;

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        decoration: BoxDecoration(
          color: SparrowColors.surface,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(SparrowConstants.borderRadiusXLarge),
          ),
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canForwardMessage(message))
                ListTile(
                  leading: const Icon(Icons.forward, color: SparrowColors.primary),
                  title: const Text('Forward', style: TextStyle(color: SparrowColors.textPrimary)),
                  onTap: () {
                    Navigator.pop(context);
                    _showForwardSheet(message);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.reply, color: SparrowColors.primary),
                title: const Text('Reply', style: TextStyle(color: SparrowColors.textPrimary)),
                onTap: () {
                  Navigator.pop(context);
                  setState(() => _replyTarget = message);
                },
              ),
              ListTile(
                leading: const Icon(Icons.emoji_emotions_outlined, color: SparrowColors.primary),
                title: const Text('React with a Microsoft emoji'),
                onTap: () {
                  Navigator.pop(context);
                  final messageId = message['id'] as String?;
                  if (messageId != null) _reactWithCustomEmote(messageId);
                },
              ),

              if (isOwn) ...[
                ListTile(
                  leading: const SparrowIcon('edit', color: SparrowColors.primary),
                  title: const Text('Edit', style: TextStyle(color: SparrowColors.textPrimary)),
                  onTap: () {
                    Navigator.pop(context);
                    _startEditing(message);
                  },
                ),
                ListTile(
                  leading: const SparrowIcon('delete', color: SparrowColors.error),
                  title: const Text('Delete', style: TextStyle(color: SparrowColors.error)),
                  onTap: () {
                    Navigator.pop(context);
                    _confirmDelete(message);
                  },
                ),
              ],
              ListTile(
                leading: const SparrowIcon('close', color: SparrowColors.textTertiary),
                title: const Text('Cancel', style: TextStyle(color: SparrowColors.textSecondary)),
                onTap: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showForwardSheet(Map<String, dynamic> message) {
    final messageId = message['id'] as String?;
    if (messageId == null) return;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => ForwardMessageSheet(
        messageId: messageId,
        currentConversationId: widget.conversationId,
        onForwarded: (count) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                count == 1 ? 'Forwarded to 1 chat' : 'Forwarded to $count chats',
              ),
              backgroundColor: SparrowColors.success,
              behavior: SnackBarBehavior.floating,
            ),
          );
        },
      ),
    );
  }

  /// Refresh the other participant's activity label. The server omits users
  /// who opted out, so a missing timestamp simply hides the subtitle.
  Future<void> _loadOtherActivity() async {
    final otherId = _otherParticipant?['id'] as String?;
    if (otherId == null || otherId.isEmpty) return;
    try {
      final activity = await SupabaseService().fetchActivity([otherId]);
      if (!mounted) return;
      setState(() => _otherLastSeen = activity[otherId]);
    } catch (_) {
      // Presence is decoration; a failed read leaves the subtitle hidden.
    }
  }

  /// Resolve display names for `forwarded_from_id` so bubbles can credit the
  /// original author. Streamed rows carry no embedded profile, so names are
  /// fetched once per unknown id.
  Future<void> _loadForwardedNames(List<Map<String, dynamic>> messages) async {
    final unknown = <String>{};
    for (final message in messages) {
      final id = message['forwarded_from_id'];
      if (id is String && id.isNotEmpty && !_forwardedNames.containsKey(id)) {
        unknown.add(id);
      }
    }
    if (unknown.isEmpty) return;
    try {
      final response = await SupabaseService()
          .client
          .from(SparrowConstants.tableProfiles)
          .select('id, username')
          .inFilter('id', unknown.toList());
      if (!mounted) return;
      setState(() {
        for (final row in response) {
          final id = row['id'] as String?;
          if (id == null) continue;
          _forwardedNames[id] = (row['username'] as String? ?? '').trim();
        }
      });
    } catch (_) {
      // A missing name only degrades the label to "Forwarded".
    }
  }

  void _startEditing(Map<String, dynamic> message) {
    _editingMessageId = message['id'] as String;
    _editController.text = message['content'] as String? ?? '';
    _messageController.clear();

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusXLarge),
        ),
        title: const Text(
          'Edit message',
          style: TextStyle(color: SparrowColors.textPrimary),
        ),
        content: TextField(
          controller: _editController,
          style: const TextStyle(color: SparrowColors.textPrimary),
          autofocus: true,
          maxLines: 3,
          decoration: InputDecoration(
            hintText: 'Edit your message...',
            hintStyle: TextStyle(color: SparrowColors.textTertiary),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
              borderSide: BorderSide(color: SparrowColors.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusMedium),
              borderSide: BorderSide(color: SparrowColors.primary),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _editingMessageId = null;
              _editController.clear();
            },
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              final newContent = _editController.text.trim();
              if (newContent.isEmpty) return;
              Navigator.pop(context);
              if (_editingMessageId == null) return;
              try {
                await SupabaseService().editMessage(_editingMessageId!, newContent);
                if (mounted) {
                  setState(() => _editingMessageId = null);
                  _editController.clear();
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Failed to edit message'),
                      backgroundColor: SparrowColors.error,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: SparrowColors.primary),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _confirmDelete(Map<String, dynamic> message) {
    final messageId = message['id'] as String;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusXLarge),
        ),
        title: const Text(
          'Delete message?',
          style: TextStyle(color: SparrowColors.textPrimary),
        ),
        content: const Text(
          'This message will be deleted for everyone.',
          style: TextStyle(color: SparrowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(context);
              try {
                await SupabaseService().deleteMessage(messageId);
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Failed to delete message'),
                      backgroundColor: SparrowColors.error,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: SparrowColors.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  Future<void> _sendImage(ImageSource source) async {
    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null || _isSending) return;

    final uploaded = <UploadedMedia>[];
    var messageCreated = false;
    var messageWriteAttempted = false;
    try {
      final xfile = await _picker.pickImage(source: source);
      if (xfile == null) return;

      setState(() => _isSending = true);
      final messageId = const Uuid().v4();
      final bytes = await xfile.readAsBytes();
      final image = await SupabaseService().uploadMedia(
        bucket: SparrowConstants.bucketChat,
        path: '$currentUserId/$messageId/${const Uuid().v4()}',
        bytes: bytes,
      );
      uploaded.add(image);
      if (image.spec.kind != MediaUploadKind.image) {
        throw const MediaValidationException('This upload requires an image.');
      }

      // If the response is lost, the message may already reference this object.
      // Retain it after any attempted write; only pre-write failures are cleaned.
      messageWriteAttempted = true;
      await SupabaseService().client.from(SparrowConstants.tableMessages).insert({
        'id': messageId,
        'conversation_id': widget.conversationId,
        'sender_id': currentUserId,
        'content': '',
        'media_url': image.reference,
        'media_type': 'image',
        'message_type': 'image',
        'created_at': DateTime.now().toIso8601String(),
      });
      messageCreated = true;

      await SupabaseService().client
          .from(SparrowConstants.tableConversations)
          .update({'updated_at': DateTime.now().toIso8601String()})
          .eq('id', widget.conversationId);
    } catch (e) {
      var message = messageCreated
          ? 'Image message was sent, but the conversation timestamp was not updated: $e'
          : 'Failed to send image: $e';
      if (!messageWriteAttempted && uploaded.isNotEmpty) {
        final cleanupError = await SupabaseService().cleanupUploadedMedia(uploaded);
        if (cleanupError != null) message = '$message\n$cleanupError';
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), backgroundColor: SparrowColors.error, behavior: SnackBarBehavior.floating),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSending = false);
      }
    }
  }

  Future<void> _insertAnimatedEmoji() async {
    final glyph = await showAnimatedEmojiPicker(context);
    if (glyph == null || !mounted) return;

    final value = _messageController.value;
    final text = value.text;
    final start = value.selection.start < 0 ? text.length : value.selection.start;
    final end = value.selection.end < 0 ? start : value.selection.end;
    final updated = text.replaceRange(start, end, glyph);
    _messageController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + glyph.length),
    );
    setState(() {});
    _sendTypingIndicator(true);
  }

  Future<void> _sendMessage() async {
    final content = _messageController.text.trim();
    if (content.isEmpty || _isSending) return;

    final currentUserId = SupabaseService().currentUser?.id;
    if (currentUserId == null) return;

    setState(() => _isSending = true);
    _messageController.clear();
    final replyTarget = _replyTarget;
    setState(() => _replyTarget = null);

    try {
      await SupabaseService().client.from(SparrowConstants.tableMessages).insert({
        'conversation_id': widget.conversationId,
        'sender_id': currentUserId,
        'content': content,
        'message_type': 'text',
        if (replyTarget != null) 'reply_to': replyTarget['id'],
        'created_at': DateTime.now().toIso8601String(),
      });

      // Update conversation timestamp
      await SupabaseService().client
          .from(SparrowConstants.tableConversations)
          .update({'updated_at': DateTime.now().toIso8601String()})
          .eq('id', widget.conversationId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to send message'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSending = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SparrowColors.background,
      appBar: AppBar(
        title: _buildChatTitle(),
        actions: [
          IconButton(
            tooltip: 'Disappearing messages',
            onPressed: _showDisappearingOptions,
            icon: Icon(
              conversationDisappearSeconds(_conversation) == null
                  ? Icons.timer_outlined
                  : Icons.timer,
              color: conversationDisappearSeconds(_conversation) == null
                  ? SparrowColors.textTertiary
                  : SparrowColors.primary,
            ),
          ),
        ],
      ),
      body: _isLoading
          ? Center(child: CircularProgressIndicator(color: SparrowColors.primary))
          : _loadError != null
              ? SparrowLoadError(
                  title: 'Couldn’t open this conversation',
                  error: _loadError,
                  onRetry: _retryLoad,
                )
              : Column(
              children: [
                if (_isPendingRequest)
                  MessageRequestBanner(
                    onAccept: _acceptRequest,
                    onDelete: _deleteRequest,
                    isBusy: _requestBusy,
                  ),
                // Messages list
                Expanded(
                  child: _messages.isEmpty
                      ? _buildEmptyState()
                      : ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.all(16),
                          itemCount: _messages.length,
                          itemBuilder: (context, index) {
                            final message = _messages[index];
                            final isOwn = message['sender_id'] ==
                                SupabaseService().currentUser?.id;
                            return _buildMessageBubble(message, isOwn);
                          },
                        ),
                ),

                // Message input (locked until a pending request is accepted)
                _isPendingRequest ? _buildPendingRequestFooter() : _buildMessageInput(),
              ],
            ),
    );
  }

  Widget _buildMessageBubble(Map<String, dynamic> message, bool isOwn) {
    final content = message['content'] as String?;
    final createdAt = message['created_at'] as String?;
    final messageType = message['message_type'] as String? ?? 'text';
    final messageId = message['id'] as String? ?? '';
    final isEdited = message['edited_at'] != null;
    final replyTo = message['reply_to'] as String?;
    final reactions = _messageReactions[messageId];

    return GestureDetector(
      onLongPress: () => _showMessageOptions(message),
      child: Align(
        alignment: isOwn ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.75,
          ),
          child: Column(
            crossAxisAlignment:
                isOwn ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              // Sender name for group messages from other members.
              if (_conversation?['is_group'] == true && !isOwn)
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 2),
                  child: Text(
                    _getUserName(message['sender_id'] as String? ?? ''),
                    style: const TextStyle(
                      color: SparrowColors.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              // Reply context
              if (replyTo != null) ...[
                _buildReplyPreview(message, replyTo),
                const SizedBox(height: 4),
              ],

              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  color: isOwn
                      ? SparrowColors.primary
                      : SparrowColors.surfaceVariant,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(16),
                    topRight: const Radius.circular(16),
                    bottomLeft: Radius.circular(isOwn ? 16 : 4),
                    bottomRight: Radius.circular(isOwn ? 4 : 16),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (message['forwarded_from_id'] != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          forwardedLabel(
                            username: _forwardedNames[
                                message['forwarded_from_id'] as String?],
                          ),
                          style: TextStyle(
                            color: isOwn
                                ? SparrowColors.textOnPrimary.withValues(alpha: 0.8)
                                : SparrowColors.textPrimary.withValues(alpha: 0.8),
                            fontSize: 11,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                    if (messageType == 'image') _buildImageMessage(message) else ...[
                      if (_replyTarget?['id'] == messageId && !isOwn)
                        Text(
                          'Replying to ${_otherParticipant?['username'] ?? 'someone'}',
                          style: TextStyle(
                            color: isOwn
                                ? SparrowColors.textOnPrimary.withValues(alpha: 0.8)
                                : SparrowColors.textPrimary.withValues(alpha: 0.8),
                            fontSize: 11,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      AnimatedEmojiText(
                        data: content ?? '',
                        emojiSize: 24,
                        style: TextStyle(
                          color: isOwn
                              ? SparrowColors.textOnPrimary
                              : SparrowColors.textPrimary,
                          fontSize: 15,
                          height: 1.4,
                        ),
                      ),
                    ],
                    if (isEdited)
                      Text(
                        'Edited',
                        style: TextStyle(
                          color: isOwn
                              ? SparrowColors.textOnPrimary.withValues(alpha: 0.6)
                              : SparrowColors.textPrimary.withValues(alpha: 0.6),
                          fontSize: 9,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                  ],
                ),
              ),

              // Reactions row
              if (reactions != null && reactions['reactions'] != null)
                Container(
                  margin: const EdgeInsets.only(top: 6),
                  child: _buildReactionsRow(messageId, reactions),
                ),

              const SizedBox(height: 2),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (createdAt != null)
                      Text(
                        _formatTime(createdAt),
                        style: TextStyle(
                          color: SparrowColors.textTertiary,
                          fontSize: 11,
                        ),
                      ),
                    if (isOwn) ...[
                      const SizedBox(width: 4),
                      SvgPicture.asset(
                        message['is_read'] == true
                            ? 'assets/icons/done_all.svg'
                            : 'assets/icons/check.svg',
                        width: 12,
                        height: 12,
                        colorFilter: ColorFilter.mode(
                          message['is_read'] == true
                              ? SparrowColors.primary
                              : SparrowColors.textTertiary,
                          BlendMode.srcIn,
                        ),
                      ),
                    ],
                    if (disappearingCountdown(message['expires_at']) != null) ...[
                      const SizedBox(width: 6),
                      const Icon(
                        Icons.timer_outlined,
                        size: 12,
                        color: SparrowColors.textTertiary,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        disappearingCountdown(message['expires_at'])!,
                        style: const TextStyle(
                          color: SparrowColors.textTertiary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildReactionsRow(String messageId, Map<String, dynamic> reactions) {
    final reactionMap = reactions['reactions'] as Map<String, int>?;
    final userReactions = reactions['userReactions'] as Set<String>?;

    if (reactionMap == null || reactionMap.isEmpty) return const SizedBox.shrink();

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: reactionMap.entries.map((entry) {
        final emoji = entry.key;
        final count = entry.value;
        final hasUserReaction = userReactions?.contains(emoji) ?? false;

        return GestureDetector(
          onTap: () => _toggleReaction(messageId, emoji),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: hasUserReaction
                  ? SparrowColors.primary.withValues(alpha: 0.2)
                  : SparrowColors.surfaceVariant,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: hasUserReaction
                    ? SparrowColors.primary
                    : SparrowColors.border,
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedEmojiText(
                  data: emoji,
                  emojiSize: 18,
                  style: const TextStyle(fontSize: 14),
                ),
                if (count > 1)
                  Text(
                    ' $count',
                    style: TextStyle(
                      color: SparrowColors.textPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildReplyPreview(Map<String, dynamic> message, String replyToId) {
    final replied = _messages.firstWhere(
      (m) => m['id'] == replyToId,
      orElse: () => <String, dynamic>{},
    );
    if (replied.isEmpty) return const SizedBox.shrink();

    final repliedContent = replied['content'] as String?;
    final repliedSenderId = replied['sender_id'] as String?;
    final currentUserId = SupabaseService().currentUser?.id;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: SparrowColors.surfaceVariant.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(color: SparrowColors.primary, width: 3),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 2,
            height: 20,
            color: SparrowColors.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  repliedSenderId == currentUserId ? 'You' : _otherParticipant?['username'] ?? 'Someone',
                  style: TextStyle(
                    color: SparrowColors.textTertiary,
                    fontSize: 10,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  repliedContent ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SparrowColors.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          if (_replyTarget?['id'] == replyToId)
            GestureDetector(
              onTap: () => setState(() => _replyTarget = null),
              child: const Icon(
                Icons.close,
                size: 16,
                color: SparrowColors.textTertiary,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildImageMessage(Map<String, dynamic> message) {
    final mediaUrl = message['media_url'] as String?;
    if (mediaUrl == null) return const SizedBox.shrink();

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SparrowMediaImage(
        imageUrl: mediaUrl,
        fit: BoxFit.cover,
        width: 200,
        height: 200,
        placeholder: (context, url) => Container(
          width: 200,
          height: 200,
          color: SparrowColors.surfaceVariant,
          child: Center(
            child: CircularProgressIndicator(color: SparrowColors.primary),
          ),
        ),
        errorWidget: (context, url, error) => Container(
          width: 200,
          height: 200,
          color: SparrowColors.surfaceVariant,
          child: SvgPicture.asset(
            'assets/icons/photo_library.svg',
            colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
          ),
        ),
      ),
    );
  }

  Future<void> _acceptRequest() async {
    setState(() => _requestBusy = true);
    try {
      await SupabaseService().acceptMessageRequest(widget.conversationId);
      if (!mounted) return;
      setState(() {
        _isPendingRequest = false;
        _requestBusy = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Moved to your inbox'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _requestBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Could not accept the request. Try again.'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _deleteRequest() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: SparrowColors.surface,
        title: const Text(
          'Delete this request?',
          style: TextStyle(color: SparrowColors.textPrimary),
        ),
        content: const Text(
          'This removes the conversation from your account. They will not be notified.',
          style: TextStyle(color: SparrowColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: SparrowColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete', style: TextStyle(color: SparrowColors.error)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _requestBusy = true);
    try {
      await SupabaseService().deleteMessageRequest(widget.conversationId);
      if (!mounted) return;
      context.go(SparrowConstants.routeDms);
    } catch (_) {
      if (!mounted) return;
      setState(() => _requestBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Could not delete the request. Try again.'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _buildPendingRequestFooter() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: SparrowColors.background,
        border: Border(
          top: BorderSide(color: SparrowColors.divider, width: 0.5),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Text(
          'Accept this request to reply.',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: SparrowColors.textTertiary,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  Widget _buildMessageInput() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: SparrowColors.background,
        border: Border(
          top: BorderSide(color: SparrowColors.divider, width: 0.5),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Typing indicator
            if (_typingUsers.isNotEmpty)
              Builder(builder: (context) {
                final firstUser = _typingUsers.first;
                final style = _typingStyles[firstUser] ?? const {};
                final customText = style['indicator_text'] as String?;
                final customEmoji = style['indicator_emoji'] as String? ?? '';
                final animation = style['indicator_animation'] as String? ?? 'dots';
                final color = _typingColor(style['indicator_color'] as String?);
                final label = _typingUsers.length > 3
                    ? '${_typingUsers.length} people typing'
                    : '${_getUserName(firstUser)} ${customText?.trim().isNotEmpty == true ? customText : 'is typing...'}';
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (animation != 'none') ...[
                        AnimatedTypingDots(color: color, pulse: animation == 'pulse'),
                        const SizedBox(width: 4),
                      ],
                      if (customEmoji.isNotEmpty) ...[
                        Text(customEmoji, style: const TextStyle(fontSize: 13)),
                        const SizedBox(width: 4),
                      ],
                      Text(
                        label,
                        style: TextStyle(
                          color: SparrowColors.textTertiary,
                          fontSize: 11,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                  ),
                );
              }),

            // Reply / edit bar
            if (_replyTarget != null || _editingMessageId != null)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: SparrowColors.surfaceVariant,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    if (_replyTarget != null) ...[
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: SparrowColors.primary.withValues(alpha: 0.2),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.reply, size: 16, color: SparrowColors.primary),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Replying',
                              style: TextStyle(
                                color: SparrowColors.textTertiary,
                                fontSize: 11,
                              ),
                            ),
                            Text(
                              _replyTarget!['content'] as String? ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: SparrowColors.textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      GestureDetector(
                        onTap: () => setState(() => _replyTarget = null),
                        child: const SparrowIcon('close', size: 18, color: SparrowColors.textTertiary),
                      ),
                    ] else if (_editingMessageId != null) ...[
                      Text(
                        'Editing message',
                        style: TextStyle(
                          color: SparrowColors.textTertiary,
                          fontSize: 11,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _editController,
                          style: const TextStyle(color: SparrowColors.textPrimary),
                          decoration: InputDecoration(
                            hintText: 'Edit your message...',
                            hintStyle: TextStyle(color: SparrowColors.textTertiary),
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.zero,
                          ),
                          maxLines: 2,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _saveEdit(),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => setState(() => _editingMessageId = null),
                        child: const SparrowIcon('close', size: 18, color: SparrowColors.textTertiary),
                      ),
                    ],
                  ],
                ),
              ),

            // Message input
            Row(
              children: [
                IconButton(
                  icon: SvgPicture.asset(
                    'assets/icons/photo_library.svg',
                    width: 24,
                    height: 24,
                    colorFilter: ColorFilter.mode(SparrowColors.textSecondary, BlendMode.srcIn),
                  ),
                  onPressed: _editingMessageId == null ? () => _sendImage(ImageSource.gallery) : null,
                ),
                IconButton(
                  icon: SvgPicture.asset(
                    'assets/icons/camera.svg',
                    width: 24,
                    height: 24,
                    colorFilter: ColorFilter.mode(SparrowColors.textSecondary, BlendMode.srcIn),
                  ),
                  onPressed: _editingMessageId == null ? () => _sendImage(ImageSource.camera) : null,
                ),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: BoxDecoration(
                      color: SparrowColors.surfaceVariant,
                      borderRadius: BorderRadius.circular(SparrowConstants.borderRadiusFull),
                    ),
                    child: TextField(
                      controller: _messageController,
                      onChanged: (_) {
                        setState(() {});
                        _sendTypingIndicator(true);
                      },
                      style: const TextStyle(color: SparrowColors.textPrimary),
                      decoration: InputDecoration(
                        hintText: _editingMessageId != null
                            ? 'Edit message...'
                            : 'Message...',
                        hintStyle: TextStyle(color: SparrowColors.textTertiary),
                        suffixIcon: IconButton(
                          tooltip: 'Choose a Microsoft emoji',
                          onPressed: _insertAnimatedEmoji,
                          icon: const Icon(Icons.emoji_emotions_outlined),
                          color: SparrowColors.primary,
                        ),
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      maxLines: null,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _editingMessageId != null ? _saveEdit() : _sendMessage(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: SvgPicture.asset(
                    'assets/icons/send.svg',
                    width: 24,
                    height: 24,
                    colorFilter: ColorFilter.mode(
                      _messageController.text.trim().isEmpty || _isSending
                          ? SparrowColors.textTertiary
                          : SparrowColors.primary,
                      BlendMode.srcIn,
                    ),
                  ),
                  onPressed: (_messageController.text.trim().isEmpty || _isSending || _editingMessageId != null)
                      ? null
                      : _sendMessage,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Color _typingColor(String? value) {
    if (value == null || !RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(value)) {
      return SparrowColors.primary;
    }
    return Color(int.parse(value.substring(1), radix: 16) | 0xFF000000);
  }

  String _getUserName(String userId) {
    for (final member in _groupMembers) {
      if (member['user_id'] == userId) {
        return groupMemberDisplayName(member);
      }
    }
    // Try to find the username from the conversation participants or messages
    final other = _otherParticipant;
    if (other != null && other['id'] == userId) {
      return other['username'] as String? ?? 'User';
    }
    return 'User';
  }

  Widget _buildChatTitle() {
    final conversation = _conversation;
    if (conversation != null && conversation['is_group'] == true) {
      final avatarUrl = groupConversationAvatarUrl(conversation);
      return GestureDetector(
        onTap: _showGroupInfo,
        child: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: SparrowColors.surfaceVariant,
              backgroundImage:
                  avatarUrl != null ? CachedNetworkImageProvider(avatarUrl) : null,
              child: avatarUrl == null
                  ? const Icon(
                      Icons.group,
                      size: 18,
                      color: SparrowColors.textPrimary,
                    )
                  : null,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    groupConversationName(conversation),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    groupMemberCountLabel(_groupMembers.length),
                    style: const TextStyle(
                      color: SparrowColors.textTertiary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final other = _otherParticipant;
    if (other == null) return const Text('Chat');
    final activityText = activityLabel(_otherLastSeen);
    return GestureDetector(
      onTap: () {
        final username = other['username'] as String?;
        if (username != null) {
          context.push('/user/$username');
        }
      },
      child: Row(
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: SparrowColors.surfaceVariant,
            backgroundImage: other['avatar_url'] != null
                ? CachedNetworkImageProvider(other['avatar_url'])
                : null,
            child: other['avatar_url'] == null
                ? Text(
                    other['username']?[0]?.toUpperCase() ?? '?',
                    style: const TextStyle(
                      color: SparrowColors.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  )
                : null,
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  other['display_name'] ?? other['username'] ?? 'Unknown',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (activityText != null)
                  Text(
                    activityText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: SparrowColors.textTertiary,
                      fontSize: 11,
                    ),
                  ),
                if (disappearingSummary(
                        conversationDisappearSeconds(_conversation)) !=
                    null)
                  Text(
                    disappearingSummary(
                        conversationDisappearSeconds(_conversation))!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: SparrowColors.primary,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Timer picker for this conversation.
  Future<void> _showDisappearingOptions() async {
    final current = conversationDisappearSeconds(_conversation) ?? disappearingOff;
    final chosen = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: SparrowColors.surface,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                'Disappearing messages',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: SparrowColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(
                'New messages vanish for everyone in this chat after the timer.',
                style: const TextStyle(
                  color: SparrowColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ),
            for (final option in disappearingOptions)
              ListTile(
                leading: Icon(
                  option == current ? Icons.check_circle : Icons.radio_button_off,
                  color: option == current
                      ? SparrowColors.primary
                      : SparrowColors.textTertiary,
                ),
                title: Text(
                  disappearingLabel(option),
                  style: const TextStyle(color: SparrowColors.textPrimary),
                ),
                subtitle: Text(
                  disappearingDescription(option),
                  style: const TextStyle(
                    color: SparrowColors.textTertiary,
                    fontSize: 12,
                  ),
                ),
                onTap: () => Navigator.of(sheetContext).pop(option),
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    if (chosen == current) return;
    try {
      final stored = await SupabaseService()
          .setConversationDisappearing(widget.conversationId, chosen);
      if (!mounted) return;
      setState(() {
        _conversation = {
          ...?_conversation,
          'disappear_after_seconds': stored ?? (chosen == disappearingOff ? null : chosen),
        };
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            chosen == disappearingOff
                ? 'Disappearing messages off'
                : 'Disappearing messages on · ${disappearingLabel(chosen)}',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Could not change disappearing messages. Try again.'),
          backgroundColor: SparrowColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _showGroupInfo() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GroupInfoSheet(
        conversationId: widget.conversationId,
        onChanged: _loadConversation,
        onLeftGroup: () {
          if (mounted) {
            context.go(SparrowConstants.routeDms);
          }
        },
      ),
    );
  }

  Future<void> _sendTypingIndicator(bool isTyping) async {
    await SupabaseService().setTyping(widget.conversationId, isTyping);
  }

  Future<void> _saveEdit() async {
    if (_editingMessageId == null) return;
    final newContent = _editController.text.trim();
    if (newContent.isEmpty) return;

    try {
      await SupabaseService().editMessage(_editingMessageId!, newContent);
      if (mounted) {
        setState(() {
          _editingMessageId = null;
        });
        _editController.clear();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to edit message'),
            backgroundColor: SparrowColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  String _formatTime(String timestamp) {
    try {
      final dateTime = DateTime.parse(timestamp);
      final now = DateTime.now();
      final difference = now.difference(dateTime);

      if (difference.inDays > 0) {
        return '${dateTime.day}/${dateTime.month}';
      } else if (difference.inHours > 0) {
        return '${dateTime.hour}:${dateTime.minute.toString().padLeft(2, '0')}';
      } else {
        return '${dateTime.hour}:${dateTime.minute.toString().padLeft(2, '0')}';
      }
    } catch (e) {
      return '';
    }
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SvgPicture.asset(
            'assets/icons/chat.svg',
            width: 64,
            height: 64,
            colorFilter: ColorFilter.mode(SparrowColors.textTertiary, BlendMode.srcIn),
          ),
          const SizedBox(height: 16),
          Text(
            'No messages yet',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: SparrowColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Start the conversation!',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SparrowColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}
