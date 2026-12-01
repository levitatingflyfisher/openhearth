(() => {
  'use strict';

  const DB_NAME = 'openhearth_tally_v1';
  const DB_VERSION = 1;
  const APP_ID = 'tally';
  const OHBK = globalThis.OpenHearthOhbk;
  const CATEGORIES = [
    { id: 'groceries', label: 'Groceries', account: 'expenses:groceries' },
    { id: 'dining', label: 'Dining', account: 'expenses:dining' },
    { id: 'home', label: 'Home', account: 'expenses:home' },
    { id: 'kids', label: 'Kids', account: 'expenses:kids' },
    { id: 'medical', label: 'Medical', account: 'expenses:medical' },
    { id: 'clothing', label: 'Clothing', account: 'expenses:clothing' },
    { id: 'fuel', label: 'Fuel', account: 'expenses:auto:fuel' },
    { id: 'other', label: 'Other', account: 'expenses:misc' }
  ];

  let db = null;
  let receipts = [];
  let pendingPhotoBlob = null;
  let pendingPhotoThumbUrl = '';
  let currentModalReceipt = null;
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
    if (crypto.randomUUID) return crypto.randomUUID().slice(0, 8);
    return 'r' + Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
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

  /* Cent-Exact Integer Math (Zero Floating-Point Drift) */
  function parseDollarsToCents(raw) {
    if (raw === null || raw === undefined) return null;
    const cleaned = String(raw).trim().replace(/[$,\s]/g, '');
    if (!cleaned) return null;
    const neg = cleaned.startsWith('-');
    const body = neg ? cleaned.slice(1) : cleaned;
    if (!/^\d+(\.\d*)?$|^\.\d+$/.test(body)) return null;
    const parts = body.split('.');
    const dollars = parseInt(parts[0] || '0', 10);
    const fracRaw = (parts[1] || '').padEnd(2, '0');
    const cents = parseInt(fracRaw.slice(0, 2), 10);
    const total = dollars * 100 + cents;
    return neg ? -total : total;
  }

  function formatCents(cents) {
    const sign = cents < 0 ? '-' : '';
    const abs = Math.abs(Math.round(cents));
    const d = Math.floor(abs / 100);
    const c = String(abs % 100).padStart(2, '0');
    return `${sign}$${d}.${c}`;
  }

  function categoryAccount(catId) {
    const found = CATEGORIES.find((c) => c.id === catId);
    return found ? found.account : 'expenses:misc';
  }

  function categoryLabel(catId) {
    const found = CATEGORIES.find((c) => c.id === catId);
    return found ? found.label : 'Other';
  }

  /* IndexedDB */
  function openDB() {
    return new Promise((resolve, reject) => {
      const req = indexedDB.open(DB_NAME, DB_VERSION);
      req.onupgradeneeded = () => {
        const d = req.result;
        if (!d.objectStoreNames.contains('receipts')) d.createObjectStore('receipts', { keyPath: 'id' });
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

  /* Line Item Builder */
  function addLineItemRow(initial) {
    const wrap = $('line-items-wrap');
    const row = document.createElement('div');
    row.className = 'line-row';

    const top = document.createElement('div');
    top.className = 'line-row-top';
    const nameInput = document.createElement('input');
    nameInput.type = 'text';
    nameInput.className = 'input item-name';
    nameInput.placeholder = 'Item (e.g. Milk, Apples, Screws)';
    nameInput.value = initial ? initial.name : '';

    const delBtn = document.createElement('button');
    delBtn.type = 'button';
    delBtn.className = 'line-del';
    delBtn.setAttribute('aria-label', 'Remove item');
    delBtn.textContent = '×';
    delBtn.addEventListener('click', () => {
      row.remove();
      if (!wrap.children.length) addLineItemRow();
      recalcLiveMath();
    });
    top.append(nameInput, delBtn);

    const bot = document.createElement('div');
    bot.className = 'line-row-bottom';

    const catSel = document.createElement('select');
    catSel.className = 'item-cat';
    CATEGORIES.forEach((c) => {
      const opt = document.createElement('option');
      opt.value = c.id;
      opt.textContent = c.label;
      catSel.appendChild(opt);
    });
    if (initial && initial.category) catSel.value = initial.category;

    const priceInput = document.createElement('input');
    priceInput.type = 'text';
    priceInput.inputMode = 'decimal';
    priceInput.className = 'input input-num item-price';
    priceInput.placeholder = '0.00';
    if (initial && typeof initial.cents === 'number') {
      priceInput.value = (initial.cents / 100).toFixed(2);
    }
    priceInput.addEventListener('input', recalcLiveMath);

    bot.append(catSel, priceInput);
    row.append(top, bot);
    wrap.appendChild(row);
    recalcLiveMath();
  }

  function readFormItems() {
    const items = [];
    document.querySelectorAll('#line-items-wrap .line-row').forEach((row) => {
      const name = row.querySelector('.item-name').value.trim();
      const category = row.querySelector('.item-cat').value;
      const cents = parseDollarsToCents(row.querySelector('.item-price').value);
      if (cents !== null && (cents !== 0 || name)) {
        items.push({ name: name || categoryLabel(category), category, cents });
      }
    });
    return items;
  }

  function recalcLiveMath() {
    const items = readFormItems();
    const subtotalCents = items.reduce((s, it) => s + it.cents, 0);
    const taxCents = parseDollarsToCents($('rc-tax').value) || 0;
    const tipCents = parseDollarsToCents($('rc-tip').value) || 0;
    const computedTotalCents = subtotalCents + taxCents + tipCents;
    const printedRaw = $('rc-printed').value.trim();
    const printedTotalCents = printedRaw ? parseDollarsToCents(printedRaw) : null;

    $('calc-subtotal').textContent = formatCents(subtotalCents);
    $('calc-taxtip').textContent = formatCents(taxCents + tipCents);
    $('calc-total').textContent = formatCents(computedTotalCents);

    const banner = $('math-status');
    banner.className = 'math-banner';

    if (printedTotalCents === null) {
      banner.textContent = 'Enter the printed total from the receipt to check the math to the cent.';
    } else {
      const diff = printedTotalCents - computedTotalCents;
      if (diff === 0) {
        banner.classList.add('ok');
        banner.textContent = `Matches to the cent ($0.00 difference · ${formatCents(printedTotalCents)})`;
      } else {
        banner.classList.add('mismatch');
        const dir = diff > 0 ? 'higher' : 'lower';
        banner.textContent = `Penny mismatch flagged: printed total is ${formatCents(Math.abs(diff))} ${dir} than items + tax + tip.`;
      }
    }
    return { items, subtotalCents, taxCents, tipCents, computedTotalCents, printedTotalCents };
  }

  /* Receipt Photo Helper */
  function makeThumb(file) {
    return new Promise((resolve) => {
      const url = URL.createObjectURL(file);
      const img = new Image();
      img.onload = () => {
        const c = document.createElement('canvas');
        const scale = Math.min(1, 200 / Math.max(img.naturalWidth || 1, img.naturalHeight || 1));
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

  /* Balanced Glean / hledger Exporter (Largest-Remainder Cent Tax Allocation) */
  function allocateTaxLargestRemainder(catTotals, taxCents) {
    const entries = Array.from(catTotals.entries());
    const result = new Map();
    if (!taxCents || !entries.length) {
      entries.forEach(([k]) => result.set(k, 0));
      return result;
    }
    const baseSum = entries.reduce((s, [, v]) => s + Math.max(0, v), 0);
    if (baseSum <= 0) {
      entries.forEach(([k], idx) => result.set(k, idx === 0 ? taxCents : 0));
      return result;
    }
    let allocated = 0;
    const shares = entries.map(([k, v]) => {
      const exact = (Math.max(0, v) * taxCents) / baseSum;
      const floor = Math.floor(exact);
      allocated += floor;
      return { k, floor, rem: exact - floor };
    });
    let leftover = taxCents - allocated;
    shares.sort((a, b) => b.rem - a.rem);
    for (let i = 0; i < shares.length; i++) {
      const extra = leftover > 0 ? 1 : 0;
      if (leftover > 0) leftover--;
      result.set(shares[i].k, shares[i].floor + extra);
    }
    return result;
  }

  function formatSingleHledger(r, allocateTax) {
    const payee = (r.merchant || 'Receipt').replace(/[\r\n;]+/g, ' ').trim();
    const lines = [`${r.date} * ${payee}  ; tally-id:${r.id}, source:tally`];

    const catTotals = new Map();
    const catNotes = new Map();
    (r.items || []).forEach((it) => {
      const acct = categoryAccount(it.category);
      catTotals.set(acct, (catTotals.get(acct) || 0) + it.cents);
      if (!catNotes.has(acct)) catNotes.set(acct, []);
      if (it.name) catNotes.get(acct).push(it.name);
    });

    const taxAlloc = allocateTax ? allocateTaxLargestRemainder(catTotals, r.taxCents || 0) : new Map();
    let postingsSum = 0;

    for (const [acct, baseCents] of catTotals.entries()) {
      const cents = baseCents + (taxAlloc.get(acct) || 0);
      postingsSum += cents;
      const note = (catNotes.get(acct) || []).slice(0, 4).join(', ');
      lines.push(`    ${acct.padEnd(30)}${formatCents(cents).padStart(10)}${note ? '  ; ' + note : ''}`);
    }

    if (!allocateTax && r.taxCents) {
      postingsSum += r.taxCents;
      lines.push(`    ${'expenses:taxes:sales'.padEnd(30)}${formatCents(r.taxCents).padStart(10)}`);
    }

    if (r.tipCents) {
      postingsSum += r.tipCents;
      lines.push(`    ${'expenses:dining:tip'.padEnd(30)}${formatCents(r.tipCents).padStart(10)}`);
    }

    const finalTotal = typeof r.printedTotalCents === 'number' ? r.printedTotalCents : r.computedTotalCents;
    const residual = finalTotal - postingsSum;
    if (residual !== 0) {
      postingsSum += residual;
      lines.push(`    ${'expenses:receipt-adjustment'.padEnd(30)}${formatCents(residual).padStart(10)}  ; printed math discrepancy`);
    }

    const payAcct = (r.paymentAccount || 'assets:checking').trim();
    lines.push(`    ${payAcct.padEnd(30)}${formatCents(-postingsSum).padStart(10)}`);
    return lines.join('\n');
  }

  function buildFullJournal() {
    const allocateTax = $('opt-alloc-tax').checked;
    const sorted = [...receipts].sort((a, b) => a.date.localeCompare(b.date) || a.id.localeCompare(b.id));
    if (!sorted.length) return '; Add a receipt to preview balanced hledger output.';
    const head = [
      '; OpenHearth Tally - Balanced Glean / hledger export',
      `; Receipts: ${sorted.length}`,
      ''
    ];
    return head.join('\n') + sorted.map((r) => formatSingleHledger(r, allocateTax)).join('\n\n') + '\n';
  }

  function buildCsv() {
    const rows = [['date', 'merchant', 'payment_account', 'item', 'category', 'account', 'item_amount', 'receipt_tax', 'receipt_tip', 'printed_total', 'math_diff']];
    const esc = (v) => `"${String(v ?? '').replace(/"/g, '""')}"`;
    receipts.forEach((r) => {
      const total = typeof r.printedTotalCents === 'number' ? r.printedTotalCents : r.computedTotalCents;
      (r.items || []).forEach((it) => {
        rows.push([
          r.date, r.merchant, r.paymentAccount, it.name, categoryLabel(it.category),
          categoryAccount(it.category), (it.cents / 100).toFixed(2),
          ((r.taxCents || 0) / 100).toFixed(2), ((r.tipCents || 0) / 100).toFixed(2),
          (total / 100).toFixed(2), ((r.diffCents || 0) / 100).toFixed(2)
        ]);
      });
    });
    return rows.map((row) => row.map(esc).join(',')).join('\n') + '\n';
  }

  /* Render Receipts, Summary, Export */
  async function reloadState() {
    receipts = await idbGetAll('receipts');
    receipts.sort((a, b) => b.date.localeCompare(a.date) || b.createdAt - a.createdAt);
    renderAll();
  }

  function renderAll() {
    renderReceiptsList();
    renderSummary();
    renderExport();
    updateStorageStats();
  }

  function renderReceiptsList() {
    const q = ($('receipt-search').value || '').trim().toLowerCase();
    const filtered = receipts.filter((r) => {
      if (!q) return true;
      const hay = [
        r.merchant, r.date, r.notes,
        ...(r.items || []).map((i) => `${i.name} ${categoryLabel(i.category)}`)
      ].join(' ').toLowerCase();
      return hay.includes(q);
    });

    $('receipts-empty').hidden = receipts.length > 0;
    const list = $('receipt-list');
    list.innerHTML = '';

    filtered.forEach((r) => {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'receipt-item';

      const left = document.createElement('div');
      const title = document.createElement('p');
      title.className = 'receipt-merchant';
      title.textContent = r.merchant;

      const sub = document.createElement('p');
      sub.className = 'receipt-sub';
      sub.textContent = `${r.date} · ${(r.items || []).length} item${(r.items || []).length === 1 ? '' : 's'} · ${r.paymentAccount}`;

      const badges = document.createElement('div');
      badges.className = 'badge-row';

      if (r.diffCents === 0 && typeof r.printedTotalCents === 'number') {
        const b = document.createElement('span');
        b.className = 'badge badge-ok';
        b.textContent = 'Balanced';
        badges.appendChild(b);
      } else if (typeof r.diffCents === 'number' && r.diffCents !== 0) {
        const b = document.createElement('span');
        b.className = 'badge badge-warn';
        b.textContent = `Off by ${formatCents(Math.abs(r.diffCents))}`;
        badges.appendChild(b);
      }
      if (r.photoThumbUrl || r.photoBlob) {
        const b = document.createElement('span');
        b.className = 'badge';
        b.textContent = 'Photo';
        badges.appendChild(b);
      }
      const cats = Array.from(new Set((r.items || []).map((i) => categoryLabel(i.category)))).slice(0, 2);
      cats.forEach((c) => {
        const b = document.createElement('span');
        b.className = 'badge';
        b.textContent = c;
        badges.appendChild(b);
      });

      left.append(title, sub, badges);

      const right = document.createElement('div');
      right.className = 'receipt-total';
      const displayTotal = typeof r.printedTotalCents === 'number' ? r.printedTotalCents : r.computedTotalCents;
      right.textContent = formatCents(displayTotal);

      btn.append(left, right);
      btn.addEventListener('click', () => openReceiptModal(r));
      list.appendChild(btn);
    });
  }

  function renderSummary() {
    const sel = $('summary-month');
    const prevVal = sel.value || 'all';
    const months = Array.from(new Set(receipts.map((r) => (r.date || '').slice(0, 7)).filter(Boolean))).sort().reverse();
    sel.innerHTML = '<option value="all">All Time</option>';
    months.forEach((m) => {
      const opt = document.createElement('option');
      opt.value = m;
      opt.textContent = m;
      sel.appendChild(opt);
    });
    if (months.includes(prevVal)) sel.value = prevVal;

    const chosen = sel.value;
    const subset = chosen === 'all' ? receipts : receipts.filter((r) => (r.date || '').startsWith(chosen));

    let spend = 0;
    let flags = 0;
    let tax = 0;
    const byCat = new Map();

    subset.forEach((r) => {
      const t = typeof r.printedTotalCents === 'number' ? r.printedTotalCents : r.computedTotalCents;
      spend += t;
      tax += r.taxCents || 0;
      if (r.diffCents && r.diffCents !== 0) flags++;
      (r.items || []).forEach((it) => {
        byCat.set(it.category, (byCat.get(it.category) || 0) + it.cents);
      });
    });

    $('sum-spend').textContent = formatCents(spend);
    $('sum-count').textContent = String(subset.length);
    $('sum-flags').textContent = String(flags);
    $('sum-tax').textContent = formatCents(tax);

    const bars = $('cat-bars');
    bars.innerHTML = '';
    const entries = Array.from(byCat.entries()).sort((a, b) => b[1] - a[1]);
    const itemTotal = entries.reduce((s, [, v]) => s + v, 0);

    if (!entries.length) {
      const p = document.createElement('p');
      p.className = 'muted';
      p.style.marginBottom = '0';
      p.textContent = 'No categorized items in this period yet.';
      bars.appendChild(p);
      return;
    }

    entries.forEach(([catId, cents]) => {
      const pct = itemTotal > 0 ? Math.round((cents / itemTotal) * 100) : 0;
      const wrap = document.createElement('div');
      const head = document.createElement('div');
      head.className = 'cat-row-head';
      const l = document.createElement('span');
      l.textContent = categoryLabel(catId);
      const r = document.createElement('span');
      r.style.fontFamily = 'var(--mono)';
      r.textContent = `${formatCents(cents)} (${pct}%)`;
      head.append(l, r);

      const track = document.createElement('div');
      track.className = 'cat-track';
      const fill = document.createElement('div');
      fill.className = 'cat-fill';
      fill.style.width = `${Math.max(2, pct)}%`;
      track.appendChild(fill);

      wrap.append(head, track);
      bars.appendChild(wrap);
    });
  }

  function renderExport() {
    $('journal-preview').textContent = buildFullJournal();
  }

  async function updateStorageStats() {
    $('stat-rc-count').textContent = String(receipts.length);
    const withPhoto = receipts.filter((r) => Boolean(r.photoBlob)).length;
    $('stat-rc-photos').textContent = String(withPhoto);
    const bytes = receipts.reduce((s, r) => s + (r.photoBlob ? r.photoBlob.size : 0) + 512, 0);
    $('stat-rc-size').textContent = formatBytes(bytes);

    let persistLabel = 'Standard';
    try {
      if (navigator.storage && navigator.storage.persisted) {
        persistLabel = (await navigator.storage.persisted()) ? 'Protected' : 'Browser default';
      }
    } catch (_) { /* ignore */ }
    $('stat-rc-persist').textContent = persistLabel;
  }

  function openReceiptModal(r) {
    currentModalReceipt = r;
    $('rc-modal-title').textContent = r.merchant;
    const img = $('rc-modal-photo');
    objectUrls.forEach((u) => URL.revokeObjectURL(u));
    objectUrls.clear();
    if (r.photoBlob) {
      const u = URL.createObjectURL(r.photoBlob);
      objectUrls.add(u);
      img.src = u;
      img.hidden = false;
    } else {
      img.hidden = true;
    }

    const diffCopy = typeof r.printedTotalCents === 'number'
      ? (r.diffCents === 0 ? 'Balanced to the cent' : `Math mismatch: ${formatCents(r.diffCents)}`)
      : 'No printed total entered';

    $('rc-modal-meta').textContent = [r.date, r.paymentAccount, diffCopy, r.notes].filter(Boolean).join(' · ');
    $('rc-modal-journal').textContent = formatSingleHledger(r, $('opt-alloc-tax').checked);
    $('rc-modal').hidden = false;
  }

  /* Backup & Download */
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

  async function buildBackupPayload() {
    const out = [];
    for (const r of receipts) {
      const copy = { ...r, photoBlob: undefined };
      if (r.photoBlob) {
        copy.photoB64 = bytesToB64(await r.photoBlob.arrayBuffer());
        copy.photoMime = r.photoBlob.type || 'image/jpeg';
      }
      out.push(copy);
    }
    return {
      receipts: out
    };
  }

  async function applyRestoredPayload(payload) {
    if (!payload || !Array.isArray(payload.receipts)) {
      throw new Error('Missing receipts list in backup payload.');
    }
    for (const item of payload.receipts) {
      const rec = { ...item };
      if (item.photoB64) {
        rec.photoBlob = new Blob([b64ToBytes(item.photoB64)], { type: item.photoMime || 'image/jpeg' });
      }
      delete rec.photoB64;
      delete rec.photoMime;
      await idbPut('receipts', rec);
    }
    await reloadState();
    return payload.receipts.length;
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
      const filename = OHBK.makeEncryptedBackupFilename('tally-receipts', todayIso());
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
      showToast(`Decrypted and restored ${count} receipts from .ohbk`);
    } catch (err) {
      showToast(err && err.message ? err.message : 'Could not decrypt .ohbk backup.');
    }
  }

  async function exportPlaintextJson() {
    const payload = await buildBackupPayload();
    const doc = {
      format: 'openhearth-tally-plaintext-json',
      encrypted: false,
      warning: 'UNENCRYPTED PLAINTEXT EXPORT. Do not share or store in untrusted cloud storage.',
      app: APP_ID,
      schemaVersion: 1,
      exportedAt: new Date().toISOString(),
      ...payload
    };
    const filename = OHBK.makePlaintextExportFilename('tally-receipts', todayIso());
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
        (parsed && parsed.format === 'openhearth-tally-plaintext-json') ||
        (parsed && parsed.format === 'openhearth-tally-ohbk');
      if (!validFormat || !Array.isArray(payload.receipts)) {
        showToast('Not a valid Tally plaintext JSON file.');
        return;
      }
      const count = await applyRestoredPayload(payload);
      showToast(`Imported ${count} receipts from plaintext JSON`);
    } catch (_) {
      showToast('Could not read plaintext JSON file.');
    }
  }

  /* Navigation & Event Wiring */
  function switchTab(name) {
    document.querySelectorAll('.tab-panel').forEach((p) => p.classList.toggle('active', p.id === 'tab-' + name));
    document.querySelectorAll('.tab-btn').forEach((b) => b.classList.toggle('active', b.dataset.tab === name));
    if (name === 'export') { renderExport(); updateStorageStats(); }
    if (name === 'summary') renderSummary();
  }

  function resetNewForm() {
    $('receipt-form').reset();
    $('rc-date').value = todayIso();
    $('rc-account').value = 'assets:checking';
    pendingPhotoBlob = null;
    pendingPhotoThumbUrl = '';
    $('rc-photo-thumb').hidden = true;
    $('rc-photo-clear').hidden = true;
    $('line-items-wrap').innerHTML = '';
    addLineItemRow({ name: '', category: 'groceries' });
    addLineItemRow({ name: '', category: 'home' });
    recalcLiveMath();
  }

  function bindEvents() {
    document.querySelectorAll('.tab-btn').forEach((btn) => {
      btn.addEventListener('click', () => switchTab(btn.dataset.tab));
    });

    $('add-item-btn').addEventListener('click', () => addLineItemRow());
    $('rc-tax').addEventListener('input', recalcLiveMath);
    $('rc-tip').addEventListener('input', recalcLiveMath);
    $('rc-printed').addEventListener('input', recalcLiveMath);

    $('rc-photo-input').addEventListener('change', async (e) => {
      const f = e.target.files[0];
      if (!f) return;
      pendingPhotoBlob = f;
      pendingPhotoThumbUrl = await makeThumb(f);
      $('rc-photo-thumb').src = pendingPhotoThumbUrl;
      $('rc-photo-thumb').hidden = false;
      $('rc-photo-clear').hidden = false;
      e.target.value = '';
    });

    $('rc-photo-clear').addEventListener('click', () => {
      pendingPhotoBlob = null;
      pendingPhotoThumbUrl = '';
      $('rc-photo-thumb').hidden = true;
      $('rc-photo-clear').hidden = true;
    });

    $('receipt-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const { items, subtotalCents, taxCents, tipCents, computedTotalCents, printedTotalCents } = recalcLiveMath();
      if (!items.length) {
        showToast('Add at least one line item with an amount.');
        return;
      }
      const diffCents = printedTotalCents === null ? 0 : (printedTotalCents - computedTotalCents);
      const rec = {
        id: makeId(),
        date: $('rc-date').value || todayIso(),
        merchant: $('rc-merchant').value.trim() || 'Receipt',
        paymentAccount: $('rc-account').value.trim() || 'assets:checking',
        items,
        subtotalCents,
        taxCents,
        tipCents,
        computedTotalCents,
        printedTotalCents,
        diffCents,
        notes: $('rc-notes').value.trim(),
        photoBlob: pendingPhotoBlob,
        photoThumbUrl: pendingPhotoThumbUrl,
        createdAt: Date.now()
      };
      await idbPut('receipts', rec);
      resetNewForm();
      await reloadState();
      switchTab('receipts');
      showToast(diffCents === 0 ? 'Receipt saved (balanced to the cent)' : `Receipt saved (flagged ${formatCents(Math.abs(diffCents))} mismatch)`);
    });

    $('receipt-search').addEventListener('input', renderReceiptsList);
    $('empty-new-btn').addEventListener('click', () => switchTab('new'));
    $('summary-month').addEventListener('change', renderSummary);
    $('opt-alloc-tax').addEventListener('change', renderExport);

    $('dl-journal-btn').addEventListener('click', () => {
      triggerDownload(new Blob([buildFullJournal()], { type: 'text/plain;charset=utf-8' }), `tally-glean-${todayIso()}.journal`);
      showToast('Downloaded Glean .journal');
    });

    $('copy-journal-btn').addEventListener('click', async () => {
      try {
        await navigator.clipboard.writeText(buildFullJournal());
        showToast('Copied .journal to clipboard');
      } catch (_) {
        showToast('Select and copy from preview box.');
      }
    });

    $('dl-csv-btn').addEventListener('click', () => {
      triggerDownload(new Blob([buildCsv()], { type: 'text/csv;charset=utf-8' }), `tally-receipts-${todayIso()}.csv`);
      showToast('Downloaded receipts .csv');
    });

    $('close-rc-modal-btn').addEventListener('click', () => { $('rc-modal').hidden = true; });
    $('rc-modal-copy-btn').addEventListener('click', async () => {
      if (!currentModalReceipt) return;
      try {
        await navigator.clipboard.writeText(formatSingleHledger(currentModalReceipt, $('opt-alloc-tax').checked));
        showToast('Copied hledger entry');
      } catch (_) {
        showToast('Copy failed in this context.');
      }
    });
    $('rc-modal-del-btn').addEventListener('click', async () => {
      if (!currentModalReceipt) return;
      await idbDelete('receipts', currentModalReceipt.id);
      $('rc-modal').hidden = true;
      await reloadState();
      showToast('Receipt deleted');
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
    bindEvents();
    resetNewForm();
    await reloadState();
  }

  init();
})();
