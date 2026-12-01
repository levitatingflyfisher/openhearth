import 'dart:convert';
import 'dart:typed_data';

import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart'
    show
        BackupEnvelope,
        BackupManifest,
        BackupSerializer,
        PreviewableBackupSerializer;

/// The result of decoding a vault snapshot, whatever its generation:
/// the metadata map that becomes the live `metadata.json`, plus the
/// allowlisted settings the snapshot carried (null for pre-composite
/// snapshots, which never had any).
class ParsedSnapshot {
  final Map<String, dynamic> metadata;
  final Map<String, dynamic>? settings;
  const ParsedSnapshot({required this.metadata, required this.settings});
}

/// PT's vault-snapshot codec on the fleet-standard [BackupEnvelope]
/// (C2-backup): new snapshots are single-encoded as `{app, schemaVersion,
/// createdAt, payload: {metadata, settings}}` without duplicating payload
/// bodies at top level. Reading stays backward-compatible with every older
/// generation: v2 dual-key envelopes, legacy v2 composites
/// `{snapshotVersion, metadata, settings}`, and original raw metadata maps.
///
/// File/prefs plumbing is injected as callbacks: [BackupService] stays the
/// owner of where metadata lives and how settings are applied; this class
/// owns only the wire shape and its validation.
class SnapshotSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  SnapshotSerializer({
    required this.readMetadata,
    required this.dumpSettings,
    required this.writeMetadata,
    required this.applySettings,
  });

  static const String appId = 'punctumtemporis';

  /// Current canonical single-payload envelope generation.
  /// - v1: raw metadata map (no envelope, no settings)
  /// - v2: legacy composite or dual-key envelope
  /// - v3: canonical single-payload BackupEnvelope (no duplicated top-level body)
  static const int schemaVersion = 3;

  final Future<Map<String, Object?>> Function() readMetadata;
  final Future<Map<String, Object?>> Function() dumpSettings;
  final Future<void> Function(Map<String, dynamic> metadata) writeMetadata;
  final Future<void> Function(Map<String, dynamic> settings) applySettings;

  /// Encodes metadata and settings once in the canonical [BackupEnvelope].
  @override
  Future<Uint8List> dumpAll() async {
    final metadata = await readMetadata();
    final settings = await dumpSettings();
    return BackupEnvelope.wrap(
      appId: appId,
      schemaVersion: schemaVersion,
      createdAt: DateTime.now(),
      payload: {'metadata': metadata, 'settings': settings},
    );
  }

  @override
  Future<void> restoreAll(Uint8List plaintext) async {
    final parsed = parse(plaintext);
    await writeMetadata(parsed.metadata);
    final settings = parsed.settings;
    if (settings != null) await applySettings(settings);
  }

  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    parse(plaintext); // throw exactly what restoreAll would refuse
    return BackupEnvelope.describe(plaintext);
  }

  /// Decodes and validates any snapshot generation WITHOUT writing:
  /// canonical v3 envelope, legacy v2 dual-key envelope (both validated via
  /// [BackupEnvelope.unwrap] so wrong app and future schema reject), legacy v2
  /// composite, or legacy raw metadata. Throws [FormatException] /
  /// `BackupSchemaException` for anything unrestorable.
  static ParsedSnapshot parse(Uint8List bytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on Object {
      throw const FormatException('Snapshot is not valid JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Snapshot is not a JSON object');
    }

    // Envelope-wrapped (v2 dual-key and v3 canonical both carry schemaVersion).
    if (decoded.containsKey('schemaVersion')) {
      final unwrapped = BackupEnvelope.unwrap(
        bytes,
        expectedAppId: appId,
        currentSchemaVersion: schemaVersion,
      );
      final metadata = unwrapped.payload['metadata'];
      if (metadata is! Map<String, dynamic>) {
        throw const FormatException('Snapshot payload has no metadata map');
      }
      final settings = unwrapped.payload['settings'];
      return ParsedSnapshot(
        metadata: metadata,
        settings: settings is Map<String, dynamic> ? settings : null,
      );
    }

    // Legacy v2 composite: {snapshotVersion, metadata, settings}.
    if (decoded.containsKey('snapshotVersion')) {
      final metadata = decoded['metadata'];
      if (metadata is! Map<String, dynamic>) {
        throw const FormatException('Snapshot composite has no metadata map');
      }
      final settings = decoded['settings'];
      return ParsedSnapshot(
        metadata: metadata,
        settings: settings is Map<String, dynamic> ? settings : null,
      );
    }

    // Legacy raw metadata map (pre-composite; never carried settings).
    return ParsedSnapshot(metadata: decoded, settings: null);
  }
}
