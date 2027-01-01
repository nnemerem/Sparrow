/// Returns a word-aware preview for long or multiline feed captions.
///
/// Previews are limited to two explicit lines and [maxLength] characters.
/// A non-positive [maxLength] disables only the character limit.
String captionPreviewForFeed(String caption, {int maxLength = 120}) {
  final trimmed = caption.trimRight();
  if (trimmed.isEmpty) return trimmed;

  var end = maxLength <= 0 || maxLength > trimmed.length
      ? trimmed.length
      : maxLength;
  final lines = trimmed.split('\n');
  if (lines.length > 2) {
    final twoLineEnd = lines[0].length + 1 + lines[1].length;
    if (twoLineEnd < end) end = twoLineEnd;
  }
  if (end >= trimmed.length) return trimmed;

  final lastSpace = trimmed.lastIndexOf(' ', end);
  final lastNewline = trimmed.lastIndexOf('\n', end);
  final lastBreak = lastSpace > lastNewline ? lastSpace : lastNewline;
  if (lastBreak >= (end * 0.65).floor()) end = lastBreak;

  return trimmed.substring(0, end.clamp(0, trimmed.length).toInt()).trimRight();
}

bool captionExceedsFeedPreview(String caption, {int maxLength = 120}) {
  final trimmed = caption.trimRight();
  return captionPreviewForFeed(trimmed, maxLength: maxLength) != trimmed;
}

/// Formats engagement counts using compact social-app notation.
String formatSocialCount(int count) {
  if (count < 1000) return count.toString();

  final double value;
  final String suffix;
  if (count >= 1000000000) {
    value = count / 1000000000;
    suffix = 'B';
  } else if (count >= 1000000) {
    value = count / 1000000;
    suffix = 'M';
  } else {
    value = count / 1000;
    suffix = 'K';
  }

  final formatted = value.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '');
  if (formatted == '1000' && suffix == 'K') return '1M';
  if (formatted == '1000' && suffix == 'M') return '1B';
  return '$formatted$suffix';
}
