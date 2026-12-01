import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';

/// Canonical OpenHearth Tally theme wrapper using `openhearth_design`.
///
/// Uses the fleet's warm hearth terracotta and linen palette in light mode
/// and warm hearth-dark in dark mode, with zero local token hex retyping.
abstract final class TallyTheme {
  static ThemeData get light => OhTheme.light();

  static ThemeData get dark => OhTheme.hearthDark();
}
