// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'ChronoVault';

  @override
  String get navFiles => 'Files';

  @override
  String get navHistory => 'History';

  @override
  String get navRecovery => 'Recovery';

  @override
  String get navSync => 'Sync';

  @override
  String get navSettings => 'Settings';

  @override
  String get titleWorkspace => 'Workspace';

  @override
  String get titleEditor => 'Editor';

  @override
  String get titleHistory => 'History';

  @override
  String get titleCompare => 'Compare versions';

  @override
  String get titleRecovery => 'Recovery center';

  @override
  String get titleStacks => 'Undo and redo stacks';

  @override
  String get titleSync => 'Sync';

  @override
  String get titleSignIn => 'Sign in';

  @override
  String get titleReview => 'AI version review';

  @override
  String get titleSettings => 'Settings';

  @override
  String get todoPlaceholder =>
      'TODO: implemented by a later task. See docs/app.md.';

  @override
  String get onboardingTitle => 'Welcome to ChronoVault';

  @override
  String get onboardingIntro =>
      'ChronoVault keeps a recoverable history of the files in one folder you choose.';

  @override
  String get onboardingScopeTitle => 'Only your workspace';

  @override
  String get onboardingScopeBody =>
      'ChronoVault never watches your whole device. It only reads and records changes inside the workspace folder you select, and you can change or remove it at any time.';

  @override
  String get onboardingOfflineTitle => 'Works offline';

  @override
  String get onboardingOfflineBody =>
      'History is stored on this device first and synchronized later when you sign in.';

  @override
  String get onboardingChooseFolder => 'Choose workspace folder';

  @override
  String get onboardingUseAppFolder => 'Use the app folder';

  @override
  String get onboardingIosNote =>
      'On iOS, ChronoVault uses its own Documents folder, which is visible in the Files app. Copy files in there to track them.';

  @override
  String get onboardingNoSelection => 'No folder was selected.';

  @override
  String get onboardingPickFailed =>
      'Couldn\'t open that folder. Please try another one.';

  @override
  String get settingsTheme => 'Theme';

  @override
  String get settingsThemeSystem => 'System';

  @override
  String get settingsThemeLight => 'Light';

  @override
  String get settingsThemeDark => 'Dark';

  @override
  String get settingsAiConsent => 'Allow AI version review';

  @override
  String get settingsAiConsentHint =>
      'Off by default. Review is advisory and never changes files.';
}
