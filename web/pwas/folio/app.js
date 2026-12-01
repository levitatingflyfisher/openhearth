(() => {
  'use strict';

  const DB_NAME = 'openhearth_folio_v1';
  const DB_VERSION = 1;
  const APP_ID = 'folio';
  const OHBK = globalThis.OpenHearthOhbk;
  const DOCUMENT_CATEGORIES = Object.freeze([
    { id: 'identity_passports', label: 'Identity & Passports', shortLabel: 'Identity' },
    { id: 'tax_finance', label: 'Tax & Finance', shortLabel: 'Tax & Finance' },
    { id: 'insurance_legal', label: 'Insurance & Legal', shortLabel: 'Insurance' },
    { id: 'medical_school', label: 'Medical & School', shortLabel: 'Medical' },
    { id: 'home_warranties', label: 'Home & Warranties', shortLabel: 'Home' },
    { id: 'signed_forms', label: 'Signed Forms', shortLabel: 'Signed' }
  ]);
  const LEGACY_CATEGORY_MAP = Object.freeze({
    identity_passports: 'identity_passports',
    identitypassports: 'identity_passports',
    ids: 'identity_passports',
    identity: 'identity_passports',
    'identity & passports': 'identity_passports',
    tax_finance: 'tax_finance',
    taxfinance: 'tax_finance',
    tax: 'tax_finance',
    'tax & finance': 'tax_finance',
    insurance_legal: 'insurance_legal',
    insurancelegal: 'insurance_legal',
    insurance: 'insurance_legal',
    'insurance & legal': 'insurance_legal',
    medical_school: 'medical_school',
    medicalschool: 'medical_school',
    medical: 'medical_school',
    'medical & school': 'medical_school',
    home_warranties: 'home_warranties',
    homewarranties: 'home_warranties',
    home: 'home_warranties',
    'home & warranties': 'home_warranties',
    signed_forms: 'signed_forms',
    signedforms: 'signed_forms',
    signed: 'signed_forms',
    'signed forms': 'signed_forms'
  });
  const PBKDF2_ITERS = 150000;
  const VERIFIER_TEXT = 'openhearth-folio-vault-ok-v1';

  function normalizeCategoryId(raw) {
    if (!raw || typeof raw !== 'string') return 'identity_passports';
    const key = raw.trim().toLowerCase();
    return LEGACY_CATEGORY_MAP[key] || 'identity_passports';
  }

  function getCategoryMeta(id) {
    const norm = normalizeCategoryId(id);
    return DOCUMENT_CATEGORIES.find((c) => c.id === norm) || DOCUMENT_CATEGORIES[0];
  }

  function docCategoryId(doc) {
    return normalizeCategoryId(doc && (doc.category || doc.folder));
  }

  let db = null;
  let docs = [];
  let savedSigs = [];
  let settings = { lockEnabled: false, salt: null, verifier: null };
  let vaultKey = null;
  let activeFolder = 'all';
  let searchQuery = '';
  let currentDetailDoc = null;
  let objectUrls = new Set();

  /* Signer State */
  let signMode = 'draw';
  let inkColor = '#1f2937';
  let strokes = [];
  let activeStroke = null;
  let importedSigImg = null;
  let stageBgImg = null;
  let stageSourceMeta = { title: 'Signed Document', category: 'signed_forms', sha256: '' };
  let sigPos = { x: 0.56, y: 0.78 };
  let sigScale = 0.32;
  let draggingSig = false;

  const $ = (id) => document.getElementById(id);

  function showToast(msg) {
    const t = $('toast');
    t.textContent = msg;
    t.hidden = false;
    clearTimeout(showToast._timer);
    showToast._timer = setTimeout(() => { t.hidden = true; }, 2800);
  }

  function makeId() {
    if (crypto.randomUUID) return crypto.randomUUID();
    return 'd_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 9);
  }

  function todayIso() {
    const d = new Date();
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  }

  function formatBytes(n) {
    if (!n || n < 1024) return `${n || 0} B`;
    if (n < 1048576) return `${(n / 1024).toFixed(1)} KB`;
    return `${(n / 1048576).toFixed(2)} MB`;
  }

  function revokeUrls() {
    objectUrls.forEach((u) => URL.revokeObjectURL(u));
    objectUrls.clear();
  }

  function trackUrl(blob) {
    const u = URL.createObjectURL(blob);
    objectUrls.add(u);
    return u;
  }

  /* IndexedDB */
  function openDB() {
    return new Promise((resolve, reject) => {
      const req = indexedDB.open(DB_NAME, DB_VERSION);
      req.onupgradeneeded = () => {
        const d = req.result;
        if (!d.objectStoreNames.contains('docs')) d.createObjectStore('docs', { keyPath: 'id' });
        if (!d.objectStoreNames.contains('signatures')) d.createObjectStore('signatures', { keyPath: 'id' });
        if (!d.objectStoreNames.contains('settings')) d.createObjectStore('settings', { keyPath: 'key' });
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    });
  }

  function txDone(tx) {
    return new Promise((resolve, reject) => {
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error);
      tx.onabort = () => reject(tx.error);
    });
  }

  function idbGetAll(store) {
    return new Promise((resolve, reject) => {
      const tx = db.transaction(store, 'readonly');
      const req = tx.objectStore(store).getAll();
      req.onsuccess = () => resolve(req.result || []);
      req.onerror = () => reject(req.error);
    });
  }

  async function idbPut(store, rec) {
    const tx = db.transaction(store, 'readwrite');
    tx.objectStore(store).put(rec);
    await txDone(tx);
    requestPersistenceOnce();
  }

  async function idbDelete(store, key) {
    const tx = db.transaction(store, 'readwrite');
    tx.objectStore(store).delete(key);
    await txDone(tx);
  }

  async function saveSetting(key, value) {
    settings[key] = value;
    await idbPut('settings', { key, value });
  }

  let persistAttempted = false;
  async function requestPersistenceOnce(explicit) {
    if (!explicit && persistAttempted) return;
    persistAttempted = true;
    try {
      if (navigator.storage && navigator.storage.persist) {
        const already = await navigator.storage.persisted();
        if (!already) await navigator.storage.persist();
      }
    } catch (_) { /* ignore */ }
    updateStorageStats();
  }

  /* WebCrypto PBKDF2 + AES-GCM */
  function bytesToB64(bytes) {
    let bin = '';
    const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
    const chunk = 0x8000;
    for (let i = 0; i < arr.length; i += chunk) {
      bin += String.fromCharCode.apply(null, arr.subarray(i, i + chunk));
    }
    return btoa(bin);
  }

  function b64ToBytes(b64) {
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }

  async function sha256Hex(buffer) {
    const hash = await crypto.subtle.digest('SHA-256', buffer);
    return Array.from(new Uint8Array(hash)).map((b) => b.toString(16).padStart(2, '0')).join('');
  }

  async function deriveKey(passphrase, saltBytes) {
    const baseKey = await crypto.subtle.importKey(
      'raw', new TextEncoder().encode(passphrase), 'PBKDF2', false, ['deriveKey']
    );
    return crypto.subtle.deriveKey(
      { name: 'PBKDF2', salt: saltBytes, iterations: PBKDF2_ITERS, hash: 'SHA-256' },
      baseKey, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']
    );
  }

  async function encryptBuffer(key, buf) {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, buf);
    return { iv: bytesToB64(iv), data: ct };
  }

  async function decryptBuffer(key, encObj) {
    return crypto.subtle.decrypt({ name: 'AES-GCM', iv: b64ToBytes(encObj.iv) }, key, encObj.data);
  }

  async function getDocBlob(doc) {
    if (doc.encrypted && doc.encBlob) {
      if (!vaultKey) return null;
      const plain = await decryptBuffer(vaultKey, doc.encBlob);
      return new Blob([plain], { type: doc.mime || 'application/octet-stream' });
    }
    return doc.blob || null;
  }

  /* Thumbnails & Blank Form Page */
  function makeImageThumb(blob) {
    return new Promise((resolve) => {
      if (!blob || !blob.type || !blob.type.startsWith('image/')) {
        resolve('');
        return;
      }
      const url = URL.createObjectURL(blob);
      const img = new Image();
      img.onload = () => {
        const c = document.createElement('canvas');
        const scale = Math.min(1, 160 / Math.max(img.naturalWidth || 1, img.naturalHeight || 1));
        c.width = Math.max(1, Math.round(img.naturalWidth * scale));
        c.height = Math.max(1, Math.round(img.naturalHeight * scale));
        c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
        URL.revokeObjectURL(url);
        resolve(c.toDataURL('image/jpeg', 0.78));
      };
      img.onerror = () => { URL.revokeObjectURL(url); resolve(''); };
      img.src = url;
    });
  }

  function makeDocumentCardImage(title, subtitle, lines) {
    const c = document.createElement('canvas');
    c.width = 680;
    c.height = 880;
    const ctx = c.getContext('2d');
    ctx.fillStyle = '#fffdf8';
    ctx.fillRect(0, 0, c.width, c.height);
    ctx.strokeStyle = '#d8d1c3';
    ctx.lineWidth = 2;
    ctx.strokeRect(28, 28, c.width - 56, c.height - 56);

    ctx.fillStyle = '#244736';
    ctx.font = 'bold 14px ui-monospace, Menlo, monospace';
    ctx.fillText('OPENHEARTH FOLIO  ·  OFFLINE SIGNED DOCUMENT', 56, 78);

    ctx.fillStyle = '#1b211d';
    ctx.font = 'bold 30px Georgia, serif';
    ctx.fillText(title.slice(0, 38), 56, 128);

    ctx.fillStyle = '#59615b';
    ctx.font = '16px system-ui, -apple-system, sans-serif';
    ctx.fillText(subtitle, 56, 160);

    ctx.strokeStyle = '#d8d1c3';
    ctx.beginPath();
    ctx.moveTo(56, 184);
    ctx.lineTo(c.width - 56, 184);
    ctx.stroke();

    ctx.fillStyle = '#2e3530';
    ctx.font = '17px Georgia, serif';
    let y = 228;
    lines.forEach((line) => {
      ctx.fillText(line, 56, y);
      y += 32;
    });

    ctx.strokeStyle = '#bfb7a5';
    ctx.beginPath();
    ctx.moveTo(56, 760);
    ctx.lineTo(320, 760);
    ctx.moveTo(360, 760);
    ctx.lineTo(624, 760);
    ctx.stroke();

    ctx.fillStyle = '#59615b';
    ctx.font = '13px ui-monospace, Menlo, monospace';
    ctx.fillText('SIGNATURE', 56, 782);
    ctx.fillText('DATE', 360, 782);

    const img = new Image();
    img.src = c.toDataURL('image/png');
    return new Promise((res) => { img.onload = () => res(img); });
  }

  async function loadBlankFormPage() {
    stageSourceMeta = { title: 'Family Permission Slip', category: 'signed_forms', sha256: '' };
    $('signed-doc-title').value = 'Family Permission Slip (Signed)';
    stageBgImg = await makeDocumentCardImage(
      'Household Authorization & Form',
      `Prepared locally on ${todayIso()}`,
      [
        'This offline sheet lets you stamp a clean handwritten or typed',
        'signature directly on your device with zero cloud upload.',
        '',
        'You can also upload any scanned form photo or PDF above,',
        'drag your signature into position, resize it, and export a',
        'signed PDF or PNG copy straight to your Files app.',
        '',
        'Signed locally in OpenHearth Folio.'
      ]
    );
    renderStage();
  }

  async function loadFileIntoStage(blob, title, category) {
    const buf = await blob.arrayBuffer();
    const digest = await sha256Hex(buf);
    stageSourceMeta = {
      title: title || 'Document',
      category: normalizeCategoryId(category || 'signed_forms'),
      sha256: digest
    };
    $('signed-doc-title').value = `${stageSourceMeta.title} (Signed)`;

    if (blob.type && blob.type.startsWith('image/')) {
      const url = URL.createObjectURL(blob);
      const img = new Image();
      await new Promise((resolve) => {
        img.onload = () => { URL.revokeObjectURL(url); resolve(); };
        img.onerror = () => { URL.revokeObjectURL(url); resolve(); };
        img.src = url;
      });
      stageBgImg = img;
    } else {
      stageBgImg = await makeDocumentCardImage(
        stageSourceMeta.title,
        `PDF source · ${formatBytes(blob.size)} · SHA-256 ${digest.slice(0, 16)}...`,
        [
          'Source PDF attached locally in Folio.',
          `File size: ${formatBytes(blob.size)}`,
          `SHA-256: ${digest.slice(0, 32)}`,
          `         ${digest.slice(32)}`,
          '',
          'Place your signature below to generate a certified signed',
          'signature sheet PDF or PNG stored offline in your Vault.'
        ]
      );
    }
    renderStage();
  }

  /* Signature Pad Drawing & Rendering */
  function getSignatureBitmap() {
    if (importedSigImg) return importedSigImg;

    const c = document.createElement('canvas');
    c.width = 520;
    c.height = 190;
    const ctx = c.getContext('2d');
    ctx.clearRect(0, 0, c.width, c.height);

    let hasInk = false;
    if (signMode === 'type') {
      const text = ($('sig-type-input').value || '').trim();
      if (text) {
        hasInk = true;
        ctx.fillStyle = inkColor;
        ctx.font = 'italic 58px Georgia, "Brush Script MT", "Snell Roundhand", serif';
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';
        ctx.fillText(text, c.width / 2, 82, c.width - 32);
      }
    } else if (strokes.length > 0) {
      hasInk = true;
      ctx.strokeStyle = inkColor;
      ctx.lineWidth = 4.5;
      ctx.lineCap = 'round';
      ctx.lineJoin = 'round';
      strokes.forEach((st) => {
        if (!st.length) return;
        ctx.beginPath();
        ctx.moveTo(st[0].x, st[0].y);
        for (let i = 1; i < st.length; i++) ctx.lineTo(st[i].x, st[i].y);
        if (st.length === 1) ctx.lineTo(st[0].x + 0.5, st[0].y + 0.5);
        ctx.stroke();
      });
    }

    if (!hasInk) return null;

    if ($('sig-date-check').checked) {
      ctx.fillStyle = inkColor;
      ctx.font = '600 18px ui-monospace, Menlo, monospace';
      ctx.textAlign = 'center';
      ctx.fillText(`Signed ${todayIso()}`, c.width / 2, 164);
    }
    return c;
  }

  function redrawSigPad() {
    const canvas = $('sig-canvas');
    const ctx = canvas.getContext('2d');
    ctx.clearRect(0, 0, canvas.width, canvas.height);

    // Subtle baseline guide
    ctx.strokeStyle = '#e5ded0';
    ctx.lineWidth = 1.5;
    ctx.beginPath();
    ctx.moveTo(24, 126);
    ctx.lineTo(canvas.width - 24, 126);
    ctx.stroke();

    ctx.strokeStyle = inkColor;
    ctx.lineWidth = 4;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    strokes.forEach((st) => {
      if (!st.length) return;
      ctx.beginPath();
      ctx.moveTo(st[0].x, st[0].y);
      for (let i = 1; i < st.length; i++) ctx.lineTo(st[i].x, st[i].y);
      if (st.length === 1) ctx.lineTo(st[0].x + 0.5, st[0].y + 0.5);
      ctx.stroke();
    });
  }

  function renderStage() {
    const canvas = $('stage-canvas');
    const ctx = canvas.getContext('2d');
    if (stageBgImg) {
      const maxW = 900;
      const ratio = (stageBgImg.naturalHeight || stageBgImg.height || 880) / (stageBgImg.naturalWidth || stageBgImg.width || 680);
      canvas.width = maxW;
      canvas.height = Math.max(320, Math.round(maxW * ratio));
      ctx.fillStyle = '#ffffff';
      ctx.fillRect(0, 0, canvas.width, canvas.height);
      ctx.drawImage(stageBgImg, 0, 0, canvas.width, canvas.height);
    } else {
      ctx.fillStyle = '#fffdf8';
      ctx.fillRect(0, 0, canvas.width, canvas.height);
    }

    const sigBmp = getSignatureBitmap();
    if (sigBmp) {
      const drawW = canvas.width * sigScale;
      const aspect = (sigBmp.height || 190) / (sigBmp.width || 520);
      const drawH = drawW * aspect;
      const x = Math.max(8, Math.min(canvas.width - drawW - 8, sigPos.x * canvas.width - drawW / 2));
      const y = Math.max(8, Math.min(canvas.height - drawH - 8, sigPos.y * canvas.height - drawH / 2));
      ctx.drawImage(sigBmp, x, y, drawW, drawH);

      // Subtle placement frame during preview
      if (!renderStage._exporting) {
        ctx.save();
        ctx.strokeStyle = 'rgba(158, 71, 42, 0.55)';
        ctx.setLineDash([6, 4]);
        ctx.lineWidth = 2;
        ctx.strokeRect(x - 4, y - 4, drawW + 8, drawH + 8);
        ctx.restore();
      }
    }
  }

  /* Pure-JS Standards-Compliant %PDF-1.4 Image Wrapper (Zero External Libs) */
  function buildPdfFromJpeg(jpegBytes, imgW, imgH) {
    const pageW = 612;
    const pageH = Math.round(612 * (imgH / imgW));
    const enc = new TextEncoder();
    const parts = [];
    const offsets = [0];
    let pos = 0;

    function pushStr(s) {
      const b = enc.encode(s);
      parts.push(b);
      pos += b.length;
    }
    function pushBytes(b) {
      parts.push(b);
      pos += b.length;
    }

    pushStr('%PDF-1.4\n%\xFF\xFF\xFF\xFF\n');

    offsets.push(pos);
    pushStr('1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n');

    offsets.push(pos);
    pushStr('2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n');

    offsets.push(pos);
    pushStr(`3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${pageW} ${pageH}] /Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>\nendobj\n`);

    offsets.push(pos);
    pushStr(`4 0 obj\n<< /Type /XObject /Subtype /Image /Width ${imgW} /Height ${imgH} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${jpegBytes.length} >>\nstream\n`);
    pushBytes(jpegBytes);
    pushStr('\nendstream\nendobj\n');

    const contentStream = `q\n${pageW} 0 0 ${pageH} 0 0 cm\n/Im0 Do\nQ\n`;
    offsets.push(pos);
    pushStr(`5 0 obj\n<< /Length ${contentStream.length} >>\nstream\n${contentStream}endstream\nendobj\n`);

    const xrefPos = pos;
    pushStr(`xref\n0 ${offsets.length}\n0000000000 65535 f \n`);
    for (let i = 1; i < offsets.length; i++) {
      pushStr(String(offsets[i]).padStart(10, '0') + ' 00000 n \n');
    }
    pushStr(`trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n${xrefPos}\n%%EOF\n`);
    return new Blob(parts, { type: 'application/pdf' });
  }

  async function renderCleanSignedCanvas() {
    renderStage._exporting = true;
    renderStage();
    const canvas = $('stage-canvas');
    const pngBlob = await new Promise((res) => canvas.toBlob(res, 'image/png'));
    const jpgBlob = await new Promise((res) => canvas.toBlob(res, 'image/jpeg', 0.9));
    renderStage._exporting = false;
    renderStage();
    return { pngBlob, jpgBlob, width: canvas.width, height: canvas.height };
  }

  function triggerDownload(blob, filename) {
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1500);
  }

  /* Rendering Vault & Signatures */
  async function reloadState() {
    docs = await idbGetAll('docs');
    savedSigs = await idbGetAll('signatures');
    const rawSettings = await idbGetAll('settings');
    rawSettings.forEach((s) => { settings[s.key] = s.value; });

    docs.sort((a, b) => (b.pinned ? 1 : 0) - (a.pinned ? 1 : 0) || b.addedAt - a.addedAt);
    renderAll();
  }

  function renderAll() {
    revokeUrls();
    const lockedOut = Boolean(settings.lockEnabled && !vaultKey);
    $('vault-gate').hidden = !lockedOut;
    $('vault-unlocked-area').hidden = lockedOut;
    $('header-lock-btn').hidden = !settings.lockEnabled || lockedOut;
    if (lockedOut) return;

    renderFolders();
    renderDocs();
    renderSavedSignatures();
    renderVaultSelect();
    renderLockControls();
    updateStorageStats();
  }

  function renderFolders() {
    const wrap = $('folder-chips');
    wrap.innerHTML = '';
    const allChip = { id: 'all', shortLabel: 'All' };
    const chips = [allChip, ...DOCUMENT_CATEGORIES];
    chips.forEach((cat) => {
      const count = cat.id === 'all'
        ? docs.length
        : docs.filter((d) => docCategoryId(d) === cat.id).length;
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'chip' + (activeFolder === cat.id ? ' active' : '');
      btn.textContent = `${cat.shortLabel} (${count})`;
      btn.addEventListener('click', () => {
        activeFolder = cat.id;
        renderFolders();
        renderDocs();
      });
      wrap.appendChild(btn);
    });
  }

  function daysUntil(isoDate) {
    if (!isoDate) return null;
    const diff = new Date(isoDate + 'T00:00:00').getTime() - new Date(todayIso() + 'T00:00:00').getTime();
    return Math.round(diff / 86400000);
  }

  function renderDocs() {
    const q = searchQuery.trim().toLowerCase();
    const filtered = docs.filter((d) => {
      const catId = docCategoryId(d);
      if (activeFolder !== 'all' && catId !== activeFolder) return false;
      if (!q) return true;
      const meta = getCategoryMeta(catId);
      return [d.title, meta.label, meta.shortLabel, catId, d.notes, d.fileName, d.expiresOn].join(' ').toLowerCase().includes(q);
    });

    $('doc-count').textContent = `${filtered.length} of ${docs.length} documents saved locally`;
    $('vault-empty').hidden = docs.length > 0;

    // Renewal reminders within 60 days
    const soon = docs.filter((d) => {
      const rem = daysUntil(d.expiresOn);
      return rem !== null && rem <= 60;
    });
    $('expiry-banner').hidden = soon.length === 0;
    if (soon.length > 0) {
      $('expiry-text').textContent = soon.map((d) => {
        const rem = daysUntil(d.expiresOn);
        return rem < 0 ? `${d.title} expired ${Math.abs(rem)}d ago` : `${d.title} expires in ${rem}d (${d.expiresOn})`;
      }).join(' · ');
    }

    const list = $('doc-list');
    list.innerHTML = '';
    filtered.forEach((d) => {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'doc-item';

      const thumb = document.createElement('div');
      thumb.className = 'doc-thumb';
      if (d.thumbDataUrl) {
        const img = document.createElement('img');
        img.src = d.thumbDataUrl;
        img.alt = '';
        thumb.appendChild(img);
      } else {
        thumb.textContent = (d.mime || '').includes('pdf') ? 'PDF' : 'DOC';
      }

      const body = document.createElement('div');
      body.style.minWidth = '0';
      const title = document.createElement('p');
      title.className = 'doc-title';
      title.textContent = d.title;

      const badges = document.createElement('div');
      badges.className = 'doc-badges';

      const fBadge = document.createElement('span');
      fBadge.className = 'badge';
      fBadge.textContent = getCategoryMeta(docCategoryId(d)).shortLabel;
      badges.appendChild(fBadge);

      if (d.signed) {
        const sBadge = document.createElement('span');
        sBadge.className = 'badge badge-signed';
        sBadge.textContent = 'Signed';
        badges.appendChild(sBadge);
      }
      if (d.pinned) {
        const pBadge = document.createElement('span');
        pBadge.className = 'badge badge-pin';
        pBadge.textContent = 'Pinned';
        badges.appendChild(pBadge);
      }
      const rem = daysUntil(d.expiresOn);
      if (rem !== null && rem <= 60) {
        const wBadge = document.createElement('span');
        wBadge.className = 'badge badge-warn';
        wBadge.textContent = rem < 0 ? 'Expired' : `Renews ${d.expiresOn}`;
        badges.appendChild(wBadge);
      }

      const sizeBadge = document.createElement('span');
      sizeBadge.className = 'badge';
      sizeBadge.textContent = formatBytes(d.size);
      badges.appendChild(sizeBadge);

      body.append(title, badges);
      btn.append(thumb, body);
      btn.addEventListener('click', () => openDetailModal(d));
      list.appendChild(btn);
    });
  }

  function renderVaultSelect() {
    const sel = $('sign-vault-select');
    sel.innerHTML = '<option value="">Select from Vault...</option>';
    docs.forEach((d) => {
      const opt = document.createElement('option');
      opt.value = d.id;
      opt.textContent = `${d.title} (${getCategoryMeta(docCategoryId(d)).shortLabel})`;
      sel.appendChild(opt);
    });
  }

  function renderSavedSignatures() {
    const list = $('saved-sigs-list');
    const sel = $('reuse-sig-select');
    list.innerHTML = '';
    sel.innerHTML = '<option value="">Use saved signature...</option>';

    if (!savedSigs.length) {
      const p = document.createElement('p');
      p.className = 'muted';
      p.style.marginBottom = '0';
      p.textContent = 'No saved signatures yet. Draw or type one in the Sign tab and tap "Save Signature for Reuse".';
      list.appendChild(p);
      return;
    }

    savedSigs.forEach((s) => {
      const opt = document.createElement('option');
      opt.value = s.id;
      opt.textContent = s.name;
      sel.appendChild(opt);

      const card = document.createElement('div');
      card.className = 'saved-sig-card';
      const prev = document.createElement('div');
      prev.className = 'saved-sig-preview';
      const img = document.createElement('img');
      img.src = s.dataUrl;
      img.alt = s.name;
      prev.appendChild(img);

      const foot = document.createElement('div');
      foot.className = 'saved-sig-foot';
      const label = document.createElement('strong');
      label.textContent = s.name;
      const actions = document.createElement('div');
      actions.style.display = 'flex';
      actions.style.gap = '6px';

      const useBtn = document.createElement('button');
      useBtn.type = 'button';
      useBtn.className = 'btn btn-sm btn-pine';
      useBtn.textContent = 'Use';
      useBtn.addEventListener('click', () => {
        applySavedSignature(s);
        switchTab('sign');
        showToast(`Loaded signature "${s.name}"`);
      });

      const delBtn = document.createElement('button');
      delBtn.type = 'button';
      delBtn.className = 'btn btn-sm btn-danger';
      delBtn.textContent = 'Delete';
      delBtn.addEventListener('click', async () => {
        await idbDelete('signatures', s.id);
        await reloadState();
        showToast('Signature deleted');
      });

      actions.append(useBtn, delBtn);
      foot.append(label, actions);
      card.append(prev, foot);
      list.appendChild(card);
    });
  }

  function applySavedSignature(sig) {
    const img = new Image();
    img.onload = () => {
      importedSigImg = img;
      renderStage();
    };
    img.src = sig.dataUrl;
  }

  async function openDetailModal(doc) {
    currentDetailDoc = doc;
    $('detail-title').textContent = doc.title;
    $('detail-pin-btn').textContent = doc.pinned ? 'Unpin' : 'Pin to Top';
    $('detail-meta').textContent = [
      getCategoryMeta(docCategoryId(doc)).label,
      doc.fileName,
      formatBytes(doc.size),
      doc.signed ? `Signed ${doc.signedAt || ''}` : null,
      doc.expiresOn ? `Expires ${doc.expiresOn}` : null,
      doc.notes || null
    ].filter(Boolean).join(' · ');

    const preview = $('detail-preview');
    preview.innerHTML = '';
    const blob = await getDocBlob(doc);
    if (blob && blob.type.startsWith('image/')) {
      const img = document.createElement('img');
      img.src = trackUrl(blob);
      img.alt = doc.title;
      preview.appendChild(img);
    } else {
      const p = document.createElement('p');
      p.className = 'muted';
      p.style.margin = '12px 0';
      p.textContent = `Stored locally (${doc.mime || 'document'}, ${formatBytes(doc.size)}). Tap Download or Sign This below.`;
      preview.appendChild(p);
    }
    $('doc-detail-modal').hidden = false;
  }

  function renderLockControls() {
    const active = Boolean(settings.lockEnabled);
    $('enable-lock-form').hidden = active;
    $('lock-active-controls').hidden = !active;
    $('lock-status-copy').textContent = active
      ? 'Vault Lock is active. Document blobs are stored as AES-GCM-256 ciphertext in IndexedDB.'
      : 'Optional encryption at rest. When enabled, all document blobs in IndexedDB are encrypted with PBKDF2 + AES-GCM-256.';
  }

  async function updateStorageStats() {
    $('stat-docs').textContent = String(docs.length);
    $('stat-signed').textContent = String(docs.filter((d) => d.signed).length);
    const totalBytes = docs.reduce((s, d) => s + (d.size || 0), 0);
    $('stat-size').textContent = formatBytes(totalBytes);

    let persistLabel = 'Standard';
    try {
      if (navigator.storage && navigator.storage.persisted) {
        persistLabel = (await navigator.storage.persisted()) ? 'Protected' : 'Browser default';
      }
    } catch (_) { /* ignore */ }
    $('stat-persist').textContent = persistLabel;
  }

  /* Save Document Helper */
  async function saveDocumentRecord({ title, category, folder, expiresOn, pinned, notes, blob, fileName, signed }) {
    const thumbDataUrl = await makeImageThumb(blob);
    const catId = normalizeCategoryId(category || folder);
    const rec = {
      id: makeId(),
      title: title.trim() || 'Untitled Document',
      category: catId,
      folder: catId,
      expiresOn: expiresOn || '',
      pinned: Boolean(pinned),
      notes: (notes || '').trim(),
      mime: blob.type || 'application/octet-stream',
      fileName: fileName || 'document',
      size: blob.size,
      addedAt: Date.now(),
      signed: Boolean(signed),
      signedAt: signed ? todayIso() : '',
      thumbDataUrl,
      encrypted: Boolean(settings.lockEnabled && vaultKey),
      blob: null,
      encBlob: null
    };
    if (rec.encrypted) {
      rec.encBlob = await encryptBuffer(vaultKey, await blob.arrayBuffer());
    } else {
      rec.blob = blob;
    }
    await idbPut('docs', rec);
    return rec;
  }

  /* Backup & Restore (Encrypted Binary .ohbk + Explicit Unencrypted .json) */
  async function buildBackupPayload() {
    const outDocs = [];
    for (const d of docs) {
      const catId = docCategoryId(d);
      const entry = {
        id: d.id, title: d.title, category: catId, folder: catId, expiresOn: d.expiresOn,
        pinned: d.pinned, notes: d.notes, mime: d.mime, fileName: d.fileName,
        size: d.size, addedAt: d.addedAt, signed: d.signed, signedAt: d.signedAt,
        thumbDataUrl: d.thumbDataUrl, encrypted: d.encrypted
      };
      if (d.encrypted && d.encBlob) {
        entry.encBlob = { iv: d.encBlob.iv, dataB64: bytesToB64(d.encBlob.data) };
      } else if (d.blob) {
        entry.blobB64 = bytesToB64(await d.blob.arrayBuffer());
      }
      outDocs.push(entry);
    }
    return {
      settings,
      signatures: savedSigs,
      docs: outDocs
    };
  }

  async function applyRestoredPayload(payload) {
    if (!payload || !Array.isArray(payload.docs)) {
      throw new Error('Missing documents list in backup payload.');
    }
    if (payload.settings) {
      for (const [k, v] of Object.entries(payload.settings)) await saveSetting(k, v);
    }
    if (Array.isArray(payload.signatures)) {
      for (const s of payload.signatures) await idbPut('signatures', s);
    }
    for (const item of payload.docs) {
      const catId = normalizeCategoryId(item.category || item.folder);
      const rec = {
        ...item,
        category: catId,
        folder: catId,
        blob: item.blobB64 ? new Blob([b64ToBytes(item.blobB64)], { type: item.mime || 'application/octet-stream' }) : null,
        encBlob: item.encBlob ? { iv: item.encBlob.iv, data: b64ToBytes(item.encBlob.dataB64).buffer } : null
      };
      delete rec.blobB64;
      await idbPut('docs', rec);
    }
    await reloadState();
    return payload.docs.length;
  }

  async function exportEncryptedOhbk() {
    const mode = $('backup-mode').value;
    const secret = ($('backup-secret').value || '').trim();
    if (!secret) {
      showToast(mode === 'phrase' ? 'Enter your 12 or 24-word recovery phrase first.' : 'Enter a backup passphrase (min 4 characters) first.');
      return;
    }
    try {
      const payload = await buildBackupPayload();
      const { bytes, mime } = await OHBK.encryptBackupBlob({
        appId: APP_ID,
        schemaVersion: 1,
        payload,
        mode,
        secret
      });
      const filename = OHBK.makeEncryptedBackupFilename('folio-vault', todayIso());
      triggerDownload(new Blob([bytes], { type: mime }), filename);
      $('backup-secret').value = '';
      showToast(`Exported encrypted binary backup (${filename})`);
    } catch (err) {
      showToast(err && err.message ? err.message : 'Encrypted backup failed.');
    }
  }

  async function restoreEncryptedOhbk(file) {
    if (!file) return;
    const secret = ($('backup-secret').value || '').trim();
    try {
      const bytes = new Uint8Array(await file.arrayBuffer());
      const header = OHBK.inspectOhbkHeader(bytes);
      if (!header.isOhbk) {
        showToast('Not an encrypted binary .ohbk file. Use Import Plaintext JSON (.json) for unencrypted exports.');
        return;
      }
      if (!secret) {
        showToast(
          header.suite === OHBK.OHBK_SUITE_CHACHA20_POLY1305
            ? 'Enter your 12 or 24-word recovery phrase above, then select the .ohbk file.'
            : 'Enter your backup passphrase above, then select the .ohbk file.'
        );
        return;
      }
      const { payload } = await OHBK.decryptBackupBlob({
        bytes,
        expectedAppId: APP_ID,
        maxSchemaVersion: 1,
        secret
      });
      const count = await applyRestoredPayload(payload);
      $('backup-secret').value = '';
      showToast(`Decrypted and restored ${count} documents from .ohbk`);
    } catch (err) {
      showToast(err && err.message ? err.message : 'Could not decrypt .ohbk backup.');
    }
  }

  async function exportPlaintextJson() {
    const payload = await buildBackupPayload();
    const doc = {
      format: 'openhearth-folio-plaintext-json',
      encrypted: false,
      warning: 'UNENCRYPTED PLAINTEXT EXPORT. Do not share or store in untrusted cloud storage.',
      app: APP_ID,
      schemaVersion: 1,
      exportedAt: new Date().toISOString(),
      ...payload
    };
    const filename = OHBK.makePlaintextExportFilename('folio-vault', todayIso());
    triggerDownload(new Blob([JSON.stringify(doc, null, 2)], { type: 'application/json' }), filename);
    showToast(`Exported UNENCRYPTED plaintext JSON (${filename})`);
  }

  async function importPlaintextJson(file) {
    if (!file) return;
    try {
      const bytes = new Uint8Array(await file.arrayBuffer());
      if (OHBK.hasOhbkMagic(bytes)) {
        showToast('This is an encrypted binary .ohbk file. Use Restore Encrypted Backup (.ohbk) above.');
        return;
      }
      const parsed = JSON.parse(new TextDecoder().decode(bytes));
      const payload = parsed && parsed.app === APP_ID && parsed.payload ? parsed.payload : parsed;
      const validFormat =
        (parsed && parsed.app === APP_ID) ||
        (parsed && parsed.format === 'openhearth-folio-plaintext-json') ||
        (parsed && parsed.format === 'openhearth-folio-ohbk');
      if (!validFormat || !Array.isArray(payload.docs)) {
        showToast('Not a valid Folio plaintext JSON file.');
        return;
      }
      const count = await applyRestoredPayload(payload);
      showToast(`Imported ${count} documents from plaintext JSON`);
    } catch (_) {
      showToast('Could not read plaintext JSON file.');
    }
  }

  /* Navigation & Events */
  function switchTab(name) {
    document.querySelectorAll('.tab-panel').forEach((p) => p.classList.toggle('active', p.id === 'tab-' + name));
    document.querySelectorAll('.tab-btn').forEach((b) => b.classList.toggle('active', b.dataset.tab === name));
    if (name === 'backup') updateStorageStats();
  }

  function bindPointerDrawing() {
    const pad = $('sig-canvas');
    function getPt(e) {
      const r = pad.getBoundingClientRect();
      return {
        x: ((e.clientX - r.left) / r.width) * pad.width,
        y: ((e.clientY - r.top) / r.height) * pad.height
      };
    }
    pad.addEventListener('pointerdown', (e) => {
      pad.setPointerCapture(e.pointerId);
      importedSigImg = null;
      activeStroke = [getPt(e)];
      strokes.push(activeStroke);
      redrawSigPad();
      renderStage();
    });
    pad.addEventListener('pointermove', (e) => {
      if (!activeStroke) return;
      activeStroke.push(getPt(e));
      redrawSigPad();
      renderStage();
    });
    const endDraw = () => { activeStroke = null; };
    pad.addEventListener('pointerup', endDraw);
    pad.addEventListener('pointercancel', endDraw);

    const stage = $('stage-canvas');
    function updatePos(e) {
      const r = stage.getBoundingClientRect();
      sigPos.x = Math.max(0.08, Math.min(0.92, (e.clientX - r.left) / r.width));
      sigPos.y = Math.max(0.06, Math.min(0.94, (e.clientY - r.top) / r.height));
      renderStage();
    }
    stage.addEventListener('pointerdown', (e) => {
      stage.setPointerCapture(e.pointerId);
      draggingSig = true;
      updatePos(e);
    });
    stage.addEventListener('pointermove', (e) => {
      if (!draggingSig) return;
      updatePos(e);
    });
    const endDrag = () => { draggingSig = false; };
    stage.addEventListener('pointerup', endDrag);
    stage.addEventListener('pointercancel', endDrag);
  }

  function bindEvents() {
    document.querySelectorAll('.tab-btn').forEach((btn) => {
      btn.addEventListener('click', () => switchTab(btn.dataset.tab));
    });

    $('doc-search').addEventListener('input', (e) => {
      searchQuery = e.target.value;
      renderDocs();
    });

    const openAdd = () => { $('add-doc-modal').hidden = false; };
    $('open-add-doc-btn').addEventListener('click', openAdd);
    $('empty-add-btn').addEventListener('click', openAdd);
    $('empty-sign-btn').addEventListener('click', () => switchTab('sign'));
    $('close-add-doc-btn').addEventListener('click', () => { $('add-doc-modal').hidden = true; });

    $('doc-file-input').addEventListener('change', (e) => {
      const f = e.target.files[0];
      if (f && !$('doc-title-input').value.trim()) {
        $('doc-title-input').value = f.name.replace(/\.[^.]+$/, '').replace(/[_-]+/g, ' ');
      }
    });

    $('add-doc-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const file = $('doc-file-input').files[0];
      if (!file) return;
      await saveDocumentRecord({
        title: $('doc-title-input').value,
        category: $('doc-folder-input').value,
        expiresOn: $('doc-expiry-input').value,
        pinned: $('doc-pin-input').checked,
        notes: $('doc-notes-input').value,
        blob: file,
        fileName: file.name,
        signed: false
      });
      $('add-doc-form').reset();
      $('add-doc-modal').hidden = true;
      await reloadState();
      showToast('Document saved locally');
    });

    $('close-detail-btn').addEventListener('click', () => { $('doc-detail-modal').hidden = true; });
    $('detail-sign-btn').addEventListener('click', async () => {
      if (!currentDetailDoc) return;
      const blob = await getDocBlob(currentDetailDoc);
      $('doc-detail-modal').hidden = true;
      switchTab('sign');
      if (blob) await loadFileIntoStage(blob, currentDetailDoc.title, docCategoryId(currentDetailDoc));
    });
    $('detail-dl-btn').addEventListener('click', async () => {
      if (!currentDetailDoc) return;
      const blob = await getDocBlob(currentDetailDoc);
      if (blob) triggerDownload(blob, currentDetailDoc.fileName || 'document');
    });
    $('detail-pin-btn').addEventListener('click', async () => {
      if (!currentDetailDoc) return;
      const upd = { ...currentDetailDoc, pinned: !currentDetailDoc.pinned };
      await idbPut('docs', upd);
      currentDetailDoc = upd;
      $('detail-pin-btn').textContent = upd.pinned ? 'Unpin' : 'Pin to Top';
      await reloadState();
      showToast(upd.pinned ? 'Pinned to top' : 'Unpinned');
    });
    $('detail-del-btn').addEventListener('click', async () => {
      if (!currentDetailDoc) return;
      await idbDelete('docs', currentDetailDoc.id);
      $('doc-detail-modal').hidden = true;
      await reloadState();
      showToast('Document deleted');
    });

    /* Signer Events */
    $('sign-file-input').addEventListener('change', async (e) => {
      const f = e.target.files[0];
      if (!f) return;
      await loadFileIntoStage(f, f.name.replace(/\.[^.]+$/, ''), 'signed_forms');
      e.target.value = '';
    });
    $('load-sample-page-btn').addEventListener('click', loadBlankFormPage);
    $('sign-vault-select').addEventListener('change', async (e) => {
      const doc = docs.find((d) => d.id === e.target.value);
      if (!doc) return;
      const blob = await getDocBlob(doc);
      if (blob) await loadFileIntoStage(blob, doc.title, docCategoryId(doc));
    });

    $('sig-mode-draw').addEventListener('click', () => {
      signMode = 'draw';
      importedSigImg = null;
      $('draw-pane').hidden = false;
      $('type-pane').hidden = true;
      $('sig-mode-draw').classList.add('btn-pine');
      $('sig-mode-type').classList.remove('btn-pine');
      renderStage();
    });
    $('sig-mode-type').addEventListener('click', () => {
      signMode = 'type';
      importedSigImg = null;
      $('draw-pane').hidden = true;
      $('type-pane').hidden = false;
      $('sig-mode-type').classList.add('btn-pine');
      $('sig-mode-draw').classList.remove('btn-pine');
      renderStage();
    });

    document.querySelectorAll('.ink-btn').forEach((btn) => {
      btn.addEventListener('click', () => {
        inkColor = btn.dataset.ink;
        importedSigImg = null;
        document.querySelectorAll('.ink-btn').forEach((b) => b.classList.toggle('active', b === btn));
        redrawSigPad();
        renderStage();
      });
    });

    $('sig-type-input').addEventListener('input', () => { importedSigImg = null; renderStage(); });
    $('sig-date-check').addEventListener('change', () => { importedSigImg = null; renderStage(); });
    $('sig-undo-btn').addEventListener('click', () => { strokes.pop(); redrawSigPad(); renderStage(); });
    $('sig-clear-btn').addEventListener('click', () => { strokes = []; importedSigImg = null; redrawSigPad(); renderStage(); });

    $('sig-scale').addEventListener('input', (e) => {
      sigScale = Number(e.target.value) / 100;
      $('sig-scale-label').textContent = `${e.target.value}%`;
      renderStage();
    });

    document.querySelectorAll('[data-snap]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const s = btn.dataset.snap;
        if (s === 'bl') sigPos = { x: 0.27, y: 0.84 };
        if (s === 'bc') sigPos = { x: 0.50, y: 0.84 };
        if (s === 'br') sigPos = { x: 0.73, y: 0.84 };
        renderStage();
      });
    });

    $('save-sig-btn').addEventListener('click', async () => {
      const bmp = getSignatureBitmap();
      if (!bmp) { showToast('Draw or type a signature first.'); return; }
      const c = document.createElement('canvas');
      c.width = bmp.width || 520;
      c.height = bmp.height || 190;
      c.getContext('2d').drawImage(bmp, 0, 0);
      const name = signMode === 'type' && $('sig-type-input').value.trim()
        ? $('sig-type-input').value.trim()
        : `Signature ${savedSigs.length + 1}`;
      await idbPut('signatures', { id: makeId(), name, dataUrl: c.toDataURL('image/png'), createdAt: Date.now() });
      await reloadState();
      showToast('Signature saved locally');
    });

    $('reuse-sig-select').addEventListener('change', (e) => {
      const sig = savedSigs.find((s) => s.id === e.target.value);
      if (sig) applySavedSignature(sig);
    });

    $('save-signed-vault-btn').addEventListener('click', async () => {
      const bmp = getSignatureBitmap();
      if (!bmp) { showToast('Draw or type your signature first.'); return; }
      const { pngBlob } = await renderCleanSignedCanvas();
      const title = $('signed-doc-title').value.trim() || 'Signed Document';
      await saveDocumentRecord({
        title,
        category: 'signed_forms',
        expiresOn: '',
        pinned: false,
        notes: stageSourceMeta.sha256 ? `Signed offline · Source SHA-256 ${stageSourceMeta.sha256.slice(0, 12)}` : 'Signed offline in Folio',
        blob: pngBlob,
        fileName: `${title.toLowerCase().replace(/[^a-z0-9]+/g, '-')}.png`,
        signed: true
      });
      await reloadState();
      showToast('Signed copy saved to Vault');
    });

    $('download-signed-png-btn').addEventListener('click', async () => {
      const { pngBlob } = await renderCleanSignedCanvas();
      const base = ($('signed-doc-title').value.trim() || 'signed-document').toLowerCase().replace(/[^a-z0-9]+/g, '-');
      triggerDownload(pngBlob, `${base}.png`);
      showToast('Downloaded signed PNG');
    });

    $('download-signed-pdf-btn').addEventListener('click', async () => {
      const { jpgBlob, width, height } = await renderCleanSignedCanvas();
      const jpgBytes = new Uint8Array(await jpgBlob.arrayBuffer());
      const pdfBlob = buildPdfFromJpeg(jpgBytes, width, height);
      const base = ($('signed-doc-title').value.trim() || 'signed-document').toLowerCase().replace(/[^a-z0-9]+/g, '-');
      triggerDownload(pdfBlob, `${base}.pdf`);
      showToast('Downloaded signed PDF');
    });

    /* Vault Encryption Controls */
    $('enable-lock-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const pass = $('new-lock-pass').value;
      const salt = crypto.getRandomValues(new Uint8Array(16));
      const key = await deriveKey(pass, salt);
      const verifier = await encryptBuffer(key, new TextEncoder().encode(VERIFIER_TEXT));

      // Encrypt existing unencrypted blobs
      for (const d of docs) {
        if (!d.encrypted && d.blob) {
          const encBlob = await encryptBuffer(key, await d.blob.arrayBuffer());
          await idbPut('docs', { ...d, encrypted: true, encBlob, blob: null });
        }
      }
      vaultKey = key;
      await saveSetting('salt', bytesToB64(salt));
      await saveSetting('verifier', { iv: verifier.iv, dataB64: bytesToB64(verifier.data) });
      await saveSetting('lockEnabled', true);
      $('new-lock-pass').value = '';
      await reloadState();
      showToast('AES-GCM Vault Lock enabled');
    });

    const lockNow = () => {
      vaultKey = null;
      revokeUrls();
      renderAll();
      showToast('Vault locked');
    };
    $('lock-vault-now-btn').addEventListener('click', lockNow);
    $('header-lock-btn').addEventListener('click', lockNow);

    $('disable-lock-btn').addEventListener('click', async () => {
      if (!vaultKey) return;
      for (const d of docs) {
        if (d.encrypted && d.encBlob) {
          const plain = await decryptBuffer(vaultKey, d.encBlob);
          await idbPut('docs', { ...d, encrypted: false, blob: new Blob([plain], { type: d.mime }), encBlob: null });
        }
      }
      vaultKey = null;
      await saveSetting('lockEnabled', false);
      await saveSetting('salt', null);
      await saveSetting('verifier', null);
      await reloadState();
      showToast('Vault Lock removed');
    });

    $('gate-unlock-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      try {
        const key = await deriveKey($('gate-pass').value, b64ToBytes(settings.salt));
        const vPlain = new TextDecoder().decode(await decryptBuffer(key, {
          iv: settings.verifier.iv,
          data: b64ToBytes(settings.verifier.dataB64).buffer
        }));
        if (vPlain !== VERIFIER_TEXT) throw new Error('bad');
        vaultKey = key;
        $('gate-pass').value = '';
        renderAll();
        showToast('Vault unlocked');
      } catch (_) {
        showToast('Incorrect passphrase.');
      }
    });

    $('request-persist-btn').addEventListener('click', async () => {
      await requestPersistenceOnce(true);
      showToast('Checked persistent storage');
    });
    $('backup-mode').addEventListener('change', (e) => {
      const isPhrase = e.target.value === 'phrase';
      $('backup-secret-label').textContent = isPhrase
        ? '12 or 24-Word Recovery Phrase'
        : 'Backup Passphrase (min 4 characters)';
      $('backup-secret').placeholder = isPhrase
        ? 'Enter your 12 or 24-word recovery phrase'
        : 'Enter a strong backup passphrase';
    });
    $('export-ohbk-btn').addEventListener('click', exportEncryptedOhbk);
    $('restore-ohbk-input').addEventListener('change', async (e) => {
      await restoreEncryptedOhbk(e.target.files[0]);
      e.target.value = '';
    });
    $('export-json-btn').addEventListener('click', exportPlaintextJson);
    $('restore-json-input').addEventListener('change', async (e) => {
      await importPlaintextJson(e.target.files[0]);
      e.target.value = '';
    });
  }

  async function init() {
    if ('serviceWorker' in navigator) {
      navigator.serviceWorker.register('./sw.js').catch(() => {});
    }
    db = await openDB();
    bindPointerDrawing();
    bindEvents();
    redrawSigPad();
    await loadBlankFormPage();
    await reloadState();
  }

  init();
})();
