import 'package:flutter/material.dart';
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class CustomEmote {
  final String id;
  final String label;
  final String assetPath;

  const CustomEmote({required this.id, required this.label, required this.assetPath});

  String get shortcode => '[:$id:]';
}

/// The creator-provided Sparrow emote pack, bundled for offline use.
const List<CustomEmote> customEmotes = [
  CustomEmote(id: 'bookangry', label: 'Bookangry', assetPath: 'assets/emotes/bookangry.png'),
  CustomEmote(id: 'bookcool', label: 'Bookcool', assetPath: 'assets/emotes/bookcool.png'),
  CustomEmote(id: 'bookcry', label: 'Bookcry', assetPath: 'assets/emotes/bookcry.png'),
  CustomEmote(id: 'bookfair', label: 'Bookfair', assetPath: 'assets/emotes/bookfair.png'),
  CustomEmote(id: 'bookfever', label: 'Bookfever', assetPath: 'assets/emotes/bookfever.png'),
  CustomEmote(id: 'bookhalo', label: 'Bookhalo', assetPath: 'assets/emotes/bookhalo.png'),
  CustomEmote(id: 'bookheart', label: 'Bookheart', assetPath: 'assets/emotes/bookheart.png'),
  CustomEmote(id: 'bookhug', label: 'Bookhug', assetPath: 'assets/emotes/bookhug.png'),
  CustomEmote(id: 'bookjoy', label: 'Bookjoy', assetPath: 'assets/emotes/bookjoy.png'),
  CustomEmote(id: 'booklaugh', label: 'Booklaugh', assetPath: 'assets/emotes/booklaugh.png'),
  CustomEmote(id: 'booklove', label: 'Booklove', assetPath: 'assets/emotes/booklove.png'),
  CustomEmote(id: 'bookmark', label: 'Bookmark', assetPath: 'assets/emotes/bookmark.png'),
  CustomEmote(id: 'bookmarklet', label: 'Bookmarklet', assetPath: 'assets/emotes/bookmarklet.png'),
  CustomEmote(id: 'bookmystery', label: 'Bookmystery', assetPath: 'assets/emotes/bookmystery.png'),
  CustomEmote(id: 'booknerd', label: 'Booknerd', assetPath: 'assets/emotes/booknerd.png'),
  CustomEmote(id: 'bookphones', label: 'Bookphones', assetPath: 'assets/emotes/bookphones.png'),
  CustomEmote(id: 'bookpilot', label: 'Bookpilot', assetPath: 'assets/emotes/bookpilot.png'),
  CustomEmote(id: 'bookshock', label: 'Bookshock', assetPath: 'assets/emotes/bookshock.png'),
  CustomEmote(id: 'booksip', label: 'Booksip', assetPath: 'assets/emotes/booksip.png'),
  CustomEmote(id: 'booksleepy', label: 'Booksleepy', assetPath: 'assets/emotes/booksleepy.png'),
  CustomEmote(id: 'booksmile', label: 'Booksmile', assetPath: 'assets/emotes/booksmile.png'),
  CustomEmote(id: 'bookstack', label: 'Bookstack', assetPath: 'assets/emotes/bookstack.png'),
  CustomEmote(id: 'bookstarry', label: 'Bookstarry', assetPath: 'assets/emotes/bookstarry.png'),
  CustomEmote(id: 'bookthink', label: 'Bookthink', assetPath: 'assets/emotes/bookthink.png'),
  CustomEmote(id: 'booktongue', label: 'Booktongue', assetPath: 'assets/emotes/booktongue.png'),
  CustomEmote(id: 'bookwink', label: 'Bookwink', assetPath: 'assets/emotes/bookwink.png'),
  CustomEmote(id: 'bookwizard', label: 'Bookwizard', assetPath: 'assets/emotes/bookwizard.png'),
  CustomEmote(id: 'bookworm-wiggle', label: 'Bookworm Wiggle', assetPath: 'assets/emotes/bookworm-wiggle.png'),
  CustomEmote(id: 'bookworm', label: 'Bookworm', assetPath: 'assets/emotes/bookworm.png'),
  CustomEmote(id: 'bookzzz', label: 'Bookzzz', assetPath: 'assets/emotes/bookzzz.png'),
  CustomEmote(id: 'bounce-heart', label: 'Bounce Heart', assetPath: 'assets/emotes/bounce-heart.png'),
  CustomEmote(id: 'coffee-steam', label: 'Coffee Steam', assetPath: 'assets/emotes/coffee-steam.png'),
  CustomEmote(id: 'coffee', label: 'Coffee', assetPath: 'assets/emotes/coffee.png'),
  CustomEmote(id: 'comet-fly', label: 'Comet Fly', assetPath: 'assets/emotes/comet-fly.png'),
  CustomEmote(id: 'comet', label: 'Comet', assetPath: 'assets/emotes/comet.png'),
  CustomEmote(id: 'cool-shine', label: 'Cool Shine', assetPath: 'assets/emotes/cool-shine.png'),
  CustomEmote(id: 'cry-loop', label: 'Cry Loop', assetPath: 'assets/emotes/cry-loop.png'),
  CustomEmote(id: 'dream-z', label: 'Dream Z', assetPath: 'assets/emotes/dream-z.png'),
  CustomEmote(id: 'glasses', label: 'Glasses', assetPath: 'assets/emotes/glasses.png'),
  CustomEmote(id: 'grumpy-shake', label: 'Grumpy Shake', assetPath: 'assets/emotes/grumpy-shake.png'),
  CustomEmote(id: 'halo-float', label: 'Halo Float', assetPath: 'assets/emotes/halo-float.png'),
  CustomEmote(id: 'heart', label: 'Heart', assetPath: 'assets/emotes/heart.png'),
  CustomEmote(id: 'heartbeat', label: 'Heartbeat', assetPath: 'assets/emotes/heartbeat.png'),
  CustomEmote(id: 'lamp', label: 'Lamp', assetPath: 'assets/emotes/lamp.png'),
  CustomEmote(id: 'lantern', label: 'Lantern', assetPath: 'assets/emotes/lantern.png'),
  CustomEmote(id: 'loveletter', label: 'Loveletter', assetPath: 'assets/emotes/loveletter.png'),
  CustomEmote(id: 'magic-sparkle', label: 'Magic Sparkle', assetPath: 'assets/emotes/magic-sparkle.png'),
  CustomEmote(id: 'medal-shine', label: 'Medal Shine', assetPath: 'assets/emotes/medal-shine.png'),
  CustomEmote(id: 'medal', label: 'Medal', assetPath: 'assets/emotes/medal.png'),
  CustomEmote(id: 'moon', label: 'Moon', assetPath: 'assets/emotes/moon.png'),
  CustomEmote(id: 'nerd-spin', label: 'Nerd Spin', assetPath: 'assets/emotes/nerd-spin.png'),
  CustomEmote(id: 'nest', label: 'Nest', assetPath: 'assets/emotes/nest.png'),
  CustomEmote(id: 'nightowl', label: 'Nightowl', assetPath: 'assets/emotes/nightowl.png'),
  CustomEmote(id: 'openbook', label: 'Openbook', assetPath: 'assets/emotes/openbook.png'),
  CustomEmote(id: 'owl-bounce', label: 'Owl Bounce', assetPath: 'assets/emotes/owl-bounce.png'),
  CustomEmote(id: 'owl', label: 'Owl', assetPath: 'assets/emotes/owl.png'),
  CustomEmote(id: 'party-book', label: 'Party Book', assetPath: 'assets/emotes/party-book.png'),
  CustomEmote(id: 'poet', label: 'Poet', assetPath: 'assets/emotes/poet.png'),
  CustomEmote(id: 'pulse-moon', label: 'Pulse Moon', assetPath: 'assets/emotes/pulse-moon.png'),
  CustomEmote(id: 'quill', label: 'Quill', assetPath: 'assets/emotes/quill.png'),
  CustomEmote(id: 'rocket-quill', label: 'Rocket Quill', assetPath: 'assets/emotes/rocket-quill.png'),
  CustomEmote(id: 'scroll', label: 'Scroll', assetPath: 'assets/emotes/scroll.png'),
  CustomEmote(id: 'shake-laugh', label: 'Shake Laugh', assetPath: 'assets/emotes/shake-laugh.png'),
  CustomEmote(id: 'shelf', label: 'Shelf', assetPath: 'assets/emotes/shelf.png'),
  CustomEmote(id: 'sparkles', label: 'Sparkles', assetPath: 'assets/emotes/sparkles.png'),
  CustomEmote(id: 'spin-star', label: 'Spin Star', assetPath: 'assets/emotes/spin-star.png'),
  CustomEmote(id: 'star', label: 'Star', assetPath: 'assets/emotes/star.png'),
  CustomEmote(id: 'starstruck-twinkle', label: 'Starstruck Twinkle', assetPath: 'assets/emotes/starstruck-twinkle.png'),
  CustomEmote(id: 'tongue-out', label: 'Tongue Out', assetPath: 'assets/emotes/tongue-out.png'),
  CustomEmote(id: 'wink-loop', label: 'Wink Loop', assetPath: 'assets/emotes/wink-loop.png'),
  CustomEmote(id: 'wizard-orbit', label: 'Wizard Orbit', assetPath: 'assets/emotes/wizard-orbit.png'),
  CustomEmote(id: 'wow-shock', label: 'Wow Shock', assetPath: 'assets/emotes/wow-shock.png'),
];

