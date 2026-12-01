import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_es.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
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
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('es'),
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'OpenHearth Domovoi'**
  String get appTitle;

  /// No description provided for @tabModelVault.
  ///
  /// In en, this message translates to:
  /// **'Model Vault'**
  String get tabModelVault;

  /// No description provided for @tabCloudAssist.
  ///
  /// In en, this message translates to:
  /// **'Cloud Assist'**
  String get tabCloudAssist;

  /// No description provided for @tabSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get tabSettings;

  /// No description provided for @navVault.
  ///
  /// In en, this message translates to:
  /// **'Vault'**
  String get navVault;

  /// No description provided for @navAssist.
  ///
  /// In en, this message translates to:
  /// **'Assist'**
  String get navAssist;

  /// No description provided for @navSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get navSettings;

  /// No description provided for @modeOnDeviceOnly.
  ///
  /// In en, this message translates to:
  /// **'On-Device Only'**
  String get modeOnDeviceOnly;

  /// No description provided for @modeCloudAssist.
  ///
  /// In en, this message translates to:
  /// **'Cloud Assist'**
  String get modeCloudAssist;

  /// No description provided for @onDeviceSummary.
  ///
  /// In en, this message translates to:
  /// **'Nothing leaves this device. All AI runs locally.'**
  String get onDeviceSummary;

  /// No description provided for @cloudAssistNotice.
  ///
  /// In en, this message translates to:
  /// **'Cloud Assist sends prompts to your chosen AI provider. Auto-redaction masks saved names and number patterns (cards, SSNs, phones, emails), but cannot catch everything.'**
  String get cloudAssistNotice;

  /// No description provided for @idleMemoryGuard.
  ///
  /// In en, this message translates to:
  /// **'Idle Memory Guard'**
  String get idleMemoryGuard;

  /// No description provided for @idleMbTag.
  ///
  /// In en, this message translates to:
  /// **'{mb} MB idle'**
  String idleMbTag(int mb);

  /// No description provided for @lruUnloadTag.
  ///
  /// In en, this message translates to:
  /// **'{seconds}s LRU unload'**
  String lruUnloadTag(int seconds);

  /// No description provided for @onTrimMemoryReady.
  ///
  /// In en, this message translates to:
  /// **'onTrimMemory ready'**
  String get onTrimMemoryReady;

  /// No description provided for @unloadNow.
  ///
  /// In en, this message translates to:
  /// **'Unload now'**
  String get unloadNow;

  /// No description provided for @modelZooHeader.
  ///
  /// In en, this message translates to:
  /// **'OpenHearth Model Zoo (v0-models)'**
  String get modelZooHeader;

  /// No description provided for @statusTraining.
  ///
  /// In en, this message translates to:
  /// **'Training'**
  String get statusTraining;

  /// No description provided for @statusReady.
  ///
  /// In en, this message translates to:
  /// **'Ready'**
  String get statusReady;

  /// No description provided for @statusNotInstalled.
  ///
  /// In en, this message translates to:
  /// **'Not installed'**
  String get statusNotInstalled;

  /// No description provided for @removeModel.
  ///
  /// In en, this message translates to:
  /// **'Remove model'**
  String get removeModel;

  /// No description provided for @installModel.
  ///
  /// In en, this message translates to:
  /// **'Install model'**
  String get installModel;

  /// No description provided for @alwaysOnDevice.
  ///
  /// In en, this message translates to:
  /// **'Always On-Device'**
  String get alwaysOnDevice;

  /// No description provided for @alwaysOnDeviceSummary.
  ///
  /// In en, this message translates to:
  /// **'Locked folders and vaults never leave this device.'**
  String get alwaysOnDeviceSummary;

  /// No description provided for @zoneLucidaLocked.
  ///
  /// In en, this message translates to:
  /// **'Lucida Locked'**
  String get zoneLucidaLocked;

  /// No description provided for @zoneFolioVault.
  ///
  /// In en, this message translates to:
  /// **'Folio Vault'**
  String get zoneFolioVault;

  /// No description provided for @zoneBulwarkSecrets.
  ///
  /// In en, this message translates to:
  /// **'Bulwark Secrets'**
  String get zoneBulwarkSecrets;

  /// No description provided for @pathAKeyVault.
  ///
  /// In en, this message translates to:
  /// **'Path A: Key Vault'**
  String get pathAKeyVault;

  /// No description provided for @pathBShareBridge.
  ///
  /// In en, this message translates to:
  /// **'Path B: Share Bridge'**
  String get pathBShareBridge;

  /// No description provided for @pathCHomeStove.
  ///
  /// In en, this message translates to:
  /// **'Path C: Home Stove'**
  String get pathCHomeStove;

  /// No description provided for @storedInKeystore.
  ///
  /// In en, this message translates to:
  /// **'Stored encrypted in Android Keystore.'**
  String get storedInKeystore;

  /// No description provided for @apiKeyLabel.
  ///
  /// In en, this message translates to:
  /// **'API key'**
  String get apiKeyLabel;

  /// No description provided for @cancelAction.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancelAction;

  /// No description provided for @saveKeyAction.
  ///
  /// In en, this message translates to:
  /// **'Save key'**
  String get saveKeyAction;

  /// No description provided for @keySavedBadge.
  ///
  /// In en, this message translates to:
  /// **'{badge} · Key saved'**
  String keySavedBadge(String badge);

  /// No description provided for @updateAction.
  ///
  /// In en, this message translates to:
  /// **'Update'**
  String get updateAction;

  /// No description provided for @addKeyAction.
  ///
  /// In en, this message translates to:
  /// **'Add key'**
  String get addKeyAction;

  /// No description provided for @removeAction.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get removeAction;

  /// No description provided for @reviewBeforeSending.
  ///
  /// In en, this message translates to:
  /// **'Review Before Sending'**
  String get reviewBeforeSending;

  /// No description provided for @reviewBeforeSendingNotice.
  ///
  /// In en, this message translates to:
  /// **'Auto-redaction masks saved names and number patterns (cards, SSNs, phones, emails), but cannot catch everything. Review and trim the outbound text below.'**
  String get reviewBeforeSendingNotice;

  /// No description provided for @approveAndShare.
  ///
  /// In en, this message translates to:
  /// **'Approve & Share'**
  String get approveAndShare;

  /// No description provided for @approveAndSend.
  ///
  /// In en, this message translates to:
  /// **'Approve & Send'**
  String get approveAndSend;

  /// No description provided for @approvedOutboundReady.
  ///
  /// In en, this message translates to:
  /// **'Approved outbound text ready ({count} chars).'**
  String approvedOutboundReady(int count);

  /// No description provided for @shareBridgeSummary.
  ///
  /// In en, this message translates to:
  /// **'\$0 API key. Auto-redacts saved names and number patterns before sharing to Claude, ChatGPT, or Gemini, then restores saved names locally.'**
  String get shareBridgeSummary;

  /// No description provided for @textToReviewAndRedact.
  ///
  /// In en, this message translates to:
  /// **'Text to review & redact'**
  String get textToReviewAndRedact;

  /// No description provided for @reviewAndShare.
  ///
  /// In en, this message translates to:
  /// **'Review & Share'**
  String get reviewAndShare;

  /// No description provided for @pasteReply.
  ///
  /// In en, this message translates to:
  /// **'Paste reply'**
  String get pasteReply;

  /// No description provided for @restoreNames.
  ///
  /// In en, this message translates to:
  /// **'Restore names'**
  String get restoreNames;

  /// No description provided for @noJsonBlockFound.
  ///
  /// In en, this message translates to:
  /// **'No ---OH-JSON--- block found in pasted text.'**
  String get noJsonBlockFound;

  /// No description provided for @portTag.
  ///
  /// In en, this message translates to:
  /// **'Port {port}'**
  String portTag(int port);

  /// No description provided for @pairedStatus.
  ///
  /// In en, this message translates to:
  /// **'Paired'**
  String get pairedStatus;

  /// No description provided for @notPairedStatus.
  ///
  /// In en, this message translates to:
  /// **'Not paired'**
  String get notPairedStatus;

  /// No description provided for @stoveQrOrIp.
  ///
  /// In en, this message translates to:
  /// **'Stove QR or IP'**
  String get stoveQrOrIp;

  /// No description provided for @householdPhraseOptional.
  ///
  /// In en, this message translates to:
  /// **'Household phrase (optional)'**
  String get householdPhraseOptional;

  /// No description provided for @pairStove.
  ///
  /// In en, this message translates to:
  /// **'Pair Stove'**
  String get pairStove;

  /// No description provided for @unpairAction.
  ///
  /// In en, this message translates to:
  /// **'Unpair'**
  String get unpairAction;

  /// No description provided for @exactOutboundPreview.
  ///
  /// In en, this message translates to:
  /// **'Exact outbound preview'**
  String get exactOutboundPreview;

  /// No description provided for @editOrTrimOutbound.
  ///
  /// In en, this message translates to:
  /// **'Edit or trim outbound text'**
  String get editOrTrimOutbound;

  /// No description provided for @appearanceTitle.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get appearanceTitle;

  /// No description provided for @themeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get themeSystem;

  /// No description provided for @themeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get themeLight;

  /// No description provided for @themeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get themeDark;

  /// No description provided for @familyDictionaryTitle.
  ///
  /// In en, this message translates to:
  /// **'Family Dictionary'**
  String get familyDictionaryTitle;

  /// No description provided for @familyNamesNotice.
  ///
  /// In en, this message translates to:
  /// **'Saved names auto-masked to [PERSON_N] before sending.'**
  String get familyNamesNotice;

  /// No description provided for @addFamilyNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Add family name'**
  String get addFamilyNameLabel;

  /// No description provided for @addNameAction.
  ///
  /// In en, this message translates to:
  /// **'Add name'**
  String get addNameAction;

  /// No description provided for @storeAliasesNotice.
  ///
  /// In en, this message translates to:
  /// **'Saved store names auto-masked to [STORE_N] before sending.'**
  String get storeAliasesNotice;

  /// No description provided for @addStoreAliasLabel.
  ///
  /// In en, this message translates to:
  /// **'Add store alias'**
  String get addStoreAliasLabel;

  /// No description provided for @addStoreAction.
  ///
  /// In en, this message translates to:
  /// **'Add store'**
  String get addStoreAction;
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
      <String>['en', 'es'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'es':
      return AppLocalizationsEs();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
