/// Local multi-language Piper VITS voice hooks for Domovoi / `v0-models`.
///
/// Pure Dart descriptors so Trellis can resolve locally installed Piper VITS
/// voices per language (`en`, `ru`, `es`, `fr`, `de`) without coupling
/// `ml_runtime` to `dart:io` or modifying pinned catalog hashes.
library;

/// Descriptor for a local Piper VITS voice hosted in `v0-models` / Domovoi.
class PiperDomovoiVoice {
  final String id;
  final String lang;
  final String locale;
  final String modelFileName;
  final String configFileName;
  final String releaseTag;

  const PiperDomovoiVoice({
    required this.id,
    required this.lang,
    required this.locale,
    required this.modelFileName,
    required this.configFileName,
    this.releaseTag = 'v0-models',
  });

  /// Canonical file path relative to a Domovoi / Trellis models root.
  String modelRelativePath() => 'piper/$lang/$modelFileName';

  /// Canonical JSON config path relative to a Domovoi / Trellis models root.
  String configRelativePath() => 'piper/$lang/$configFileName';
}

/// Curated multi-language Piper VITS voices for offline Domovoi playback.
const List<PiperDomovoiVoice> domovoiPiperVoices = [
  PiperDomovoiVoice(
    id: 'piper-en-lessac',
    lang: 'en',
    locale: 'en_US',
    modelFileName: 'en_US-lessac-medium.onnx',
    configFileName: 'en_US-lessac-medium.onnx.json',
  ),
  PiperDomovoiVoice(
    id: 'piper-ru-denis',
    lang: 'ru',
    locale: 'ru_RU',
    modelFileName: 'ru_RU-denis-medium.onnx',
    configFileName: 'ru_RU-denis-medium.onnx.json',
  ),
  PiperDomovoiVoice(
    id: 'piper-es-davefx',
    lang: 'es',
    locale: 'es_ES',
    modelFileName: 'es_ES-davefx-medium.onnx',
    configFileName: 'es_ES-davefx-medium.onnx.json',
  ),
  PiperDomovoiVoice(
    id: 'piper-fr-upmc',
    lang: 'fr',
    locale: 'fr_FR',
    modelFileName: 'fr_FR-upmc-medium.onnx',
    configFileName: 'fr_FR-upmc-medium.onnx.json',
  ),
  PiperDomovoiVoice(
    id: 'piper-de-thorsten',
    lang: 'de',
    locale: 'de_DE',
    modelFileName: 'de_DE-thorsten-medium.onnx',
    configFileName: 'de_DE-thorsten-medium.onnx.json',
  ),
];

/// Returns the Piper VITS voice hook for [lang] (normalized to base ISO-639-1),
/// or null if no Piper voice is registered for that language.
PiperDomovoiVoice? domovoiPiperVoiceFor(String? lang) {
  if (lang == null || lang.trim().isEmpty) return null;
  final base = lang.trim().toLowerCase().split(RegExp(r'[-_]')).first;
  for (final v in domovoiPiperVoices) {
    if (v.lang == base) return v;
  }
  return null;
}

/// Checks whether a local models store (via [fileExists]) holds both the ONNX
/// model and JSON config for [lang]'s Piper VITS voice.
PiperDomovoiVoice? resolveInstalledPiperVoice(
  String? lang, {
  required bool Function(String relativePath) fileExists,
}) {
  final voice = domovoiPiperVoiceFor(lang);
  if (voice == null) return null;
  if (fileExists(voice.modelRelativePath()) &&
      fileExists(voice.configRelativePath())) {
    return voice;
  }
  return null;
}
