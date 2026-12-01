(() => {
  'use strict';

  const DB_NAME = 'openhearth_lucida_v1';
  const DB_VERSION = 1;
  const APP_ID = 'lucida';
  const OHBK = globalThis.OpenHearthOhbk;
  const PBKDF2_ITERS = 150000;
  const VERIFIER_TEXT = 'openhearth-lucida-vault-ok-v1';

  let db = null;
  let allPhotos = [];
  let settings = {
    mutedTags: [],
    mutedDates: [],
    lockedSalt: null,
    lockedVerifier: null
  };
  let unlockedKey = null;
  let activeFilter = 'all';
  let searchQuery = '';
  let currentModalPhoto = null;
  let objectUrls = new Set();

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
    return 'p_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 9);
  }

  function todayIso() {
    const d = new Date();
    const y = d.getFullYear();
    const m = String(d.getMonth() + 1).padStart(2, '0');
    const day = String(d.getDate()).padStart(2, '0');
    return `${y}-${m}-${day}`;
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

  /* IndexedDB Helpers */
  function openDB() {
    return new Promise((resolve, reject) => {
      const req = indexedDB.open(DB_NAME, DB_VERSION);
      req.onupgradeneeded = () => {
        const d = req.result;
        if (!d.objectStoreNames.contains('photos')) {
          d.createObjectStore('photos', { keyPath: 'id' });
        }
        if (!d.objectStoreNames.contains('settings')) {
          d.createObjectStore('settings', { keyPath: 'key' });
        }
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

  function idbGetAll(storeName) {
    return new Promise((resolve, reject) => {
      const tx = db.transaction(storeName, 'readonly');
      const req = tx.objectStore(storeName).getAll();
      req.onsuccess = () => resolve(req.result || []);
      req.onerror = () => reject(req.error);
    });
  }

  async function idbPut(storeName, record) {
    const tx = db.transaction(storeName, 'readwrite');
    tx.objectStore(storeName).put(record);
    await txDone(tx);
    requestPersistenceOnce();
  }

  async function idbDelete(storeName, key) {
    const tx = db.transaction(storeName, 'readwrite');
    tx.objectStore(storeName).delete(key);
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

  async function deriveKey(passphrase, saltBytes) {
    const enc = new TextEncoder();
    const baseKey = await crypto.subtle.importKey(
      'raw',
      enc.encode(passphrase),
      'PBKDF2',
      false,
      ['deriveKey']
    );
    return crypto.subtle.deriveKey(
      { name: 'PBKDF2', salt: saltBytes, iterations: PBKDF2_ITERS, hash: 'SHA-256' },
      baseKey,
      { name: 'AES-GCM', length: 256 },
      false,
      ['encrypt', 'decrypt']
    );
  }

  async function encryptBytes(key, arrayBuffer) {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, arrayBuffer);
    return { iv: bytesToB64(iv), data: ct };
  }

  async function decryptBytes(key, encObj) {
    const iv = b64ToBytes(encObj.iv);
    return crypto.subtle.decrypt({ name: 'AES-GCM', iv }, key, encObj.data);
  }

  /* Client-side Thumbnail Generator */
  async function generateThumbnail(file) {
    return new Promise((resolve) => {
      const url = URL.createObjectURL(file);
      const img = new Image();
      img.onload = () => {
        const maxSide = 360;
        let w = img.naturalWidth || 360;
        let h = img.naturalHeight || 360;
        const scale = Math.min(1, maxSide / Math.max(w, h));
        const tw = Math.max(1, Math.round(w * scale));
        const th = Math.max(1, Math.round(h * scale));
        const canvas = document.createElement('canvas');
        canvas.width = tw;
        canvas.height = th;
        const ctx = canvas.getContext('2d');
        ctx.drawImage(img, 0, 0, tw, th);
        URL.revokeObjectURL(url);
        canvas.toBlob((blob) => {
          resolve({
            thumbBlob: blob || file,
            width: img.naturalWidth || tw,
            height: img.naturalHeight || th
          });
        }, 'image/jpeg', 0.82);
      };
      img.onerror = () => {
        URL.revokeObjectURL(url);
        resolve({ thumbBlob: file, width: 0, height: 0 });
      };
      img.src = url;
    });
  }

  async function importFiles(files, intoLocked) {
    if (!files || !files.length) return;
    if (intoLocked && !unlockedKey) {
      showToast('Unlock the Locked Folder first.');
      return;
    }
    let added = 0;
    for (const file of Array.from(files)) {
      if (!file.type.startsWith('image/')) continue;
      const { thumbBlob, width, height } = await generateThumbnail(file);
      const baseName = file.name.replace(/\.[^.]+$/, '').replace(/[_-]+/g, ' ').trim();
      const takenDate = file.lastModified
        ? new Date(file.lastModified).toISOString().slice(0, 10)
        : todayIso();

      const rec = {
        id: makeId(),
        name: file.name,
        caption: baseName || 'Family Photo',
        takenDate,
        addedAt: Date.now(),
        width,
        height,
        size: file.size,
        mime: file.type || 'image/jpeg',
        album: '',
        people: [],
        tags: [],
        favorite: false,
        locked: Boolean(intoLocked),
        thumbBlob: null,
        fullBlob: null,
        encThumb: null,
        encFull: null
      };

      if (intoLocked) {
        rec.encThumb = await encryptBytes(unlockedKey, await thumbBlob.arrayBuffer());
        rec.encFull = await encryptBytes(unlockedKey, await file.arrayBuffer());
      } else {
        rec.thumbBlob = thumbBlob;
        rec.fullBlob = file;
      }
      await idbPut('photos', rec);
      added++;
    }
    await reloadState();
    showToast(added === 1 ? 'Saved 1 photo locally' : `Saved ${added} photos locally`);
  }

  /* Data Loading & Rendering */
  async function reloadState() {
    allPhotos = await idbGetAll('photos');
    allPhotos.sort((a, b) => (b.takenDate || '').localeCompare(a.takenDate || '') || (b.addedAt - a.addedAt));
    const rawSettings = await idbGetAll('settings');
    rawSettings.forEach((s) => { settings[s.key] = s.value; });
    renderAll();
  }

  function renderAll() {
    revokeUrls();
    renderFilterChips();
    renderLibrary();
    renderMemories();
    renderLockedTab();
    updateStorageStats();
  }

  function getUnlockedPhotos() {
    return allPhotos.filter((p) => !p.locked);
  }

  function getLockedPhotos() {
    return allPhotos.filter((p) => p.locked);
  }

  function renderFilterChips() {
    const unlocked = getUnlockedPhotos();
    const albums = Array.from(new Set(unlocked.map((p) => p.album).filter(Boolean))).sort();
    const chips = [
      { id: 'all', label: `All (${unlocked.length})` },
      { id: 'fav', label: `Favorites (${unlocked.filter((p) => p.favorite).length})` },
      ...albums.map((a) => ({ id: 'album:' + a, label: a }))
    ];
    const container = $('filter-chips');
    container.innerHTML = '';
    chips.forEach((c) => {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'chip' + (activeFilter === c.id ? ' active' : '');
      btn.textContent = c.label;
      btn.addEventListener('click', () => {
        activeFilter = c.id;
        renderFilterChips();
        renderLibrary();
      });
      container.appendChild(btn);
    });
  }

  function matchesSearch(p, q) {
    if (!q) return true;
    const hay = [
      p.caption, p.name, p.album, p.takenDate,
      ...(p.people || []), ...(p.tags || [])
    ].join(' ').toLowerCase();
    return q.split(/\s+/).every((tok) => hay.includes(tok));
  }

  function renderLibrary() {
    const unlocked = getUnlockedPhotos();
    const q = searchQuery.trim().toLowerCase();
    const filtered = unlocked.filter((p) => {
      if (activeFilter === 'fav' && !p.favorite) return false;
      if (activeFilter.startsWith('album:') && p.album !== activeFilter.slice(6)) return false;
      return matchesSearch(p, q);
    });

    $('library-count').textContent = `${filtered.length} of ${unlocked.length} photos stored locally`;
    $('library-empty').hidden = unlocked.length > 0;

    const grid = $('photo-grid');
    grid.innerHTML = '';
    if (unlocked.length > 0 && filtered.length === 0) {
      const msg = document.createElement('p');
      msg.className = 'muted';
      msg.style.gridColumn = '1 / -1';
      msg.textContent = 'No photos match that filter or search.';
      grid.appendChild(msg);
      return;
    }

    filtered.forEach((p) => {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'photo-tile';
      btn.setAttribute('aria-label', p.caption || p.name);
      const img = document.createElement('img');
      if (p.thumbBlob) img.src = trackUrl(p.thumbBlob);
      img.alt = p.caption || p.name;
      img.loading = 'lazy';
      btn.appendChild(img);

      const badges = document.createElement('div');
      badges.className = 'tile-badges';
      if (p.album || p.caption) {
        const pill = document.createElement('span');
        pill.className = 'tile-pill';
        pill.textContent = p.album || p.caption;
        badges.appendChild(pill);
      }
      if (p.favorite) {
        const fav = document.createElement('span');
        fav.className = 'tile-fav';
        fav.textContent = 'Fav';
        badges.appendChild(fav);
      }
      btn.appendChild(badges);
      btn.addEventListener('click', () => openPhotoModal(p));
      grid.appendChild(btn);
    });
  }

  /* Memories & Muting */
  function isMutedPhoto(p) {
    const mTags = (settings.mutedTags || []).map((t) => t.toLowerCase());
    const mDates = settings.mutedDates || [];
    if (p.takenDate && mDates.includes(p.takenDate)) return true;
    const tokens = [
      ...(p.tags || []),
      ...(p.people || []),
      p.album || ''
    ].map((x) => x.toLowerCase());
    return tokens.some((tok) => mTags.includes(tok));
  }

  function renderMemories() {
    const eligible = getUnlockedPhotos().filter((p) => !isMutedPhoto(p));
    const list = $('memories-list');
    list.innerHTML = '';

    if (eligible.length === 0) {
      const p = document.createElement('p');
      p.className = 'muted';
      p.style.marginBottom = '0';
      p.textContent = getUnlockedPhotos().length === 0
        ? 'Add photos to your library to see local memories here.'
        : 'All photos are currently hidden by your muted tags or muted dates.';
      list.appendChild(p);
    } else {
      const picks = [...eligible].sort((a, b) => (b.favorite ? 1 : 0) - (a.favorite ? 1 : 0) || b.addedAt - a.addedAt).slice(0, 6);
      picks.forEach((p) => {
        const card = document.createElement('article');
        card.className = 'memory-card';
        const img = document.createElement('img');
        if (p.thumbBlob) img.src = trackUrl(p.thumbBlob);
        img.alt = p.caption || p.name;
        card.appendChild(img);

        const meta = document.createElement('div');
        meta.className = 'memory-meta';
        const left = document.createElement('div');
        const title = document.createElement('p');
        title.className = 'memory-title';
        title.textContent = p.caption || p.name;
        const sub = document.createElement('p');
        sub.className = 'memory-sub';
        sub.textContent = [p.takenDate, p.album, ...(p.people || [])].filter(Boolean).join(' · ');
        left.append(title, sub);

        const viewBtn = document.createElement('button');
        viewBtn.type = 'button';
        viewBtn.className = 'btn btn-sm';
        viewBtn.textContent = 'Open';
        viewBtn.addEventListener('click', () => openPhotoModal(p));
        meta.append(left, viewBtn);
        card.appendChild(meta);
        list.appendChild(card);
      });
    }

    renderMutedChips('muted-tags-list', settings.mutedTags || [], async (val) => {
      await saveSetting('mutedTags', (settings.mutedTags || []).filter((x) => x !== val));
      renderMemories();
    });
    renderMutedChips('muted-dates-list', settings.mutedDates || [], async (val) => {
      await saveSetting('mutedDates', (settings.mutedDates || []).filter((x) => x !== val));
      renderMemories();
    });
  }

  function renderMutedChips(containerId, items, onRemove) {
    const el = $(containerId);
    el.innerHTML = '';
    if (!items.length) {
      const span = document.createElement('span');
      span.className = 'muted';
      span.style.margin = '0';
      span.textContent = 'None muted.';
      el.appendChild(span);
      return;
    }
    items.forEach((item) => {
      const pill = document.createElement('span');
      pill.className = 'tag-pill';
      const txt = document.createElement('span');
      txt.textContent = item;
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.setAttribute('aria-label', `Unmute ${item}`);
      btn.textContent = '×';
      btn.addEventListener('click', () => onRemove(item));
      pill.append(txt, btn);
      el.appendChild(pill);
    });
  }

  /* Locked Folder Tab */
  async function renderLockedTab() {
    const hasSetup = Boolean(settings.lockedSalt && settings.lockedVerifier);
    const lockedPhotos = getLockedPhotos();

    $('locked-setup').hidden = hasSetup;
    $('locked-unlock').hidden = !hasSetup || Boolean(unlockedKey);
    $('locked-open').hidden = !hasSetup || !unlockedKey;

    if (hasSetup && !unlockedKey) {
      $('locked-summary').textContent = `${lockedPhotos.length} encrypted photo${lockedPhotos.length === 1 ? '' : 's'} stored as AES-GCM ciphertext inside IndexedDB.`;
      return;
    }

    if (hasSetup && unlockedKey) {
      $('locked-count').textContent = `${lockedPhotos.length} encrypted photo${lockedPhotos.length === 1 ? '' : 's'} unlocked`;
      $('locked-empty').hidden = lockedPhotos.length > 0;
      const grid = $('locked-grid');
      grid.innerHTML = '';
      for (const p of lockedPhotos) {
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'photo-tile';
        btn.setAttribute('aria-label', p.caption || p.name);
        const img = document.createElement('img');
        try {
          const plain = await decryptBytes(unlockedKey, p.encThumb);
          const blob = new Blob([plain], { type: 'image/jpeg' });
          img.src = trackUrl(blob);
        } catch (_) {
          img.alt = 'Decryption error';
        }
        btn.appendChild(img);
        const badges = document.createElement('div');
        badges.className = 'tile-badges';
        const pill = document.createElement('span');
        pill.className = 'tile-pill';
        pill.textContent = p.caption || 'Locked';
        badges.appendChild(pill);
        btn.appendChild(badges);
        btn.addEventListener('click', () => openPhotoModal(p));
        grid.appendChild(btn);
      }
    }
  }

  /* Photo Detail Modal */
  async function openPhotoModal(photo) {
    currentModalPhoto = photo;
    $('modal-title').textContent = photo.locked ? 'Locked Photo Details' : 'Photo Details';
    $('meta-caption').value = photo.caption || '';
    $('meta-date').value = photo.takenDate || '';
    $('meta-album').value = photo.album || '';
    $('meta-people').value = (photo.people || []).join(', ');
    $('meta-tags').value = (photo.tags || []).join(', ');
    $('modal-fav-btn').textContent = photo.favorite ? 'Unfavorite' : 'Favorite';
    $('modal-lock-btn').textContent = photo.locked ? 'Move to Library' : 'Move to Locked';

    const imgEl = $('modal-img');
    imgEl.src = '';
    if (photo.locked) {
      if (!unlockedKey) return;
      const plain = await decryptBytes(unlockedKey, photo.encFull);
      imgEl.src = trackUrl(new Blob([plain], { type: photo.mime || 'image/jpeg' }));
    } else if (photo.fullBlob) {
      imgEl.src = trackUrl(photo.fullBlob);
    }
    $('photo-modal').hidden = false;
  }

  function closePhotoModal() {
    $('photo-modal').hidden = true;
    currentModalPhoto = null;
  }

  async function toggleLockOnCurrent() {
    if (!currentModalPhoto) return;
    const p = { ...currentModalPhoto };
    if (!p.locked) {
      if (!settings.lockedSalt || !unlockedKey) {
        closePhotoModal();
        switchTab('locked');
        showToast(settings.lockedSalt ? 'Unlock Locked Folder first, then move.' : 'Set up a Locked Folder passphrase first.');
        return;
      }
      p.encThumb = await encryptBytes(unlockedKey, await p.thumbBlob.arrayBuffer());
      p.encFull = await encryptBytes(unlockedKey, await p.fullBlob.arrayBuffer());
      p.thumbBlob = null;
      p.fullBlob = null;
      p.locked = true;
      await idbPut('photos', p);
      closePhotoModal();
      await reloadState();
      showToast('Encrypted and moved to Locked Folder');
    } else {
      if (!unlockedKey) return;
      const plainThumb = await decryptBytes(unlockedKey, p.encThumb);
      const plainFull = await decryptBytes(unlockedKey, p.encFull);
      p.thumbBlob = new Blob([plainThumb], { type: 'image/jpeg' });
      p.fullBlob = new Blob([plainFull], { type: p.mime || 'image/jpeg' });
      p.encThumb = null;
      p.encFull = null;
      p.locked = false;
      await idbPut('photos', p);
      closePhotoModal();
      await reloadState();
      showToast('Moved back to Library');
    }
  }

  /* Storage & Backup */
  async function updateStorageStats() {
    const lib = getUnlockedPhotos();
    const locked = getLockedPhotos();
    $('stat-lib').textContent = String(lib.length);
    $('stat-locked').textContent = String(locked.length);
    const totalBytes = allPhotos.reduce((acc, p) => acc + (p.size || 0), 0);
    $('stat-size').textContent = formatBytes(totalBytes);

    let persistLabel = 'Standard';
    try {
      if (navigator.storage && navigator.storage.persisted) {
        const isP = await navigator.storage.persisted();
        persistLabel = isP ? 'Protected' : 'Browser default';
      }
    } catch (_) { /* ignore */ }
    $('stat-persist').textContent = persistLabel;
  }

  async function buildBackupPayload() {
    const serialized = [];
    for (const p of allPhotos) {
      const item = {
        id: p.id, name: p.name, caption: p.caption, takenDate: p.takenDate,
        addedAt: p.addedAt, width: p.width, height: p.height, size: p.size,
        mime: p.mime, album: p.album, people: p.people, tags: p.tags,
        favorite: p.favorite, locked: p.locked
      };
      if (p.locked && p.encFull && p.encThumb) {
        item.encThumb = { iv: p.encThumb.iv, dataB64: bytesToB64(p.encThumb.data) };
        item.encFull = { iv: p.encFull.iv, dataB64: bytesToB64(p.encFull.data) };
      } else if (p.fullBlob && p.thumbBlob) {
        item.thumbB64 = bytesToB64(await p.thumbBlob.arrayBuffer());
        item.fullB64 = bytesToB64(await p.fullBlob.arrayBuffer());
      }
      serialized.push(item);
    }
    return {
      settings,
      photos: serialized
    };
  }

  async function applyRestoredPayload(payload) {
    if (!payload || !Array.isArray(payload.photos)) {
      throw new Error('Missing photos list in backup payload.');
    }
    if (payload.settings) {
      for (const [k, v] of Object.entries(payload.settings)) {
        await saveSetting(k, v);
      }
    }
    let restored = 0;
    for (const item of payload.photos) {
      const rec = {
        id: item.id || makeId(),
        name: item.name || 'photo.jpg',
        caption: item.caption || '',
        takenDate: item.takenDate || todayIso(),
        addedAt: item.addedAt || Date.now(),
        width: item.width || 0,
        height: item.height || 0,
        size: item.size || 0,
        mime: item.mime || 'image/jpeg',
        album: item.album || '',
        people: item.people || [],
        tags: item.tags || [],
        favorite: Boolean(item.favorite),
        locked: Boolean(item.locked),
        thumbBlob: null,
        fullBlob: null,
        encThumb: null,
        encFull: null
      };
      if (rec.locked && item.encFull && item.encThumb) {
        rec.encThumb = { iv: item.encThumb.iv, data: b64ToBytes(item.encThumb.dataB64).buffer };
        rec.encFull = { iv: item.encFull.iv, data: b64ToBytes(item.encFull.dataB64).buffer };
      } else if (item.fullB64 && item.thumbB64) {
        rec.thumbBlob = new Blob([b64ToBytes(item.thumbB64)], { type: 'image/jpeg' });
        rec.fullBlob = new Blob([b64ToBytes(item.fullB64)], { type: rec.mime });
      }
      await idbPut('photos', rec);
      restored++;
    }
    await reloadState();
    return restored;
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
      const filename = OHBK.makeEncryptedBackupFilename('lucida-vault', todayIso());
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
      const restored = await applyRestoredPayload(payload);
      $('backup-secret').value = '';
      showToast(`Decrypted and restored ${restored} photos from .ohbk`);
    } catch (err) {
      showToast(err && err.message ? err.message : 'Could not decrypt .ohbk backup.');
    }
  }

  async function exportPlaintextJson() {
    const payload = await buildBackupPayload();
    const doc = {
      format: 'openhearth-lucida-plaintext-json',
      encrypted: false,
      warning: 'UNENCRYPTED PLAINTEXT EXPORT. Do not share or store in untrusted cloud storage.',
      app: APP_ID,
      schemaVersion: 1,
      exportedAt: new Date().toISOString(),
      ...payload
    };
    const filename = OHBK.makePlaintextExportFilename('lucida-vault', todayIso());
    const blob = new Blob([JSON.stringify(doc, null, 2)], { type: 'application/json' });
    triggerDownload(blob, filename);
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
        (parsed && parsed.format === 'openhearth-lucida-plaintext-json') ||
        (parsed && parsed.format === 'openhearth-lucida-ohbk');
      if (!validFormat || !Array.isArray(payload.photos)) {
        showToast('Not a valid Lucida plaintext JSON file.');
        return;
      }
      const restored = await applyRestoredPayload(payload);
      showToast(`Imported ${restored} photos from plaintext JSON`);
    } catch (_) {
      showToast('Could not read plaintext JSON file.');
    }
  }

  /* Pure JS Store-Mode ZIP Exporter (Zero External Dependencies) */
  function crc32(bytes) {
    let crc = 0xffffffff;
    for (let i = 0; i < bytes.length; i++) {
      crc ^= bytes[i];
      for (let j = 0; j < 8; j++) {
        crc = (crc >>> 1) ^ (0xedb88320 & -(crc & 1));
      }
    }
    return (crc ^ 0xffffffff) >>> 0;
  }

  function buildStoreZip(entries) {
    const enc = new TextEncoder();
    const localParts = [];
    const centralParts = [];
    let offset = 0;

    entries.forEach(({ name, data }) => {
      const nameBytes = enc.encode(name);
      const crc = crc32(data);
      const lh = new Uint8Array(30 + nameBytes.length);
      const lv = new DataView(lh.buffer);
      lv.setUint32(0, 0x04034b50, true);
      lv.setUint16(4, 20, true);
      lv.setUint16(8, 0, true);
      lv.setUint32(14, crc, true);
      lv.setUint32(18, data.length, true);
      lv.setUint32(22, data.length, true);
      lv.setUint16(26, nameBytes.length, true);
      lh.set(nameBytes, 30);
      localParts.push(lh, data);

      const ch = new Uint8Array(46 + nameBytes.length);
      const cv = new DataView(ch.buffer);
      cv.setUint32(0, 0x02014b50, true);
      cv.setUint16(4, 20, true);
      cv.setUint16(6, 20, true);
      cv.setUint32(16, crc, true);
      cv.setUint32(20, data.length, true);
      cv.setUint32(24, data.length, true);
      cv.setUint16(28, nameBytes.length, true);
      cv.setUint32(42, offset, true);
      ch.set(nameBytes, 46);
      centralParts.push(ch);

      offset += lh.length + data.length;
    });

    const centralSize = centralParts.reduce((s, p) => s + p.length, 0);
    const eocd = new Uint8Array(22);
    const ev = new DataView(eocd.buffer);
    ev.setUint32(0, 0x06054b50, true);
    ev.setUint16(8, entries.length, true);
    ev.setUint16(10, entries.length, true);
    ev.setUint32(12, centralSize, true);
    ev.setUint32(16, offset, true);

    return new Blob([...localParts, ...centralParts, eocd], { type: 'application/zip' });
  }

  async function exportUnlockedZip() {
    const unlocked = getUnlockedPhotos();
    if (!unlocked.length) {
      showToast('No unlocked photos to export.');
      return;
    }
    const entries = [];
    const seen = new Set();
    for (const p of unlocked) {
      if (!p.fullBlob) continue;
      let fname = `${p.takenDate || 'photo'}_${(p.name || 'image.jpg').replace(/[^a-zA-Z0-9._-]/g, '_')}`;
      while (seen.has(fname)) fname = 'copy_' + fname;
      seen.add(fname);
      entries.push({ name: fname, data: new Uint8Array(await p.fullBlob.arrayBuffer()) });
    }
    const zipBlob = buildStoreZip(entries);
    triggerDownload(zipBlob, `lucida-photos-${todayIso()}.zip`);
    showToast(`Exported ${entries.length} photos as ZIP`);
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

  /* Navigation */
  function switchTab(tabName) {
    document.querySelectorAll('.tab-panel').forEach((el) => {
      el.classList.toggle('active', el.id === 'tab-' + tabName);
    });
    document.querySelectorAll('.tab-btn').forEach((btn) => {
      btn.classList.toggle('active', btn.dataset.tab === tabName);
    });
    if (tabName === 'backup') updateStorageStats();
  }

  /* Event Wiring */
  function bindEvents() {
    document.querySelectorAll('.tab-btn').forEach((btn) => {
      btn.addEventListener('click', () => switchTab(btn.dataset.tab));
    });

    $('search-input').addEventListener('input', (e) => {
      searchQuery = e.target.value;
      renderLibrary();
    });

    $('photo-input').addEventListener('change', async (e) => {
      await importFiles(e.target.files, false);
      e.target.value = '';
    });

    $('locked-photo-input').addEventListener('change', async (e) => {
      await importFiles(e.target.files, true);
      e.target.value = '';
    });

    $('add-mute-tag-btn').addEventListener('click', async () => {
      const val = $('mute-tag-input').value.trim();
      if (!val) return;
      const list = Array.from(new Set([...(settings.mutedTags || []), val]));
      await saveSetting('mutedTags', list);
      $('mute-tag-input').value = '';
      renderMemories();
      showToast(`Muted "${val}" from memories`);
    });

    $('add-mute-date-btn').addEventListener('click', async () => {
      const val = $('mute-date-input').value;
      if (!val) return;
      const list = Array.from(new Set([...(settings.mutedDates || []), val]));
      await saveSetting('mutedDates', list);
      $('mute-date-input').value = '';
      renderMemories();
      showToast(`Muted ${val} from memories`);
    });

    $('locked-setup-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const p1 = $('setup-pass').value;
      const p2 = $('setup-pass-confirm').value;
      if (p1 !== p2) {
        showToast('Passphrases do not match.');
        return;
      }
      const salt = crypto.getRandomValues(new Uint8Array(16));
      const key = await deriveKey(p1, salt);
      const verifier = await encryptBytes(key, new TextEncoder().encode(VERIFIER_TEXT));
      await saveSetting('lockedSalt', bytesToB64(salt));
      await saveSetting('lockedVerifier', { iv: verifier.iv, dataB64: bytesToB64(verifier.data) });
      unlockedKey = key;
      $('setup-pass').value = '';
      $('setup-pass-confirm').value = '';
      renderLockedTab();
      showToast('Encrypted Locked Folder ready');
    });

    $('locked-unlock-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const pass = $('unlock-pass').value;
      try {
        const salt = b64ToBytes(settings.lockedSalt);
        const key = await deriveKey(pass, salt);
        const vObj = {
          iv: settings.lockedVerifier.iv,
          data: b64ToBytes(settings.lockedVerifier.dataB64).buffer
        };
        const plain = new TextDecoder().decode(await decryptBytes(key, vObj));
        if (plain !== VERIFIER_TEXT) throw new Error('bad');
        unlockedKey = key;
        $('unlock-pass').value = '';
        renderLockedTab();
        showToast('Locked Folder unlocked');
      } catch (_) {
        showToast('Incorrect passphrase.');
      }
    });

    $('lock-now-btn').addEventListener('click', () => {
      unlockedKey = null;
      revokeUrls();
      renderAll();
      showToast('Locked Folder locked');
    });

    $('close-modal-btn').addEventListener('click', closePhotoModal);
    $('photo-modal').addEventListener('click', (e) => {
      if (e.target === $('photo-modal')) closePhotoModal();
    });

    $('photo-meta-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      if (!currentModalPhoto) return;
      const updated = {
        ...currentModalPhoto,
        caption: $('meta-caption').value.trim(),
        takenDate: $('meta-date').value || currentModalPhoto.takenDate,
        album: $('meta-album').value.trim(),
        people: $('meta-people').value.split(',').map((s) => s.trim()).filter(Boolean),
        tags: $('meta-tags').value.split(',').map((s) => s.trim()).filter(Boolean)
      };
      await idbPut('photos', updated);
      closePhotoModal();
      await reloadState();
      showToast('Photo details saved');
    });

    $('modal-fav-btn').addEventListener('click', async () => {
      if (!currentModalPhoto) return;
      const updated = { ...currentModalPhoto, favorite: !currentModalPhoto.favorite };
      await idbPut('photos', updated);
      currentModalPhoto = updated;
      $('modal-fav-btn').textContent = updated.favorite ? 'Unfavorite' : 'Favorite';
      await reloadState();
      showToast(updated.favorite ? 'Added to favorites' : 'Removed from favorites');
    });

    $('modal-lock-btn').addEventListener('click', toggleLockOnCurrent);

    $('modal-dl-btn').addEventListener('click', async () => {
      if (!currentModalPhoto) return;
      let blob = currentModalPhoto.fullBlob;
      if (currentModalPhoto.locked && unlockedKey) {
        const plain = await decryptBytes(unlockedKey, currentModalPhoto.encFull);
        blob = new Blob([plain], { type: currentModalPhoto.mime || 'image/jpeg' });
      }
      if (blob) triggerDownload(blob, currentModalPhoto.name || 'photo.jpg');
    });

    $('modal-del-btn').addEventListener('click', async () => {
      if (!currentModalPhoto) return;
      await idbDelete('photos', currentModalPhoto.id);
      closePhotoModal();
      await reloadState();
      showToast('Photo deleted');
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
    $('export-zip-btn').addEventListener('click', exportUnlockedZip);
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
    bindEvents();
    await reloadState();
  }

  init();
})();
