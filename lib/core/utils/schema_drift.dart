/// Detection for a client that is ahead of its deployed database.
///
/// Sparrow ships migrations and app code in the same release, but the hosted
/// project is applied separately and on purpose. Until a migration lands, a
/// query that names a new column (`request_status`, `pinned_at`, `audience`,
/// ...) fails with PostgREST's PGRST204/PGRST205, and a screen that catches
/// that error silently shows nothing. Detecting the drift lets the client
/// fall back to the pre-migration shape instead of rendering an empty screen.

/// True when [error] means "the deployed schema does not have this yet".
bool isMissingSchemaError(Object error) {
  final message = error.toString().toLowerCase();
  return message.contains('pgrst204') ||
      message.contains('pgrst205') ||
      message.contains('could not find') ||
      message.contains('column') && message.contains('does not exist') ||
      message.contains('42703') ||
      message.contains('relation') && message.contains('does not exist');
}

/// A one-line, user-facing explanation for a failed screen load.
String loadErrorMessage(Object error) {
  if (isMissingSchemaError(error)) {
    return 'This screen needs a newer version of the app. Update and try again.';
  }
  return 'Something went wrong. Check your connection and try again.';
}