import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

/// Bottom sheet for sharing a post, Reel, or profile link.
///
/// This project does not include an OS share plugin, so the available action
/// is deliberately an honest clipboard action rather than a simulated share.
class ShareSheet extends StatelessWidget {
  final String link;
  final String? caption;
  final String shareText;

  const ShareSheet({
    super.key,
    required this.link,
    this.caption,
    required this.shareText,
  });

  static Future<void> show(
    BuildContext context, {
    required String link,
    String? caption,
    required String shareText,
  }) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => ShareSheet(link: link, caption: caption, shareText: shareText),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.socialBackground,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: context.socialBorder,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const SizedBox(width: 44),
                  Expanded(
                    child: Text(
                      'Share',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: context.socialText,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: SparrowIcon('close', color: context.socialText),
                  ),
                ],
              ),
              if (caption != null && caption!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    caption!,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.socialSecondaryText,
                      fontSize: 14,
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                decoration: BoxDecoration(
                  color: context.socialSurface,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  link,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.socialSecondaryText,
                    fontSize: 13,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: ElevatedButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: '$shareText $link'));
                    if (context.mounted) {
                      Navigator.of(context).pop();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Link copied to clipboard')),
                      );
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.socialAction,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  icon: const Icon(Icons.link_outlined, size: 19),
                  label: const Text(
                    'Copy link',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
