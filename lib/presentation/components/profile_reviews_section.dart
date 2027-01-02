import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:sparrow/config/theme.dart';
import 'package:sparrow/services/supabase_service.dart';
import 'package:sparrow/presentation/components/sparrow_icon.dart';

class ProfileReviewsSection extends StatefulWidget {
  const ProfileReviewsSection({
    super.key,
    required this.profileId,
    required this.isOwnProfile,
  });

  final String profileId;
  final bool isOwnProfile;

  @override
  State<ProfileReviewsSection> createState() => _ProfileReviewsSectionState();
}

class _ProfileReviewsSectionState extends State<ProfileReviewsSection> {
  List<Map<String, dynamic>> _reviews = [];
  bool _loading = true;
  bool _submitting = false;
  String? _loadError;
  int _rating = 0;
  final _bodyController = TextEditingController();
  String? _myReviewId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ProfileReviewsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profileId != widget.profileId) _load();
  }

  @override
  void dispose() {
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final reviews = await SupabaseService().getProfileReviews(widget.profileId);
      final userId = SupabaseService().currentUser?.id;
      final ownReviews = reviews.where((review) => review['reviewer_id'] == userId).toList();
      final ownReview = ownReviews.isEmpty ? null : ownReviews.first;
      if (mounted) {
        setState(() {
          _reviews = reviews;
          _myReviewId = ownReview?['id'] as String?;
          if (ownReview != null) {
            _rating = ownReview['rating'] as int? ?? 0;
            _bodyController.text = ownReview['body'] as String? ?? '';
          }
        });
      }
    } catch (error) {
      if (mounted) setState(() => _loadError = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  double get _average {
    if (_reviews.isEmpty) return 0;
    return _reviews.fold<int>(0, (total, review) => total + (review['rating'] as int? ?? 0)) /
        _reviews.length;
  }

  int _ratingCount(int stars) =>
      _reviews.where((review) => review['rating'] == stars).length;

  Future<void> _submit() async {
    if (_rating == 0 || _submitting) return;
    setState(() => _submitting = true);
    try {
      await SupabaseService().submitProfileReview(
        profileId: widget.profileId,
        rating: _rating,
        body: _bodyController.text,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Your review has been saved')),
        );
      }
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save review: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _deleteOwnReview() async {
    final reviewId = _myReviewId;
    if (reviewId == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete your review?'),
        content: const Text('This removes your rating and review from this profile.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await SupabaseService().deleteProfileReview(reviewId);
      if (!mounted) return;
      setState(() {
        _myReviewId = null;
        _rating = 0;
        _bodyController.clear();
      });
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not delete review: $error')),
        );
      }
    }
  }

  Future<void> _toggleHelpful(Map<String, dynamic> review) async {
    final id = review['id'] as String?;
    if (id == null) return;
    final current = review['has_voted'] == true;
    setState(() {
      review['has_voted'] = !current;
      review['helpful_count'] = ((review['helpful_count'] as int? ?? 0) + (current ? -1 : 1)).clamp(0, 1 << 31);
    });
    try {
      await SupabaseService().toggleProfileReviewHelpful(
        reviewId: id,
        currentlyHelpful: current,
      );
    } catch (error) {
      if (mounted) {
        setState(() {
          review['has_voted'] = current;
          review['helpful_count'] = ((review['helpful_count'] as int? ?? 0) + (current ? 1 : -1)).clamp(0, 1 << 31);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update helpful vote: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = _reviews.length;
    return _loading
        ? const Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: CircularProgressIndicator()),
          )
        : _loadError != null
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.reviews_outlined, size: 36),
                    const SizedBox(height: 8),
                    const Text('Reviews are temporarily unavailable.'),
                    const SizedBox(height: 10),
                    OutlinedButton(onPressed: _load, child: const Text('Retry')),
                  ],
                ),
              )
            : ListView(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Column(
                    children: [
                      Text(
                        total == 0 ? '—' : _average.toStringAsFixed(1),
                        style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      _StarDisplay(rating: _average),
                      const SizedBox(height: 4),
                      Text('$total review${total == 1 ? '' : 's'}', style: TextStyle(color: SparrowColors.textSecondary, fontSize: 12)),
                    ],
                  ),
                  const SizedBox(width: 22),
                  Expanded(
                    child: Column(
                      children: [5, 4, 3, 2, 1].map((stars) {
                        final fraction = total == 0 ? 0.0 : _ratingCount(stars) / total;
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              SizedBox(width: 12, child: Text('$stars', style: TextStyle(color: SparrowColors.textSecondary, fontSize: 11))),
                              const SizedBox(width: 5),
                              Expanded(child: ClipRRect(borderRadius: BorderRadius.circular(6), child: LinearProgressIndicator(value: fraction, minHeight: 7, backgroundColor: SparrowColors.surfaceVariant, color: const Color(0xFFFFB400)))),
                              const SizedBox(width: 8),
                              SizedBox(width: 22, child: Text('${_ratingCount(stars)}', style: TextStyle(color: SparrowColors.textTertiary, fontSize: 10))),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ),
              if (!widget.isOwnProfile && SupabaseService().currentUser != null) ...[
                const SizedBox(height: 20),
                Card(
                  color: SparrowColors.surface,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_myReviewId == null ? 'Review this person' : 'Your review', style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            ...List.generate(5, (index) => IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '${index + 1} star${index == 0 ? '' : 's'}',
                              onPressed: () => setState(() => _rating = index + 1),
                              icon: Icon(index < _rating ? Icons.star_rounded : Icons.star_outline_rounded, color: const Color(0xFFFFB400), size: 30),
                            )),
                            if (_myReviewId != null)
                              IconButton(tooltip: 'Delete your review', onPressed: _deleteOwnReview, icon: const SparrowIcon('delete')),
                          ],
                        ),
                        TextField(
                          controller: _bodyController,
                          maxLength: 1000,
                          maxLines: 3,
                          decoration: const InputDecoration(
                            hintText: 'Share your experience with this person (optional)',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: FilledButton.icon(
                            onPressed: _rating == 0 || _submitting ? null : _submit,
                            icon: _submitting ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const SparrowIcon('send', size: 17),
                            label: Text(_myReviewId == null ? 'Post review' : 'Update review'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              if (_reviews.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: Text('No reviews yet. Be the first to share helpful feedback.', textAlign: TextAlign.center, style: TextStyle(color: SparrowColors.textSecondary))),
                )
              else
                ..._reviews.map(_buildReviewCard),
            ],
          );
  }

  Widget _buildReviewCard(Map<String, dynamic> review) {
    final reviewer = Map<String, dynamic>.from(review['reviewer'] as Map? ?? const {});
    final username = reviewer['username'] as String? ?? 'Sparrow user';
    final avatar = reviewer['avatar_url'] as String?;
    final displayName = reviewer['display_name'] as String? ?? username;
    final body = review['body'] as String? ?? '';
    final createdAt = DateTime.tryParse(review['updated_at'] as String? ?? review['created_at'] as String? ?? '');
    final isOwnReview = review['reviewer_id'] == SupabaseService().currentUser?.id;
    return Card(
      margin: const EdgeInsets.only(top: 10),
      color: SparrowColors.surface,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: SparrowColors.surfaceVariant,
                  backgroundImage: avatar == null || avatar.isEmpty ? null : CachedNetworkImageProvider(avatar),
                  child: avatar == null || avatar.isEmpty ? Text(username.isEmpty ? '?' : username.substring(0, 1).toUpperCase()) : null,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(displayName, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text('@$username', style: TextStyle(color: SparrowColors.textTertiary, fontSize: 12)),
                    ],
                  ),
                ),
                if (createdAt != null) Text(timeago.format(createdAt), style: TextStyle(color: SparrowColors.textTertiary, fontSize: 11)),
              ],
            ),
            const SizedBox(height: 6),
            _StarDisplay(rating: (review['rating'] as int? ?? 0).toDouble(), small: true),
            if (body.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(body, style: TextStyle(color: SparrowColors.textPrimary, height: 1.35)),
            ],
            if (!isOwnReview && !widget.isOwnProfile && SupabaseService().currentUser != null) ...[
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => _toggleHelpful(review),
                  icon: Icon(review['has_voted'] == true ? Icons.thumb_up : Icons.thumb_up_outlined, size: 16),
                  label: Text('Helpful · ${review['helpful_count'] ?? 0}'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StarDisplay extends StatelessWidget {
  const _StarDisplay({required this.rating, this.small = false});
  final double rating;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(5, (index) {
        final filled = rating - index >= 0.75;
        final half = !filled && rating - index >= 0.25;
        return Icon(
          filled ? Icons.star_rounded : half ? Icons.star_half_rounded : Icons.star_outline_rounded,
          color: const Color(0xFFFFB400),
          size: small ? 17 : 20,
        );
      }),
    );
  }
}
