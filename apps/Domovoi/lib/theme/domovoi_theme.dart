import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';

/// Canonical OpenHearth Domovoi theme wrapper using `openhearth_design`.
abstract final class DomovoiTheme {
  static ThemeData get light => OhTheme.light();

  static ThemeData get dark => OhTheme.hearthDark();
}
