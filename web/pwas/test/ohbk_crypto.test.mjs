import test from 'node:test';
import assert from 'node:assert/strict';
import nodeCrypto from 'node:crypto';
import OHBK from '../shared/ohbk.js';

const ABANDON_PHRASE =
  'abandon abandon abandon abandon abandon abandon ' +
  'abandon abandon abandon abandon abandon about';

test('RFC 8439 section 2.3.2 ChaCha20 block function vector', () => {
  const key = OHBK.hexToBytes(
    '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f'
  );
  const nonce = OHBK.hexToBytes('000000090000004a00000000');
  const block = OHBK.chacha20Block(key, 1, nonce);
  const expected =
    '10f1e7e4d13b5915500fdd1fa32071c4' +
    'c7d1f4c733c068030422aa9ac3d46c4e' +
    'd2826446079faa0914c2d705d98b02a2' +
    'b5129cd1de164eb9cbd083e8a2503c4e';
  assert.equal(OHBK.bytesToHex(block), expected);
});

test('RFC 8439 section 2.5.2 Poly1305 MAC vector', () => {
  const otk = OHBK.hexToBytes(
    '85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b'
  );
  const msg = new TextEncoder().encode('Cryptographic Forum Research Group');
  const tag = OHBK.poly1305Mac(otk, msg);
  assert.equal(OHBK.bytesToHex(tag), 'a8061dc1305136c6c22b8baf0c0127a9');
});

test('RFC 8439 section 2.8.2 ChaCha20-Poly1305 AEAD official vector', () => {
  const key = OHBK.hexToBytes(
    '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f'
  );
  const nonce = OHBK.hexToBytes('070000004041424344454647');
  const aad = OHBK.hexToBytes('50515253c0c1c2c3c4c5c6c7');
  const plaintext = new TextEncoder().encode(
    "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
  );
  const expectedCt =
    'd31a8d34648e60db7b86afbc53ef7ec2' +
    'a4aded51296e08fea9e2b5a736ee62d6' +
    '3dbea45e8ca9671282fafb69da92728b' +
    '1a71de0a9e060b2905d6a5b67ecd3b36' +
    '92ddbd7f2d778b8c9803aee328091b58' +
    'fab324e4fad675945585808b4831d7bc' +
    '3ff4def08e4b7a9de576d26586cec64b' +
    '6116';
  const expectedTag = '1ae10b594f09e26a7e902ecbd0600691';

  const enc = OHBK.chacha20Poly1305Encrypt(plaintext, key, nonce, aad);
  assert.equal(OHBK.bytesToHex(enc.ciphertext), expectedCt);
  assert.equal(OHBK.bytesToHex(enc.mac), expectedTag);

  const dec = OHBK.chacha20Poly1305Decrypt(enc.ciphertext, key, nonce, enc.mac, aad);
  assert.deepEqual(dec, plaintext);
});

test('ChaCha20-Poly1305 matches OpenSSL across payload sizes', () => {
  const sizes = [0, 1, 15, 16, 17, 63, 64, 65, 1024, 65537];
  for (const size of sizes) {
    const key = nodeCrypto.randomBytes(32);
    const nonce = nodeCrypto.randomBytes(12);
    const aad = Buffer.from(`OHBK\x02\x01size-${size}`);
    const pt = nodeCrypto.randomBytes(size);

    const cipher = nodeCrypto.createCipheriv('chacha20-poly1305', key, nonce, {
      authTagLength: 16,
    });
    cipher.setAAD(aad);
    const opensslCt = Buffer.concat([cipher.update(pt), cipher.final()]);
    const opensslTag = cipher.getAuthTag();

    const jsEnc = OHBK.chacha20Poly1305Encrypt(pt, key, nonce, aad);
    assert.equal(Buffer.compare(opensslCt, Buffer.from(jsEnc.ciphertext)), 0);
    assert.equal(Buffer.compare(opensslTag, Buffer.from(jsEnc.mac)), 0);

    const jsDec = OHBK.chacha20Poly1305Decrypt(opensslCt, key, nonce, opensslTag, aad);
    assert.equal(Buffer.compare(pt, Buffer.from(jsDec)), 0);
  }
});

