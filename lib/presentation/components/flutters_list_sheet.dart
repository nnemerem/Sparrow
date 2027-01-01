import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/services/supabase_service.dart';

/// Bottom sheet listing the accounts that fluttered a Chirp or Reel.
///
/// The historical class name is retained so existing callers do not need a
/// breaking rename; user-visible copy retains Sparrow’s flutter terminology.
class FluttersListSheet extends StatefulWidget {
  final String table;
  final String idColumn;
  final String id;

  const FluttersListSheet({
    super.key,
    required this.table,
    required this.idColumn,
    required this.id,
  });

  static Future<void> show(
    BuildContext context, {
    required String table,
    required String idColumn,
    required String id,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => FluttersListSheet(table: table, idColumn: idColumn, id: id),
    );
  }

  @override
  State<FluttersListSheet> createState() => _FluttersListSheetState();
}

class _FluttersListSheetState extends State<FluttersListSheet> {
  bool _isLoading = true;
  List<Map<String, dynamic>> _likes = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final response = await SupabaseService().client
          .from(widget.table)
          .select('''
            user_id,
            profiles:user_id (id, username, display_name, avatar_url)
          ''')
          .eq(widget.idColumn, widget.id);

      if (mounted) {
        setState(() {
          _likes = List<Map<String, dynamic>>.from(response);
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.7,
      ),
      decoration: BoxDecoration(
        color: context.socialBackground,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: context.socialBorder,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Text(
                'Fluttered by',
                style: TextStyle(
                  color: context.socialText,
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
              ),
            ),
            Divider(color: context.socialBorder, height: 1),
            Flexible(
              child: _isLoading
                  ? Padding(
                      padding: const EdgeInsets.all(32),
                      child: Center(
                        child: CircularProgressIndicator(color: context.socialAction),
                      ),
                    )
                  : _likes.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(32),
                          child: Center(
                            child: Text(
                              'No flutters yet',
                              style: TextStyle(color: context.socialSecondaryText),
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          shrinkWrap: true,
                          itemCount: _likes.length,
                          itemBuilder: (context, index) {
                            final like = _likes[index];
                            final profile = like['profiles'] is Map
                                ? Map<String, dynamic>.from(like['profiles'] as Map)
                                : null;
                            final username =
                                profile?['username']?.toString() ?? 'unknown';
                            final avatarUrl = profile?['avatar_url']?.toString();
                            final initial = username.isEmpty
                                ? '?'
                                : username[0].toUpperCase();
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                              leading: CircleAvatar(
                                radius: 22,
                                backgroundColor: context.socialSurface,
                                backgroundImage: avatarUrl != null && avatarUrl.isNotEmpty
                                    ? CachedNetworkImageProvider(avatarUrl)
                                    : null,
                                child: avatarUrl == null || avatarUrl.isEmpty
                                    ? Text(
                                        initial,
                                        style: TextStyle(
                                          color: context.socialText,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      )
                                    : null,
                              ),
                              title: Text(
                                profile?['display_name']?.toString() ?? username,
                                style: TextStyle(
                                  color: context.socialText,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                '@$username',
                                style: TextStyle(
                                  color: context.socialSecondaryText,
                                  fontSize: 13,
                                ),
                              ),
                              onTap: username.isEmpty
                                  ? null
                                  : () {
                                      Navigator.of(context).pop();
                                      context.push('/user/$username');
                                    },
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