final Map<String, CustomEmote> _customEmotesById = {
  for (final emote in customEmotes) emote.id: emote,
};

CustomEmote? customEmoteFromShortcode(String shortcode) {
  if (!shortcode.startsWith('[:') || !shortcode.endsWith(':]')) return null;
  return _customEmotesById[shortcode.substring(2, shortcode.length - 2)];
}

InlineSpan customEmoteInlineSpan(
  String shortcode, {
  double size = 22,
  TextStyle? style,
}) {
  final emote = customEmoteFromShortcode(shortcode);
  if (emote == null) return TextSpan(text: shortcode, style: style);
  return WidgetSpan(
    alignment: PlaceholderAlignment.middle,
    child: Semantics(
      label: emote.label,
      image: true,
      child: Image.asset(
        emote.assetPath,
        width: size,
        height: size,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => Text(emote.label, style: style),
      ),
    ),
  );
}

Future<bool> insertCustomEmoteIntoController(
  BuildContext context,
  TextEditingController controller,
) async {
  final emote = await showCustomEmotePicker(context);
  if (emote == null || !context.mounted) return false;
  final value = controller.value;
  final text = value.text;
  final start = value.selection.start < 0 ? text.length : value.selection.start;
  final end = value.selection.end < 0 ? start : value.selection.end;
  final shortcode = emote.shortcode;
  final updated = text.replaceRange(start, end, shortcode);
  controller.value = TextEditingValue(
    text: updated,
    selection: TextSelection.collapsed(offset: start + shortcode.length),
  );
  return true;
}

