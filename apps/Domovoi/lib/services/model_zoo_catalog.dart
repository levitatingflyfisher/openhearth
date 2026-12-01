import 'dart:convert';

import 'package:flutter/services.dart';

/// Concrete downloadable weight file inside a [ModelZooEntry].
class ModelArtifactSpec {
  const ModelArtifactSpec({
    required this.file,
    required this.url,
    this.sha256,
    this.sizeBytes,
  });

  final String file;
  final String url;
  final String? sha256;
  final int? sizeBytes;

  factory ModelArtifactSpec.fromJson(Map<String, Object?> json) {
    final sha = json['sha256'] as String?;
    return ModelArtifactSpec(
      file: json['file'] as String? ?? '',
      url: json['url'] as String? ?? '',
      sha256: (sha != null && sha.isNotEmpty) ? sha : null,
      sizeBytes: (json['size_bytes'] as num?)?.toInt(),
    );
  }
}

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
    this.artifacts = const <ModelArtifactSpec>[],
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
  final List<ModelArtifactSpec> artifacts;

  /// Direct weight files required on disk for this model to be considered
  /// installed. Returns an empty list if the manifest entry points to a
  /// release index page rather than direct downloadable weight files.
  List<ModelArtifactSpec> get resolvedArtifacts {
    if (artifacts.isNotEmpty) return artifacts;
    final uri = Uri.tryParse(downloadUrl);
    if (uri == null || uri.pathSegments.isEmpty) {
      return const <ModelArtifactSpec>[];
    }
    final last = uri.pathSegments.last;
    const weightExtensions = ['.onnx', '.task', '.bin', '.gguf', '.tflite'];
    final hasWeightExt = weightExtensions.any(
      (ext) => last.toLowerCase().endsWith(ext),
    );
    if (!hasWeightExt) return const <ModelArtifactSpec>[];
    return <ModelArtifactSpec>[
      ModelArtifactSpec(
        file: last,
        url: downloadUrl,
        sha256: sha256,
        sizeBytes: sizeBytes,
      ),
    ];
  }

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
    final rawArtifacts =
        (json['artifacts'] as List<Object?>? ?? const <Object?>[])
            .whereType<Map<String, Object?>>()
            .map(ModelArtifactSpec.fromJson)
            .where((a) => a.file.isNotEmpty && a.url.isNotEmpty)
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
      artifacts: rawArtifacts,
    );
  }
}

/// Loader for the signed-checksum OpenHearth Model Zoo manifest (`v0-models`).
///
/// Single source of truth: loaded exclusively from the bundled
/// `assets/model_zoo_manifest.json` synced from `model-zoo/manifest.json`
/// (zero duplicated hardcoded Dart model tables).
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

  /// Loads the catalog from Flutter's bundled [AssetBundle].
  static Future<List<ModelZooEntry>> loadFromAssetBundle([
    AssetBundle? bundle,
  ]) async {
    final raw = await (bundle ?? rootBundle).loadString(bundledAssetPath);
    return parseManifestJson(raw);
  }
}
