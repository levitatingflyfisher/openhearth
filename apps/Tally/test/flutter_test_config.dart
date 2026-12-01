import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Loads bundled design-system fonts (Lora/Nunito) and SDK Material fonts
/// for widget and layout tests.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await _loadAppBundledFonts();
  await _loadSdkFonts();
  return testMain();
}

Future<void> _loadAppBundledFonts() async {
  final List<dynamic> families;
  try {
    final String manifest = await rootBundle.loadString('FontManifest.json');
    families = json.decode(manifest) as List<dynamic>;
  } catch (_) {
    return;
  }
  for (final dynamic entry in families) {
    try {
      final Map<String, dynamic> e = entry as Map<String, dynamic>;
      final String? family = e['family'] as String?;
      final List<dynamic>? fonts = e['fonts'] as List<dynamic>?;
      if (family == null || fonts == null) continue;
      final FontLoader loader = FontLoader(family);
      for (final dynamic f in fonts) {
        final String? asset = (f as Map<String, dynamic>)['asset'] as String?;
        if (asset != null) loader.addFont(rootBundle.load(asset));
      }
      await loader.load();
    } catch (e) {
      // ignore: avoid_print
      print('flutter_test_config: skipped font family: $e');
    }
  }
}

Future<void> _loadSdkFonts() async {
  final Directory? fontsDir = _materialFontsDir();
  if (fontsDir == null) return;

  ByteData? read(String name) {
    final File f = File('${fontsDir.path}/$name');
    if (!f.existsSync()) return null;
    return ByteData.view(Uint8List.fromList(f.readAsBytesSync()).buffer);
  }

  Future<void> load(String family, List<String> files) async {
    final FontLoader loader = FontLoader(family);
    bool any = false;
    for (final String file in files) {
      final ByteData? data = read(file);
      if (data != null) {
        loader.addFont(Future<ByteData>.value(data));
        any = true;
      }
    }
    if (any) await loader.load();
  }

  await load('Roboto', <String>[
    'Roboto-Regular.ttf',
    'Roboto-Medium.ttf',
    'Roboto-Bold.ttf',
    'Roboto-Light.ttf',
  ]);
  await load('MaterialIcons', <String>['MaterialIcons-Regular.otf']);
}

Directory? _materialFontsDir() {
  final List<String> candidates = <String>[];
  final String? root = Platform.environment['FLUTTER_ROOT'];
  if (root != null && root.isNotEmpty) {
    candidates.add('$root/bin/cache/artifacts/material_fonts');
  }
  try {
    final Directory cache =
        File(Platform.resolvedExecutable).parent.parent.parent;
    candidates.add('${cache.path}/artifacts/material_fonts');
  } catch (_) {}
  for (final String c in candidates) {
    final Directory d = Directory(c);
    if (d.existsSync()) return d;
  }
  return null;
}
