// Run after `npm run build`: `npm test`.
//
// The home page is the public landing page (board-0176: the one link on the
// Christmas card). These checks hold the owner's rulings for its app cards.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
import { cards, footerText, homePage, hrefs } from './site.mjs';
import { readTextFiles, toPlainText } from './claims.mjs';

const DIST = fileURLToPath(new URL('../../dist', import.meta.url));

// The 21 OpenHearth apps and companion tools, by name and link target id.
// A card's id is a public link target (for example #trellis): keep it.
const APPS = [
  ['Sundial', 'sundial'],
  ['Furrow', 'furrow'],
  ['Bulwark', 'bulwark'],
  ['Peckish', 'peckish'],
  ['WeatherGlass', 'weatherglass'],
  ['NightGlass', 'nightglass'],
  ['Parlour', 'parlour'],
  ['Lilt', 'lilt'],
  ['Punctum Temporis', 'punctumtemporis'],
  ['Lullaby', 'lullaby'],
  ['Trellis', 'trellis'],
  ['Hatch', 'hatch'],
  ['StillLife', 'stilllife'],
  ['Reckon', 'reckon'],
  ['Mantle', 'mantle'],
  ['Porch', 'porch'],
  ['glean', 'glean'],
  ['Domovoi', 'domovoi'],
  ['OpenHearth Courier', 'courier'],
  ['OpenHearth Model Zoo (v0-models)', 'model-zoo'],
  ['OpenHearth Slow TV', 'slowtv'],
];

const INTRO =
  'Free apps for family life. Open any of them in your browser, on a phone or a computer. ' +
  'What you save stays on your device unless you choose to share it. No accounts, no ads.';

// Owner: "sideloading is FOSS freedom." Never remove or reword this line.
const SIDELOAD =
  'Each app is a Progressive Web App: open it in your phone\'s browser and choose ' +
  '“Install” / “Add to Home screen” to keep it offline. Android users can also sideload the APK.';

const home = () => homePage(DIST);
const byId = (id) => cards(home()).find((c) => c.id === id);

test('every one of the 21 OpenHearth entries has a card, with its link target id', () => {
  const found = cards(home()).map((c) => [c.name, c.id]);
  assert.deepEqual(found, APPS);
});

test('every card has a colon-free name and one plain line with no em dash', () => {
  for (const c of cards(home())) {
    assert.ok(c.name, `${c.id} has no name`);
    assert.ok(!c.name.includes(':'), `${c.name} contains a colon`);
    assert.ok(c.line, `${c.name} has no line`);
    assert.ok(!c.line.includes('\u2014'), `${c.name}'s line has an em dash: ${c.line}`);
  }
});

test('no built HTML page contains a Unicode em dash', () => {
  const htmlFiles = readTextFiles(DIST).filter((f) => f.path.endsWith('.html'));
  assert.ok(htmlFiles.length >= 4, 'expected built HTML pages');
  for (const f of htmlFiles) {
    assert.ok(!f.text.includes('\u2014'), `${f.path} contains a Unicode em dash`);
    assert.ok(!new RegExp('&' + 'mdash;', 'i').test(f.text), `${f.path} contains HTML em-dash entity`);
  }
});

test('the hero shows the final intro, word for word', () => {
  assert.ok(toPlainText(home()).includes(INTRO));
});

test('every card with an APK link shows "Android APK ↓"', () => {
  const withApk = cards(home()).filter((c) => hrefs(c.html).some((h) => /\.apk$/i.test(h)));
  assert.ok(withApk.length >= 15, `only ${withApk.length} cards link an APK`);
  for (const c of withApk) {
    assert.match(c.text, /Android APK ↓/, `${c.name} links an APK without the button text`);
  }
});

test('the sideload line is in the footer, word for word', () => {
  const footer = footerText(home());
  assert.ok(footer, 'the home page has no footer');
  assert.ok(footer.includes(SIDELOAD), `footer is: ${footer}`);
});

test('Trellis keeps its web app and APK links', () => {
  const links = hrefs(byId('trellis').html);
  assert.ok(links.includes('https://levitatingflyfisher.github.io/Trellis/'));
  assert.ok(links.includes('https://github.com/levitatingflyfisher/Trellis/releases/latest/download/Trellis.apk'));
});

test('porch says its web preview is paused and keeps the APK', () => {
  const c = byId('porch');
  assert.match(c.text, /Web preview paused →/);
  assert.match(c.text, /Android APK ↓/);
  const links = hrefs(c.html);
  assert.ok(links.includes('https://levitatingflyfisher.github.io/porch/'));
  assert.ok(links.includes('https://github.com/levitatingflyfisher/levitatingflyfisher.github.io/releases/download/porch-preview/Porch.apk'));
});

test('glean keeps its web viewer, desktop downloads by OS and "All desktop platforms"', () => {
  const c = byId('glean');
  assert.match(c.text, /Web viewer →/);
  assert.match(c.text, /All desktop platforms/);
  const all = c.html;
  const base = 'https://github.com/levitatingflyfisher/levitatingflyfisher.github.io/releases/';
  for (const asset of [
    'download/glean-desktop-v0/glean-windows-setup.exe',
    'download/glean-desktop-v0/glean-macos.dmg',
    'download/glean-desktop-v0/glean-x86_64.AppImage',
    'tag/glean-desktop-v0',
  ]) {
    assert.ok(all.includes(base + asset), `glean is missing ${asset}`);
  }
  assert.ok(hrefs(all).includes('https://levitatingflyfisher.github.io/glean/'));
});

test('new companion entries render Domovoi, Courier, Model Zoo, and Slow TV cleanly', () => {
  assert.match(byId('domovoi').text, /17\.9 MB/);
  assert.match(byId('domovoi').text, /stove-linux-x64/);
  assert.match(byId('courier').text, /RFC 9382 SPAKE2/);
  assert.match(byId('courier').text, /4 MiB/);
  assert.match(byId('model-zoo').text, /SHA-256/);
  assert.match(byId('slowtv').text, /25 verified/);
  assert.match(byId('slowtv').text, /FAT32 USB/);
});

test('no font or script comes from another server', () => {
  const html = home();
  const outside = [
    ...html.matchAll(/<link\b[^>]*href="(https?:)?\/\/[^"]*"[^>]*>/gi),
    ...html.matchAll(/<script\b[^>]*src="(https?:)?\/\/[^"]*"[^>]*>/gi),
  ].map((m) => m[0]);
  assert.deepEqual(outside, []);
  assert.match(html, /href="\/fonts\/fonts\.css"/);
});
