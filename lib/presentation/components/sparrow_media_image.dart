import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:sparrow/services/media_service.dart';

/// Displays public images directly and authorizes private Storage references.
/// Private responses are not written to cached_network_image's disk cache.
class SparrowMediaImage extends StatefulWidget {
  final String imageUrl;
  final BoxFit? fit;
  final double? width;
  final double? height;
  final Widget Function(BuildContext context, String url)? placeholder;
  final Widget Function(BuildContext context, String url, dynamic error)? errorWidget;
  final DateTime? notAfter;

  const SparrowMediaImage({
    super.key,
    required this.imageUrl,
    this.fit,
    this.width,
    this.height,
    this.placeholder,
    this.errorWidget,
    this.notAfter,
  });

  @override
  State<SparrowMediaImage> createState() => _SparrowMediaImageState();
}

class _SparrowMediaImageState extends State<SparrowMediaImage> {
  String? _resolvedUrl;
  Object? _error;
  bool _isPrivate = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant SparrowMediaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl || oldWidget.notAfter != widget.notAfter) {
      _resolve();
    }
  }

  Future<void> _resolve() async {
    final request = ++_request;
    if (mounted) {
      setState(() {
        _resolvedUrl = null;
        _error = null;
      });
    }
    try {
      final reference = MediaService.parseObjectReference(widget.imageUrl);
      final resolved = await MediaService().resolveUrl(
        widget.imageUrl,
        notAfter: widget.notAfter,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _isPrivate = reference != null && reference.bucket != 'avatars';
        _resolvedUrl = resolved;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() => _error = error);
    }
  }

  Widget _placeholder(BuildContext context) {
    final custom = widget.placeholder;
    if (custom != null) return custom(context, widget.imageUrl);
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
    );
  }

  Widget _errorView(BuildContext context, Object error) {
    final custom = widget.errorWidget;
    if (custom != null) return custom(context, widget.imageUrl, error);
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: const Center(child: Icon(Icons.image_not_supported_outlined)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) return _errorView(context, error);
    final resolved = _resolvedUrl;
    if (resolved == null) return _placeholder(context);

    if (_isPrivate) {
      return Image.network(
        resolved,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
        loadingBuilder: (context, child, chunk) {
          if (chunk == null) return child;
          return _placeholder(context);
        },
        errorBuilder: (context, error, stackTrace) => _errorView(context, error),
      );
    }

    return CachedNetworkImage(
      imageUrl: resolved,
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      placeholder: (context, _) => _placeholder(context),
      errorWidget: (context, _, error) => _errorView(context, error),
    );
  }
}
