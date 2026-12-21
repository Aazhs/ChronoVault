import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/contracts/contracts.dart';
import '../../l10n/app_localizations.dart';
import '../../review/review_models.dart';
import '../../review/review_providers.dart';
import '../common/core_ui.dart';
import '../compare/compare_page.dart';

/// Read-only review of the exact comparison at `/review?from=&to=`.
class ReviewPage extends ConsumerWidget {
  const ReviewPage({
    super.key,
    required this.fromVersionId,
    required this.toVersionId,
  });

  final String fromVersionId;
  final String toVersionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pair = (from: fromVersionId, to: toVersionId);
    return Scaffold(
      appBar: AppBar(title: Text(AppLocalizations.of(context).titleReview)),
      body: !ref.watch(aiReviewConsentProvider)
          ? EmptyState(
              icon: Icons.auto_awesome_outlined,
              title: 'AI review is off',
              message:
                  'Get an advisory summary and risk flags. When signed in, '
                  'running a review sends file paths, diff excerpts and version '
                  'identifiers to the cloud reviewer. You can preview the request '
                  'first and turn review off in Settings. Your files stay unchanged.',
              action: FilledButton(
                onPressed: () =>
                    ref.read(aiReviewConsentProvider.notifier).set(true),
                child: const Text('Enable AI review'),
              ),
            )
          : AsyncBody<VersionComparison>(
              value: ref.watch(comparisonProvider(pair)),
              onRetry: () => ref.invalidate(comparisonProvider(pair)),
              builder: (comparison) => _Comparison(comparison),
            ),
    );
  }
}

class _Comparison extends ConsumerWidget {
  const _Comparison(this.comparison);
  final VersionComparison comparison;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (comparison.changedFiles.isEmpty) {
      return const EmptyState(
        icon: Icons.check_circle_outline,
        title: 'No differences',
      );
    }
    return AsyncBody<String>(
      value: ref.watch(reviewWorkspaceProvider),
      onRetry: () => ref.invalidate(reviewWorkspaceProvider),
      builder: (workspace) => _ReviewBody(
        comparison,
        ReviewRequest.fromComparison(comparison, workspaceId: workspace),
      ),
    );
  }
}

class _ReviewBody extends ConsumerWidget {
  const _ReviewBody(this.comparison, this.request);
  final VersionComparison comparison;
  final ReviewRequest request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final provider = ref.watch(reviewProviderProvider);
    final resultProvider = reviewResultProvider((
      workspace: request.workspaceId,
      from: request.fromVersionId,
      to: request.toVersionId,
      provider: provider.name,
    ));
    final state = ref.watch(resultProvider);
    final result = state.value;
    final error = state.error;
    final files = request.files.length;
    final lines = request.lineCount;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          '${shortId(request.fromVersionId)} → ${shortId(request.toVersionId)}',
          style: theme.textTheme.titleMedium,
        ),
        Card(
          margin: const EdgeInsets.symmetric(vertical: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Text('Privacy preview', style: theme.textTheme.titleMedium),
                Text(provider.name),
                Text(
                  '$files ${files == 1 ? "file" : "files"} · $lines ${lines == 1 ? "line" : "lines"} · '
                  '${request.truncated ? "Truncated to fit review limits" : "Not truncated"}',
                ),
                Text(
                  'Withheld for privacy: ${request.withheld.isEmpty ? "None" : request.withheld.join(", ")}',
                ),
                if (request.files.isEmpty)
                  const Text('No files available for review.')
                else if (state.isLoading) ...[
                  const Text('Reviewing changes…'),
                  const LinearProgressIndicator(),
                ] else ...[
                  if (error != null)
                    Text(
                      error is ReviewException
                          ? error.message
                          : describeError(error),
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  FilledButton(
                    onPressed: () => ref
                        .read(resultProvider.notifier)
                        .run(provider, request),
                    child: Text(
                      error != null
                          ? 'Retry'
                          : result == null
                          ? 'Run review'
                          : 'Run again',
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (result != null) _Report(result),
        ExpansionTile(
          title: const Text('Show exact diff'),
          children: [
            for (final file in comparison.changedFiles)
              FileDiffCard(change: file),
          ],
        ),
      ],
    );
  }
}

class _Report extends StatelessWidget {
  const _Report(this.result);
  final ReviewResult result;

  @override
  Widget build(BuildContext context) {
    final review = result.review;
    final theme = Theme.of(context);
    Widget heading(String text) =>
        Text(text, style: theme.textTheme.titleMedium);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        ColoredBox(
          color: theme.colorScheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              'Advisory only — the exact diff below is authoritative and nothing was changed',
              style: TextStyle(color: theme.colorScheme.onSecondaryContainer),
            ),
          ),
        ),
        heading('Summary'),
        Text(review.summary),
        heading('File changes'),
        for (final change in review.changes)
          Text('${change.path} — ${change.description}'),
        heading('Risk flags'),
        if (review.risks.isEmpty) const Text('No risks flagged.'),
        for (final risk in review.risks)
          Row(
            children: [
              Chip(
                backgroundColor: switch (risk.severity) {
                  RiskSeverity.high => Colors.red.shade100,
                  RiskSeverity.medium => Colors.amber.shade100,
                  RiskSeverity.low => Colors.green.shade100,
                },
                labelStyle: const TextStyle(color: Colors.black87),
                label: Text(risk.severity.name),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text([?risk.path, risk.description].join(' — '))),
            ],
          ),
        heading('Recommendation'),
        Text(review.recommendation),
        Text(
          '${review.provider} · ${review.model} · Prompt ${review.promptVersion} · '
          '${result.cached ? "Cached" : "Fresh"} · ${relativeTime(result.time)}',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}
