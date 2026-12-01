/// OpenHearth Family Data Airlock: deterministic PII scrubber and local token
/// re-hydrator for Domovoi.
///
/// Runs zero-LLM, zero-network, sub-millisecond deterministic redaction before
/// any payload leaves the household device via Path A (opt-in BYOK API) or
/// Path B (Share-Sheet Bridge).
///
/// Design invariants:
/// 1. Hard-wired Never-Leave Zones (`clearanceZone >= 100`: Lucida Locked
///    Folder, Folio Encrypted Vault, Bulwark Secrets) throw
///    [NeverLeaveZoneException] unconditionally.
/// 2. Deterministic ordered redaction: structured secrets and numbers first
///    (SSN, cards, bank/routing, MRN, GPS, email, phone, street address, DOB),
///    then local household dictionary names and merchant aliases.
/// 3. Ephemeral re-hydration map stays in volatile RAM for one request
///    lifecycle and restores safe display tokens (`[PERSON_1]`, `[STORE_1]`)
///    locally while keeping `[CARD_1]`, `[SSN_1]`, `[MED_ID_1]` masked.
library;

/// Clearance classification enforced at both Dart type level and Android Binder.
///
/// Any zone with [wireCode] >= 100 is structurally non-routable and throws
/// [NeverLeaveZoneException] if handed to an external route.
enum ClearanceZone {
  /// General household text eligible for opt-in scrubbed cloud assist.
  standard(0, neverLeave: false, label: 'standard'),

  /// Receipt text from Tally or StillLife.
  receipts(1, neverLeave: false, label: 'receipts'),

  /// Meal notes and recipe text from Peckish.
  meals(2, neverLeave: false, label: 'meals'),

  /// Study decks and notes from Trellis.
  study(3, neverLeave: false, label: 'study'),

  /// Lucida Locked Folder items: hard-wired local only.
  lucidaLockedFolder(100, neverLeave: true, label: 'lucida_locked_folder'),

  /// Folio Encrypted Vault documents: hard-wired local only.
  folioEncryptedVault(101, neverLeave: true, label: 'folio_encrypted_vault'),

  /// Bulwark passwords and recovery secrets: hard-wired local only.
  bulwarkSecrets(102, neverLeave: true, label: 'bulwark_secrets');

  /// Creates a clearance zone descriptor with its Binder [wireCode].
  const ClearanceZone(
    this.wireCode, {
    required this.neverLeave,
    required this.label,
  });

  /// Integer code passed across Android AIDL Binder calls.
  final int wireCode;

  /// True when this zone can never leave the device under any setting.
  final bool neverLeave;

  /// Stable human-readable zone label for summaries and diagnostics.
  final String label;

  /// Minimum wire code that is unconditionally blocked from external routing.
  static const int neverLeaveThreshold = 100;

  /// Whether this zone is structurally blocked from leaving the device.
  bool get isNeverLeave => neverLeave || wireCode >= neverLeaveThreshold;

  /// Maps a Binder integer code back to a [ClearanceZone].
  ///
  /// Unknown codes >= 100 fail closed to [bulwarkSecrets].
  static ClearanceZone fromWireCode(int code) {
    for (final zone in values) {
      if (zone.wireCode == code) return zone;
    }
    if (code >= neverLeaveThreshold) return bulwarkSecrets;
    return standard;
  }
}

/// Thrown when a payload originates from a structurally non-routable vault zone.
class NeverLeaveZoneException implements Exception {
  /// Creates a [NeverLeaveZoneException] for [zone] or a raw [wireCode].
  NeverLeaveZoneException({
    required this.zone,
    required this.message,
    int? wireCode,
  }) : wireCode = wireCode ?? zone.wireCode;

  /// The clearance zone that triggered the block.
  final ClearanceZone zone;

  /// The integer wire code that triggered the block (>= 100).
  final int wireCode;

  /// User-readable explanation of why routing was refused.
  final String message;

  @override
  String toString() => 'NeverLeaveZoneException($wireCode): $message';
}

/// Single redaction event recorded for the local Airlock preview sheet.
class RedactionHit {
  /// Creates an immutable redaction audit record.
  const RedactionHit({
    required this.category,
    required this.token,
    required this.originalPreview,
  });