test('OHBK v2 binary wire format matches Dart GhostBackup layout and round-trips', async () => {
  const key = nodeCrypto.randomBytes(32);
  const emptyBlob = await OHBK.exportOhbkV2(new Uint8Array(0), key);
  assert.equal(emptyBlob.length, 34);
  assert.deepEqual(Array.from(emptyBlob.subarray(0, 4)), [0x4f, 0x48, 0x42, 0x4b]);
  assert.equal(emptyBlob[4], 0x02);
  assert.equal(emptyBlob[5], 0x01);

  const payload = Uint8Array.from({ length: 512 }, (_, i) => (i * 19) & 0xff);
  const blob = await OHBK.exportOhbkV2(payload, key);
  assert.equal(blob.length, 34 + payload.length);
  const recovered = await OHBK.importOhbkV2(blob, key);
  assert.deepEqual(recovered, payload);
});

test('OHBK v2 rejects wrong key, AAD context mismatch, and tampering', async () => {
  const key = nodeCrypto.randomBytes(32);
  const wrongKey = nodeCrypto.randomBytes(32);
  const payload = new TextEncoder().encode('{"secret":"household-vault"}');
  const blob = await OHBK.exportOhbkV2(payload, key, { context: 'ghost-backup/v1' });

  await assert.rejects(
    () => OHBK.importOhbkV2(blob, wrongKey, { context: 'ghost-backup/v1' }),
    (err) => err instanceof OHBK.BackupCryptoError
  );

  await assert.rejects(
    () => OHBK.importOhbkV2(blob, key, { context: 'sync-dump/v1' }),
    (err) => err instanceof OHBK.BackupCryptoError
  );

  // Tamper nonce byte
  const badNonce = Uint8Array.from(blob);
  badNonce[6] ^= 0xff;
  await assert.rejects(
    () => OHBK.importOhbkV2(badNonce, key),
    (err) => err instanceof OHBK.BackupCryptoError
  );

  // Tamper MAC byte
  const badMac = Uint8Array.from(blob);
  badMac[20] ^= 0x01;
  await assert.rejects(
    () => OHBK.importOhbkV2(badMac, key),
    (err) => err instanceof OHBK.BackupCryptoError
  );

  // Tamper ciphertext byte
  const badCt = Uint8Array.from(blob);
  badCt[badCt.length - 1] ^= 0x80;
  await assert.rejects(
    () => OHBK.importOhbkV2(badCt, key),
    (err) => err instanceof OHBK.BackupCryptoError
  );
});

test('OHBK v2 rejects malformed headers, plaintext JSON, truncated, and oversized blobs', async () => {
  const key = nodeCrypto.randomBytes(32);

  // Truncated blob (< 34B)
  await assert.rejects(
    () => OHBK.importOhbkV2(new Uint8Array(33), key),
    (err) => err instanceof OHBK.BackupFormatError
  );

  // Plaintext JSON passed where OHBK binary expected
  const jsonBytes = new TextEncoder().encode('{"format":"openhearth-folio-plaintext-json","docs":[]}');
  await assert.rejects(
    () => OHBK.importOhbkV2(jsonBytes, key),
    (err) => err instanceof OHBK.BackupFormatError
  );

  // Unsupported version and unsupported suite
  const valid = await OHBK.exportOhbkV2(new Uint8Array([1, 2, 3]), key);
  const badVersion = Uint8Array.from(valid);
  badVersion[4] = 0xff;
  await assert.rejects(
    () => OHBK.importOhbkV2(badVersion, key),
    (err) => err instanceof OHBK.BackupFormatError
  );

  const badSuite = Uint8Array.from(valid);
  badSuite[5] = 0xff;
  await assert.rejects(
    () => OHBK.importOhbkV2(badSuite, key),
    (err) => err instanceof OHBK.BackupFormatError
  );

  // Oversized export ceiling (10 MB)
  await assert.rejects(
    () => OHBK.exportOhbkV2(new Uint8Array(OHBK.OHBK_MAX_BLOB_LENGTH), key),
    (err) => err instanceof OHBK.BackupFormatError && /too large/i.test(err.message)
  );
});

test('OHBK v1 legacy blob (no AAD) decrypts cleanly for backwards compatibility', async () => {
  const key = nodeCrypto.randomBytes(32);
  const nonce = nodeCrypto.randomBytes(12);
  const payload = Uint8Array.from({ length: 32 }, (_, i) => (i * 7) & 0xff);
  const enc = OHBK.chacha20Poly1305Encrypt(payload, key, nonce, new Uint8Array(0));
  const v1Blob = new Uint8Array(6 + 12 + 16 + enc.ciphertext.length);
  v1Blob.set([0x4f, 0x48, 0x42, 0x4b, 0x01, 0x01], 0);
  v1Blob.set(enc.nonce, 6);
  v1Blob.set(enc.mac, 18);
  v1Blob.set(enc.ciphertext, 34);

  const recovered = await OHBK.importOhbkV2(v1Blob, key, { context: 'any-label' });
  assert.deepEqual(recovered, payload);
});

