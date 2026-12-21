import 'dart:async';

import 'package:chronovault/app/providers.dart';
import 'package:chronovault/cloud/cloud_models.dart';
import 'package:chronovault/cloud/cloud_providers.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/mock/mock_core_service.dart';
import 'package:chronovault/core/prefs/app_preferences.dart';
import 'package:chronovault/features/compare/compare_page.dart';
import 'package:chronovault/features/review/review_page.dart';
import 'package:chronovault/l10n/app_localizations.dart';
import 'package:chronovault/review/review_models.dart';
import 'package:chronovault/review/review_provider.dart';
import 'package:chronovault/review/review_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _pair = (from: 'older', to: 'newer');

FileChange _file(
  String path,
  List<String> lines, {
  FileStatus status = FileStatus.modified,
}) => FileChange(
  path: path,
  status: status,
  hunks: [
    DiffHunk(oldStart: 1, oldLines: 1, newStart: 1, newLines: 1, lines: lines),
  ],
);

VersionComparison _comparison(List<FileChange> files) => VersionComparison(
  fromVersionId: _pair.from,
  toVersionId: _pair.to,
  files: files,
);

ReviewRequest _request(List<FileChange> files) =>
    ReviewRequest.fromComparison(_comparison(files), workspaceId: 'workspace');

class _Reviewer implements ReviewProvider {
  final requests = <ReviewRequest>[];
  bool fail = false;
  @override
  String get name => 'Test reviewer';

  @override
  Future<VersionReview> review(ReviewRequest request) async {
    requests.add(request);
    if (fail) throw const ReviewException('Temporarily unavailable');
    return const FakeReviewProvider().review(request);
  }
}