  /// Semantic category such as `SSN`, `CARD`, `MED_ID`, `PERSON`, or `STORE`.
  final String category;

  /// Replacement placeholder emitted in the scrubbed payload.
  final String token;

  /// Masked local preview string for the on-device Airlock diff card.
  final String originalPreview;
}

/// Output of a deterministic [FamilyDataAirlock.scrub] pass.
class ScrubResult {
  /// Creates a [ScrubResult] holding scrubbed output and ephemeral local map.
  const ScrubResult({
    required this.scrubbedText,
    required this.scrubbedExif,
    required this.rehydrationMap,
    required this.hits,
    required this.elapsedMs,
    required this.summaryLine,
    required this.withheldCategories,
  });

  /// Text safe to send across opt-in Airlock or Path B Share Sheet.
  final String scrubbedText;

  /// Sanitized EXIF metadata with GPS, owner, and serial keys stripped.
  final Map<String, String> scrubbedExif;

  /// Volatile RAM-only map from placeholder token to original local text.
  final Map<String, String> rehydrationMap;

  /// Ordered list of individual redaction hits for the preview UI.
  final List<RedactionHit> hits;

  /// Wall-clock duration of the scrub pass in milliseconds.
  final double elapsedMs;

  /// One-line human summary for the Airlock confirmation card.
  final String summaryLine;

  /// Sorted unique categories withheld during this scrub pass.
  final List<String> withheldCategories;
}

/// Sensitive EXIF metadata keys stripped unconditionally.
const Set<String> kExifSensitiveKeys = {
  'gpslatitude',
  'gpslongitude',
  'gpsaltitude',
  'gpsposition',
  'gpsdatestamp',
  'gpstimestamp',
  'gpslat',
  'gpslon',
  'latitude',
  'longitude',
  'location',
  'cameraownername',
  'ownername',
  'bodyserialnumber',
  'lensserialnumber',
  'artist',
  'hostcomputer',
};

/// Deterministic PII scrubber and local token re-hydrator for Domovoi.
///
/// Keep [familyNames] and [storeAliases] strictly in local device state.
/// Tokens such as `[PERSON_1]` and `[STORE_1]` preserve semantic structure
/// while keeping raw names and secrets on the household device.
class FamilyDataAirlock {
  /// Creates a scrubber with optional local household dictionaries.
  FamilyDataAirlock({
    Iterable<String> familyNames = const [],
    Iterable<String> storeAliases = const [],
    Set<String>? rehydratableCategories,
  })  : familyNames = _sortedUniqueLongestFirst(familyNames),
        storeAliases = _sortedUniqueLongestFirst(storeAliases),
        rehydratableCategories = Set<String>.unmodifiable(
          rehydratableCategories ?? const {'PERSON', 'STORE'},
        ) {
    _familyNameRe = _compileDictionaryRegex(this.familyNames);
    _storeAliasRe = _compileDictionaryRegex(this.storeAliases);
  }

  /// Local family names sorted longest-first so full names match first.
  final List<String> familyNames;

  /// Local merchant aliases sorted longest-first.
  final List<String> storeAliases;

  /// Categories permitted to re-hydrate locally by default.
  ///
  /// High-risk secrets (`CARD`, `SSN`, `BANK`, `MED_ID`, `GPS`, `DOB`) stay
  /// masked unless explicitly overridden for a local-only inspection screen.
  final Set<String> rehydratableCategories;

  late final RegExp? _familyNameRe;
  late final RegExp? _storeAliasRe;

  static RegExp? _compileDictionaryRegex(List<String> entries) {
    if (entries.isEmpty) return null;
    final joined = entries.map(RegExp.escape).join('|');
    return RegExp('(?<!\\w)(?:$joined)(?!\\w)', caseSensitive: false);
  }

  static final RegExp _zeroWidthRe = RegExp(r'[\u200b\u200c\u200d\ufeff\u00ad]');

