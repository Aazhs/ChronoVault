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

  @override
  String get keySetup => 'Set up encrypted sync';

  @override
  String get keySetupBody =>
      'New workspaces get a unique key on this device. Existing workspaces need their original key. Sync stays paused until you unlock it.';

  @override
  String get keyWarning =>
      'Save your recovery key in a password manager. If you lose the key and all devices that hold it, we can’t recover your encrypted data. Anyone with this key and access to the workspace can read your files.';

  @override
  String get keyLink => 'Link workspace';

  @override
  String get keyLinked => 'Workspace linked. Unlock the key to start syncing.';

  @override
  String get keyLocked => 'Encrypted sync is locked';

  @override
  String get keyLockedBody =>
      'Unlock with the key stored on this device or import the recovery key from another device. Local files remain available.';

  @override
  String get keyNeeded => 'This device needs the recovery key';

  @override
  String get keyUnlocked => 'Encrypted sync is unlocked';

  @override
  String keyDetails(String id, int generation) {
    return 'Key $id · Generation $generation';
  }

  @override
  String get keyUnlock => 'Unlock on this device';

  @override
  String get keyLock => 'Lock sync';

  @override
  String get keyExport => 'Show recovery key';

  @override
  String get keyImport => 'Import recovery key';

  @override
  String get keyLabel => 'Recovery key';

  @override
  String get keySave => 'Save and unlock';

  @override
  String get keyHide => 'Hide key';

  @override
  String get keyCancel => 'Cancel';

  @override
  String get keyInvalid =>
      'Couldn’t verify or save the key. Check the workspace, recovery key and connection.';

  @override
  String get keyUnavailable =>
      'Couldn’t access secure storage. Unlock this device and try again.';

  @override
  String get keyStop => 'Stop syncing';

  @override
  String get keyStopPrompt =>
      'Unlink this folder? Local history and the saved key stay on this device.';
}
