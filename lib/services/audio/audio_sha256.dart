import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Incremental SHA-256 with an idempotent close and a Future-based result.
///
/// package:crypto accepts a [Sink<Digest>], rather than a digest callback.
/// Keeping the small adapter here avoids subtly different hash lifecycle code
/// in uploads, previews, and exports.
class AudioSha256 {
  final Completer<String> _digest = Completer<String>();
  late final _DigestSink _digestSink = _DigestSink(_digest);
  late final ByteConversionSink _conversion =
      sha256.startChunkedConversion(_digestSink);
  bool _closed = false;

  void add(List<int> chunk) {
    if (_closed) throw StateError('Cannot add bytes after the hash is closed.');
    _conversion.add(chunk);
  }

  Future<String> close() async {
    if (!_closed) {
      _closed = true;
      _conversion.close();
    }
    return _digest.future;
  }
}

class _DigestSink implements Sink<Digest> {
  final Completer<String> _digest;

  const _DigestSink(this._digest);

  @override
  void add(Digest value) {
    if (!_digest.isCompleted) _digest.complete(value.toString());
  }

  @override
  void close() {
    // Hash implementations add the digest before closing their output sink.
  }
}