  // 1. SSN (formatted with dash/space/dot, or labeled 9-digit)
  static final RegExp _ssnFormattedRe = RegExp(
    r'(?<!\d)(?!000|666|9\d\d)\d{3}[-\s\.\u2010-\u2015](?!00)\d{2}[-\s\.\u2010-\u2015](?!0000)\d{4}(?!\d)',
  );
  static final RegExp _ssnLabeledRe = RegExp(
    r'\b(?:ssn|social\s*security(?:\s*(?:no|num|number|#))?)\s*[:#=-]?\s*(\d{9})\b',
    caseSensitive: false,
  );

  // 2. Credit / Debit cards: 13-19 digits (Luhn-checked) + masked last-4 patterns
  static final RegExp _cardCandidateRe =
      RegExp(r'(?<!\d)(?:\d[ -]?){13,19}(?!\d)');
  static final RegExp _cardMaskedRe = RegExp(
    r'\b(?:visa|mastercard|mc|amex|discover|debit|credit|card|acct|ending\s+in)'
    r'[\s:#*\-xX\.]{0,14}(?:[*xX•]{4,12}[\s\-]?|ending\s+in\s+)(\d{4})\b',
    caseSensitive: false,
  );
  static final RegExp _cardStarsRe =
      RegExp(r'(?<!\w)(?:[*xX•]{4}[\s\-]?){2,3}\d{4}(?!\d)');

  // 3. Bank Routing / Account / IBAN / Medical MRN / Member IDs
  static final RegExp _bankAccountRe = RegExp(
    r'\b(?:routing(?:\s*(?:no|num|number|#))?|aba|acct(?:\s*(?:no|num|number|#))?|'
    r'account(?:\s*(?:no|num|number|#))?|checking|savings)\s*[:#=-]?\s*([*xX\d\-]{6,18})\b',
    caseSensitive: false,
  );
  static final RegExp _ibanRe = RegExp(r'\b[A-Z]{2}\d{2}[A-Z0-9]{11,30}\b');
  static final RegExp _medIdRe = RegExp(
    r'\b(?:mrn|patient\s*id|member\s*id|policy\s*(?:no|num|number|#)|group\s*(?:no|#)|rx\s*#?)\s*[:#=-]?\s*([A-Z0-9\-]{5,18})\b',
    caseSensitive: false,
  );

  // 4. GPS coordinates (DMS and decimal lat/lon pairs)
  static final RegExp _gpsDecimalRe = RegExp(
    r'(?:gps|lat(?:itude)?|loc(?:ation)?|coords?)?\s*[:=]?\s*'
    r'([+-]?(?:[1-8]?\d(?:\.\d{3,8})|90(?:\.0{3,8})))\s*[,\s/;]+\s*'
    r'(?:lon(?:gitude)?\s*[:=]?\s*)?([+-]?(?:1[0-7]\d(?:\.\d{3,8})|[1-9]?\d(?:\.\d{3,8})|180(?:\.0{3,8})))',
    caseSensitive: false,
  );
  static final RegExp _gpsDmsRe = RegExp(
    r'''\b\d{1,3}\s*°\s*\d{1,2}\s*['′]\s*\d{1,2}(?:\.\d+)?\s*["″]?\s*[NSns]'''
    r'''[\s,;]+\d{1,3}\s*°\s*\d{1,2}\s*['′]\s*\d{1,2}(?:\.\d+)?\s*["″]?\s*[EWew]\b''',
  );

  // 5. Email addresses
  static final RegExp _emailRe = RegExp(
    r'\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,12}\b',
  );

  // 6. Phone numbers (international + US)
  static final RegExp _phoneRe = RegExp(
    r'(?<!\d)(?:\+?1[-.\s]?)?(?:\(\d{3}\)|\d{3})[-.\s]\d{3}[-.\s]\d{4}(?!\d)',
  );
  static final RegExp _intlPhoneRe = RegExp(
    r'(?<!\d)\+[2-9]\d{1,2}[-.\s]?\d{2,4}[-.\s]?\d{3,4}[-.\s]?\d{3,4}(?!\d)',
  );

