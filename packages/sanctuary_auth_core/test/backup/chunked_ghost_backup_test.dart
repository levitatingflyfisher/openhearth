import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';

void main() {
  final cipher = EnvelopeCipher();
  final key = Uint8List.fromList(List<int>.generate(32, (i) => (i * 7 + 3) & 0xff));
  final wrongKey = Uint8List.fromList(List<int>.generate(32, (i) => (i * 11 + 5) & 0xff));

  group('ChunkedGhostBackup (OHBK v3)', () {
    test('round-trips empty stream', () async {
      final encrypted = await ChunkedGhostBackup.exportBytes(
        Uint8List(0),
        key,
        cipher,
        context: 'folio-vault/v3',
        chunkSize: 4096,
      );
      expect(ChunkedGhostBackup.isChunkedOhbk(encrypted), isTrue);

      final decrypted = await ChunkedGhostBackup.importBytes(
        encrypted,
        key,
        cipher,
        context: 'folio-vault/v3',
      );
      expect(decrypted, isEmpty);
    });

    test('round-trips payload exceeding GhostBackup 10 MiB ceiling', () async {
      // 11 MiB synthetic binary payload proves the 10 MiB cap is gone.
      const totalBytes = 11 * 1024 * 1024;
      final payload = Uint8List(totalBytes);
      for (var i = 0; i < payload.length; i += 4096) {
        payload[i] = (i ~/ 4096) & 0xff;
      }

      final encrypted = await ChunkedGhostBackup.exportBytes(
        payload,
        key,
        cipher,
        context: 'folio-vault/v3',
        chunkSize: 1024 * 1024,
      );
      expect(ChunkedGhostBackup.isChunkedOhbk(encrypted), isTrue);

      final decrypted = await ChunkedGhostBackup.importBytes(
        encrypted,
        key,
        cipher,
        context: 'folio-vault/v3',
      );
      expect(decrypted.length, totalBytes);
      expect(decrypted[0], payload[0]);
      expect(decrypted[totalBytes - 4096], payload[totalBytes - 4096]);
    });

    test('rejects wrong key, wrong context, truncation, and trailing bytes', () async {
      final data = Uint8List.fromList(List<int>.generate(12000, (i) => i & 0xff));
      final encrypted = await ChunkedGhostBackup.exportBytes(
        data,
        key,
        cipher,
        context: 'folio-vault/v3',
        chunkSize: 4096,
      );

      await expectLater(
        ChunkedGhostBackup.importBytes(
          encrypted,
          wrongKey,
          cipher,
          context: 'folio-vault/v3',
        ),
        throwsA(isA<CryptoException>()),
      );

      await expectLater(
        ChunkedGhostBackup.importBytes(
          encrypted,
          key,
          cipher,
          context: 'other-app/v3',
        ),
        throwsA(isA<CryptoException>()),
      );

      // Truncate before final chunk.
      await expectLater(
        ChunkedGhostBackup.importBytes(
          Uint8List.sublistView(encrypted, 0, 14 + 5 + 12 + 16 + 4096),
          key,
          cipher,
          context: 'folio-vault/v3',
        ),
        throwsA(isA<BackupFormatException>()),
      );

      // Trailing unauthenticated bytes.
      final withTrailing = Uint8List(encrypted.length + 1)
        ..setRange(0, encrypted.length, encrypted)
        ..[encrypted.length] = 0xAA;
      await expectLater(
        ChunkedGhostBackup.importBytes(
          withTrailing,
          key,
          cipher,
          context: 'folio-vault/v3',
        ),
        throwsA(isA<BackupFormatException>()),
      );
    });

    test('rejects reordered chunks via chunkIndex AAD binding', () async {
      final data = Uint8List.fromList(List<int>.generate(9000, (i) => i & 0xff));
      final encrypted = await ChunkedGhostBackup.exportBytes(
        data,
        key,
        cipher,
        context: 'folio-vault/v3',
        chunkSize: 4096,
      );

      // Chunk 0 and Chunk 1 both have length 4096 and isFinal = 0.
      const chunkFrameLen = 5 + 12 + 16 + 4096;
      final swapped = Uint8List.fromList(encrypted);
      final chunk0 = encrypted.sublist(14, 14 + chunkFrameLen);
      final chunk1 = encrypted.sublist(14 + chunkFrameLen, 14 + 2 * chunkFrameLen);
      swapped.setRange(14, 14 + chunkFrameLen, chunk1);
      swapped.setRange(14 + chunkFrameLen, 14 + 2 * chunkFrameLen, chunk0);

      await expectLater(
        ChunkedGhostBackup.importBytes(
          swapped,
          key,
          cipher,
          context: 'folio-vault/v3',
        ),
        throwsA(isA<CryptoException>()),
      );
    });
  });

  group('VaultArchiveCodec (OHVA v1) + ChunkedGhostBackup', () {
    test('streams manifest and raw binary entries through ChunkedGhostBackup', () async {
      final pdfA = Uint8List.fromList(utf8.encode('%PDF-1.4\nAlpha document bytes'));
      final pdfB = Uint8List.fromList(List<int>.generate(10000, (i) => (i * 3) & 0xff));

      final plainArchiveStream = VaultArchiveCodec.encodeStream(
        manifest: {
          'app': 'folio',
          'schemaVersion': 2,
          'docCount': 2,
        },
        entries: [
          VaultArchiveEntry.fromBytes(name: 'doc-1.pdf', bytes: pdfA),
          VaultArchiveEntry.fromBytes(name: 'doc-2.pdf', bytes: pdfB),
        ],
      );

      final encryptedStream = ChunkedGhostBackup.exportStream(
        plainArchiveStream,
        key,
        cipher,
        context: 'folio-vault/v3',
        chunkSize: 4096,
      );

      final decryptedStream = ChunkedGhostBackup.importStream(
        encryptedStream,
        key,
        cipher,
        context: 'folio-vault/v3',
      );

      final restoredEntries = <String, Uint8List>{};
      final manifest = await VaultArchiveCodec.decodeStream(
        decryptedStream,
        onEntry: (name, byteLength, data) async {
          final b = BytesBuilder(copy: false);
          await for (final chunk in data) {
            b.add(chunk);
          }
          final bytes = b.toBytes();
          expect(bytes.length, byteLength);
          restoredEntries[name] = bytes;
        },
      );

      expect(manifest['app'], 'folio');
      expect(manifest['schemaVersion'], 2);
      expect(restoredEntries['doc-1.pdf'], pdfA);
      expect(restoredEntries['doc-2.pdf'], pdfB);
    });
  });
}
