import 'package:chronovault/app/providers.dart';
import 'package:chronovault/core/contracts/contracts.dart';
import 'package:chronovault/core/mock/mock_core_service.dart';
import 'package:chronovault/features/stacks/stacks_page.dart';
import 'package:chronovault/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('long project stacks scroll independently on desktop', (
    tester,
  ) async {
    final core = MockCoreService(seedDemo: false);
    addTearDown(core.dispose);
    final edits = List.generate(
      80,
      (i) => OperationSummary(
        id: '$i',
        kind: OperationKind.edit,
        path: 'lib/file-$i.dart',
        createdAt: DateTime.now(),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreServiceProvider.overrideWithValue(core),
          stackStateProvider.overrideWith(
            (_) async => StackState(
              undo: edits,
              redo: edits.reversed.toList(),
              canUndo: true,
              canRedo: true,
            ),
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: StacksPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Undo stack (80)'), findsOneWidget);
    expect(find.text('edit lib/file-0.dart'), findsOneWidget);
    await tester.drag(find.byType(ListView).first, const Offset(0, -750));
    await tester.pumpAndSettle();
    expect(find.text('edit lib/file-0.dart'), findsNothing);
    expect(find.text('edit lib/file-79.dart'), findsOneWidget);
    expect(find.text('Undo top'), findsOneWidget);
  });
}