  // 7. Street addresses
  static const String _streetSuffix =
      r'(?:Street|St|Avenue|Ave|Road|Rd|Boulevard|Blvd|Drive|Dr|Lane|Ln|Court|Ct|'
      r'Circle|Cir|Way|Place|Pl|Parkway|Pkwy|Trail|Trl|Terrace|Ter|Loop|Commons)';
  static final RegExp _streetAddrRe = RegExp(
    r"\b\d{1,6}[A-Za-z]?[ \t]+(?:[NSEW]\.?[ \t]+)?[A-Za-z0-9][A-Za-z0-9'\.\-]*(?:[ \t]+[A-Za-z0-9'\.\-]+){0,3}[ \t]+"
    '$_streetSuffix'
    r'\.?(?:[ \t]*(?:Apt|Unit|Suite|Ste|#)[ \t]*[A-Za-z0-9\-]+)?'
    r'(?:,[ \t]*[A-Za-z][A-Za-z \t\.\-]{1,24},[ \t]*[A-Z]{2}(?:[ \t]+\d{5}(?:-\d{4})?)?)?',
    caseSensitive: false,
  );

  // 8. Labeled date of birth
  static final RegExp _dobRe = RegExp(
    r'\b(?:dob|date\s+of\s+birth|birth\s*date|born)\s*[:#=-]?\s*'
    r'(\d{1,2}[/\-\.]\d{1,2}[/\-\.]\d{2,4}|\d{4}[/\-\.]\d{1,2}[/\-\.]\d{1,2}|'
    r'(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)[a-z]*\.?\s+\d{1,2},?\s+\d{4})\b',
    caseSensitive: false,
  );

  static final RegExp _nonDigitRe = RegExp(r'\D');
  static final RegExp _nonAlphaNumRe = RegExp(r'[^a-z0-9]');

  /// Guards any raw Binder [clearanceZoneCode] before external routing.
  ///
  /// Throws [NeverLeaveZoneException] whenever [clearanceZoneCode] >= 100.
  static void assertRoutableCode(
    int clearanceZoneCode, {
    String providerLabel = 'Cloud Assist',
  }) {
    if (clearanceZoneCode >= ClearanceZone.neverLeaveThreshold) {
      final zone = ClearanceZone.fromWireCode(clearanceZoneCode);
      throw NeverLeaveZoneException(
        zone: zone,
        wireCode: clearanceZoneCode,
        message:
            "Zone '${zone.label}' ($clearanceZoneCode) is hard-wired Local-Only and cannot be routed to $providerLabel.",
      );
    }
  }

