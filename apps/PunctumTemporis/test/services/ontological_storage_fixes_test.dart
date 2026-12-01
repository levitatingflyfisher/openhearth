import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:punctum_temporis/models/clip.dart';
import 'package:punctum_temporis/platform/file_storage.dart';
import 'package:punctum_temporis/services/backup_service.dart';
import 'package:punctum_temporis/services/snapshot_serializer.dart';
import 'package:punctum_temporis/services/storage_service.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.base);
  final String base;

  @override
  Future<String?> getApplicationDocumentsPath() async => base;

  @override
  Future<String?> getApplicationSupportPath() async => base;

  @override
  Future<String?> getTemporaryPath() async => '$base/tmp';
}

/// File wrapper that fails temporary writes when [failWrites] is true and
/// tracks concurrent active write count to verify single-flight serialization.
class _TrackingFile implements File {
  _TrackingFile(this._real, this._state);
  final File _real;
  final _WriteTrackerState _state;

  bool get _isMetadataTemp => _real.path.contains('metadata.json.') &&
      _real.path.endsWith('.tmp');

  @override
  String get path => _real.path;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _real.delete(recursive: recursive);

  @override
  Future<Uint8List> readAsBytes() => _real.readAsBytes();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _real.readAsString(encoding: encoding);

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    if (_isMetadataTemp) {
      _state.activeWrites++;
      if (_state.activeWrites > _state.maxConcurrentWrites) {
        _state.maxConcurrentWrites = _state.activeWrites;
      }
      _state.tempNamesSeen.add(path);
      try {
        if (_state.delayPerWrite > Duration.zero) {
          await Future<void>.delayed(_state.delayPerWrite);
        }
        if (_state.failNextWrite) {
          _state.failNextWrite = false;
          throw FileSystemException('Simulated disk full', path);
        }
        return await _real.writeAsString(
          contents,
          mode: mode,
          encoding: encoding,
          flush: flush,
        );
      } finally {
        _state.activeWrites--;
      }
    }
    return _real.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
  }

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    if (_state.failByteWrites && path.endsWith('.tmp')) {
      throw FileSystemException('Simulated binary write failure', path);
    }
    return _real.writeAsBytes(bytes, mode: mode, flush: flush);
  }

  @override
  Future<File> rename(String newPath) => _real.rename(newPath);

  @override
  Future<File> copy(String newPath) => _real.copy(newPath);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _WriteTrackerState {
  int activeWrites = 0;
  int maxConcurrentWrites = 0;
  bool failNextWrite = false;
  bool failByteWrites = false;
  Duration delayPerWrite = Duration.zero;
  final Set<String> tempNamesSeen = {};
}

final class _TrackingOverrides extends IOOverrides {
  _TrackingOverrides(this.state);
  final _WriteTrackerState state;

  @override
  File createFile(String path) => _TrackingFile(super.createFile(path), state);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late SharedPreferences prefs;
  late StorageService storage;
  late InMemoryVaultStore vaultStore;

