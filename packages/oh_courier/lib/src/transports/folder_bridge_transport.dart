import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../canonical_json.dart';
import '../range_reconciler.dart';
import 'courier_transport.dart';

/// Universal encrypted dumb-folder drop-box transport.
///
/// Works over any mounted directory: USB sticks, Syncthing folders, Android
/// Storage Access Framework exports, or OpenHearth Stove `rclone` mounts
/// (unlocking 70+ S3, WebDAV, Backblaze B2, and NAS backends) with ZERO
/// network sockets and ZERO `android.permission.INTERNET` requirement.
class FolderBridgeTransport implements CourierTransport {
  FolderBridgeTransport({required this.rootDirectory, this.label});

  final Directory rootDirectory;
  final String? label;

  static final _sha256 = Sha256();
  final StreamController<CourierWatchEvent> _events =
      StreamController<CourierWatchEvent>.broadcast();

  @override
  String get id => 'folder-bridge';

  @override
  String get displayName => label ?? 'Folder Bridge (${rootDirectory.path})';

  @override
  bool get supportsOfflineGhostMode => true;

  Directory _namespaceDir(String namespace) {
    final safeNs = _encodeSafeName(namespace);
    return Directory('${rootDirectory.path}${Platform.pathSeparator}$safeNs');
  }

  File _objectFile(Directory nsDir, String key) =>
      File('${nsDir.path}${Platform.pathSeparator}${_encodeSafeName(key)}.ohbin');

  File _metaFile(Directory nsDir, String key) => File(
    '${nsDir.path}${Platform.pathSeparator}${_encodeSafeName(key)}.meta.json',
  );

  @override
  Future<CourierPutResult> put(String namespace, CourierObject object) async {
    final nsDir = _namespaceDir(namespace);
    await nsDir.create(recursive: true);

    final digest = bytesToHex((await _sha256.hash(object.bytes)).bytes);
    final dataFile = _objectFile(nsDir, object.key);
    final metaFile = _metaFile(nsDir, object.key);

    var dedupHit = false;
    if (await metaFile.exists() && await dataFile.exists()) {
      try {
        final existingMeta =
            jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
        if (existingMeta['sha256'] == digest) {
          dedupHit = true;
        }
      } catch (_) {
        // Rewrite corrupted sidecar atomically below.
      }
    }

    if (!dedupHit) {
      final tmpData = File('${dataFile.path}.tmp');
      await tmpData.writeAsBytes(object.bytes, flush: true);
      await tmpData.rename(dataFile.path);

      final tmpMeta = File('${metaFile.path}.tmp');
      final metaJson = jsonEncode({
        'v': 1,
        'key': object.key,
        'sort_key': object.sortKey,
        'sha256': digest,
        'size_bytes': object.bytes.length,
        'content_type': object.contentType,
        'created_at_ms': object.createdAtMs,
        'metadata': object.metadata,
      });
      await tmpMeta.writeAsString(metaJson, flush: true);
      await tmpMeta.rename(metaFile.path);
    }

    if (!_events.isClosed) {
      _events.add(
        CourierWatchEvent(
          kind: CourierWatchEventKind.put,
          namespace: namespace,
          key: object.key,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          sha256Hex: digest,
        ),
      );
    }

    return CourierPutResult(
      key: object.key,
      sha256Hex: digest,
      bytesWritten: object.bytes.length,
      dedupHit: dedupHit,
      transportId: id,
    );
  }

  @override
  Future<CourierObject?> get(String namespace, String key) async {
    final nsDir = _namespaceDir(namespace);
    final dataFile = _objectFile(nsDir, key);
    if (!await dataFile.exists()) return null;

    final bytes = Uint8List.fromList(await dataFile.readAsBytes());
    final actualSha = bytesToHex((await _sha256.hash(bytes)).bytes);
    final metaFile = _metaFile(nsDir, key);

    String sortKey = key;
    String contentType = 'application/octet-stream';
    int createdAtMs = 0;
    Map<String, String> metadata = const {};

    if (await metaFile.exists()) {
      final meta =
          jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
      final expectedSha = meta['sha256'] as String?;
      if (expectedSha != null && expectedSha != actualSha) {
        throw StateError(
          'FolderBridge integrity check failed for $key ($actualSha != $expectedSha)',
        );
      }
      sortKey = meta['sort_key'] as String? ?? key;
      contentType = meta['content_type'] as String? ?? contentType;
      createdAtMs = (meta['created_at_ms'] as num?)?.toInt() ?? 0;
      final rawMeta = meta['metadata'];
      if (rawMeta is Map) {
        metadata = rawMeta.map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        );
      }
    }

