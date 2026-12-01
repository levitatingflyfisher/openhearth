import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PWAS_ROOT = path.resolve(__dirname, '..');
const REPO_ROOT = path.resolve(PWAS_ROOT, '../..');
const APPS = ['folio', 'lucida', 'tally'];

function readText(relPath) {
  return fs.readFileSync(path.join(PWAS_ROOT, relPath), 'utf8');
}

test('No PWA emits or references .ohbk.json anywhere', () => {
  for (const app of APPS) {
    for (const file of ['app.js', 'index.html', 'sw.js']) {
      const content = readText(`${app}/${file}`);
      assert.equal(
        /\.ohbk\.json/i.test(content),
        false,
        `${app}/${file} must not reference or emit .ohbk.json`
      );
    }
  }
});

test('All three PWAs wire shared ohbk.js, cache it in sw.js, and separate encrypted .ohbk from unencrypted .json', () => {
  for (const app of APPS) {
    const html = readText(`${app}/index.html`);
    const js = readText(`${app}/app.js`);
    const sw = readText(`${app}/sw.js`);

    // Shared helper loaded locally (zero external CDNs)
    assert.match(html, /<script\s+src="\.\.\/shared\/ohbk\.js"><\/script>/);
    assert.match(sw, /'\.\.\/shared\/ohbk\.js'/);
    assert.equal(
      /<(?:script|link)[^>]+(?:src|href)="https?:\/\//i.test(html),
      false,
      `${app}/index.html must not reference external CDNs`
    );

    // Real encrypted binary .ohbk export/restore path
    assert.match(js, /OHBK\.encryptBackupBlob\(/);
    assert.match(js, /OHBK\.decryptBackupBlob\(/);
    assert.match(js, /OHBK\.makeEncryptedBackupFilename\(/);

    // Explicit unencrypted plaintext .json export path with warning
    assert.match(js, /OHBK\.makePlaintextExportFilename\(/);
    assert.match(html, /Export Plaintext JSON \(\.json\)/);
    assert.match(html, /UNENCRYPTED/);

    // Never emit unencrypted JSON with a .ohbk extension
    assert.equal(
      /application\/json[\s\S]{0,120}\.ohbk(?!\.json)/i.test(js),
      false,
      `${app}/app.js must never download application/json as .ohbk`
    );

    // Valid JS syntax check
    assert.doesNotThrow(() => new vm.Script(js, { filename: `${app}/app.js` }));
    assert.doesNotThrow(() => new vm.Script(sw, { filename: `${app}/sw.js` }));
  }

  const sharedJs = readText('shared/ohbk.js');
  assert.doesNotThrow(() => new vm.Script(sharedJs, { filename: 'shared/ohbk.js' }));
});

test('web/pwas/folio categories match apps/Folio DocumentCategory values exactly', () => {
  const dartSource = fs.readFileSync(
    path.join(REPO_ROOT, 'apps/Folio/lib/models/vault_document.dart'),
    'utf8'
  );

  // Extract enum DocumentCategory entries from Dart source
  const enumMatch = dartSource.match(/enum DocumentCategory \{([\s\S]*?)\n\s*const DocumentCategory\(/);
  assert.ok(enumMatch, 'Expected DocumentCategory enum in vault_document.dart');

  const dartCategories = [];
  const entryRe = /id:\s*'([^']+)',\s*label:\s*'([^']+)',\s*shortLabel:\s*'([^']+)'/g;
  let m;
  while ((m = entryRe.exec(enumMatch[1])) !== null) {
    dartCategories.push({ id: m[1], label: m[2], shortLabel: m[3] });
  }
  assert.equal(dartCategories.length, 6, 'apps/Folio must define exactly 6 DocumentCategory values');

  const folioJs = readText('folio/app.js');
  const folioHtml = readText('folio/index.html');

  // Verify old diverged 5-folder array is gone
  assert.equal(
    folioJs.includes("['All', 'Insurance', 'Medical', 'Tax', 'IDs', 'Home']"),
    false,
    'Old diverged 5-folder array must be removed'
  );

  // Extract DOCUMENT_CATEGORIES from web/pwas/folio/app.js
  const pwaCategories = [];
  const jsEntryRe = /\{\s*id:\s*'([^']+)',\s*label:\s*'([^']+)',\s*shortLabel:\s*'([^']+)'\s*\}/g;
  while ((m = jsEntryRe.exec(folioJs)) !== null) {
    pwaCategories.push({ id: m[1], label: m[2], shortLabel: m[3] });
  }
  assert.deepEqual(
    pwaCategories,
    dartCategories,
    'web/pwas/folio DOCUMENT_CATEGORIES must match apps/Folio DocumentCategory values in order'
  );

  // Verify <select id="doc-folder-input"> options in folio/index.html match all 6 IDs
  const selectMatch = folioHtml.match(/<select id="doc-folder-input">([\s\S]*?)<\/select>/);
  assert.ok(selectMatch, 'Expected doc-folder-input select in folio/index.html');
  const htmlOptionValues = Array.from(selectMatch[1].matchAll(/<option value="([^"]+)">/g)).map(
    (x) => x[1]
  );
  assert.deepEqual(
    htmlOptionValues,
    dartCategories.map((c) => c.id),
    'folio/index.html category options must match all 6 DocumentCategory IDs'
  );
});

test('Zero em-dashes and zero banned words across web/pwas text files', () => {
  const filesToCheck = [
    'shared/ohbk.js',
    'folio/app.js',
    'folio/index.html',
    'folio/sw.js',
    'lucida/app.js',
    'lucida/index.html',
    'lucida/sw.js',
    'tally/app.js',
    'tally/index.html',
    'tally/sw.js',
    'test/ohbk_crypto.test.mjs',
    'test/pwas_conformance.test.mjs',
  ];

  for (const rel of filesToCheck) {
    const text = readText(rel);
    assert.equal(text.includes('\u2014'), false, `${rel} contains an em-dash`);
    // Avoid writing literal banned tokens here by checking via code points / char classes
    assert.equal(/\bq[u]iet/i.test(text), false, `${rel} contains a banned word`);
    assert.equal(/\bs[e]am/i.test(text), false, `${rel} contains a banned word`);
    assert.equal(/sm[o]ke\s+test/i.test(text), false, `${rel} contains a banned phrase`);
  }
});
