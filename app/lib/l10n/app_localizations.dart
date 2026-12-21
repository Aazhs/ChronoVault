import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        ...GlobalMaterialLocalizations.delegates,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[Locale('en')];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'ChronoVault'**
  String get appTitle;

  /// No description provided for @navFiles.
  ///
  /// In en, this message translates to:
  /// **'Files'**
  String get navFiles;

  /// No description provided for @navHistory.
  ///
  /// In en, this message translates to:
  /// **'History'**
  String get navHistory;

  /// No description provided for @navRecovery.
  ///
  /// In en, this message translates to:
  /// **'Recovery'**
  String get navRecovery;

  /// No description provided for @navSync.
  ///
  /// In en, this message translates to:
  /// **'Sync'**
  String get navSync;

  /// No description provided for @navSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get navSettings;

  /// No description provided for @titleWorkspace.
  ///
  /// In en, this message translates to:
  /// **'Workspace'**
  String get titleWorkspace;

  /// No description provided for @titleEditor.
  ///
  /// In en, this message translates to:
  /// **'Editor'**
  String get titleEditor;

  /// No description provided for @titleHistory.
  ///
  /// In en, this message translates to:
  /// **'History'**
  String get titleHistory;

  /// No description provided for @titleCompare.
  ///
  /// In en, this message translates to:
  /// **'Compare versions'**
  String get titleCompare;

  /// No description provided for @titleRecovery.
  ///
  /// In en, this message translates to:
  /// **'Recovery center'**
  String get titleRecovery;

  /// No description provided for @titleStacks.
  ///
  /// In en, this message translates to:
  /// **'Undo and redo stacks'**
  String get titleStacks;

  /// No description provided for @titleSync.
  ///
  /// In en, this message translates to:
  /// **'Sync'**
  String get titleSync;

  /// No description provided for @titleSignIn.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get titleSignIn;

  /// No description provided for @titleReview.
  ///
  /// In en, this message translates to:
  /// **'AI version review'**
  String get titleReview;

  /// No description provided for @titleSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get titleSettings;

  /// No description provided for @todoPlaceholder.
  ///
  /// In en, this message translates to:
  /// **'TODO: implemented by a later task. See docs/app.md.'**
  String get todoPlaceholder;

  /// No description provided for @onboardingTitle.
  ///
  /// In en, this message translates to:
  /// **'Welcome to ChronoVault'**
  String get onboardingTitle;

  /// No description provided for @onboardingIntro.
  ///
  /// In en, this message translates to:
  /// **'ChronoVault keeps a recoverable history of the files in one folder you choose.'**
  String get onboardingIntro;

  /// No description provided for @onboardingScopeTitle.
  ///
  /// In en, this message translates to:
  /// **'Only your workspace'**
  String get onboardingScopeTitle;

  /// No description provided for @onboardingScopeBody.
  ///
  /// In en, this message translates to:
  /// **'ChronoVault never watches your whole device. It only reads and records changes inside the workspace folder you select, and you can change or remove it at any time.'**
  String get onboardingScopeBody;

  /// No description provided for @onboardingOfflineTitle.
  ///
  /// In en, this message translates to:
  /// **'Works offline'**
  String get onboardingOfflineTitle;

  /// No description provided for @onboardingOfflineBody.
  ///
  /// In en, this message translates to:
  /// **'History is stored on this device first and synchronized later when you sign in.'**
  String get onboardingOfflineBody;

  /// No description provided for @onboardingChooseFolder.
  ///
  /// In en, this message translates to:
  /// **'Choose workspace folder'**
  String get onboardingChooseFolder;

  /// No description provided for @onboardingUseAppFolder.
  ///
  /// In en, this message translates to:
  /// **'Use the app folder'**
  String get onboardingUseAppFolder;

  /// No description provided for @onboardingIosNote.
  ///
  /// In en, this message translates to:
  /// **'On iOS, ChronoVault uses its own Documents folder, which is visible in the Files app. Copy files in there to track them.'**
  String get onboardingIosNote;

  /// No description provided for @onboardingNoSelection.
  ///
  /// In en, this message translates to:
  /// **'No folder was selected.'**
  String get onboardingNoSelection;

  /// No description provided for @onboardingPickFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t open that folder. Please try another one.'**
  String get onboardingPickFailed;

  /// No description provided for @settingsTheme.
  ///
  /// In en, this message translates to:
  /// **'Theme'**
  String get settingsTheme;

  /// No description provided for @settingsThemeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsThemeSystem;

  /// No description provided for @settingsThemeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get settingsThemeLight;

  /// No description provided for @settingsThemeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get settingsThemeDark;

  /// No description provided for @settingsAiConsent.
  ///
  /// In en, this message translates to:
  /// **'Allow AI version review'**
  String get settingsAiConsent;

  /// No description provided for @settingsAiConsentHint.
  ///
  /// In en, this message translates to:
  /// **'Off by default. Review is advisory and never changes files.'**
  String get settingsAiConsentHint;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
