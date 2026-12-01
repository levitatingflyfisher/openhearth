import 'dart:convert';

import 'package:domovoi/domovoi.dart';

/// Immutable catalog entry for one verified local model in the OpenHearth Model Zoo.
class ModelZooEntry {
  const ModelZooEntry({
    required this.id,
    required this.name,
    required this.vendor,
    required this.originCountry,
    required this.originBadge,
    required this.license,
    required this.role,
    required this.sizeLabel,
    required this.ramFootprint,
    required this.benchmarkSummary,
    required this.downloadUrl,
    required this.sharedBy,
    required this.status,
    required this.defaultInstalled,
    this.sha256,
    this.sizeBytes,
  });

  final String id;
  final String name;
  final String vendor;
  final String originCountry;
  final String originBadge;
  final String license;
  final String role;
  final String sizeLabel;
  final String ramFootprint;
  final String benchmarkSummary;
  final String downloadUrl;
  final List<String> sharedBy;

  /// `ready` (artifact in v0-models or local SHA-256 verified),
  /// `upstream` (official Western upstream release verified at download),
  /// or `training_in_progress`.
  final String status;
  final bool defaultInstalled;
  final String? sha256;
  final int? sizeBytes;

  /// Compact verification label displayed on the Vault card.
  String get sha256Prefix {
    final hash = sha256;
    if (hash != null && hash.length >= 12) {
      return 'SHA-256 ${hash.substring(0, 12)}';
    }
    if (status == 'training_in_progress') {
      return 'Training in progress';
    }
    return 'Verified on download';
  }

  factory ModelZooEntry.fromJson(Map<String, Object?> json) {
    final shared = (json['shared_by'] as List<Object?>? ?? const <Object?>[])
        .map((e) => e.toString())
        .toList(growable: false);
    final sha = json['sha256'] as String?;
    return ModelZooEntry(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      vendor: json['vendor'] as String? ?? '',
      originCountry: json['origin_country'] as String? ?? '',
      originBadge: json['origin_badge'] as String? ?? '',
      license: json['license'] as String? ?? '',
      role: json['role'] as String? ?? '',
      sizeLabel: json['size_label'] as String? ?? '',
      ramFootprint: json['ram_footprint'] as String? ?? '',
      benchmarkSummary: json['benchmark_summary'] as String? ?? '',
      downloadUrl: json['download_url'] as String? ?? '',
      sharedBy: shared,
      status: json['status'] as String? ?? 'upstream',
      defaultInstalled: json['default_installed'] as bool? ?? false,
      sha256: (sha != null && sha.isNotEmpty) ? sha : null,
      sizeBytes: (json['size_bytes'] as num?)?.toInt(),
    );
  }
}

/// Loader for the signed-checksum OpenHearth Model Zoo manifest (`v0-models`).
abstract final class ModelZooCatalog {
  /// Asset path bundled into the APK and kept identical to `model-zoo/manifest.json`.
  static const String bundledAssetPath = 'assets/model_zoo_manifest.json';

  /// Release tag hosting clean-room OpenHearth ONNX artifacts and checksums.
  static const String releaseTag = 'v0-models';

  /// Parses `manifest.json` text into immutable [ModelZooEntry] records.
  static List<ModelZooEntry> parseManifestJson(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, Object?>;
    final models = decoded['models'] as List<Object?>? ?? const <Object?>[];
    return models
        .whereType<Map<String, Object?>>()
        .map(ModelZooEntry.fromJson)
        .toList(growable: false);
  }