test('Key derivation matches frozen Dart KeyDerivation.fromSeed KAT vectors byte-for-byte', async () => {
  const seed = await OHBK.deriveSeedFromPhrase(ABANDON_PHRASE);
  assert.equal(seed.length, 64);

  // Frozen legacy KATs from packages/sanctuary_auth_core/test/crypto/key_derivation_test.dart
  const legacy = await OHBK.deriveKeysFromSeed(seed, { appDomain: null });
  assert.equal(
    OHBK.bytesToHex(legacy.masterEncryptionKey),
    'a0e7fa41ce299cb582be43d84de04fd116489379c02c062916ed7e6fbd626aa2'
  );
  assert.equal(
    OHBK.bytesToHex(legacy.syncKey),
    '9c34024d9a3a2f7e9537f66a180b9340011579f44bd974c118c9c2755a5770e9'
  );
  assert.equal(
    OHBK.bytesToHex(legacy.authKey),
    '03e3d9d98e99ce317fc6e96ff750e5612e4f2061cca4b317e88481069e08eaae'
  );
  assert.equal(
    OHBK.bytesToHex(legacy.recoveryKey),
    '04203889b3fdf5f1b3073a9030246711eb39b8a6f361036cd173998d56e2dcfb'
  );

  // Frozen per-app KATs from packages/sanctuary_auth_core/test/crypto/key_derivation_domain_test.dart
  const sundial = await OHBK.deriveKeysFromSeed(seed, { appDomain: 'sundial' });
  assert.equal(
    OHBK.bytesToHex(sundial.masterEncryptionKey),
    '85a1c5b3e70cb490b10c212b98193d5997361636fa49f4a00c33ef90117c3aeb'
  );
  assert.equal(
    OHBK.bytesToHex(sundial.syncChannelId),
    '464aee8f625d46da71a9551fddf83288194126f078d15bff4e52c6397b1c2706'
  );

  // Domain separation across folio, lucida, tally
  const [folioKey, lucidaKey, tallyKey] = await Promise.all([
    OHBK.deriveMasterKeyFromPhrase(ABANDON_PHRASE, { appDomain: 'folio' }),
    OHBK.deriveMasterKeyFromPhrase(ABANDON_PHRASE, { appDomain: 'lucida' }),
    OHBK.deriveMasterKeyFromPhrase(ABANDON_PHRASE, { appDomain: 'tally' }),
  ]);
  assert.notEqual(OHBK.bytesToHex(folioKey), OHBK.bytesToHex(lucidaKey));
  assert.notEqual(OHBK.bytesToHex(folioKey), OHBK.bytesToHex(tallyKey));
  assert.notEqual(OHBK.bytesToHex(lucidaKey), OHBK.bytesToHex(tallyKey));
  assert.notEqual(OHBK.bytesToHex(folioKey), OHBK.bytesToHex(legacy.masterEncryptionKey));
});

test('Key derivation rejects reserved or invalid appDomain and malformed phrases', async () => {
  const seed = new Uint8Array(64);
  for (const reserved of ['encryption', 'sync', 'auth', 'recovery', 'channel']) {
    await assert.rejects(() => OHBK.deriveKeysFromSeed(seed, { appDomain: reserved }), RangeError);
  }
  for (const bad of ['', 'Folio', 'fo-lio', 'fo.lio', 'fo lio', 'fo_lio']) {
    await assert.rejects(() => OHBK.deriveKeysFromSeed(seed, { appDomain: bad }), RangeError);
  }
  await assert.rejects(() => OHBK.deriveSeedFromPhrase('too short phrase'), RangeError);

  // Whitespace and uppercase normalization matches canonical phrase
  const messy = '  ABANDON   abandon\tabandon abandon abandon abandon abandon abandon abandon abandon abandon ABOUT  ';
  const k1 = await OHBK.deriveMasterKeyFromPhrase(ABANDON_PHRASE, { appDomain: 'folio' });
  const k2 = await OHBK.deriveMasterKeyFromPhrase(messy, { appDomain: 'folio' });
  assert.deepEqual(k1, k2);
});

