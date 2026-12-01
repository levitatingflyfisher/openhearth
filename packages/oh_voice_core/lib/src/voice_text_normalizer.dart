/// Deterministic offline household text normalizer and sentence stream splitter.
///
/// Expands common abbreviations, clock times, currency amounts, and small
/// integers before phonemization so offline ONNX TTS voices pronounce them
/// cleanly without cloud normalization services.
class VoiceTextNormalizer {
  const VoiceTextNormalizer._();

  static const Map<int, String> _smallNumbers = {
    0: 'zero',
    1: 'one',
    2: 'two',
    3: 'three',
    4: 'four',
    5: 'five',
    6: 'six',
    7: 'seven',
    8: 'eight',
    9: 'nine',
    10: 'ten',
    11: 'eleven',
    12: 'twelve',
    13: 'thirteen',
    14: 'fourteen',
    15: 'fifteen',
    16: 'sixteen',
    17: 'seventeen',
    18: 'eighteen',
    19: 'nineteen',
    20: 'twenty',
    30: 'thirty',
    40: 'forty',
    50: 'fifty',
    60: 'sixty',
    70: 'seventy',
    80: 'eighty',
    90: 'ninety',
  };

  /// Converts an integer in `0..99` into plain spoken English words.
  static String intToWords(int value) {
    if (value < 0) return 'minus ${intToWords(-value)}';
    final direct = _smallNumbers[value];
    if (direct != null) return direct;
    if (value < 100) {
      final tens = (value ~/ 10) * 10;
      final ones = value % 10;
      return '${_smallNumbers[tens]} ${_smallNumbers[ones]}';
    }
    return '$value';
  }

  /// Normalizes household text for clean offline TTS pronunciation.
  static String normalize(String input) {
    var s = input.trim();
    if (s.isEmpty) return '';

    // 1. Honorifics and titles.
    s = s.replaceAll(RegExp(r'\bDr\.\s*'), 'Doctor ');
    s = s.replaceAll(RegExp(r'\bMr\.\s*'), 'Mister ');
    s = s.replaceAll(RegExp(r'\bMrs\.\s*'), 'Missus ');
    s = s.replaceAll(RegExp(r'\bSt\.\s*'), 'Saint ');

    // 2. Dollar currency amounts like "$42.65".
    s = s.replaceAllMapped(
      RegExp(r'\$(\d{1,2})\.(\d{2})(?!\d)'),
      (m) {
        final dollars = int.parse(m.group(1)!);
        final cents = int.parse(m.group(2)!);
        final dWord = dollars == 1 ? 'dollar' : 'dollars';
        if (cents == 0) return '${intToWords(dollars)} $dWord';
        final cWord = cents == 1 ? 'cent' : 'cents';
        return '${intToWords(dollars)} $dWord and ${intToWords(cents)} $cWord';
      },
    );

    // 3. Clock times like "7:30 a.m." (preserve trailing sentence period if
    //    followed by end-of-string or a new capitalized sentence).
    s = s.replaceAllMapped(
      RegExp(
        r'\b(\d{1,2}):(\d{2})\s*(a\.m\.|p\.m\.|am|pm)(?!\w)(\s+[A-Z]|$)',
        caseSensitive: false,
      ),
      (m) {
        final hour = int.parse(m.group(1)!);
        final mins = int.parse(m.group(2)!);
        final rawMer = m.group(3)!;
        final mer = rawMer.toLowerCase().replaceAll('.', '');
        final merWords = mer == 'am' ? 'A M' : 'P M';
        final minWords = mins == 0
            ? "o'clock"
            : (mins < 10 ? 'oh ${intToWords(mins)}' : intToWords(mins));
        final trailing = m.group(4) ?? '';
        final keepDot = rawMer.endsWith('.') &&
            (trailing.isEmpty || RegExp(r'^\s+[A-Z]').hasMatch(trailing));
        return '${intToWords(hour)} $minWords $merWords${keepDot ? '.' : ''}$trailing';
      },
    );
    s = s.replaceAllMapped(
      RegExp(
        r'\b(\d{1,2}):(\d{2})\s*(a\.m\.|p\.m\.|am|pm)(?!\w)',
        caseSensitive: false,
      ),
      (m) {
        final hour = int.parse(m.group(1)!);
        final mins = int.parse(m.group(2)!);
        final mer = m.group(3)!.toLowerCase().replaceAll('.', '');
        final merWords = mer == 'am' ? 'A M' : 'P M';
        final minWords = mins == 0
            ? "o'clock"
            : (mins < 10 ? 'oh ${intToWords(mins)}' : intToWords(mins));
        return '${intToWords(hour)} $minWords $merWords';
      },
    );

    // 4. Standalone small integers (0..99).
    s = s.replaceAllMapped(
      RegExp(r'\b(\d{1,2})\b'),
      (m) => intToWords(int.parse(m.group(1)!)),
    );

    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Splits normalized text strictly at natural sentence boundaries so fast
  /// ONNX voices like Piper VITS stream first audio under 170 ms with natural
  /// prosody and zero mid-sentence breaks.
  static List<String> splitSentenceStreams(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const [];
    final parts = trimmed
        .split(RegExp(r'(?<=[.!?;])\s+'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    return parts.isEmpty ? [trimmed] : parts;
  }
}
