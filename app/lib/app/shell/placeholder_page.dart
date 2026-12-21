import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';

/// Temporary body used by feature placeholders. Feature owners delete their
/// use of this widget when they implement the page.
class PlaceholderPage extends StatelessWidget {
  const PlaceholderPage({
    super.key,
    required this.title,
    this.details = const [],
  });

  final String title;

  /// Extra lines such as route parameters, shown under the TODO text.
  final List<String> details;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.todoPlaceholder,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              for (final d in details) Text(d, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}