class CustomEmoteText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final double emoteSize;
  final int? maxLines;
  final TextOverflow overflow;

  const CustomEmoteText(
    this.text, {
    super.key,
    this.style,
    this.emoteSize = 22,
    this.maxLines,
    this.overflow = TextOverflow.clip,
  });

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    final token = RegExp(r"\[:([a-z0-9-]+):\]");
    var cursor = 0;
    for (final match in token.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      final emote = customEmoteFromShortcode(match.group(0)!);
      if (emote == null) {
        spans.add(TextSpan(text: match.group(0)));
      } else {
        spans.add(WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Semantics(
            label: emote.label,
            image: true,
            child: Image.asset(
              emote.assetPath,
              width: emoteSize,
              height: emoteSize,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Text(emote.label, style: style),
            ),
          ),
        ));
      }
      cursor = match.end;
    }
    if (cursor < text.length) spans.add(TextSpan(text: text.substring(cursor)));
    return RichText(
      maxLines: maxLines,
      overflow: overflow,
      text: TextSpan(style: style, children: spans),
    );
  }
}

Future<CustomEmote?> showCustomEmotePicker(BuildContext context) {
  return showModalBottomSheet<CustomEmote>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _CustomEmotePickerSheet(),
  );
}

class _CustomEmotePickerSheet extends StatefulWidget {
  const _CustomEmotePickerSheet();

  @override
  State<_CustomEmotePickerSheet> createState() => _CustomEmotePickerSheetState();
}

class _CustomEmotePickerSheetState extends State<_CustomEmotePickerSheet> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final emotes = customEmotes.where((emote) {
      return query.isEmpty ||
          emote.id.toLowerCase().contains(query) ||
          emote.label.toLowerCase().contains(query);
    }).toList();
    return SafeArea(
      top: false,
      child: Container(
        height: MediaQuery.of(context).size.height * 0.72,
        decoration: const BoxDecoration(
          color: SparrowColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 16, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('Sparrow Emotes', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: SparrowColors.textPrimary)),
                  ),
                  IconButton(
                    tooltip: 'Close emote picker',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const SparrowIcon('close', color: SparrowColors.textPrimary),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Find an emote',
                  prefixIcon: const SparrowIcon('search'),
                  filled: true,
                  fillColor: SparrowColors.surfaceVariant,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                ),
                style: const TextStyle(color: SparrowColors.textPrimary),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: emotes.isEmpty
                  ? Center(child: Text('No emotes found', style: TextStyle(color: SparrowColors.textSecondary)))
                  : GridView.builder(
                      padding: const EdgeInsets.all(12),
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 5,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                      ),
                      itemCount: emotes.length,
                      itemBuilder: (context, index) {
                        final emote = emotes[index];
                        return Semantics(
                          button: true,
                          label: 'Send ${emote.label} emote',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => Navigator.of(context).pop(emote),
                            child: Padding(
                              padding: const EdgeInsets.all(6),
                              child: Image.asset(emote.assetPath, fit: BoxFit.contain),
                            ),
                          ),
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
