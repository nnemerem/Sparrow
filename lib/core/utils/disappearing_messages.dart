/// Disappearing-message helpers (`20261218000018_disappearing_messages.sql`).
///
/// A conversation may carry a timer; every message sent while it is on gets an
/// `expires_at` stamped by a database trigger, and expired rows stop being
/// readable through the messages SELECT policy.

/// Timer off.
const int disappearingOff = 0;

/// One hour.
const int disappearingHour = 3600;

/// One day.
const int disappearingDay = 86400;

/// One week.
const int disappearingWeek = 604800;

/// Selectable timers, in the order the picker shows them.
const List<int> disappearingOptions = [
  disappearingOff,
  disappearingHour,
  disappearingDay,
  disappearingWeek,
];

/// True when [seconds] is one of the stored timers.
bool isDisappearingOption(int? seconds) =>
    disappearingOptions.contains(seconds);

/// Short label for the timer value ("Off", "1 hour", "24 hours", "7 days").
String disappearingLabel(int? seconds) {
  if (seconds == disappearingHour) return '1 hour';
  if (seconds == disappearingDay) return '24 hours';
  if (seconds == disappearingWeek) return '7 days';
  return 'Off';
}

/// One-line explanation of what the timer does.
String disappearingDescription(int? seconds) {
  if (seconds == null || seconds == disappearingOff) {
    return 'Messages stay in this chat until someone deletes them.';
  }
  return 'New messages disappear for everyone ${disappearingLabel(seconds)} after they are sent.';
}

/// Chat header summary, or null when the timer is off (no badge noise).
String? disappearingSummary(int? seconds) {
  if (seconds == null || seconds == disappearingOff) return null;
  return 'Disappearing messages · ${disappearingLabel(seconds)}';
}

/// Relative countdown for a message expiry, or null when the message has none.
///
/// A message whose expiry has already passed is reported as "expired": the
/// policy hides it from every participant, so the label explains why a bubble
/// vanished rather than leaving a gap.
String? disappearingCountdown(Object? expiresAt) {
  final raw = expiresAt?.toString();
  if (raw == null || raw.isEmpty) return null;
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return null;
  final remaining = parsed.difference(DateTime.now());
  if (remaining.isNegative) return 'expired';
  if (remaining.inMinutes < 1) return 'expires in <1m';
  if (remaining.inMinutes < 60) return 'expires in ${remaining.inMinutes}m';
  final hours = remaining.inHours;
  if (hours < 24) return 'expires in ${hours}h';
  return 'expires in ${remaining.inDays}d';
}

/// Parses the stored timer from a conversation row.
int? conversationDisappearSeconds(Map<String, dynamic>? conversation) {
  final value = conversation?['disappear_after_seconds'];
  if (value is int) return value;
  if (value is num) return value.toInt();
  return null;
}