test('Passphrase OHBK v2 (suite 0x02 AES-256-GCM) round-trips and enforces AAD + integrity', async () => {
  const payload = new TextEncoder().encode('{"app":"folio","docs":[{"id":"1"}]}');
  const blob = await OHBK.exportOhbkPassphrase(payload, 'correct-horse-battery', {
    context: 'folio-backup/v1',
    iterations: 100000,
  });

  const header = OHBK.inspectOhbkHeader(blob);
  assert.equal(header.isOhbk, true);
  assert.equal(header.version, 0x02);
  assert.equal(header.suite, OHBK.OHBK_SUITE_PBKDF2_AES256_GCM);

  const plain = await OHBK.importOhbkPassphrase(blob, 'correct-horse-battery', {
    context: 'folio-backup/v1',
  });
  assert.deepEqual(plain, payload);

  // Wrong passphrase
  await assert.rejects(
    () => OHBK.importOhbkPassphrase(blob, 'wrong-passphrase', { context: 'folio-backup/v1' }),
    (err) => err instanceof OHBK.BackupCryptoError
  );

  // Context mismatch
  await assert.rejects(
    () => OHBK.importOhbkPassphrase(blob, 'correct-horse-battery', { context: 'tally-backup/v1' }),
    (err) => err instanceof OHBK.BackupCryptoError
  );

  // Tampered salt byte (authenticated via AAD)
  const badSalt = Uint8Array.from(blob);
  badSalt[12] ^= 0x55;
  await assert.rejects(
    () => OHBK.importOhbkPassphrase(badSalt, 'correct-horse-battery', { context: 'folio-backup/v1' }),
    (err) => err instanceof OHBK.BackupCryptoError
  );

  // Downgraded iterations (< 100000) rejected as format error
  const downgraded = Uint8Array.from(blob);
  new DataView(downgraded.buffer).setUint32(6, 1000, false);
  await assert.rejects(
    () => OHBK.importOhbkPassphrase(downgraded, 'correct-horse-battery', { context: 'folio-backup/v1' }),
    (err) => err instanceof OHBK.BackupFormatError
  );
});

test('High-level encryptBackupBlob / decryptBackupBlob round-trips all 3 apps and blocks cross-app replay', async () => {
  for (const appId of ['folio', 'lucida', 'tally']) {
    const samplePayload = { items: [{ id: `${appId}-1`, value: 42 }] };

    // Recovery phrase mode (canonical OHBK v2 ChaCha20-Poly1305)
    const phraseEnc = await OHBK.encryptBackupBlob({
      appId,
      payload: samplePayload,
      mode: 'phrase',
      secret: ABANDON_PHRASE,
    });
    assert.equal(phraseEnc.suite, OHBK.OHBK_SUITE_CHACHA20_POLY1305);
    assert.equal(OHBK.hasOhbkMagic(phraseEnc.bytes), true);
    const phraseDec = await OHBK.decryptBackupBlob({
      bytes: phraseEnc.bytes,
      expectedAppId: appId,
      secret: ABANDON_PHRASE,
    });
    assert.deepEqual(phraseDec.payload, samplePayload);

    // Cross-app replay fails (both key domain and AAD context differ)
    const otherApp = appId === 'folio' ? 'tally' : 'folio';
    await assert.rejects(
      () =>
        OHBK.decryptBackupBlob({
          bytes: phraseEnc.bytes,
          expectedAppId: otherApp,
          secret: ABANDON_PHRASE,
        }),
      (err) => err instanceof OHBK.BackupCryptoError
    );

    // Passphrase mode (OHBK v2 AES-256-GCM)
    const passEnc = await OHBK.encryptBackupBlob({
      appId,
      payload: samplePayload,
      mode: 'passphrase',
      secret: 'hearth-pass-2026',
    });
    assert.equal(passEnc.suite, OHBK.OHBK_SUITE_PBKDF2_AES256_GCM);
    const passDec = await OHBK.decryptBackupBlob({
      bytes: passEnc.bytes,
      expectedAppId: appId,
      secret: 'hearth-pass-2026',
    });
    assert.deepEqual(passDec.payload, samplePayload);
  }
});

test('Backup filename helpers never emit .ohbk.json and separate encrypted vs plaintext extensions', () => {
  const encName = OHBK.makeEncryptedBackupFilename('folio-vault', '2026-12-19');
  assert.equal(encName, 'folio-vault-2026-12-19.ohbk');
  assert.equal(OHBK.isForbiddenOhbkJsonFilename(encName), false);

  const plainName = OHBK.makePlaintextExportFilename('folio-vault', '2026-12-19');
  assert.equal(plainName, 'folio-vault-plaintext-2026-12-19.json');
  assert.equal(plainName.endsWith('.json'), true);
  assert.equal(plainName.includes('.ohbk'), false);

  assert.equal(OHBK.isForbiddenOhbkJsonFilename('folio-vault-2026-12-19.ohbk.json'), true);
});