  /// Deterministically scrubs PII from [text] and optional [exif] metadata.
  ///
  /// Throws [NeverLeaveZoneException] unconditionally for any zone with
  /// `clearanceZone >= 100` (`Lucida Locked`, `Folio Vault`, `Bulwark Secrets`).
  ScrubResult scrub(
    String text, {
    ClearanceZone zone = ClearanceZone.standard,
    Map<String, String>? exif,
    String providerLabel = 'Cloud Assist',
  }) {
    final sw = Stopwatch()..start();

    if (zone.isNeverLeave) {
      throw NeverLeaveZoneException(
        zone: zone,
        message:
            "Zone '${zone.label}' is hard-wired Local-Only and cannot be routed to $providerLabel.",
      );
    }

    // Normalize invisible zero-width obfuscation characters before scanning.
    var working = text.replaceAll(_zeroWidthRe, '');

    final counters = <String, int>{};
    final valueToToken = <String, String>{};
    final rehydrationMap = <String, String>{};
    final hits = <RedactionHit>[];
    final withheldSet = <String>{};

    String allocate(String category, String rawValue) {
      final trimmed = rawValue.trim();
      final normKey = '$category::${trimmed.toLowerCase()}';
      final existing = valueToToken[normKey];
      if (existing != null) return existing;

      final nextCount = (counters[category] ?? 0) + 1;
      counters[category] = nextCount;
      final token = '[${category}_$nextCount]';
      valueToToken[normKey] = token;
      rehydrationMap[token] = trimmed;
      hits.add(
        RedactionHit(
          category: category,
          token: token,
          originalPreview: _maskPreview(trimmed, category),
        ),
      );
      withheldSet.add(category);
      return token;
    }

    // 1. SSNs
    working = working.replaceAllMapped(
      _ssnFormattedRe,
      (m) => allocate('SSN', m.group(0)!),
    );
    working = working.replaceAllMapped(_ssnLabeledRe, (m) {
      final full = m.group(0)!;
      final digits = m.group(1)!;
      return full.replaceFirst(digits, allocate('SSN', digits));
    });

    // 2. Credit/Debit cards (Luhn-checked PANs + masked last-4 patterns)
    working = working.replaceAllMapped(_cardCandidateRe, (m) {
      final raw = m.group(0)!;
      final digits = raw.replaceAll(_nonDigitRe, '');
      if (_luhnValid(digits)) {
        return allocate('CARD', raw);
      }
      return raw;
    });
    working = working.replaceAllMapped(
      _cardMaskedRe,
      (m) => allocate('CARD', m.group(0)!),
    );
    working = working.replaceAllMapped(
      _cardStarsRe,
      (m) => allocate('CARD', m.group(0)!),
    );

    // 3. Bank routing/account, IBAN, Medical IDs
    working = working.replaceAllMapped(_bankAccountRe, (m) {
      final full = m.group(0)!;
      final acct = m.group(1)!;
      return full.replaceFirst(acct, allocate('BANK', acct));
    });
    working = working.replaceAllMapped(
      _ibanRe,
      (m) => allocate('BANK', m.group(0)!),
    );
    working = working.replaceAllMapped(_medIdRe, (m) {
      final full = m.group(0)!;
      final id = m.group(1)!;
      return full.replaceFirst(id, allocate('MED_ID', id));
    });

    // 4. GPS coordinates (DMS first, then decimal pairs)
    working = working.replaceAllMapped(
      _gpsDmsRe,
      (m) => allocate('GPS', m.group(0)!),
    );
    working = working.replaceAllMapped(
      _gpsDecimalRe,
      (m) => allocate('GPS', m.group(0)!),
    );

    // 5. Emails
    working = working.replaceAllMapped(
      _emailRe,
      (m) => allocate('EMAIL', m.group(0)!),
    );

    // 6. Phone numbers (international + US)
    working = working.replaceAllMapped(
      _intlPhoneRe,
      (m) => allocate('PHONE', m.group(0)!),
    );
    working = working.replaceAllMapped(
      _phoneRe,
      (m) => allocate('PHONE', m.group(0)!),
    );

    // 7. Street addresses
    working = working.replaceAllMapped(
      _streetAddrRe,
      (m) => allocate('ADDR', m.group(0)!),
    );

    // 8. Labeled DOB
    working = working.replaceAllMapped(_dobRe, (m) {
      final full = m.group(0)!;
      final dob = m.group(1)!;
      return full.replaceFirst(dob, allocate('DOB', dob));
    });

    // 9. Local household dictionary: precompiled family names and store aliases
    final famRe = _familyNameRe;
    if (famRe != null) {
      working = working.replaceAllMapped(
        famRe,
        (m) => allocate('PERSON', m.group(0)!),
      );
    }

    final storeRe = _storeAliasRe;
    if (storeRe != null) {
      working = working.replaceAllMapped(
        storeRe,
        (m) => allocate('STORE', m.group(0)!),
      );
    }

    // 10. Photo / Document EXIF sanitization
    final cleanExif = <String, String>{};
    if (exif != null) {
      for (final entry in exif.entries) {
        final keyNorm =
            entry.key.toLowerCase().replaceAll(_nonAlphaNumRe, '');
        if (kExifSensitiveKeys.contains(keyNorm) ||
            keyNorm.contains('gps') ||
            keyNorm.contains('serial')) {
          withheldSet.add('EXIF_GPS');
          hits.add(
            RedactionHit(
              category: 'EXIF_GPS',
              token: '[EXIF_STRIPPED]',
              originalPreview: '${entry.key}: ***',
            ),
          );
        } else {
          final subVal = entry.value;
          if (_gpsDecimalRe.hasMatch(subVal) || _gpsDmsRe.hasMatch(subVal)) {
            withheldSet.add('EXIF_GPS');
            cleanExif[entry.key] = '[GPS_STRIPPED]';
          } else {
            cleanExif[entry.key] = subVal;
          }
        }
      }
    }

    sw.stop();
    final elapsedMs = sw.elapsedMicroseconds / 1000.0;
    final withheldSorted = withheldSet.toList()..sort();
    final summary = withheldSorted.isNotEmpty
        ? 'Sending scrubbed ${zone.label} text to $providerLabel; '
            'withheld ${withheldSorted.join(', ')} (${hits.length} item(s)).'
        : 'Sending ${zone.label} text to $providerLabel; '
            'no sensitive fields detected.';

    return ScrubResult(
      scrubbedText: working,
      scrubbedExif: cleanExif,
      rehydrationMap: rehydrationMap,
      hits: List<RedactionHit>.unmodifiable(hits),
      elapsedMs: elapsedMs,
      summaryLine: summary,
      withheldCategories: List<String>.unmodifiable(withheldSorted),
    );
  }

