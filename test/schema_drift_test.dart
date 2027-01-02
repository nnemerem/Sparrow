import 'package:flutter_test/flutter_test.dart';
import 'package:sparrow/core/utils/schema_drift.dart';

void main() {
  group('schema drift detection', () {
    test('recognises PostgREST missing-column errors', () {
      const error =
          'ApiException(message: Could not find the \'audience\' column of '
          '\'posts\' in the schema cache, code: PGRST204)';
      expect(isMissingSchemaError(error), isTrue);
    });

    test('recognises PostgREST missing-relation errors', () {
      expect(
        isMissingSchemaError(
          const ApiErrorStub(
            message:
                'Could not find the table \'public.story_highlights\' in the schema cache',
          ),
        ),
        isTrue,
      );
    });

    test('recognises SQLSTATE undefined_column / undefined_table', () {
      expect(isMissingSchemaError('error 42703: column does not exist'), isTrue);
      expect(
        isMissingSchemaError('error 42P01: relation does not exist'),
        isTrue,
      );
    });

    test('does not treat ordinary failures as drift', () {
      expect(isMissingSchemaError('Failed to fetch'), isFalse);
      expect(isMissingSchemaError('JWT expired'), isFalse);
      expect(
        isMissingSchemaError('new row violates row-level security policy'),
        isFalse,
      );
    });
  });

  group('user-facing copy', () {
    test('drift is explained as an outdated app, not a broken account', () {
      expect(
        loadErrorMessage('code: PGRST204 column does not exist'),
        contains('Update'),
      );
    });

    test('network failures ask for a retry', () {
      expect(
        loadErrorMessage('SocketException: Failed host lookup'),
        contains('connection'),
      );
    });
  });
}

/// Stand-in for a PostgREST error whose `toString()` carries the code.
class ApiErrorStub {
  const ApiErrorStub({required this.message});

  final String message;

  @override
  String toString() => 'ApiException(message: $message, code: PGRST205)';
}