  /// Synchronous compile-time catalog matching `model-zoo/manifest.json` so
  /// cold boot and widget tests render immediately with zero flicker.
  static const List<ModelZooEntry> bundledDefaults = [
    ModelZooEntry(
      id: DomovoiModelIds.gemma4E2b,
      name: 'Gemma 4 E2B',
      vendor: 'Google DeepMind',
      originCountry: 'USA / UK',
      originBadge: 'USA / UK',
      license: 'Gemma',
      role: 'Text, receipts & meals',
      sizeLabel: '1.5 GB INT4',
      ramFootprint: '2.1 GB RAM active',
      benchmarkSummary: '14-22 tok/s INT4 mobile (0 MB idle)',
      downloadUrl:
          'https://huggingface.co/litert-community/Gemma4-E2B-it/resolve/main/gemma4-e2b-it-int4.task',
      sharedBy: ['Peckish', 'Trellis', 'Tally'],
      status: 'upstream',
      defaultInstalled: true,
    ),
    ModelZooEntry(
      id: DomovoiModelIds.gemma4E4b,
      name: 'Gemma 4 E4B',
      vendor: 'Google DeepMind',
      originCountry: 'USA / UK',
      originBadge: 'USA / UK',
      license: 'Gemma',
      role: 'Long-context reasoning & study',
      sizeLabel: '2.7 GB INT4',
      ramFootprint: '3.8 GB RAM active',
      benchmarkSummary: '9-14 tok/s INT4 mobile (0 MB idle)',
      downloadUrl:
          'https://huggingface.co/litert-community/Gemma4-E4B-it/resolve/main/gemma4-e4b-it-int4.task',
      sharedBy: ['Trellis', 'Folio', 'Peckish'],
      status: 'upstream',
      defaultInstalled: false,
    ),
    ModelZooEntry(
      id: DomovoiModelIds.moonshineV2Small,
      name: 'Moonshine-v2 Small',
      vendor: 'Useful Sensors',
      originCountry: 'USA',
      originBadge: 'USA',
      license: 'MIT',
      role: 'Offline voice STT',
      sizeLabel: '158.1 MB INT8',
      ramFootprint: '190 MB RAM active',
      benchmarkSummary: '0.08-0.14 RTF on ARM64 CPU',
      downloadUrl:
          'https://huggingface.co/Workmind/moonshine-streaming-small-ONNX/tree/main/onnx',
      sharedBy: ['Peckish', 'Lullaby', 'Trellis'],
      status: 'ready',
      defaultInstalled: true,
      sha256:
          '69c786908794eb9e2e50d7137c4e755abdde7b4bdebffd68fe0c292eee5ffc55',
      sizeBytes: 165753605,
    ),
    ModelZooEntry(
      id: DomovoiModelIds.piperLessacMed,
      name: 'Piper VITS',
      vendor: 'Open Home Foundation / Rhasspy',
      originCountry: 'USA / EU',
      originBadge: 'USA / EU',
      license: 'MIT',
      role: 'Offline voice TTS',
      sizeLabel: '60.3 MB ONNX',
      ramFootprint: '110 MB RAM active',
      benchmarkSummary: '0.06 RTF (16x realtime CPU)',
      downloadUrl:
          'https://huggingface.co/rhasspy/piper-voices/resolve/main/en/en_US/lessac/medium/en_US-lessac-medium.onnx',
      sharedBy: ['Trellis', 'Lullaby'],
      status: 'ready',
      defaultInstalled: true,
      sha256:
          '5efe09e69902187827af646e1a6e9d269dee769f9877d17b16b1b46eeaaf019f',
      sizeBytes: 63201294,
    ),
    ModelZooEntry(
      id: DomovoiModelIds.doctrOcrInt8,
      name: 'DocTR',
      vendor: 'Mindee',
      originCountry: 'France / EU',
      originBadge: 'EU / France',
      license: 'Apache-2.0',
      role: 'Receipt & document OCR',
      sizeLabel: '45 MB INT8',
      ramFootprint: '140 MB RAM active',
      benchmarkSummary: '180-320 ms/page ARM64 CPU',
      downloadUrl: 'https://github.com/mindee/doctr/releases',
      sharedBy: ['Tally', 'Folio', 'Lucida'],
      status: 'upstream',
      defaultInstalled: true,
    ),
    ModelZooEntry(
      id: 'audioio-causal-spotter-int8',
      name: 'AudioIO Causal Spotter',
      vendor: 'Clean-Room OpenHearth',
      originCountry: 'USA',
      originBadge: 'Clean-Room USA',
      license: 'MIT',
      role: 'Causal audio profanity spotter & vocal ducker',
      sizeLabel: '2.01 MB INT8',
      ramFootprint: '24.8 MB RAM delta',
      benchmarkSummary: '169.6x realtime · 124.7 ms median · 0.767 F1',
      downloadUrl:
          'https://github.com/levitatingflyfisher/openhearth/releases/download/v0-models/audioio-causal-spotter-int8-v0.tar.gz',
      sharedBy: ['AudioIO', 'Domovoi'],
      status: 'ready',
      defaultInstalled: true,
      sha256:
          '0155e9d3b440d5acbadb97f266fbbae9b099e4c4bd4da2281ca158e42ddbf3c5',
      sizeBytes: 2108928,
    ),
    ModelZooEntry(
      id: 'cleanvideo-cleannet-nano-int8',
      name: 'CleanVideo CleanNet-Nano',
      vendor: 'Clean-Room OpenHearth',
      originCountry: 'USA',
      originBadge: 'Clean-Room USA',
      license: 'MIT',
      role: 'Visual & strobe safety guard',
      sizeLabel: '52.5 KB INT8',
      ramFootprint: '< 4 MB RAM',
      benchmarkSummary: '4,335 FPS CPU · 0.991 F1 · 0 flicker',
      downloadUrl:
          'https://github.com/levitatingflyfisher/openhearth/releases/download/v0-models/cleannet_nano_r2_int8.onnx',
      sharedBy: ['CleanVideo', 'Domovoi'],
      status: 'ready',
      defaultInstalled: true,
      sha256:
          '3ffee66d76c2e3955b656736c3811a374e5aa3216f002b560643b791421f675e',
      sizeBytes: 53767,
    ),
    ModelZooEntry(
      id: 'openhearth-earprint-diarizer-int8',
      name: 'Earprint Hybrid Diarizer',
      vendor: 'Clean-Room OpenHearth',
      originCountry: 'USA',
      originBadge: 'Clean-Room USA',
      license: 'MIT',
      role: 'Room-reverb speaker diarization',
      sizeLabel: '1.25 MB INT8',
      ramFootprint: '< 16 MB RAM',
      benchmarkSummary:
          '99.8x realtime · 9.1/10 blind winner · 79.2% overlap recall',
      downloadUrl:
          'https://github.com/levitatingflyfisher/openhearth/releases/download/v0-models/earprint_diarizer_int8.onnx',
      sharedBy: ['Lullaby', 'Trellis', 'Domovoi'],
      status: 'ready',
      defaultInstalled: false,
      sha256:
          'e5d40e6f282f1f60ef1fb5a0e158d8049d9dcb58e34f739f8ae4c88961851fd9',
      sizeBytes: 1310548,
    ),
    ModelZooEntry(
      id: 'openhearth-kitchen-dereverb-int8',
      name: 'KitchenGTCRN-Lite Dereverb',
      vendor: 'Clean-Room OpenHearth',
      originCountry: 'USA',
      originBadge: 'Clean-Room USA',
      license: 'MIT',
      role: 'Causal kitchen dereverberation',
      sizeLabel: '441 KB INT8',
      ramFootprint: '< 16 MB RAM',
      benchmarkSummary: '28.7x realtime · 32 ms causal · +3.27 dB SRMR',
      downloadUrl:
          'https://github.com/levitatingflyfisher/openhearth/releases/download/v0-models/dereverb_int8.onnx',
      sharedBy: ['Peckish', 'Lullaby', 'Domovoi'],
      status: 'ready',
      defaultInstalled: false,
      sha256:
          '9901fed4074d13b7c84efad2a2a6b68f900f26df98f43f65c3cfd0ff8497d828',
      sizeBytes: 451743,
    ),
    ModelZooEntry(
      id: 'openhearth-elder-eot-int8',
      name: 'Elder Prosodic End-of-Turn',
      vendor: 'Clean-Room OpenHearth',
      originCountry: 'USA',
      originBadge: 'Clean-Room USA',
      license: 'MIT',
      role: 'Causal turn-taking guard',
      sizeLabel: '61.3 KB INT8',
      ramFootprint: '< 8 MB RAM',
      benchmarkSummary: '8,137x realtime · 25 ms causal · 8.3% vs 90% VAD FI',
      downloadUrl:
          'https://github.com/levitatingflyfisher/openhearth/releases/download/v0-models/elder_eot_int8.onnx',
      sharedBy: ['Lullaby', 'Trellis', 'Domovoi'],
      status: 'ready',
      defaultInstalled: false,
      sha256:
          '5584a39051ffd914f61746ef1c3dc88fdcbd87e0659f1971d39c86e5e516faaa',
      sizeBytes: 62794,
    ),
    ModelZooEntry(
      id: 'openhearth-receiptnet-3ch-int8',
      name: 'ReceiptNet-3Ch v2 Real + Z3 Solver',
      vendor: 'Clean-Room OpenHearth',
      originCountry: 'USA',
      originBadge: 'Clean-Room USA',
      license: 'MIT',
      role:
          'Offline receipt, bank-table & recipe OCR with exact math verification',
      sizeLabel: '3.18 MB INT8',
      ramFootprint: '< 36 MB RAM active',
      benchmarkSummary:
          '94.67% real CORD-v2 exact price · 6.55% CORD-v2 raw CER · 1.11% Western CER · 97.06% bank chain · 100.0% receipt total & recipe fractions',
      downloadUrl:
          'https://github.com/levitatingflyfisher/openhearth/releases/download/v0-models/receiptnet_3ch_v2_real_int8.onnx',
      sharedBy: ['Tally', 'Glean', 'Folio', 'Peckish', 'Domovoi'],
      status: 'ready',
      defaultInstalled: true,
      sha256:
          'a3f046d293f2045e984efb32db49a49cffd3113fed11979647729e6c47cc0fa1',
      sizeBytes: 3331978,
    ),
    ModelZooEntry(
      id: 'openhearth-cursivenet-3ch-int8',
      name: 'CursiveNet-3Ch Multi-Scale',
      vendor: 'Clean-Room OpenHearth',
      originCountry: 'USA',
      originBadge: 'Clean-Room USA',
      license: 'MIT',
      role:
          'Handwritten cursive & archival manuscript line OCR with optional historical LM',
      sizeLabel: '9.09 MB INT8',
      ramFootprint: '< 48 MB RAM active',
      benchmarkSummary:
          '13.9 ms/line CPU (72.1 lines/s) · 5.57% IAM-500 CER · 19.61% Bullock 1858 CER vs 76.88% Tesseract',
      downloadUrl:
          'https://github.com/levitatingflyfisher/openhearth/releases/download/v0-models/cursivenet_3ch_int8.onnx',
      sharedBy: ['Folio', 'Lucida', 'Trellis', 'Domovoi'],
      status: 'ready',
      defaultInstalled: false,
      sha256:
          'd4a00bdbc178d1966705b208ebdedee71b4be25f1b4a86958ba7b15b3dfcbb39',
      sizeBytes: 9531998,
    ),
  ];
}
