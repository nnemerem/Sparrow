import 'package:flutter/material.dart';
import 'package:sparrow/config/theme.dart';

/// Banner shown inside a pending message request with Accept and Delete
/// actions. Purely presentational so the chat wiring can be widget-tested.
class MessageRequestBanner extends StatelessWidget {
  const MessageRequestBanner({
    super.key,
    required this.onAccept,
    required this.onDelete,
    this.isBusy = false,
  });

  final VoidCallback onAccept;
  final VoidCallback onDelete;
  final bool isBusy;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: SparrowColors.surface,
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Row(
        children: [
          const Icon(
            Icons.mark_chat_unread_outlined,
            size: 20,
            color: SparrowColors.primary,
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Message request',
              style: TextStyle(
                color: SparrowColors.textPrimary,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ),
          TextButton(
            onPressed: isBusy ? null : onDelete,
            child: const Text(
              'Delete',
              style: TextStyle(color: SparrowColors.textSecondary),
            ),
          ),
          const SizedBox(width: 4),
          ElevatedButton(
            onPressed: isBusy ? null : onAccept,
            style: ElevatedButton.styleFrom(
              backgroundColor: SparrowColors.primary,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Accept',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }
}