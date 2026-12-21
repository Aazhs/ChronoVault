import '../cloud/cloud_models.dart';
import '../cloud/cloud_repository.dart';
import 'review_models.dart';

/// Pluggable AI review backend (CV-13). Implementations must be advisory
/// only: they return text, never file changes.
abstract class ReviewProvider {
  String get name;
  Future<VersionReview> review(ReviewRequest request);
}

/// Calls the `review-version` Edge Function, which holds the model key
/// server-side and caches results in `version_reviews`.
class CloudReviewProvider implements ReviewProvider {
  CloudReviewProvider(this.cloud);
  final CloudRepository cloud;

  @override
  String get name => 'ChronoVault cloud (Gemini)';

  @override
  Future<VersionReview> review(ReviewRequest request) async {
    if (cloud.currentUser == null) {
      throw const ReviewException('Sign in to use AI review', retryable: false);
    }
    try {
      return VersionReview.fromJson(
        await cloud.requestReview(request.toJson()),
      );
    } on CloudException catch (e) {
      throw ReviewException(
        e.offline ? "You're offline. Try again when connected." : e.message,
      );
    }
  }
}

/// Deterministic, offline reviewer for tests and demos. It only counts and
/// describes the diff; it never claims understanding it does not have.
class FakeReviewProvider implements ReviewProvider {
  const FakeReviewProvider();

  @override
  String get name => 'Offline heuristic reviewer';

  @override
  Future<VersionReview> review(ReviewRequest request) async {
    final changes = <ReviewChange>[];
    final risks = <ReviewRisk>[];
    for (final f in request.files) {
      final lines = (f['lines'] as List).cast<String>();
      final added = lines.where((l) => l.startsWith('+')).length;
      final removed = lines.where((l) => l.startsWith('-')).length;
      final path = f['path'] as String;
      changes.add(
        ReviewChange(path, '${f['status']}: +$added / -$removed lines'),
      );
      if (f['status'] == 'removed') {
        risks.add(ReviewRisk(RiskSeverity.medium, 'File removed', path: path));
      } else if (removed > 20 && removed > added * 3) {
        risks.add(
          ReviewRisk(
            RiskSeverity.medium,
            'Large deletion ($removed lines removed)',
            path: path,
          ),
        );
      }
    }
    return VersionReview(
      summary:
          '${request.files.length} file(s) changed'
          '${request.withheld.isEmpty ? '' : ', ${request.withheld.length} withheld for privacy'}.',
      changes: changes,
      risks: risks,
      recommendation: risks.isEmpty
          ? 'No obvious risks. Check the exact diff before relying on it.'
          : 'Look at the flagged files in the exact diff before keeping the newer version.',
      provider: 'local',
      model: 'heuristic-1',
      promptVersion: 'v1',
    );
  }
}