Future<ProviderContainer> _start(
  WidgetTester tester,
  _Reviewer reviewer, {
  bool consent = true,
  Stream<CloudUser?>? users,
}) async {
  final container = ProviderContainer(
    overrides: [
      preferencesProvider.overrideWithValue(
        InMemoryAppPreferences(
          lastWorkspace: '/demo',
          aiReviewConsent: consent,
        ),
      ),
      coreServiceProvider.overrideWith((ref) {
        final service = MockCoreService(stepDelay: Duration.zero);
        ref.onDispose(service.dispose);
        return service;
      }),
      stateDirResolverProvider.overrideWithValue((_) async => '/state'),
      comparisonProvider(_pair).overrideWith(
        (ref) async => _comparison([
          _file('.env', ['+token']),
          _file('notes.txt', ['-old'], status: FileStatus.removed),
        ]),
      ),
      reviewProviderProvider.overrideWithValue(reviewer),
      if (users != null) cloudUserProvider.overrideWith((ref) => users),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ReviewPage(fromVersionId: 'older', toVersionId: 'newer'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

void main() {
  test('withholds secret paths and renamed keys from the payload', () {
    final request = _request([
      _file('.env', ['+token']),
      _file('keys/id_rsa', ['+private']),
      const FileChange(
        path: 'renamed',
        oldPath: '.env.local',
        status: FileStatus.renamed,
      ),
      _file('notes', ['+public']),
    ]);
    expect(request.withheld, ['.env', 'keys/id_rsa', 'renamed']);
    expect(request.files.single['path'], 'notes');
    expect(
      request.toJson().toString(),
      isNot(matches('env|id_rsa|renamed|token|private')),
    );
    expect(request.truncated, isFalse);
  });

  test('caps file count', () {
    final request = _request(
      List.generate(reviewMaxFiles + 1, (i) => _file('file$i', [])),
    );
    expect(request.files, hasLength(reviewMaxFiles));
    expect(request.truncated, isTrue);
  });

  test('line limit applies independently to each file', () {
    final request = _request([
      _file('large', List.filled(reviewMaxLinesPerFile + 1, '+a')),
      _file('small', ['+b']),
    ]);
    expect(request.lineCount, reviewMaxLinesPerFile + 1);
    expect(request.files.first['truncated'], isTrue);
    expect(request.files.last['truncated'], isFalse);
    expect(request.truncated, isTrue);
  });

  test('character budget spans files', () {
    final request = _request([
      _file('large', ['x' * reviewMaxChars]),
      _file('small', ['+b']),
    ]);
    expect(request.lineCount, 1);
    expect(request.files.last['truncated'], isTrue);
    expect(request.truncated, isTrue);
  });

  test('offline reviewer counts changed lines and flags removals', () async {
    final review = await const FakeReviewProvider().review(
      _request([
        _file('notes', [' context', '-old', '+new', '+extra']),
        _file('gone', ['-deleted'], status: FileStatus.removed),
      ]),
    );
    expect(review.summary, '2 file(s) changed.');
    expect(review.changes.first.description, 'modified: +2 / -1 lines');
    expect(review.risks.single.path, 'gone');
    expect(review.risks.single.severity, RiskSeverity.medium);
    expect(review.provider, 'local');
  });

  testWidgets('opting in only opens the preview', (tester) async {
    final reviewer = _Reviewer();
    final container = await _start(tester, reviewer, consent: false);
    expect(find.text('Run review'), findsNothing);
    expect(reviewer.requests, isEmpty);
    await _tap(tester, 'Enable AI review');
    expect(container.read(aiReviewConsentProvider), isTrue);
    expect(find.text('Run review'), findsOneWidget);
    expect(reviewer.requests, isEmpty);
  });

  testWidgets('previews, reviews on demand and keeps the full diff read-only', (
    tester,
  ) async {
    final reviewer = _Reviewer();
    final container = await _start(tester, reviewer);
    expect(find.text('Test reviewer'), findsOneWidget);
    expect(find.textContaining('1 file · 1 line'), findsOneWidget);
    expect(find.textContaining('Withheld for privacy: .env'), findsOneWidget);
    expect(reviewer.requests, isEmpty);
    await _tap(tester, 'Run review');
    final request = reviewer.requests.single;
    expect(
      request.workspaceId,
      (await container.read(coreServiceProvider).workspaceInfo()).workspaceId,
    );
    expect(request.files.single['path'], 'notes.txt');
    expect(find.textContaining('Advisory only'), findsOneWidget);
    expect(
      find.text('1 file(s) changed, 1 withheld for privacy.'),
      findsOneWidget,
    );
    expect(find.text('medium'), findsOneWidget);
    await _tap(tester, 'Run again');
    expect(reviewer.requests, hasLength(2));
    await tester.scrollUntilVisible(find.text('Show exact diff'), 200);
    await _tap(tester, 'Show exact diff');
    expect(
      tester
          .widgetList<FileDiffCard>(find.byType(FileDiffCard))
          .map((card) => card.onRestore),
      [null, null],
    );
  });

  testWidgets('shows the review error and retries explicitly', (tester) async {
    final reviewer = _Reviewer()..fail = true;
    await _start(tester, reviewer);
    await _tap(tester, 'Run review');
    expect(find.text('Temporarily unavailable'), findsOneWidget);
    expect(reviewer.requests, hasLength(1));
    reviewer.fail = false;
    await _tap(tester, 'Retry');
    expect(reviewer.requests, hasLength(2));
    expect(find.text('Summary'), findsOneWidget);
  });

  testWidgets('restores a session result and clears it on account change', (
    tester,
  ) async {
    final users = StreamController<CloudUser?>();
    addTearDown(users.close);
    final reviewer = _Reviewer();
    final container = await _start(tester, reviewer, users: users.stream);
    await _tap(tester, 'Run review');
    container.invalidate(reviewResultProvider);
    await tester.pumpAndSettle();
    expect(find.textContaining('Cached'), findsOneWidget);
    users.add(const CloudUser(id: 'other', email: null));
    await tester.pumpAndSettle();
    expect(find.text('Run review'), findsOneWidget);
    expect(reviewer.requests, hasLength(1));
  });
}
