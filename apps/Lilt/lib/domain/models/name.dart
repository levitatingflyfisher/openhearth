enum NameGender { male, female, neutral }

class Name {
  final String id;
  final String display;
  final NameGender gender;
  final List<String> variants;
  final bool isCustom;

  const Name({
    required this.id,
    required this.display,
    required this.gender,
    this.variants = const [],
    this.isCustom = false,
  });

  static NameGender genderFromCode(String code) => switch (code) {
        'm' => NameGender.male,
        'f' => NameGender.female,
        _ => NameGender.neutral,
      };

  static String genderToCode(NameGender gender) => switch (gender) {
        NameGender.male => 'm',
        NameGender.female => 'f',
        NameGender.neutral => 'n',
      };

  /// Synthesizes a readable fallback [Name] from an ID such as "mary-kate-f"
  /// when a persisted reference points at a retired or missing catalog entry.
  static Name fallbackFromId(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) {
      return const Name(
        id: '',
        display: 'Unknown',
        gender: NameGender.neutral,
      );
    }
    var rawName = trimmed;
    var gender = NameGender.neutral;
    final lastDash = trimmed.lastIndexOf('-');
    if (lastDash > 0 && lastDash < trimmed.length - 1) {
      final suffix = trimmed.substring(lastDash + 1);
      if (suffix == 'm' || suffix == 'f' || suffix == 'n') {
        gender = genderFromCode(suffix);
        rawName = trimmed.substring(0, lastDash);
      }
    }
    final display = rawName
        .split('-')
        .map((part) => part.isEmpty
            ? ''
            : '${part[0].toUpperCase()}${part.substring(1)}')
        .join('-');
    return Name(
      id: id,
      display: display.isEmpty ? trimmed : display,
      gender: gender,
    );
  }
}
