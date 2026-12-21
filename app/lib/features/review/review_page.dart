import 'package:material_ui/material_ui.dart';

import '../../app/shell/placeholder_page.dart';
import '../../l10n/app_localizations.dart';

/// Route `/review?from=&to=`. TODO: replace this placeholder (CV-13).
class ReviewPage extends StatelessWidget {
  const ReviewPage({
    super.key,
    required this.fromVersionId,
    required this.toVersionId,
  });

  final String fromVersionId;
  final String toVersionId;

  @override
  Widget build(BuildContext context) => PlaceholderPage(
    title: AppLocalizations.of(context).titleReview,
    details: ['from: $fromVersionId', 'to: $toVersionId'],
  );
}
