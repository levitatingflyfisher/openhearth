// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'OpenHearth Domovoi';

  @override
  String get tabModelVault => 'Model Vault';

  @override
  String get tabCloudAssist => 'Cloud Assist';

  @override
  String get tabSettings => 'Settings';

  @override
  String get navVault => 'Vault';

  @override
  String get navAssist => 'Assist';

  @override
  String get navSettings => 'Settings';

  @override
  String get modeOnDeviceOnly => 'On-Device Only';

  @override
  String get modeCloudAssist => 'Cloud Assist';

  @override
  String get onDeviceSummary =>
      'Nothing leaves this device. All AI runs locally.';

  @override
  String get cloudAssistNotice =>
      'Cloud Assist sends prompts to your chosen AI provider. Auto-redaction masks saved names and number patterns (cards, SSNs, phones, emails), but cannot catch everything.';

  @override
  String get idleMemoryGuard => 'Idle Memory Guard';

  @override
  String idleMbTag(int mb) {
    return '$mb MB idle';
  }

  @override
  String lruUnloadTag(int seconds) {
    return '${seconds}s LRU unload';
  }

  @override
  String get onTrimMemoryReady => 'onTrimMemory ready';

  @override
  String get unloadNow => 'Unload now';

  @override
  String get modelZooHeader => 'OpenHearth Model Zoo (v0-models)';

  @override
  String get statusTraining => 'Training';

  @override
  String get statusReady => 'Ready';

  @override
  String get statusNotInstalled => 'Not installed';

  @override
  String get removeModel => 'Remove model';

  @override
  String get installModel => 'Install model';

  @override
  String get alwaysOnDevice => 'Always On-Device';

  @override
  String get alwaysOnDeviceSummary =>
      'Locked folders and vaults never leave this device.';

  @override
  String get zoneLucidaLocked => 'Lucida Locked';

  @override
  String get zoneFolioVault => 'Folio Vault';

  @override
  String get zoneBulwarkSecrets => 'Bulwark Secrets';

  @override
  String get pathAKeyVault => 'Path A: Key Vault';

  @override
  String get pathBShareBridge => 'Path B: Share Bridge';

  @override
  String get pathCHomeStove => 'Path C: Home Stove';

  @override
  String get storedInKeystore => 'Stored encrypted in Android Keystore.';

  @override
  String get apiKeyLabel => 'API key';

  @override
  String get cancelAction => 'Cancel';

  @override
  String get saveKeyAction => 'Save key';

  @override
  String keySavedBadge(String badge) {
    return '$badge · Key saved';
  }

  @override
  String get updateAction => 'Update';

  @override
  String get addKeyAction => 'Add key';

  @override
  String get removeAction => 'Remove';

  @override
  String get reviewBeforeSending => 'Review Before Sending';

  @override
  String get reviewBeforeSendingNotice =>
      'Auto-redaction masks saved names and number patterns (cards, SSNs, phones, emails), but cannot catch everything. Review and trim the outbound text below.';

  @override
  String get approveAndShare => 'Approve & Share';

  @override
  String get approveAndSend => 'Approve & Send';

  @override
  String approvedOutboundReady(int count) {
    return 'Approved outbound text ready ($count chars).';
  }

  @override
  String get shareBridgeSummary =>
      '\$0 API key. Auto-redacts saved names and number patterns before sharing to Claude, ChatGPT, or Gemini, then restores saved names locally.';

  @override
  String get textToReviewAndRedact => 'Text to review & redact';

  @override
  String get reviewAndShare => 'Review & Share';

  @override
  String get pasteReply => 'Paste reply';

  @override
  String get restoreNames => 'Restore names';

  @override
  String get noJsonBlockFound => 'No ---OH-JSON--- block found in pasted text.';

  @override
  String portTag(int port) {
    return 'Port $port';
  }

  @override
  String get pairedStatus => 'Paired';

  @override
  String get notPairedStatus => 'Not paired';

  @override
  String get stoveQrOrIp => 'Stove QR or IP';

  @override
  String get householdPhraseOptional => 'Household phrase (optional)';

  @override
  String get pairStove => 'Pair Stove';

  @override
  String get unpairAction => 'Unpair';

  @override
  String get exactOutboundPreview => 'Exact outbound preview';

  @override
  String get editOrTrimOutbound => 'Edit or trim outbound text';

  @override
  String get appearanceTitle => 'Appearance';

  @override
  String get themeSystem => 'System';

  @override
  String get themeLight => 'Light';

  @override
  String get themeDark => 'Dark';

  @override
  String get familyDictionaryTitle => 'Family Dictionary';

  @override
  String get familyNamesNotice =>
      'Saved names auto-masked to [PERSON_N] before sending.';

  @override
  String get addFamilyNameLabel => 'Add family name';

  @override
  String get addNameAction => 'Add name';

  @override
  String get storeAliasesNotice =>
      'Saved store names auto-masked to [STORE_N] before sending.';

  @override
  String get addStoreAliasLabel => 'Add store alias';

  @override
  String get addStoreAction => 'Add store';
}