  /// Restores safe local tokens (`[PERSON_1]`, `[STORE_1]`) in [cloudReply].
  ///
  /// High-risk secret tokens (`[CARD_1]`, `[SSN_1]`, `[MED_ID_1]`, `[BANK_1]`)
  /// remain masked unless [allowAllTokens] is explicitly set to `true`.
  String rehydrate(
    String cloudReply,
    Map<String, String> rehydrationMap, {
    bool allowAllTokens = false,
  }) {
    var result = cloudReply;
    for (final entry in rehydrationMap.entries) {
      final token = entry.key;
      final inner = token.substring(1, token.length - 1);
      final sep = inner.lastIndexOf('_');
      final cat = sep == -1 ? inner : inner.substring(0, sep);
      if (allowAllTokens || rehydratableCategories.contains(cat)) {
        result = result.replaceAll(token, entry.value);
      }
    }
    return result;
  }

  /// Extracts a Path B JSON reply bounded by `---OH-JSON---` sentinels and
  /// re-hydrates safe local tokens.
  String? extractAndRehydrateShareReply(
    String clipboardText,
    Map<String, String> rehydrationMap, {
    bool allowAllTokens = false,
  }) {
    const startTag = '---OH-JSON---';
    const endTag = '---END-OH-JSON---';
    final start = clipboardText.indexOf(startTag);
    final end = clipboardText.indexOf(endTag);
    if (start == -1 || end == -1 || end <= start) return null;
    final body = clipboardText.substring(start + startTag.length, end).trim();
    return rehydrate(body, rehydrationMap, allowAllTokens: allowAllTokens);
  }

  static List<String> _sortedUniqueLongestFirst(Iterable<String> values) {
    final cleaned = <String>{};
    for (final value in values) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) cleaned.add(trimmed);
    }
    final list = cleaned.toList()..sort((a, b) => b.length.compareTo(a.length));
    return List<String>.unmodifiable(list);
  }

  static bool _luhnValid(String digits) {
    if (digits.length < 13 || digits.length > 19) return false;
    final uniqueChars = digits.split('').toSet();
    if (uniqueChars.length == 1) return false;
    var total = 0;
    for (var i = 0; i < digits.length; i++) {
      final code = digits.codeUnitAt(digits.length - 1 - i) - 48;
      if (code < 0 || code > 9) return false;
      var n = code;
      if (i.isOdd) {
        n *= 2;
        if (n > 9) n -= 9;
      }
      total += n;
    }
    return total % 10 == 0;
  }

  static String _maskPreview(String raw, String category) {
    final cleaned = raw.trim();
    if (cleaned.length <= 4) return '****';
    if (category == 'SSN' ||
        category == 'CARD' ||
        category == 'BANK' ||
        category == 'MED_ID') {
      return '***${cleaned.substring(cleaned.length - 4)}';
    }
    return '${cleaned.substring(0, 2)}***${cleaned.substring(cleaned.length - 2)}';
  }
}

/// Builds a Path B Share-Sheet Bridge packet for the user's existing Claude,
/// ChatGPT, or Gemini mobile app with JSON sentinel markers.
String buildShareSheetPacket({
  required String appName,
  required String taskInstruction,
  required ScrubResult scrubResult,
}) {
  return 'OpenHearth $appName Assist (PII scrubbed on-device).\n'
      'Task: $taskInstruction\n'
      'Keep placeholder tokens like [PERSON_1] or [STORE_1] unchanged.\n'
      'Return your final structured answer between ---OH-JSON--- and ---END-OH-JSON---.\n\n'
      'Payload:\n${scrubResult.scrubbedText}\n';
}
