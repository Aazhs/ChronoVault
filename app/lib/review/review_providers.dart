import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../cloud/cloud_providers.dart';
import 'review_models.dart';
import 'review_provider.dart';

/// Signed-out reviews stay on this device.
final reviewProviderProvider = Provider<ReviewProvider>((ref) {
  final repo = ref.watch(cloudRepositoryProvider);
  final user = ref.watch(cloudUserProvider).value;
  return repo != null && user != null
      ? CloudReviewProvider(repo)
      : const FakeReviewProvider();
});

/// Workspace identity for the preview, including unlinked local folders.
final reviewWorkspaceProvider = FutureProvider.autoDispose<String>((ref) async {
  final linked = ref.watch(linkedWorkspaceProvider);
  if (linked != null) return linked;
  await ref.watch(coreSessionProvider.future);
  return (await ref.read(coreServiceProvider).workspaceInfo()).workspaceId;
});

/// Keep reviews separate across workspaces, version order and providers.
typedef ReviewKey = ({
  String workspace,
  String from,
  String to,
  String provider,
});

/// The local completion time covers reviewers without a server timestamp.
typedef ReviewResult = ({VersionReview review, DateTime time, bool cached});

final _sessionReviews = Provider((ref) {
  // Drop sensitive results when consent or account changes.
  ref.watch(aiReviewConsentProvider);
  ref.watch(cloudUserProvider.select((user) => user.value?.id));
  return <ReviewKey, ReviewResult>{};
});

/// Watching a pair only restores a previous result. Only [ReviewController.run]
/// invokes the reviewer.
final reviewResultProvider = NotifierProvider.autoDispose
    .family<ReviewController, AsyncValue<ReviewResult?>, ReviewKey>(
      ReviewController.new,
    );

/// Tracks one explicit request and prevents duplicate submissions.
class ReviewController extends Notifier<AsyncValue<ReviewResult?>> {
  ReviewController(this.key);
  final ReviewKey key;

  @override
  AsyncValue<ReviewResult?> build() =>
      AsyncData(ref.watch(_sessionReviews)[key]);

  /// Send exactly the previewed request, even when retrying a cached pair.
  Future<void> run(ReviewProvider provider, ReviewRequest request) async {
    if (state.isLoading ||
        !ref.read(aiReviewConsentProvider) ||
        !identical(provider, ref.read(reviewProviderProvider))) {
      return;
    }
    final cache = ref.read(_sessionReviews);
    state = const AsyncLoading();
    final result = await AsyncValue.guard(() async {
      final review = await provider.review(request);
      final time = review.createdAt ?? DateTime.now();
      cache[key] = (review: review, time: time, cached: true);
      return (review: review, time: time, cached: review.cached);
    });
    if (ref.mounted && identical(cache, ref.read(_sessionReviews))) {
      state = result;
    }
  }
}
