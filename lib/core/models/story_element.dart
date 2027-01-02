import 'package:flutter/material.dart';

/// A poll sticker attached to a story.
class StoryPoll {
  final String question;
  final List<String> options;
  final List<String> voterIds; // user IDs who voted

  StoryPoll({
    required this.question,
    required this.options,
    this.voterIds = const [],
  });

  Map<String, dynamic> toJson() => {
    'question': question,
    'options': options,
    'voterIds': voterIds,
  };

  factory StoryPoll.fromJson(Map<String, dynamic> json) => StoryPoll(
    question: json['question'] as String,
    options: List<String>.from(json['options'] as List? ?? []),
    voterIds: List<String>.from(json['voterIds'] as List? ?? []),
  );

  int get voteCount => voterIds.length;
}

/// A question sticker attached to a story.
class StoryQuestion {
  final String prompt;
  final List<Map<String, String>> responses; // {user_id, answer}

  StoryQuestion({
    required this.prompt,
    this.responses = const [],
  });

  Map<String, dynamic> toJson() => {
    'prompt': prompt,
    'responses': responses,
  };

  factory StoryQuestion.fromJson(Map<String, dynamic> json) => StoryQuestion(
    prompt: json['prompt'] as String,
    responses: List<Map<String, String>>.from(
      (json['responses'] as List? ?? []).map((r) => Map<String, String>.from(r)),
    ),
  );
}

/// What a plain `sticker` element actually is.
///
/// Poll and question stickers keep their own `poll`/`question` payload; the
/// kinds here are the lightweight tray stickers (emoji, hashtag, place and
/// mention) that only carry text plus a position.
enum StoryStickerKind { emoji, hashtag, location, mention }

/// A single element (text, sticker, drawing) on a story.
class StoryElement {
  final StoryElementType type;
  final String content;
  final TextStyle? style;
  Offset position;
  final StoryPoll? poll;
  final StoryQuestion? question;

  /// Set for tray stickers. Null for plain text and for poll/question stickers.
  final StoryStickerKind? stickerKind;

  StoryElement({
    required this.type,
    required this.content,
    this.style,
    required this.position,
    this.poll,
    this.question,
    this.stickerKind,
  });

  /// True when this element is a tray sticker (emoji, hashtag, place, mention).
  bool get isTraySticker => stickerKind != null;

  Map<String, dynamic> toJson() => {
    'type': type.name,
    'content': content,
    'style': style != null ? {
      'color': style!.color?.value.toRadixString(16),
      'fontSize': style!.fontSize,
      'fontWeight': style!.fontWeight?.index,
    } : null,
    'position': {'x': position.dx, 'y': position.dy},
    if (stickerKind != null) 'stickerKind': stickerKind!.name,
    if (poll != null) 'poll': poll!.toJson(),
    if (question != null) 'question': question!.toJson(),
  };

  factory StoryElement.fromJson(Map<String, dynamic> json) {
    final type = StoryElementType.values.firstWhere(
      (e) => e.name == (json['type'] as String? ?? 'text'),
      orElse: () => StoryElementType.text,
    );
    return StoryElement(
      type: type,
      content: json['content'] as String? ?? '',
      position: Offset(
        (json['position'] as Map?)?['x'] as double? ?? 0,
        (json['position'] as Map?)?['y'] as double? ?? 0,
      ),
      stickerKind: stickerKindFromName(json['stickerKind']),
      poll: json['poll'] != null ? StoryPoll.fromJson(json['poll']) : null,
      question: json['question'] != null
          ? StoryQuestion.fromJson(json['question'])
          : null,
    );
  }
}

enum StoryElementType { text, sticker, drawing }

/// Parses a persisted `stickerKind`, tolerating older elements and unknown
/// values so a newer client cannot break an older story.
StoryStickerKind? stickerKindFromName(Object? raw) {
  final name = raw;
  if (name is! String) return null;
  for (final kind in StoryStickerKind.values) {
    if (kind.name == name) return kind;
  }
  return null;
}
