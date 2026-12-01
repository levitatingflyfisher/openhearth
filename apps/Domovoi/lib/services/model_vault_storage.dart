import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:domovoi/domovoi.dart';

import 'model_zoo_catalog.dart';

/// Raised when a model download, SHA-256 verification, or vault write fails.
class ModelVaultException implements Exception {
  const ModelVaultException(this.message);
  final String message;

  @override
  String toString() => 'ModelVaultException: $message';
}

/// Real filesystem-backed model vault pointing at Android's `filesDir/models/`
/// (the directory served by `ModelVaultProvider` and inspected by
/// `DomovoiLocalService`).
class ModelVaultStorage {
  ModelVaultStorage({
    required this.resolveModelsDir,
    Dio? dio,
  }) : _dio = dio ?? Dio();

  final Future<Directory?> Function() resolveModelsDir;
  final Dio _dio;

  /// Returns `true` only if every required weight file for [entry] exists on
  /// disk, is non-empty, and matches its pinned SHA-256 digest (when specified).
  Future<bool> isModelVerifiedOnDisk(ModelZooEntry entry) async {
    final dir = await resolveModelsDir();
    if (dir == null || !dir.existsSync()) return false;

    final artifacts = entry.resolvedArtifacts;
    if (artifacts.isEmpty) {
      // Upstream entries without direct artifact files are only installed if
      // an explicitly named weight file exists on disk.
      final fallbackOnnx = File('${dir.path}${Platform.pathSeparator}${entry.id}.onnx');
      final fallbackTask = File('${dir.path}${Platform.pathSeparator}${entry.id}.task');
      return (fallbackOnnx.existsSync() && fallbackOnnx.lengthSync() > 0) ||
          (fallbackTask.existsSync() && fallbackTask.lengthSync() > 0);
    }

    for (final artifact in artifacts) {
      final target = File('${dir.path}${Platform.pathSeparator}${artifact.file}');
      if (!target.existsSync() || await target.length() <= 0) {
        return false;
      }
      if (artifact.sha256 != null) {
        final actual = await sha256File(target);
        if (actual.toLowerCase() != artifact.sha256!.toLowerCase()) {
          return false;
        }
      }
    }
    return true;
  }

  /// Scans all catalog entries against real files on disk.
  Future<Set<String>> scanInstalledModelIds(List<ModelZooEntry> catalog) async {
    final installed = <String>{};
    for (final entry in catalog) {
      if (await isModelVerifiedOnDisk(entry)) {
        installed.add(entry.id);
      }
    }
    return installed;
  }

  /// Downloads every artifact for [entry] via `domovoi`'s [resumableDownload],
  /// verifies SHA-256 inside `promote`, and atomically promotes to `models/`.
  Future<TransferOutcome> installModel(
    ModelZooEntry entry, {
    CancelToken? cancelToken,
    void Function(int received, int? total)? onProgress,
  }) async {
    final dir = await resolveModelsDir();
    if (dir == null) {
      throw const ModelVaultException(
        'On-device model vault directory is unavailable on this host.',
      );
    }
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }

    final artifacts = entry.resolvedArtifacts;
    if (artifacts.isEmpty) {
      throw ModelVaultException(
        'No direct downloadable weight artifact is published for ${entry.name}.',
      );
    }

    for (final artifact in artifacts) {
      if (!_isSafeFileName(artifact.file)) {
        throw ModelVaultException('Unsafe artifact filename: ${artifact.file}');
      }
      final finalFile = File('${dir.path}${Platform.pathSeparator}${artifact.file}');
      final partFile = File('${finalFile.path}.part');

      final outcome = await resumableDownload(
        dio: _dio,
        url: artifact.url,
        partFile: partFile,
        cancelToken: cancelToken,
        onProgress: onProgress,
        promote: () async {
          if (!partFile.existsSync() || await partFile.length() <= 0) {
            if (partFile.existsSync()) await partFile.delete();
            throw ModelVaultException(
              'Downloaded weight file ${artifact.file} is empty.',
            );
          }
          if (artifact.sha256 != null) {
            final actual = await sha256File(partFile);
            if (actual.toLowerCase() != artifact.sha256!.toLowerCase()) {
              await partFile.delete();
              throw ModelVaultException(
                'SHA-256 mismatch for ${artifact.file}: expected ${artifact.sha256}, got $actual.',
              );
            }
          }
          if (finalFile.existsSync()) {
            await finalFile.delete();
          }
          await partFile.rename(finalFile.path);
        },
      );
      if (outcome == TransferOutcome.cancelled) {
        return TransferOutcome.cancelled;
      }
    }
    return TransferOutcome.completed;
  }

  /// Removes all on-disk weight files and partial downloads for [entry].
  Future<void> removeModel(ModelZooEntry entry) async {
    final dir = await resolveModelsDir();
    if (dir == null || !dir.existsSync()) return;

    final fileNames = <String>{
      for (final art in entry.resolvedArtifacts) art.file,
      '${entry.id}.onnx',
      '${entry.id}.task',
    };
    for (final name in fileNames) {
      if (!_isSafeFileName(name)) continue;
      for (final suffix in const ['', '.part', '.part.validator']) {
        final f = File('${dir.path}${Platform.pathSeparator}$name$suffix');
        if (f.existsSync()) {
          await f.delete();
        }
      }
    }
  }

  static Future<String> sha256File(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  static bool _isSafeFileName(String name) {
    return name.isNotEmpty &&
        !name.contains('/') &&
        !name.contains('\\') &&
        !name.contains('..');
  }
}