    return CourierObject(
      key: key,
      sortKey: sortKey,
      bytes: bytes,
      sha256Hex: actualSha,
      contentType: contentType,
      createdAtMs: createdAtMs,
      metadata: metadata,
    );
  }

  @override
  Future<CourierRangeListing> listRange(
    String namespace, {
    String lower = '',
    String upper = '~',
    int? limit,
  }) async {
    final nsDir = _namespaceDir(namespace);
    if (!await nsDir.exists()) {
      return CourierRangeListing(
        lower: lower,
        upper: upper,
        keys: const [],
        xorFingerprintHex: await RangeReconciler.xorFingerprint(const []),
      );
    }

    final keys = <String>[];
    await for (final entity in nsDir.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.meta.json')) continue;
      try {
        final meta =
            jsonDecode(await entity.readAsString()) as Map<String, dynamic>;
        final key = meta['key'] as String?;
        if (key == null) continue;
        if (key.compareTo(lower) >= 0 && key.compareTo(upper) <= 0) {
          keys.add(key);
        }
      } catch (_) {
        // Skip partial or unrelated files written by external folder syncers.
      }
    }

    keys.sort();
    var truncated = false;
    var slice = keys;
    if (limit != null && keys.length > limit) {
      slice = keys.sublist(0, limit);
      truncated = true;
    }
    final xorHex = await RangeReconciler.xorFingerprint(slice);
    return CourierRangeListing(
      lower: lower,
      upper: upper,
      keys: slice,
      xorFingerprintHex: xorHex,
      truncated: truncated,
    );
  }

  @override
  Stream<CourierWatchEvent> watch(String namespace) {
    final nsDir = _namespaceDir(namespace);
    late StreamController<CourierWatchEvent> controller;
    StreamSubscription<CourierWatchEvent>? memSub;
    StreamSubscription<FileSystemEvent>? fsSub;

    controller = StreamController<CourierWatchEvent>(
      onListen: () async {
        memSub = _events.stream
            .where((e) => e.namespace == namespace)
            .listen(controller.add);
        try {
          if (!await nsDir.exists()) {
            await nsDir.create(recursive: true);
          }
          fsSub = nsDir.watch().listen((fsEvent) {
            if (fsEvent.path.endsWith('.meta.json')) {
              final base = fsEvent.path.split(Platform.pathSeparator).last;
              final encoded = base.substring(
                0,
                base.length - '.meta.json'.length,
              );
              final decodedKey = _tryDecodeSafeName(encoded);
              if (decodedKey != null && !controller.isClosed) {
                controller.add(
                  CourierWatchEvent(
                    kind: CourierWatchEventKind.syncHint,
                    namespace: namespace,
                    key: decodedKey,
                    timestampMs: DateTime.now().millisecondsSinceEpoch,
                  ),
                );
              }
            }
          });
        } catch (_) {
          // Directory.watch is optional on platforms without OS fs notify.
        }
      },
      onCancel: () async {
        await memSub?.cancel();
        await fsSub?.cancel();
      },
    );
    return controller.stream;
  }

  @override
  Future<void> close() async {
    await _events.close();
  }

  static String _encodeSafeName(String input) =>
      base64UrlEncode(utf8.encode(input)).replaceAll('=', '');

  static String? _tryDecodeSafeName(String encoded) {
    try {
      final padded = encoded + '=' * ((4 - encoded.length % 4) % 4);
      return utf8.decode(base64Url.decode(padded));
    } catch (_) {
      return null;
    }
  }
}
