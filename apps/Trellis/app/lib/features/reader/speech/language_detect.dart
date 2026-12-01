/// Lightweight, offline language detection and locale-matched voice selection
/// for multi-language Read Aloud.
library;

import '../../../services/device_services.dart' show SystemVoice;

final _cyrillicRe = RegExp(r'[\u0400-\u04FF]');
final _kanaRe = RegExp(r'[\u3040-\u30FF]');
final _hangulRe = RegExp(r'[\uAC00-\uD7AF]');
final _cjkRe = RegExp(r'[\u4E00-\u9FFF]');
final _arabicRe = RegExp(r'[\u0600-\u06FF]');
final _greekRe = RegExp(r'[\u0370-\u03FF]');
final _hebrewRe = RegExp(r'[\u0590-\u05FF]');
final _latinWordRe = RegExp(r"[\p{Script=Latin}’']+", unicode: true);

const Map<String, Set<String>> _stopwords = {
  'en': {
    'the', 'and', 'that', 'with', 'from', 'this', 'have', 'were', 'which',
    'their', 'would', 'about', 'there', 'because', 'through', 'between',
    'should', 'could', 'they', 'been', 'into', 'your', 'what', 'when',
  },
  'es': {
    'los', 'las', 'una', 'unos', 'unas', 'que', 'por', 'para', 'pero',
    'como', 'más', 'también', 'está', 'están', 'este', 'esta', 'estos',
    'entre', 'sobre', 'porque', 'cuando', 'donde', 'todo', 'todos', 'muy',
    'hola', 'buenos', 'gracias',
  },
  'fr': {
    'les', 'des', 'une', 'dans', 'pour', 'avec', 'mais', 'nous', 'vous',
    'sont', 'cette', 'comme', 'plus', 'aussi', 'tout', 'tous', 'très',
    'être', 'avoir', 'faire', 'chez', 'bonjour', 'merci', 'dont', 'où',
  },
  'de': {
    'der', 'die', 'das', 'und', 'ist', 'nicht', 'mit', 'auf', 'für', 'eine',
    'einem', 'einen', 'einer', 'sich', 'von', 'auch', 'werden', 'wird',
    'sind', 'oder', 'aber', 'nach', 'über', 'durch', 'wenn', 'wie', 'wir',
  },
  'it': {
    'che', 'della', 'degli', 'delle', 'nella', 'nelle', 'sono', 'anche',
    'questo', 'questa', 'questi', 'perché', 'come', 'tutto', 'tutti',
    'essere', 'stato', 'molto', 'senza', 'dopo', 'prima', 'ciao', 'grazie',
  },
  'pt': {
    'não', 'para', 'uma', 'umas', 'uns', 'dos', 'das', 'mais', 'também',
    'está', 'estão', 'são', 'como', 'muito', 'pelo', 'pela', 'isso',
    'este', 'esta', 'entre', 'depois', 'ainda', 'obrigado', 'você',
  },
  'nl': {
    'het', 'een', 'van', 'dat', 'niet', 'met', 'voor', 'maar', 'ook',
    'zijn', 'wordt', 'door', 'naar', 'deze', 'heeft', 'meer', 'onder',
    'tegen', 'geen', 'welke',
  },
};

/// Detects the primary ISO-639-1 language tag (`en`, `ru`, `es`, `fr`, `de`,
/// `it`, `pt`, `nl`, `zh`, `ja`, `ko`, `ar`, `el`, `he`) from [text], or null
/// when the text is too short or ambiguous to decide reliably.
String? detectTextLanguage(String text) {
  final sample = text.length > 2000 ? text.substring(0, 2000) : text;
  final trimmed = sample.trim();
  if (trimmed.isEmpty) return null;

  final cyrillic = _cyrillicRe.allMatches(trimmed).length;
  final kana = _kanaRe.allMatches(trimmed).length;
  final hangul = _hangulRe.allMatches(trimmed).length;
  final cjk = _cjkRe.allMatches(trimmed).length;
  final arabic = _arabicRe.allMatches(trimmed).length;
  final greek = _greekRe.allMatches(trimmed).length;
  final hebrew = _hebrewRe.allMatches(trimmed).length;

  final nonLatinTotal =
      cyrillic + kana + hangul + cjk + arabic + greek + hebrew;
  if (nonLatinTotal >= 2) {
    if (kana >= 2) return 'ja';
    if (hangul >= 2) return 'ko';
    if (cyrillic >= 2 && cyrillic >= cjk) return 'ru';
    if (cjk >= 2) return 'zh';
    if (arabic >= 2) return 'ar';
    if (greek >= 2) return 'el';
    if (hebrew >= 2) return 'he';
  }

  final scores = <String, int>{};
  // High-signal script diacritics for Latin languages.
  if (trimmed.contains('¿') || trimmed.contains('¡') || trimmed.contains('ñ')) {
    scores['es'] = (scores['es'] ?? 0) + 3;
  }
  if (trimmed.contains('ß') ||
      trimmed.contains('ä') ||
      trimmed.contains('ö') ||
      trimmed.contains('ü')) {
    scores['de'] = (scores['de'] ?? 0) + 2;
  }
  if (trimmed.contains('œ') || trimmed.contains('ê') || trimmed.contains('ç')) {
    scores['fr'] = (scores['fr'] ?? 0) + 1;
  }
  if (trimmed.contains('ã') || trimmed.contains('õ')) {
    scores['pt'] = (scores['pt'] ?? 0) + 3;
  }

  final words = [
    for (final m in _latinWordRe.allMatches(trimmed.toLowerCase()))
      m.group(0)!.replaceAll('’', "'"),
  ];
  for (final w in words) {
    for (final entry in _stopwords.entries) {
      if (entry.value.contains(w)) {
        scores[entry.key] = (scores[entry.key] ?? 0) + 2;
      }
    }
  }

  if (scores.isEmpty) return null;
  final ranked = scores.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final top = ranked.first;
  final secondScore = ranked.length > 1 ? ranked[1].value : 0;
  if (top.value >= 2 && top.value > secondScore) {
    return top.key;
  }
  return null;
}

/// Picks the best installed system voice for [lang], preferring an explicit
/// user pick in [choices], otherwise an offline local voice matching [lang].
SystemVoice? selectBestVoiceForLanguage(
  String lang,
  List<SystemVoice>? installed, {
  Map<String, String> choices = const {},
}) {
  if (installed == null || installed.isEmpty) return null;
  final base = lang.toLowerCase().split(RegExp(r'[-_]')).first;
  final matches = installed.where((v) => v.lang == base).toList();
  if (matches.isEmpty) return null;

  final picked = choices[base];
  if (picked != null && picked.startsWith('system:')) {
    final name = picked.substring('system:'.length);
    for (final v in matches) {
      if (v.name == name) return v;
    }
  }

  matches.sort((a, b) {
    if (a.needsInternet != b.needsInternet) {
      return a.needsInternet ? 1 : -1;
    }
    final byLocale = a.locale.compareTo(b.locale);
    if (byLocale != 0) return byLocale;
    return a.name.compareTo(b.name);
  });
  return matches.first;
}
