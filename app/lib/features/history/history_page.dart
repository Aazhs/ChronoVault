import 'package:material_ui/material_ui.dart';

import '../../app/shell/placeholder_page.dart';
import '../../l10n/app_localizations.dart';

/// Route `/history`. TODO: replace this placeholder (owner: CV-08).
class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});

  @override
  Widget build(BuildContext context) =>
      PlaceholderPage(title: AppLocalizations.of(context).titleHistory);
}
