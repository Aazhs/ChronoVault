import '../core/contracts/contracts.dart';

/// Limits on what is sent for review (mirrors the Edge Function's clamps).
const reviewMaxFiles = 40;
const reviewMaxLinesPerFile = 400;
const reviewMaxChars = 60000;

/// Files that are never sent to an AI provider, whatever the consent.
final _sensitive = <RegExp>[
  RegExp(r'(^|/)\.env(\..*)?$'),
  RegExp(r'\.(pem|key|p12|pfx|keystore|jks)$'),
  RegExp(r'(^|/)id_(rsa|dsa|ecdsa|ed25519)(\.pub)?$'),
  RegExp(r'(^|/)(secrets?|credentials?)(\.[a-z]+)?$', caseSensitive: false),
  RegExp(r'(^|/)\.npmrc$|(^|/)\.netrc$'),
];

bool isSensitivePath(String path) => _sensitive.any((r) => r.hasMatch(path));

/// The minimized context sent to the reviewer: changed lines with a little
/// context, never whole files, with likely-secret files withheld.
class ReviewRequest {
  const ReviewRequest({
    required this.workspaceId,
    required this.fromVersionId,
    required this.toVersionId,
    required this.files,
    required this.withheld,
    required this.truncated,
    this.fromLabel,
    this.toLabel,
  });

  /// Builds the request from an exact [VersionComparison].
  factory ReviewRequest.fromComparison(
    VersionComparison cmp, {
    required String workspaceId,
    String? fromLabel,
    String? toLabel,
  }) {
    final files = <Json>[];
    final withheld = <String>[];
    var truncated = false;
    var budget = reviewMaxChars;
    for (final f in cmp.changedFiles) {
      if (isSensitivePath(f.path) ||
          (f.oldPath != null && isSensitivePath(f.oldPath!))) {
        withheld.add(f.path);
        continue;
      }
      if (files.length >= reviewMaxFiles) {
        truncated = true;
        break;
      }
      final lines = <String>[];
      var fileTruncated = false;
      for (final h in f.hunks ?? const <DiffHunk>[]) {
        for (final l in h.lines) {
          if (lines.length >= reviewMaxLinesPerFile || budget - l.length < 0) {
            fileTruncated = true;
            break;
          }
          budget -= l.length;
          lines.add(l);
        }
      }
      truncated |= fileTruncated;
      files.add({
        'path': f.path,
        if (f.oldPath != null) 'old_path': f.oldPath,
        'status': f.status.wireName,
        'is_binary': f.isBinary,
        'lines': lines,
        'truncated': fileTruncated,
      });
    }
    return ReviewRequest(
      workspaceId: workspaceId,
      fromVersionId: cmp.fromVersionId,
      toVersionId: cmp.toVersionId,
      files: files,
      withheld: withheld,
      truncated: truncated,
      fromLabel: fromLabel,
      toLabel: toLabel,
    );
  }

  final String workspaceId;
  final String fromVersionId;
  final String toVersionId;
  final List<Json> files;
  final List<String> withheld;
  final bool truncated;
  final String? fromLabel;
  final String? toLabel;

  int get lineCount => files.fold(0, (n, f) => n + (f['lines'] as List).length);

  Json toJson() => {
    'workspace_id': workspaceId,
    'from_version_id': fromVersionId,
    'to_version_id': toVersionId,
    'from_label': fromLabel,
    'to_label': toLabel,
    'files': files,
  };
}

class ReviewChange {
  const ReviewChange(this.path, this.description);
  final String path;
  final String description;
}

enum RiskSeverity { low, medium, high }

class ReviewRisk {
  const ReviewRisk(this.severity, this.description, {this.path});
  final RiskSeverity severity;
  final String description;
  final String? path;
}

/// An advisory review. Never applied to files automatically.
class VersionReview {
  const VersionReview({
    required this.summary,
    required this.changes,
    required this.risks,
    required this.recommendation,
    required this.provider,
    required this.model,
    required this.promptVersion,
    this.cached = false,
    this.createdAt,
  });

  factory VersionReview.fromJson(Json j) {
    if (j['status'] != 'completed') {
      throw ReviewException(
        (j['error'] as String?) ?? 'The review could not be completed',
      );
    }
    return VersionReview(
      summary: j['summary'] as String? ?? '',
      changes: [
        for (final c in (j['changes'] as List? ?? const []))
          ReviewChange(c['path'] as String, c['description'] as String),
      ],
      risks: [
        for (final r in (j['risks'] as List? ?? const []))
          ReviewRisk(
            RiskSeverity.values.firstWhere(
              (s) => s.name == r['severity'],
              orElse: () => RiskSeverity.low,
            ),
            r['description'] as String,
            path: r['path'] as String?,
          ),
      ],
      recommendation: j['recommendation'] as String? ?? '',
      provider: j['provider'] as String? ?? 'unknown',
      model: j['model'] as String? ?? 'unknown',
      promptVersion: j['prompt_version'] as String? ?? 'unknown',
      cached: j['cached'] as bool? ?? false,
      createdAt: DateTime.tryParse(j['created_at'] as String? ?? ''),
    );
  }

  final String summary;
  final List<ReviewChange> changes;
  final List<ReviewRisk> risks;
  final String recommendation;
  final String provider;
  final String model;
  final String promptVersion;
  final bool cached;
  final DateTime? createdAt;
}

class ReviewException implements Exception {
  const ReviewException(this.message, {this.retryable = true});
  final String message;
  final bool retryable;
  @override
  String toString() => message;
}
