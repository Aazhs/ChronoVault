import 'package:material_ui/material_ui.dart';

import '../../app/shell/placeholder_page.dart';
import '../../l10n/app_localizations.dart';

/// Route `/compare?from=&to=`. TODO: replace this placeholder (CV-08).
class ComparePage extends StatelessWidget {
  const ComparePage({
    super.key,
    required this.fromVersionId,
    required this.toVersionId,
  });

  final String fromVersionId;
  final String toVersionId;

  @override
  Widget build(BuildContext context) => PlaceholderPage(
    title: AppLocalizations.of(context).titleCompare,
    details: ['from: $fromVersionId', 'to: $toVersionId'],
  );
}