  BackupService backupService() => BackupService(
        storage,
        vault: BackupVault(
          vaultStore,
          appId: 'punctum',
          extension: 'json',
        ),
        prefs: prefs,
      );

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pt_ontological_');
    PathProviderPlatform.instance = _FakePathProvider(tmp.path);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    vaultStore = InMemoryVaultStore();
    storage = StorageService(prefs);
    await storage.initialize();
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  group('Finding #2: Portable asset IDs, scopes, AudioSegment, and faces', () {
    test('persisted metadata.json contains zero raw OS or OPFS paths',
        () async {
      final clipFile = File('${tmp.path}/clips/c1.mp4');
      final thumbFile = File('${tmp.path}/thumbnails/c1.jpg');
      await clipFile.writeAsBytes([1, 2, 3]);
      await thumbFile.writeAsBytes([4, 5, 6]);

      await storage.addClip(Clip(
        id: 'c1',
        date: '2026-05-10',
        filePath: clipFile.path,
        thumbnailPath: thumbFile.path,
        type: ClipType.video,
        createdAt: DateTime(2026, 5, 10),
      ));

      final importedAudio = await storage.importAudioAsset(
        bytes: Uint8List.fromList([9, 8, 7]),
        fileName: 'summer_song.mp3',
      );
      final target = storage.createCompilationTarget('2026-05-01', '2026-05-31');
      await File(target.resolvedPath).writeAsBytes([10, 11, 12]);
      await storage.addCompilation(Compilation(
        id: 'comp-1',
        title: 'May 2026',
        assetName: target.assetName,
        storageScope: target.scope,
        filePath: target.resolvedPath,
        clipIds: const ['c1'],
        createdAt: DateTime(2026, 5, 31),
        originalVolume: 0.4,
        audioSegments: [
          AudioSegment(
            audioAsset: importedAudio.audioAsset,
            filePath: importedAudio.resolvedPath,
            fileName: 'summer_song.mp3',
            volume: 0.6,
          ),
        ],
      ));

      final rawJson = await File('${tmp.path}/metadata.json').readAsString();
      expect(rawJson, isNot(contains(tmp.path)),
          reason: 'raw device sandbox paths must never be written to metadata');
      expect(rawJson, isNot(contains('opfs://')));

      final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
      final savedClip =
          ((decoded['clips'] as Map)['2026-05-10'] as List).single as Map;
      expect(savedClip['mediaAsset'], 'c1.mp4');
      expect(savedClip['thumbnailAsset'], 'c1.jpg');
      expect(savedClip.containsKey('filePath'), isFalse);
      expect(savedClip.containsKey('thumbnailPath'), isFalse);

      final savedComp = (decoded['compilations'] as List).single as Map;
      expect(savedComp['assetName'], target.assetName);
      expect(savedComp['storageScope'], target.scope.name);
      expect(savedComp.containsKey('filePath'), isFalse);
      final savedSeg = (savedComp['audioSegments'] as List).single as Map;
      expect(savedSeg['audioAsset'], importedAudio.audioAsset);
      expect(savedSeg.containsKey('filePath'), isFalse);
    });

    test('loads legacy metadata with baked OS/OPFS paths and resolves to active roots',
        () async {
      await File('${tmp.path}/metadata.json').writeAsString(jsonEncode({
        'clips': {
          '2026-04-01': [
            {
              'id': 'legacy-1',
              'date': '2026-04-01',
              'filePath': '/data/user/0/old.pkg/app_flutter/clips/legacy-1.mp4',
              'thumbnailPath': 'opfs:///thumbnails/legacy-1.jpg',
              'type': 'video',
              'createdAt': '2026-04-01T10:00:00.000',
            },
          ],
        },
        'compilations': [
          {
            'id': 'legacy-m1',
            'title': 'Old Montage',
            'filePath':
                '/storage/emulated/0/Movies/PunctumTemporis/compilations/legacy-m1.mp4',
            'clipIds': ['legacy-1'],
            'createdAt': '2026-04-30T10:00:00.000',
            'audioSegments': [
              {
                'filePath': '/storage/emulated/0/Music/anthem.mp3',
                'fileName': 'anthem.mp3',
                'volume': 0.5,
              },
            ],
          },
        ],
        'knownPeople': <String, dynamic>{},
      }));

      final reloaded = StorageService(prefs);
      await reloaded.initialize();

      final clip = reloaded.getClipsForDate('2026-04-01').single;
      expect(clip.mediaAsset, 'legacy-1.mp4');
      expect(clip.thumbnailAsset, 'legacy-1.jpg');
      expect(clip.filePath, '${tmp.path}/clips/legacy-1.mp4');
      expect(clip.thumbnailPath, '${tmp.path}/thumbnails/legacy-1.jpg');

      final comp = reloaded.compilations.single;
      expect(comp.assetName, 'legacy-m1.mp4');
      expect(comp.storageScope, StorageScope.publicMovies);
      expect(comp.filePath, '${tmp.path}/compiled/legacy-m1.mp4');
      expect(comp.audioSegments!.single.audioAsset, 'anthem.mp3');
      expect(comp.audioSegments!.single.filePath, '${tmp.path}/audio/anthem.mp3');
    });

    test('sanitizeRestoredMetadata sanitizes AudioSegment paths and strips raw filePath',
        () {
      final sanitized = BackupService.sanitizeRestoredMetadata({
        'compilations': [
          {
            'id': 'm1',
            'title': 'Crafted',
            'filePath': '../../../etc/passwd',
            'clipIds': <String>[],
            'createdAt': '2026-05-01T00:00:00.000',
            'audioSegments': [
              {
                'filePath': '/data/user/0/other.app/databases/secret.db',
                'fileName': 'track.mp3',
                'volume': 0.5,
              },
              {
                'filePath': '../../..',
                'fileName': 'fallback_song.m4a',
                'volume': 0.4,
              },
            ],
          },
        ],
        'knownPersonIds': {
          'Alice': 'f47ac10b-58cc-4372-a567-0e02b2c3d479',
          '../evil': 'valid-id',
          'Bob': '../../escape',
        },
      });

      final comp = (sanitized['compilations'] as List).single as Map;
      expect(comp['assetName'], 'passwd');
      expect(comp['storageScope'], StorageScope.privateApp.name);
      expect(comp.containsKey('filePath'), isFalse);

      final segs = comp['audioSegments'] as List;
      expect((segs[0] as Map)['audioAsset'], 'secret.db');
      expect((segs[0] as Map).containsKey('filePath'), isFalse);
      expect((segs[1] as Map)['audioAsset'], 'fallback_song.m4a');
      expect((segs[1] as Map).containsKey('filePath'), isFalse);

      final personIds = sanitized['knownPersonIds'] as Map;
      expect(personIds.keys.toList(), ['Alice']);
    });

    test('backup and restore round-trips portable AudioSegment assets across sandboxes',
        () async {
      final audio = await storage.importAudioAsset(
        bytes: Uint8List.fromList([21, 22, 23, 24]),
        fileName: 'theme.mp3',
      );
      final target = storage.createCompilationTarget('2026-06-01', '2026-06-30');
      await File(target.resolvedPath).writeAsBytes([1, 2, 3, 4]);
      await storage.addCompilation(Compilation(
        id: 'm-audio',
        title: 'June',
        assetName: target.assetName,
        storageScope: target.scope,
        filePath: target.resolvedPath,
        clipIds: const [],
        createdAt: DateTime(2026, 6, 30),
        originalVolume: 0.35,
        audioSegments: [
          AudioSegment(
            audioAsset: audio.audioAsset,
            filePath: audio.resolvedPath,
            fileName: 'theme.mp3',
            volume: 0.75,
          ),
        ],
      ));

      final zipPath = '${tmp.path}/portable_audio.zip';
      await backupService().createBackup(zipPath, (_) {});
      final zipBytes = await File(zipPath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(zipBytes);
      expect(archive.map((e) => e.name), contains('audio/${audio.audioAsset}'));

      // Restore into a completely fresh device sandbox.
      final deviceB = await Directory.systemTemp.createTemp('pt_device_b_');
      addTearDown(() async {
        if (await deviceB.exists()) await deviceB.delete(recursive: true);
      });
      PathProviderPlatform.instance = _FakePathProvider(deviceB.path);
      final storageB = StorageService(prefs);
      await storageB.initialize();
      final backupB = BackupService(
        storageB,
        vault: BackupVault(
          InMemoryVaultStore(),
          appId: 'punctum',
          extension: 'json',
        ),
        prefs: prefs,
      );
      await backupB.restoreBackup(zipBytes, (_) {}, replace: true);

      final restoredComp = storageB.compilations.single;
      expect(restoredComp.storageScope, StorageScope.privateApp);
      expect(restoredComp.filePath, '${deviceB.path}/compiled/${target.assetName}');
      expect(File(restoredComp.filePath).existsSync(), isTrue);

      final restoredSeg = restoredComp.audioSegments!.single;
      expect(restoredSeg.audioAsset, audio.audioAsset);
      expect(restoredSeg.filePath, '${deviceB.path}/audio/${audio.audioAsset}');
      expect(await File(restoredSeg.filePath).readAsBytes(), [21, 22, 23, 24]);
    });

    test('legacy display-name face image still resolves asynchronously as fallback',
        () async {
      await Directory('${tmp.path}/faces').create(recursive: true);
      final legacyFace = File('${tmp.path}/faces/Bob.jpg');
      await legacyFace.writeAsBytes([7, 7, 7]);
      await File('${tmp.path}/metadata.json').writeAsString(jsonEncode({
        'clips': <String, dynamic>{},
        'compilations': <dynamic>[],
        'knownPeople': {
          'Bob': [
            [0.1, 0.2, 0.3],
          ],
        },
      }));

      final reloaded = StorageService(prefs);
      await reloaded.initialize();

      expect(reloaded.getFaceImagePath('Bob'), legacyFace.path);
      expect(await reloaded.resolveFaceImagePath('Bob'), legacyFace.path);
    });

    test('FileStorage.joinPath avoids duplicate slashes', () {
      expect(FileStorage.joinPath('/data/app/', '/clips'), '/data/app/clips');
      expect(FileStorage.joinPath('/data/app', 'clips'), '/data/app/clips');
    });
  });

  group('Finding #11: Serialized queue, atomic rollback, unique temp, single snapshot',
      () {
    test('concurrent addClip calls serialize cleanly with zero lost updates',
        () async {
      final tracker = _WriteTrackerState()
        ..delayPerWrite = const Duration(milliseconds: 15);

      await IOOverrides.runWithIOOverrides(() async {
        await Future.wait([
          storage.addClip(Clip(
            id: 'c1',
            date: '2026-08-01',
            mediaAsset: 'c1.mp4',
            type: ClipType.video,
            createdAt: DateTime(2026, 8, 1),
          )),
          storage.addClip(Clip(
            id: 'c2',
            date: '2026-08-02',
            mediaAsset: 'c2.mp4',
            type: ClipType.video,
            createdAt: DateTime(2026, 8, 2),
          )),
          storage.addClip(Clip(
            id: 'c3',
            date: '2026-08-03',
            mediaAsset: 'c3.mp4',
            type: ClipType.video,
            createdAt: DateTime(2026, 8, 3),
          )),
        ]);
      }, _TrackingOverrides(tracker));

      expect(tracker.maxConcurrentWrites, 1,
          reason: 'single-flight queue must serialize all metadata saves');
      expect(tracker.tempNamesSeen.length, 3,
          reason: 'every save must use a distinct temp file name');

      final reloaded = StorageService(prefs);
      await reloaded.initialize();
      expect(reloaded.datesWithClips, {'2026-08-01', '2026-08-02', '2026-08-03'});
    });

    test('failed save rolls back in-memory state and does not poison subsequent saves',
        () async {
      await storage.addClip(Clip(
        id: 'existing',
        date: '2026-08-10',
        mediaAsset: 'existing.mp4',
        type: ClipType.video,
        createdAt: DateTime(2026, 8, 10),
      ));
      var changeEvents = 0;
      storage.changes.addListener(() => changeEvents++);

      final tracker = _WriteTrackerState()..failNextWrite = true;
      await IOOverrides.runWithIOOverrides(() async {
        await expectLater(
          storage.addClip(Clip(
            id: 'should-rollback',
            date: '2026-08-11',
            mediaAsset: 'should-rollback.mp4',
            type: ClipType.video,
            createdAt: DateTime(2026, 8, 11),
          )),
          throwsA(isA<FileSystemException>()),
        );
      }, _TrackingOverrides(tracker));

      expect(storage.hasClipForDate('2026-08-11'), isFalse,
          reason: 'failed addClip must roll back in-memory map');
      expect(storage.totalClips, 1);

      // Failed removeClip must also roll back cleanly and not notify changes.
      tracker.failNextWrite = true;
      await IOOverrides.runWithIOOverrides(() async {
        await expectLater(
          storage.removeClip('existing'),
          throwsA(isA<FileSystemException>()),
        );
      }, _TrackingOverrides(tracker));
      expect(storage.hasClipForDate('2026-08-10'), isTrue);
      expect(storage.pendingClipRemovals, isEmpty);
      expect(changeEvents, 0);

      // Subsequent save after disk recovers must succeed (queue not poisoned).
      await storage.addClip(Clip(
        id: 'after-recovery',
        date: '2026-08-12',
        mediaAsset: 'after-recovery.mp4',
        type: ClipType.video,
        createdAt: DateTime(2026, 8, 12),
      ));
      expect(storage.hasClipForDate('2026-08-12'), isTrue);
    });

    test('FileStorage.writeBytes writes atomically via unique temp file',
        () async {
      final target = File('${tmp.path}/binary.dat');
      await target.writeAsBytes([1, 2, 3]);

      final tracker = _WriteTrackerState()..failByteWrites = true;
      await IOOverrides.runWithIOOverrides(() async {
        await expectLater(
          FileStorage.writeBytes(target.path, Uint8List.fromList([9, 9, 9])),
          throwsA(isA<FileSystemException>()),
        );
      }, _TrackingOverrides(tracker));

      expect(await target.readAsBytes(), [1, 2, 3],
          reason: 'failed atomic binary write must keep original file intact');
      final strayTemps = tmp
          .listSync()
          .where((e) => e.path.endsWith('.tmp'))
          .toList();
      expect(strayTemps, isEmpty);
    });

    test('SnapshotSerializer.dumpAll emits single payload with no duplicate body',
        () async {
      final largeMetadata = {
        'clips': {
          for (var i = 0; i < 28; i++)
            '2026-01-${(i + 1).toString().padLeft(2, '0')}': [
              {'id': 'clip-$i', 'mediaAsset': 'clip-$i.mp4'},
            ],
        },
      };
      final serializer = SnapshotSerializer(
        readMetadata: () async => largeMetadata,
        dumpSettings: () async => {'theme_mode': 2},
        writeMetadata: (_) async {},
        applySettings: (_) async {},
      );

      final bytes = await serializer.dumpAll();
      final raw = utf8.decode(bytes);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;

      expect(decoded.keys.toSet(),
          {'app', 'schemaVersion', 'createdAt', 'payload'});
      expect(decoded['schemaVersion'], SnapshotSerializer.schemaVersion);
      // Confirm clip-0 appears exactly once (not duplicated at top level).
      expect('clip-0.mp4'.allMatches(raw).length, 1);
    });
  });

  group('Finding #12: Web/Native NotFound vs StorageIOException and no existsSync',
      () {
    test('runOpfsOperation maps only NotFoundError to onNotFound and throws StorageIOException otherwise',
        () async {
      final notFoundResult = await runOpfsOperation<Uint8List?>(
        () async => throw StateError('NotFoundError: file missing'),
        path: 'opfs://metadata.json',
        onNotFound: () => null,
        extractErrorName: (_) => 'NotFoundError',
      );
      expect(notFoundResult, isNull);

      for (final errName in [
        'NotAllowedError',
        'SecurityError',
        'NotReadableError',
        'InvalidStateError',
        'QuotaExceededError',
      ]) {
        await expectLater(
          runOpfsOperation<Uint8List?>(
            () async => throw StateError(errName),
            path: 'opfs://metadata.json',
            onNotFound: () => null,
            extractErrorName: (_) => errName,
          ),
          throwsA(isA<StorageIOException>()),
          reason: '$errName must propagate so _readError blocks overwrites',
        );
      }

      // Unknown error with no DOM name also throws StorageIOException.
      await expectLater(
        runOpfsOperation<bool>(
          () async => throw Exception('transient browser storage glitch'),
          path: 'opfs://metadata.json',
          onNotFound: () => false,
          extractErrorName: (_) => null,
        ),
        throwsA(isA<StorageIOException>()),
      );
    });

    test('native FileStorage.readBytes returns null on missing file', () async {
      final missing = await FileStorage.readBytes('${tmp.path}/does_not_exist');
      expect(missing, isNull);
    });

    test('existsSync is removed from cross-platform FileStorage and StorageService',
        () {
      for (final relPath in [
        'lib/platform/file_storage.dart',
        'lib/platform/file_storage_native.dart',
        'lib/platform/file_storage_web.dart',
        'lib/services/storage_service.dart',
      ]) {
        final content = File(relPath).readAsStringSync();
        expect(content, isNot(contains('existsSync')),
            reason: '$relPath must not rely on synchronous existsSync');
      }
    });
  });
}
