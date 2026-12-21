import 'package:material_ui/material_ui.dart';

import '../../app/shell/placeholder_page.dart';
import '../../l10n/app_localizations.dart';

/// Route `/workspace/file?path=`. TODO: replace this placeholder (CV-08).
class EditorPage extends StatelessWidget {
  const EditorPage({super.key, required this.path});

  /// Workspace-relative POSIX path of the file to edit.
  final String path;

  @override
  Widget build(BuildContext context) => PlaceholderPage(
    title: AppLocalizations.of(context).titleEditor,
    details: ['path: $path'],
  );
}
