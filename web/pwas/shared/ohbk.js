/*
 * OpenHearth OHBK v2 Binary Encrypted Backup & Key Derivation Helper
 * Zero-dependency browser + Node.js (WebCrypto) implementation.
 *
 * Canonical OHBK v2 (suite 0x01) matches packages/sanctuary_auth_core:
 *   [4B magic "OHBK"]
 *   [1B version 0x02]
 *   [1B cipher suite 0x01 = ChaCha20-Poly1305 IETF (RFC 8439)]
 *   [12B nonce]
 *   [16B Poly1305 MAC]
 *   [NB ciphertext]
 *   AEAD AAD = header (6B) || utf8(context)
 *
 * Passphrase OHBK v2 (suite 0x02) for vault-passphrase browser backups:
 *   [4B magic "OHBK"]
 *   [1B version 0x02]
 *   [1B cipher suite 0x02 = PBKDF2-HMAC-SHA256 + AES-256-GCM]
 *   [4B PBKDF2 iterations (uint32 big-endian)]
 *   [16B random salt]
 *   [12B IV]
 *   [16B GCM auth tag]
 *   [NB ciphertext]
 *   AEAD AAD = prefix (26B: magic || version || suite || iterations || salt) || utf8(context)
 */
(function initOpenHearthOhbk(globalScope) {
  'use strict';

  const OHBK_MAGIC = Uint8Array.from([0x4f, 0x48, 0x42, 0x4b]); // ASCII "OHBK"
  const OHBK_VERSION_LEGACY = 0x01;
  const OHBK_VERSION_CURRENT = 0x02;
  const OHBK_SUITE_CHACHA20_POLY1305 = 0x01;
  const OHBK_SUITE_PBKDF2_AES256_GCM = 0x02;

  const OHBK_HEADER_LENGTH = 6;
  const OHBK_NONCE_LENGTH = 12;
  const OHBK_MAC_LENGTH = 16;
  const OHBK_MIN_BLOB_LENGTH = OHBK_HEADER_LENGTH + OHBK_NONCE_LENGTH + OHBK_MAC_LENGTH; // 34
  const OHBK_MAX_BLOB_LENGTH = 10 * 1024 * 1024; // 10 MB (matches Dart GhostBackup)

  const OHBK_PASSPHRASE_SALT_LENGTH = 16;
  const OHBK_PASSPHRASE_PREFIX_LENGTH = OHBK_HEADER_LENGTH + 4 + OHBK_PASSPHRASE_SALT_LENGTH; // 26
  const OHBK_PASSPHRASE_MIN_BLOB_LENGTH =
    OHBK_PASSPHRASE_PREFIX_LENGTH + OHBK_NONCE_LENGTH + OHBK_MAC_LENGTH; // 54
  const OHBK_PASSPHRASE_DEFAULT_ITERATIONS = 210000;
  const OHBK_PASSPHRASE_MIN_ITERATIONS = 100000;
  const OHBK_PASSPHRASE_MAX_ITERATIONS = 5000000;
  const OHBK_PASSPHRASE_MAX_BLOB_LENGTH = 256 * 1024 * 1024; // 256 MB for local media vaults

  const DEFAULT_GHOST_BACKUP_CONTEXT = 'ghost-backup/v1';
  const APP_BACKUP_CONTEXTS = Object.freeze({
    folio: 'folio-backup/v1',
    lucida: 'lucida-backup/v1',
    tally: 'tally-backup/v1',
  });

  const BIP39_PBKDF2_ITERATIONS = 2048;
  const BIP39_SEED_LENGTH = 64;
  const VALID_MNEMONIC_WORD_COUNTS = new Set([12, 15, 18, 21, 24]);

  const LEGACY_INFO = Object.freeze({
    encryption: 'openhearth.encryption.v1',
    syncEncryption: 'openhearth.sync.encryption.v1',
    auth: 'openhearth.auth.v1',
    recovery: 'openhearth.recovery.v1',
    syncChannel: 'openhearth.sync.channel.v1',
  });

  const DOMAIN_SUFFIX = Object.freeze({
    encryption: 'encryption.v1',
    syncEncryption: 'sync.encryption.v1',
    auth: 'auth.v1',
    recovery: 'recovery.v1',
    syncChannel: 'sync.channel.v1',
  });

  const APP_DOMAIN_PATTERN = /^[a-z0-9]+$/;
  const RESERVED_APP_DOMAINS = new Set(['encryption', 'sync', 'auth', 'recovery', 'channel']);

  const textEncoder = new TextEncoder();
  const textDecoder = new TextDecoder();

  class BackupFormatError extends Error {
    constructor(message) {
      super(message);
      this.name = 'BackupFormatError';
    }
  }

  class BackupCryptoError extends Error {
    constructor(message) {
      super(message);
      this.name = 'BackupCryptoError';
    }
  }

  function getWebCrypto() {
    const c = globalScope.crypto;
    if (!c || !c.subtle || typeof c.getRandomValues !== 'function') {
      throw new Error('WebCrypto API (crypto.subtle) is required.');
    }
    return c;
  }

  function toUint8Array(input, label) {
    if (input instanceof Uint8Array) return input;
    if (input instanceof ArrayBuffer) return new Uint8Array(input);
    if (ArrayBuffer.isView(input)) {
      return new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
    }
    throw new TypeError(`${label || 'input'} must be a Uint8Array or ArrayBuffer`);
  }

  function concatBytes(...arrays) {
    let total = 0;
    for (let i = 0; i < arrays.length; i++) total += arrays[i].length;
    const out = new Uint8Array(total);
    let offset = 0;
    for (let i = 0; i < arrays.length; i++) {
      out.set(arrays[i], offset);
      offset += arrays[i].length;
    }
    return out;
  }

  function constantTimeEqual(a, b) {
    if (a.length !== b.length) return false;
    let diff = 0;
    for (let i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff === 0;
  }

  function bytesToHex(bytes) {
    const arr = toUint8Array(bytes, 'bytes');
    let hex = '';
    for (let i = 0; i < arr.length; i++) {
      hex += arr[i].toString(16).padStart(2, '0');
    }
    return hex;
  }

  function hexToBytes(hex) {
    if (typeof hex !== 'string' || hex.length % 2 !== 0 || !/^[0-9a-fA-F]*$/.test(hex)) {
      throw new TypeError('Invalid hex string');
    }
    const out = new Uint8Array(hex.length / 2);
    for (let i = 0; i < out.length; i++) {
      out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
    }
    return out;
  }

  /* ---------------------------------------------------------------------- */
  /* RFC 8439 ChaCha20-Poly1305 IETF AEAD (Pure JS, Zero Dependencies)      */
  /* ---------------------------------------------------------------------- */

  function readU32LE(buf, offset) {
    return (
      (buf[offset] |
        (buf[offset + 1] << 8) |
        (buf[offset + 2] << 16) |
        (buf[offset + 3] << 24)) >>>
      0
    );
  }

  function writeU32LE(buf, offset, value) {
    buf[offset] = value & 0xff;
    buf[offset + 1] = (value >>> 8) & 0xff;
    buf[offset + 2] = (value >>> 16) & 0xff;
    buf[offset + 3] = (value >>> 24) & 0xff;
  }

  function writeU64LE(buf, offset, value) {
    let v = BigInt(value);
    for (let i = 0; i < 8; i++) {
      buf[offset + i] = Number(v & 0xffn);
      v >>= 8n;
    }
  }

  function rotl32(v, bits) {
    return ((v << bits) | (v >>> (32 - bits))) >>> 0;
  }

  function quarterRound(s, a, b, c, d) {
    s[a] = (s[a] + s[b]) >>> 0;
    s[d] = rotl32(s[d] ^ s[a], 16);
    s[c] = (s[c] + s[d]) >>> 0;
    s[b] = rotl32(s[b] ^ s[c], 12);
    s[a] = (s[a] + s[b]) >>> 0;
    s[d] = rotl32(s[d] ^ s[a], 8);
    s[c] = (s[c] + s[d]) >>> 0;
    s[b] = rotl32(s[b] ^ s[c], 7);
  }

  function chacha20Block(key, counter, nonce) {
    const state = new Uint32Array(16);
    // "expand 32-byte k"
    state[0] = 0x61707865;
    state[1] = 0x3320646e;
    state[2] = 0x79622d32;
    state[3] = 0x6b206574;

    for (let i = 0; i < 8; i++) {
      state[4 + i] = readU32LE(key, i * 4);
    }
    state[12] = counter >>> 0;
    state[13] = readU32LE(nonce, 0);
    state[14] = readU32LE(nonce, 4);
    state[15] = readU32LE(nonce, 8);

    const w = new Uint32Array(state);
    for (let i = 0; i < 10; i++) {
      // Column rounds
      quarterRound(w, 0, 4, 8, 12);
      quarterRound(w, 1, 5, 9, 13);
      quarterRound(w, 2, 6, 10, 14);
      quarterRound(w, 3, 7, 11, 15);
      // Diagonal rounds
      quarterRound(w, 0, 5, 10, 15);
      quarterRound(w, 1, 6, 11, 12);
      quarterRound(w, 2, 7, 8, 13);
      quarterRound(w, 3, 4, 9, 14);
    }

    const out = new Uint8Array(64);
    for (let i = 0; i < 16; i++) {
      writeU32LE(out, i * 4, (w[i] + state[i]) >>> 0);
    }
    return out;
  }

  function chacha20Xor(key, initialCounter, nonce, input) {
    const blockCount = Math.ceil(input.length / 64);
    if (initialCounter + blockCount > 0x100000000) {
      throw new BackupCryptoError('ChaCha20 counter overflow');
    }
    const output = new Uint8Array(input.length);
    for (let blockIdx = 0; blockIdx < blockCount; blockIdx++) {
      const keystream = chacha20Block(key, (initialCounter + blockIdx) >>> 0, nonce);
      const start = blockIdx * 64;
      const end = Math.min(start + 64, input.length);
      for (let i = start; i < end; i++) {
        output[i] = input[i] ^ keystream[i - start];
      }
    }
    return output;
  }

  const POLY1305_P = (1n << 130n) - 5n;
  const POLY1305_R_CLAMP = 0x0ffffffc0ffffffc0ffffffc0fffffffn;
  const MASK_128 = (1n << 128n) - 1n;

  function readU128LE(buf, offset) {
    const w0 = BigInt(readU32LE(buf, offset));
    const w1 = BigInt(readU32LE(buf, offset + 4));
    const w2 = BigInt(readU32LE(buf, offset + 8));
    const w3 = BigInt(readU32LE(buf, offset + 12));
    return w0 | (w1 << 32n) | (w2 << 64n) | (w3 << 96n);
  }

  function poly1305Mac(otk32, data) {
    const r = readU128LE(otk32, 0) & POLY1305_R_CLAMP;
    const s = readU128LE(otk32, 16);
    let acc = 0n;

    for (let offset = 0; offset < data.length; offset += 16) {
      const len = Math.min(16, data.length - offset);
      let n;
      if (len === 16) {
        n = readU128LE(data, offset) | (1n << 128n);
      } else {
        n = 0n;
        for (let i = len - 1; i >= 0; i--) {
          n = (n << 8n) | BigInt(data[offset + i]);
        }
        n |= 1n << BigInt(len * 8);
      }
      acc = ((acc + n) * r) % POLY1305_P;
    }

    let tagInt = (acc + s) & MASK_128;
    const tag = new Uint8Array(16);
    for (let i = 0; i < 16; i++) {
      tag[i] = Number(tagInt & 0xffn);
      tagInt >>= 8n;
    }
    return tag;
  }

  function buildPoly1305AeadInput(aad, ciphertext) {
    const aadPad = (16 - (aad.length % 16)) % 16;
    const ctPad = (16 - (ciphertext.length % 16)) % 16;
    const total = aad.length + aadPad + ciphertext.length + ctPad + 16;
    const buf = new Uint8Array(total);
    let offset = 0;
    buf.set(aad, offset);
    offset += aad.length + aadPad;
    buf.set(ciphertext, offset);
    offset += ciphertext.length + ctPad;
    writeU64LE(buf, offset, aad.length);
    writeU64LE(buf, offset + 8, ciphertext.length);
    return buf;
  }

  function chacha20Poly1305Encrypt(plaintext, key, nonce, aad) {
    const pt = toUint8Array(plaintext, 'plaintext');
    const k = toUint8Array(key, 'key');
    const n = toUint8Array(nonce, 'nonce');
    const a = aad ? toUint8Array(aad, 'aad') : new Uint8Array(0);
    if (k.length !== 32) throw new RangeError(`Key must be 32 bytes; got ${k.length}`);
    if (n.length !== 12) throw new RangeError(`Nonce must be 12 bytes; got ${n.length}`);

    const otk = chacha20Block(k, 0, n).subarray(0, 32);
    const ciphertext = chacha20Xor(k, 1, n, pt);
    const macInput = buildPoly1305AeadInput(a, ciphertext);
    const mac = poly1305Mac(otk, macInput);
    return { nonce: Uint8Array.from(n), ciphertext, mac };
  }

  function chacha20Poly1305Decrypt(ciphertext, key, nonce, mac, aad) {
    const ct = toUint8Array(ciphertext, 'ciphertext');
    const k = toUint8Array(key, 'key');
    const n = toUint8Array(nonce, 'nonce');
    const m = toUint8Array(mac, 'mac');
    const a = aad ? toUint8Array(aad, 'aad') : new Uint8Array(0);
    if (k.length !== 32) throw new RangeError(`Key must be 32 bytes; got ${k.length}`);
    if (n.length !== 12) throw new RangeError(`Nonce must be 12 bytes; got ${n.length}`);
    if (m.length !== 16) throw new RangeError(`MAC must be 16 bytes; got ${m.length}`);

    const otk = chacha20Block(k, 0, n).subarray(0, 32);
    const macInput = buildPoly1305AeadInput(a, ct);
    const expectedMac = poly1305Mac(otk, macInput);
    if (!constantTimeEqual(m, expectedMac)) {
      throw new BackupCryptoError('ChaCha20-Poly1305 authentication failed');
    }
    return chacha20Xor(k, 1, n, ct);
  }

  /* ---------------------------------------------------------------------- */
  /* Key Derivation (BIP39 PBKDF2-SHA512 + HKDF-SHA256 matching Dart)       */
  /* ---------------------------------------------------------------------- */

  function normalizeRecoveryPhrase(phrase) {
    if (typeof phrase !== 'string') {
      throw new TypeError('Recovery phrase must be a string');
    }
    const normalized = phrase.normalize('NFKD').trim().toLowerCase().split(/\s+/).filter(Boolean);
    if (!VALID_MNEMONIC_WORD_COUNTS.has(normalized.length)) {
      throw new RangeError(
        `Recovery phrase must contain 12, 15, 18, 21, or 24 words; got ${normalized.length}`
      );
    }
    return normalized.join(' ');
  }

  async function deriveSeedFromPhrase(phrase, options) {
    const opts = options || {};
    const normalizedPhrase = normalizeRecoveryPhrase(phrase);
    const passphrase = typeof opts.passphrase === 'string' ? opts.passphrase.normalize('NFKD') : '';
    const wc = getWebCrypto();
    const baseKey = await wc.subtle.importKey(
      'raw',
      textEncoder.encode(normalizedPhrase),
      'PBKDF2',
      false,
      ['deriveBits']
    );
    const bits = await wc.subtle.deriveBits(
      {
        name: 'PBKDF2',
        salt: textEncoder.encode('mnemonic' + passphrase),
        iterations: BIP39_PBKDF2_ITERATIONS,
        hash: 'SHA-512',
      },
      baseKey,
      BIP39_SEED_LENGTH * 8
    );
    return new Uint8Array(bits);
  }

  function validateAppDomain(appDomain) {
    if (appDomain === null || appDomain === undefined) return;
    if (typeof appDomain !== 'string' || !APP_DOMAIN_PATTERN.test(appDomain)) {
      throw new RangeError(
        `appDomain "${appDomain}" must be one or more lowercase ASCII letters/digits ([a-z0-9]+)`
      );
    }
    if (RESERVED_APP_DOMAINS.has(appDomain)) {
      throw new RangeError(
        `appDomain "${appDomain}" is reserved (collides with a frozen legacy info-string segment)`
      );
    }
  }

  function buildInfoString(legacyInfo, suffix, appDomain) {
    return appDomain === null || appDomain === undefined
      ? legacyInfo
      : `openhearth.${appDomain}.${suffix}`;
  }

  async function hkdfExpandSha256(ikmBytes, infoString) {
    const wc = getWebCrypto();
    const baseKey = await wc.subtle.importKey('raw', ikmBytes, 'HKDF', false, ['deriveBits']);
    const bits = await wc.subtle.deriveBits(
      {
        name: 'HKDF',
        hash: 'SHA-256',
        salt: new Uint8Array(0), // Matches Dart KeyDerivation (empty salt)
        info: textEncoder.encode(infoString),
      },
      baseKey,
      256
    );
    return new Uint8Array(bits);
  }

  async function deriveKeysFromSeed(seed, options) {
    const s = toUint8Array(seed, 'seed');
    if (s.length !== BIP39_SEED_LENGTH) {
      throw new RangeError(`Seed must be 64 bytes; got ${s.length}`);
    }
    const appDomain = options && options.appDomain !== undefined ? options.appDomain : null;
    validateAppDomain(appDomain);

    const [masterEncryptionKey, syncKey, authKey, recoveryKey, syncChannelId] = await Promise.all([
      hkdfExpandSha256(s, buildInfoString(LEGACY_INFO.encryption, DOMAIN_SUFFIX.encryption, appDomain)),
      hkdfExpandSha256(
        s,
        buildInfoString(LEGACY_INFO.syncEncryption, DOMAIN_SUFFIX.syncEncryption, appDomain)
      ),
      hkdfExpandSha256(s, buildInfoString(LEGACY_INFO.auth, DOMAIN_SUFFIX.auth, appDomain)),
      hkdfExpandSha256(s, buildInfoString(LEGACY_INFO.recovery, DOMAIN_SUFFIX.recovery, appDomain)),
      hkdfExpandSha256(
        s,
        buildInfoString(LEGACY_INFO.syncChannel, DOMAIN_SUFFIX.syncChannel, appDomain)
      ),
    ]);

    return {
      masterEncryptionKey,
      syncKey,
      authKey,
      recoveryKey,
      syncChannelId,
    };
  }

  async function deriveMasterKeyFromPhrase(phrase, options) {
    const opts = options || {};
    const seed = await deriveSeedFromPhrase(phrase, { passphrase: opts.passphrase });
    const keys = await deriveKeysFromSeed(seed, { appDomain: opts.appDomain ?? null });
    seed.fill(0);
    return keys.masterEncryptionKey;
  }

  async function deriveKeyFromSecret(secret, domain) {
    const s = toUint8Array(secret, 'secret');
    if (s.length === 0) throw new RangeError('secret must not be empty');
    if (typeof domain !== 'string' || domain.length === 0) {
      throw new RangeError('domain must not be empty');
    }
    return hkdfExpandSha256(s, domain);
  }

  /* ---------------------------------------------------------------------- */
  /* OHBK v2 Binary Wire Format (Suite 0x01 ChaCha20 & Suite 0x02 Passphrase)*/
  /* ---------------------------------------------------------------------- */

  function hasOhbkMagic(bytes) {
    if (!bytes || bytes.length < 4) return false;
    return (
      bytes[0] === OHBK_MAGIC[0] &&
      bytes[1] === OHBK_MAGIC[1] &&
      bytes[2] === OHBK_MAGIC[2] &&
      bytes[3] === OHBK_MAGIC[3]
    );
  }

  function inspectOhbkHeader(input) {
    const bytes = toUint8Array(input, 'blob');
    if (bytes.length < OHBK_HEADER_LENGTH || !hasOhbkMagic(bytes)) {
      return { isOhbk: false, version: null, suite: null, suiteName: null };
    }
    const version = bytes[4];
    const suite = bytes[5];
    let suiteName = 'unknown';
    if (suite === OHBK_SUITE_CHACHA20_POLY1305) suiteName = 'chacha20-poly1305';
    else if (suite === OHBK_SUITE_PBKDF2_AES256_GCM) suiteName = 'pbkdf2-aes-256-gcm';
    return { isOhbk: true, version, suite, suiteName };
  }

  function buildV2Header(version, suite) {
    const header = new Uint8Array(OHBK_HEADER_LENGTH);
    header.set(OHBK_MAGIC, 0);
    header[4] = version;
    header[5] = suite;
    return header;
  }

  function buildV2Aad(prefixBytes, context) {
    return concatBytes(prefixBytes, textEncoder.encode(context));
  }

  async function exportOhbkV2(appData, key, options) {
    const opts = options || {};
    const pt = toUint8Array(appData, 'appData');
    const k = toUint8Array(key, 'key');
    if (k.length !== 32) {
      throw new RangeError(`Key must be 32 bytes; got ${k.length}`);
    }
    const context = opts.context !== undefined ? opts.context : DEFAULT_GHOST_BACKUP_CONTEXT;
    const maxBlobLength =
      opts.maxBlobLength !== undefined ? opts.maxBlobLength : OHBK_MAX_BLOB_LENGTH;

    const blobLength = OHBK_MIN_BLOB_LENGTH + pt.length;
    if (blobLength > maxBlobLength) {
      throw new BackupFormatError(
        `Backup too large: maximum ${maxBlobLength} bytes, blob would be ${blobLength}`
      );
    }

    const header = buildV2Header(OHBK_VERSION_CURRENT, OHBK_SUITE_CHACHA20_POLY1305);
    const aad = buildV2Aad(header, context);
    const nonce = opts.nonce
      ? toUint8Array(opts.nonce, 'nonce')
      : getWebCrypto().getRandomValues(new Uint8Array(OHBK_NONCE_LENGTH));
    const envelope = chacha20Poly1305Encrypt(pt, k, nonce, aad);
    return concatBytes(header, envelope.nonce, envelope.mac, envelope.ciphertext);
  }

  async function importOhbkV2(blob, key, options) {
    const opts = options || {};
    const bytes = toUint8Array(blob, 'blob');
    const k = toUint8Array(key, 'key');
    if (k.length !== 32) {
      throw new RangeError(`Key must be 32 bytes; got ${k.length}`);
    }
    const context = opts.context !== undefined ? opts.context : DEFAULT_GHOST_BACKUP_CONTEXT;
    const maxBlobLength =
      opts.maxBlobLength !== undefined ? opts.maxBlobLength : OHBK_MAX_BLOB_LENGTH;

    if (bytes.length < OHBK_MIN_BLOB_LENGTH) {
      throw new BackupFormatError(
        `Blob too short: expected at least ${OHBK_MIN_BLOB_LENGTH} bytes, got ${bytes.length}`
      );
    }
    if (bytes.length > maxBlobLength) {
      throw new BackupFormatError(
        `Blob too large: maximum ${maxBlobLength} bytes, got ${bytes.length}`
      );
    }
    if (!hasOhbkMagic(bytes)) {
      throw new BackupFormatError('Invalid magic bytes (expected OHBK binary header)');
    }

    const version = bytes[4];
    if (version !== OHBK_VERSION_CURRENT && version !== OHBK_VERSION_LEGACY) {
      throw new BackupFormatError(
        `Unsupported version: 0x${version.toString(16).padStart(2, '0')}`
      );
    }

    const suite = bytes[5];
    if (suite !== OHBK_SUITE_CHACHA20_POLY1305) {
      throw new BackupFormatError(
        `Unsupported cipher suite: 0x${suite.toString(16).padStart(2, '0')}`
      );
    }

    const nonceEnd = OHBK_HEADER_LENGTH + OHBK_NONCE_LENGTH;
    const macEnd = nonceEnd + OHBK_MAC_LENGTH;
    const nonce = bytes.subarray(OHBK_HEADER_LENGTH, nonceEnd);
    const mac = bytes.subarray(nonceEnd, macEnd);
    const ciphertext = bytes.subarray(macEnd);

    const aad =
      version === OHBK_VERSION_CURRENT
        ? buildV2Aad(bytes.subarray(0, OHBK_HEADER_LENGTH), context)
        : new Uint8Array(0);

    return chacha20Poly1305Decrypt(ciphertext, k, nonce, mac, aad);
  }

  async function derivePassphraseAesKey(passphrase, salt, iterations) {
    if (typeof passphrase !== 'string' || passphrase.length === 0) {
      throw new RangeError('Passphrase must be a non-empty string');
    }
    const wc = getWebCrypto();
    const baseKey = await wc.subtle.importKey(
      'raw',
      textEncoder.encode(passphrase),
      'PBKDF2',
      false,
      ['deriveKey']
    );
    return wc.subtle.deriveKey(
      {
        name: 'PBKDF2',
        salt,
        iterations,
        hash: 'SHA-256',
      },
      baseKey,
      { name: 'AES-GCM', length: 256 },
      false,
      ['encrypt', 'decrypt']
    );
  }

  async function exportOhbkPassphrase(appData, passphrase, options) {
    const opts = options || {};
    const pt = toUint8Array(appData, 'appData');
    const context = opts.context !== undefined ? opts.context : DEFAULT_GHOST_BACKUP_CONTEXT;
    const iterations =
      opts.iterations !== undefined ? opts.iterations : OHBK_PASSPHRASE_DEFAULT_ITERATIONS;
    const maxBlobLength =
      opts.maxBlobLength !== undefined ? opts.maxBlobLength : OHBK_PASSPHRASE_MAX_BLOB_LENGTH;

    if (
      !Number.isInteger(iterations) ||
      iterations < OHBK_PASSPHRASE_MIN_ITERATIONS ||
      iterations > OHBK_PASSPHRASE_MAX_ITERATIONS
    ) {
      throw new RangeError(
        `PBKDF2 iterations must be between ${OHBK_PASSPHRASE_MIN_ITERATIONS} and ${OHBK_PASSPHRASE_MAX_ITERATIONS}`
      );
    }

    const blobLength = OHBK_PASSPHRASE_MIN_BLOB_LENGTH + pt.length;
    if (blobLength > maxBlobLength) {
      throw new BackupFormatError(
        `Backup too large: maximum ${maxBlobLength} bytes, blob would be ${blobLength}`
      );
    }

    const wc = getWebCrypto();
    const salt = opts.salt
      ? toUint8Array(opts.salt, 'salt')
      : wc.getRandomValues(new Uint8Array(OHBK_PASSPHRASE_SALT_LENGTH));
    if (salt.length !== OHBK_PASSPHRASE_SALT_LENGTH) {
      throw new RangeError(`Salt must be ${OHBK_PASSPHRASE_SALT_LENGTH} bytes`);
    }
    const iv = opts.iv
      ? toUint8Array(opts.iv, 'iv')
      : wc.getRandomValues(new Uint8Array(OHBK_NONCE_LENGTH));
    if (iv.length !== OHBK_NONCE_LENGTH) {
      throw new RangeError(`IV must be ${OHBK_NONCE_LENGTH} bytes`);
    }

    const prefix = new Uint8Array(OHBK_PASSPHRASE_PREFIX_LENGTH);
    prefix.set(buildV2Header(OHBK_VERSION_CURRENT, OHBK_SUITE_PBKDF2_AES256_GCM), 0);
    const dv = new DataView(prefix.buffer);
    dv.setUint32(OHBK_HEADER_LENGTH, iterations, false);
    prefix.set(salt, OHBK_HEADER_LENGTH + 4);

    const aad = buildV2Aad(prefix, context);
    const aesKey = await derivePassphraseAesKey(passphrase, salt, iterations);
    const encryptedBuf = await wc.subtle.encrypt(
      { name: 'AES-GCM', iv, additionalData: aad, tagLength: 128 },
      aesKey,
      pt
    );
    const encrypted = new Uint8Array(encryptedBuf);
    const tagStart = encrypted.length - OHBK_MAC_LENGTH;
    const ciphertext = encrypted.subarray(0, tagStart);
    const tag = encrypted.subarray(tagStart);
    return concatBytes(prefix, iv, tag, ciphertext);
  }

  async function importOhbkPassphrase(blob, passphrase, options) {
    const opts = options || {};
    const bytes = toUint8Array(blob, 'blob');
    const context = opts.context !== undefined ? opts.context : DEFAULT_GHOST_BACKUP_CONTEXT;
    const maxBlobLength =
      opts.maxBlobLength !== undefined ? opts.maxBlobLength : OHBK_PASSPHRASE_MAX_BLOB_LENGTH;

    if (bytes.length < OHBK_PASSPHRASE_MIN_BLOB_LENGTH) {
      throw new BackupFormatError(
        `Blob too short: expected at least ${OHBK_PASSPHRASE_MIN_BLOB_LENGTH} bytes, got ${bytes.length}`
      );
    }
    if (bytes.length > maxBlobLength) {
      throw new BackupFormatError(
        `Blob too large: maximum ${maxBlobLength} bytes, got ${bytes.length}`
      );
    }
    if (!hasOhbkMagic(bytes)) {
      throw new BackupFormatError('Invalid magic bytes (expected OHBK binary header)');
    }
    if (bytes[4] !== OHBK_VERSION_CURRENT) {
      throw new BackupFormatError(
        `Unsupported version: 0x${bytes[4].toString(16).padStart(2, '0')}`
      );
    }
    if (bytes[5] !== OHBK_SUITE_PBKDF2_AES256_GCM) {
      throw new BackupFormatError(
        `Unsupported cipher suite: 0x${bytes[5].toString(16).padStart(2, '0')}`
      );
    }

    const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const iterations = dv.getUint32(OHBK_HEADER_LENGTH, false);
    if (
      iterations < OHBK_PASSPHRASE_MIN_ITERATIONS ||
      iterations > OHBK_PASSPHRASE_MAX_ITERATIONS
    ) {
      throw new BackupFormatError(`Invalid PBKDF2 iteration count: ${iterations}`);
    }

    const prefix = bytes.subarray(0, OHBK_PASSPHRASE_PREFIX_LENGTH);
    const salt = bytes.subarray(OHBK_HEADER_LENGTH + 4, OHBK_PASSPHRASE_PREFIX_LENGTH);
    const ivEnd = OHBK_PASSPHRASE_PREFIX_LENGTH + OHBK_NONCE_LENGTH;
    const tagEnd = ivEnd + OHBK_MAC_LENGTH;
    const iv = bytes.subarray(OHBK_PASSPHRASE_PREFIX_LENGTH, ivEnd);
    const tag = bytes.subarray(ivEnd, tagEnd);
    const ciphertext = bytes.subarray(tagEnd);

    const aad = buildV2Aad(prefix, context);
    const aesKey = await derivePassphraseAesKey(passphrase, salt, iterations);
    const combined = concatBytes(ciphertext, tag);

    try {
      const plainBuf = await getWebCrypto().subtle.decrypt(
        { name: 'AES-GCM', iv, additionalData: aad, tagLength: 128 },
        aesKey,
        combined
      );
      return new Uint8Array(plainBuf);
    } catch (_) {
      throw new BackupCryptoError('AES-256-GCM authentication failed');
    }
  }

  /* ---------------------------------------------------------------------- */
  /* Canonical Backup Envelope & Filename Guards                            */
  /* ---------------------------------------------------------------------- */

  function wrapBackupEnvelope({ appId, schemaVersion = 1, payload, createdAt = new Date() }) {
    if (typeof appId !== 'string' || !appId) {
      throw new TypeError('appId must be a non-empty string');
    }
    const iso = createdAt instanceof Date ? createdAt.toISOString() : String(createdAt);
    const envelope = {
      app: appId,
      schemaVersion,
      createdAt: iso,
      payload,
    };
    return textEncoder.encode(JSON.stringify(envelope));
  }

  function unwrapBackupEnvelope(input, { expectedAppId, maxSchemaVersion = 1 } = {}) {
    const rawText = typeof input === 'string' ? input : textDecoder.decode(toUint8Array(input));
    let parsed;
    try {
      parsed = JSON.parse(rawText);
    } catch (_) {
      throw new BackupFormatError('Backup payload is not valid JSON');
    }
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      throw new BackupFormatError('Backup payload must be a JSON object');
    }
    if (
      typeof parsed.app === 'string' &&
      typeof parsed.schemaVersion === 'number' &&
      parsed.payload &&
      typeof parsed.payload === 'object'
    ) {
      if (expectedAppId && parsed.app !== expectedAppId) {
        throw new BackupFormatError(
          `Not a backup for ${expectedAppId} (found app="${parsed.app}")`
        );
      }
      if (parsed.schemaVersion > maxSchemaVersion) {
        throw new BackupFormatError(
          `Backup schema v${parsed.schemaVersion} is newer than supported v${maxSchemaVersion}`
        );
      }
      return {
        app: parsed.app,
        schemaVersion: parsed.schemaVersion,
        createdAt: parsed.createdAt || null,
        payload: parsed.payload,
      };
    }
    throw new BackupFormatError('Missing canonical OpenHearth backup envelope fields');
  }

  function isForbiddenOhbkJsonFilename(filename) {
    return typeof filename === 'string' && /\.ohbk\.json$/i.test(filename.trim());
  }

  function makeEncryptedBackupFilename(prefix, dateIso) {
    const clean = String(prefix || 'openhearth').replace(/[^a-z0-9_-]/gi, '-');
    return `${clean}-${dateIso}.ohbk`;
  }

  function makePlaintextExportFilename(prefix, dateIso) {
    const clean = String(prefix || 'openhearth').replace(/[^a-z0-9_-]/gi, '-');
    return `${clean}-plaintext-${dateIso}.json`;
  }

  async function encryptBackupBlob({
    appId,
    schemaVersion = 1,
    payload,
    mode = 'passphrase',
    secret,
    context,
    legacyKey = false,
    createdAt = new Date(),
    maxBlobLength,
  }) {
    const aadContext =
      context !== undefined
        ? context
        : APP_BACKUP_CONTEXTS[appId] || DEFAULT_GHOST_BACKUP_CONTEXT;
    const envelopeBytes = wrapBackupEnvelope({ appId, schemaVersion, payload, createdAt });

    if (mode === 'phrase') {
      const key = await deriveMasterKeyFromPhrase(secret, {
        appDomain: legacyKey ? null : appId,
      });
      const bytes = await exportOhbkV2(envelopeBytes, key, {
        context: aadContext,
        maxBlobLength,
      });
      key.fill(0);
      return { bytes, mime: 'application/octet-stream', suite: OHBK_SUITE_CHACHA20_POLY1305 };
    }

    if (mode === 'passphrase') {
      if (typeof secret !== 'string' || secret.length < 4) {
        throw new RangeError('Backup passphrase must be at least 4 characters');
      }
      const bytes = await exportOhbkPassphrase(envelopeBytes, secret, {
        context: aadContext,
        maxBlobLength,
      });
      return { bytes, mime: 'application/octet-stream', suite: OHBK_SUITE_PBKDF2_AES256_GCM };
    }

    throw new RangeError(`Unsupported backup encryption mode: ${mode}`);
  }

  async function decryptBackupBlob({
    bytes,
    expectedAppId,
    maxSchemaVersion = 1,
    secret,
    context,
    legacyKey = false,
    maxBlobLength,
  }) {
    const arr = toUint8Array(bytes, 'bytes');
    const header = inspectOhbkHeader(arr);
    if (!header.isOhbk) {
      throw new BackupFormatError(
        'Not an encrypted binary OHBK file. For unencrypted JSON exports, use Import Plaintext JSON (.json).'
      );
    }

    const aadContext =
      context !== undefined
        ? context
        : APP_BACKUP_CONTEXTS[expectedAppId] || DEFAULT_GHOST_BACKUP_CONTEXT;

    let plainBytes;
    if (header.suite === OHBK_SUITE_CHACHA20_POLY1305) {
      const key = await deriveMasterKeyFromPhrase(secret, {
        appDomain: legacyKey ? null : expectedAppId,
      });
      try {
        plainBytes = await importOhbkV2(arr, key, { context: aadContext, maxBlobLength });
      } finally {
        key.fill(0);
      }
    } else if (header.suite === OHBK_SUITE_PBKDF2_AES256_GCM) {
      if (typeof secret !== 'string' || secret.length === 0) {
        throw new RangeError('Enter the backup passphrase to decrypt this .ohbk file');
      }
      plainBytes = await importOhbkPassphrase(arr, secret, { context: aadContext, maxBlobLength });
    } else {
      throw new BackupFormatError(
        `Unsupported OHBK cipher suite: 0x${header.suite.toString(16).padStart(2, '0')}`
      );
    }

    const unwrapped = unwrapBackupEnvelope(plainBytes, {
      expectedAppId,
      maxSchemaVersion,
    });
    return {
      ...unwrapped,
      suite: header.suite,
      suiteName: header.suiteName,
      version: header.version,
    };
  }

  const api = Object.freeze({
    OHBK_MAGIC,
    OHBK_VERSION_LEGACY,
    OHBK_VERSION_CURRENT,
    OHBK_SUITE_CHACHA20_POLY1305,
    OHBK_SUITE_PBKDF2_AES256_GCM,
    OHBK_HEADER_LENGTH,
    OHBK_NONCE_LENGTH,
    OHBK_MAC_LENGTH,
    OHBK_MIN_BLOB_LENGTH,
    OHBK_MAX_BLOB_LENGTH,
    OHBK_PASSPHRASE_SALT_LENGTH,
    OHBK_PASSPHRASE_PREFIX_LENGTH,
    OHBK_PASSPHRASE_MIN_BLOB_LENGTH,
    OHBK_PASSPHRASE_DEFAULT_ITERATIONS,
    OHBK_PASSPHRASE_MIN_ITERATIONS,
    OHBK_PASSPHRASE_MAX_ITERATIONS,
    OHBK_PASSPHRASE_MAX_BLOB_LENGTH,
    DEFAULT_GHOST_BACKUP_CONTEXT,
    APP_BACKUP_CONTEXTS,
    BackupFormatError,
    BackupCryptoError,
    bytesToHex,
    hexToBytes,
    chacha20Block,
    chacha20Xor,
    poly1305Mac,
    chacha20Poly1305Encrypt,
    chacha20Poly1305Decrypt,
    normalizeRecoveryPhrase,
    deriveSeedFromPhrase,
    validateAppDomain,
    deriveKeysFromSeed,
    deriveMasterKeyFromPhrase,
    deriveKeyFromSecret,
    hasOhbkMagic,
    inspectOhbkHeader,
    exportOhbkV2,
    importOhbkV2,
    exportOhbkPassphrase,
    importOhbkPassphrase,
    wrapBackupEnvelope,
    unwrapBackupEnvelope,
    isForbiddenOhbkJsonFilename,
    makeEncryptedBackupFilename,
    makePlaintextExportFilename,
    encryptBackupBlob,
    decryptBackupBlob,
  });

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = api;
  }
  globalScope.OpenHearthOhbk = api;
})(typeof globalThis !== 'undefined' ? globalThis : self);
