import 'package:material_ui/material_ui.dart';

import '../../app/shell/placeholder_page.dart';
import '../../l10n/app_localizations.dart';

/// Route `/sign-in`. TODO: replace this placeholder (owner: CV-10).
class SignInPage extends StatelessWidget {
  const SignInPage({super.key});

  @override
  Widget build(BuildContext context) =>
      PlaceholderPage(title: AppLocalizations.of(context).titleSignIn);
}
