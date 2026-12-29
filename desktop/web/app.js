'use strict';
(() => {
  const $ = (id) => document.getElementById(id);
  const bz = window.bezel;
  let mirror = window.__bezelMirror === true || !bz;

  const state = {
    version: '', mode: 'browser', webapp: null, appearance: 'dark', compact: false, fullscreen: false, privateMode: false, homepage: '', windowLights: null,
    shield: { enabled: false, ruleCount: 0, disabledHosts: [] },
    darkMode: { mode: 'auto', systemDark: true, effectiveOn: true, disabledHosts: [] },
    bridge: { connected: false, hostInstalled: false, cookieCount: 0, syncing: false, lastError: '' },
    tabs: [], activeTabId: '', bookmarks: [], bookmarkFolders: [], favicons: Object.create(null), history: [], downloads: [], webapps: [],
    update: { available: false, latest: '', notes: '', autoUpdate: false, checking: false, installing: false, status: '' },
    passwords: { count: 0, passkeys: 0 }
  };
  const ui = {
    spot: false, spotIntent: 'go', spotItems: [], spotSel: 0,
    modal: null, popover: null, anchor: null, peek: false, appbar: false, find: false,
    qa: false, qaBusy: '', qaResult: null, settingsTab: 'general', install: null, editBm: null, bmFolder: '__all__', settingsBmFolder: '__all__', bmAddFolder: false, ctxOpen: false,
    downloadsOpen: false, dlShowAll: false, dlPulse: false, dlPulseKind: '', sbMore: false, sbSyncing: false
  };

  // ---------- helpers ----------
  function h(tag, attrs, ...kids) {
    const el = document.createElement(tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      if (v === null || v === undefined || v === false) continue;
      if (k === 'on') { for (const [ev, fn] of Object.entries(v)) el.addEventListener(ev, fn); }
      else if (k === 'class') el.className = v;
      else if (k === 'checked' || k === 'value' || k === 'disabled') el[k] = v;
      else el.setAttribute(k, v === true ? '' : v);
    }
    for (const kid of kids.flat()) if (kid !== null && kid !== undefined && kid !== false) el.append(kid);
    return el;
  }
  function icon(name) {
    const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    const u = document.createElementNS('http://www.w3.org/2000/svg', 'use');
    u.setAttribute('href', '#i-' + name);
    s.append(u);
    return s;
  }
  const hostOf = (url) => { try { return new URL(url).host; } catch { return ''; } };
  const bare = (host) => (host || '').replace(/^(www|m|mobile)\./i, '');
  const osLabel = () => {
    const p = `${navigator.platform || ''} ${navigator.userAgent || ''}`;
    if (/Win/i.test(p)) return 'Windows';
    if (/Mac/i.test(p)) return 'macOS';
    return 'System';
  };
  const normHost = (urlOrHost) => {
    if (!urlOrHost) return '';
    const h = String(urlOrHost).trim();
    try { return (h.includes('://') ? new URL(h).hostname : h).toLowerCase().replace(/\.+$/, ''); } catch { return ''; }
  };
  const apexHost = (h) => {
    const parts = (h || '').split('.');
    if (parts.length < 3) return '';
    const last2 = parts.slice(-2).join('.');
    const cc = new Set(['co.uk', 'org.uk', 'ac.uk', 'com.au', 'com.br', 'co.jp', 'co.nz', 'com.mx']);
    if (cc.has(last2)) return parts.length >= 4 ? parts.slice(-3).join('.') : '';
    return last2;
  };
  const favRevByHost = new Map();
  const favHostKey = (urlOrHost) => {
    const nh = normHost(urlOrHost);
    const host = state.favicons[nh] ? nh : apexHost(nh);
    return host + ':' + (favRevByHost.get(host) || 0);
  };
  const favOf = (urlOrHost, explicit) => {
    const nh = normHost(urlOrHost);
    if (!nh) return explicit || '';
    const m = state.favicons;
    if (m[nh]) return m[nh];
    if (explicit) return explicit;
    const ap = apexHost(nh);
    if (ap && m[ap]) return m[ap];
    const t = state.tabs.find((x) => normHost(x.url || x.host) === nh && x.favicon);
    return t ? t.favicon : '';
  };
  const tab = () => state.tabs.find((t) => t.id === state.activeTabId) || state.tabs[0] || null;
  const pageUrl = () => (tab() && !tab().isStartPage ? tab().url : (state.webapp ? state.webapp.url : ''));
  const pageHost = () => (tab() && tab().host) || hostOf(pageUrl());

  function mono(name, src, size) {
    const label = (bare(name) || '?').trim().charAt(0).toUpperCase() || '?';
    let n = 0;
    for (const c of String(name)) n = (n * 31 + c.charCodeAt(0)) % 360;
    const box = h('span', { class: 'fav' + (size ? ' ' + size : '') + (src ? ' has-img' : ''), 'aria-hidden': 'true' });
    const fallback = () => { box.classList.remove('has-img'); box.textContent = label; box.style.background = `linear-gradient(145deg, hsl(${n} 55% 48%), hsl(${(n + 40) % 360} 60% 34%))`; };
    if (src) box.append(h('img', { src, alt: '', on: { error: fallback } }));
    else fallback();
    return box;
  }

  // ---------- IPC ----------
  async function call(cmd, payload) {
    if (mirror) return null;
    try {
      const res = await bz.invoke(cmd, payload || {});
      if (res && res.ok === false) throw new Error(res.error || res.message || 'request refused');
      return res;
    } catch (e) {
      toast(`${cmd} failed: ${(e && e.message) || e}`, 'error');
      return null;
    }
  }
  async function act(cmd, payload) {
    const res = await call(cmd, payload);
    if (res) apply(res);
    return res;
  }
  const KEYS = ['version', 'mode', 'webapp', 'appearance', 'compact', 'fullscreen', 'privateMode', 'homepage', 'windowLights', 'tabs', 'activeTabId', 'bookmarks', 'bookmarkFolders', 'history', 'downloads', 'webapps', 'occluded', 'lowPower', 'reduceTransparency'];
  const MERGED = ['shield', 'darkMode', 'bridge', 'update', 'passwords', 'perf'];
  function apply(patch) {
    if (!patch) return;
    const prevDl = state.downloads || [];
    const previousReload = tab()?.shieldNeedsReload && tab().id;
    for (const k of KEYS) if (patch[k] !== undefined) state[k] = patch[k];
    if (patch.downloads !== undefined) {
      const prevIds = new Set(prevDl.map((d) => d.id));
      const prevActiveIds = new Set(prevDl.filter((d) => d.state === 'active').map((d) => d.id));
      const list = state.downloads || [];
      const started = list.some((d) => d.state === 'active' && !prevActiveIds.has(d.id));
      if (started && state.mode !== 'webapp') {
        ui.downloadsOpen = true;
        $('dl-tray').querySelector('.dl-list')?.scrollTo(0, 0);
      }
      const finished = list.filter((d) => d.state !== 'active' && (prevActiveIds.has(d.id) || (ui.dlHydrated && !prevIds.has(d.id))));
      ui.dlHydrated = true;
      if (!list.some((d) => d.state !== 'active')) clearDlPulse();
      if (finished.length) {
        $('dl-live').textContent = finished.map((d) => {
          const status = d.state === 'done' ? 'complete' : d.state;
          return `Download ${status}: ${d.filename || 'download'}${d.state === 'failed' && d.error ? '. ' + d.error : ''}`;
        }).join('. ');
        if (!ui.downloadsOpen) {
          if (finished.some((d) => d.state === 'failed')) ui.dlPulseKind = 'err';
          else if (finished.some((d) => d.state === 'done') && !ui.dlPulse) ui.dlPulseKind = 'done';
          ui.dlPulse = !!ui.dlPulseKind;
        }
      } else if (started || !list.length) $('dl-live').textContent = '';
    }
    if (patch.tabDelta && patch.tabDelta.id) {
      const idx = state.tabs.findIndex((x) => x.id === patch.tabDelta.id);
      if (idx >= 0) state.tabs[idx] = { ...state.tabs[idx], ...patch.tabDelta };
    }
    if (patch.historyAdd && patch.historyAdd.url) {
      state.history = [patch.historyAdd, ...(state.history || [])].slice(0, 80);
    }
    for (const icons of [patch.favicons, patch.faviconDelta]) {
      if (!icons || typeof icons !== 'object') continue;
      for (const [host, src] of Object.entries(icons)) {
        if (state.favicons[host] === src) continue;
        state.favicons[host] = src;
        favRevByHost.set(host, (favRevByHost.get(host) || 0) + 1);
      }
    }
    for (const k of MERGED) if (patch[k]) state[k] = { ...state[k], ...patch[k] };
    if (patch.shield && patch.shield.sponsorblock && patch.shield.sponsorblock.rules) { ui.sbSyncing = false; clearTimeout(sbSyncTimer); }
    if (patch.bookmarkFeedback && mirror) showBookmarkPill(!!patch.bookmarkFeedback.added, patch.bookmarkFeedback.title || '');
    if (patch.openedRequestForm && ui.modal === 'settings') closeOverlays();
    if (ui.modal === 'install' && ui.install && (ui.install.tabId !== tab()?.id || ui.install.pageUrl !== pageUrl())) closeOverlays();
    if (tab()?.shieldNeedsReload && previousReload !== tab().id) {
      toast('Save your work, then reload to apply Shield changes.', 'warn');
    }
    if (patch.toast) toast(patch.toast.message || patch.toast, patch.toast.kind);
    render();
  }

  // ---------- layout / overlay ----------
  let layoutFrame = 0, lastLayout = '';
  function reportLayout() {
    cancelAnimationFrame(layoutFrame);
    layoutFrame = requestAnimationFrame(() => {
      const r = $('canvas').getBoundingClientRect();
      const t = tab();
      const rect = {
        x: Math.round(r.left), y: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height),
        radius: 0,
        visible: !!t && !t.isStartPage
      };
      const key = JSON.stringify(rect);
      if (key === lastLayout || mirror) return;
      lastLayout = key;
      call('native.layout', rect);
    });
  }
  // Coalesced in a microtask: closing reaches native at once, close-then-open never flickers.
  let overlayOpen = false, overlayPeek = false, overlayKey = '', overlayQueued = false, overlaySettleTimer = 0;
  function collectOverlayRects() {
    const rects = [];
    const addSettled = (el, settledBox) => {
      if (!el || el.hidden) return;
      if (settledBox) { rects.push(settledBox); return; }
      const r = el.getBoundingClientRect();
      if (r.width > 1 && r.height > 1) rects.push({ x: Math.round(r.left), y: Math.round(r.top), w: Math.round(r.width), h: Math.round(r.height) });
    };
    if (ui.peek) {
      const sb = $('sidebar');
      const w = Math.max(sb ? sb.offsetWidth : 0, 256);
      addSettled(sb, { x: 0, y: 0, w, h: Math.round(innerHeight) });
    }
    if (ui.appbar) {
      const ab = $('appbar');
      const aw = Math.max(ab ? ab.offsetWidth : 0, 320);
      const ah = Math.max(ab ? ab.offsetHeight : 0, 40);
      addSettled(ab, { x: Math.round((innerWidth - aw) / 2), y: 0, w: aw, h: ah + 12 });
    }
    if (ui.find) addSettled($('find'), null);
    if (ui.ctxOpen) addSettled($('ctxmenu'), null);
    return rects;
  }
  function syncOverlay() {
    if (overlayQueued) return;
    overlayQueued = true;
    queueMicrotask(flushOverlay);
  }
  function flushOverlay(isSettle) {
    overlayQueued = false;
    const wantModal = !!(ui.spot || ui.modal || ui.popover || ui.ctxOpen);
    const want = !!(wantModal || ui.peek || ui.appbar || ui.find);
    const wantPeek = !!ui.peek;
    const rects = (want && !wantModal) ? collectOverlayRects() : [];
    const key = JSON.stringify({ open: want, modal: wantModal, peek: wantPeek, find: !!ui.find, rects });
    if (key !== overlayKey) {
      overlayKey = key;
      overlayOpen = want;
      overlayPeek = wantPeek;
      document.body.dataset.overlay = String(want);
      call('native.overlay', { open: want, modal: wantModal, peek: wantPeek, find: !!ui.find, rects });
    }
    clearTimeout(overlaySettleTimer);
    if (!isSettle && want && !wantModal) {
      overlaySettleTimer = setTimeout(() => flushOverlay(true), 220);
    }
  }

  // The exit animation is cosmetic: callers sync the overlay as soon as closing begins.
  const timers = new WeakMap();
  function show(el) {
    clearTimeout(timers.get(el));
    el.classList.remove('leaving');
    el.hidden = false;
  }
  function hide(el) {
    if (el.hidden) return;
    el.classList.add('leaving');
    clearTimeout(timers.get(el));
    timers.set(el, setTimeout(() => { el.hidden = true; el.classList.remove('leaving'); }, mirror ? 0 : 170));
  }
  function scrim() {
    const s = $('scrim');
    if (ui.spot || ui.modal || ui.popover) { show(s); s.classList.toggle('clear', !ui.spot && !ui.modal); }
    else hide(s);
  }
  let bmPillTimer = 0;
  function showBookmarkPill(added, title) {
    const el = $('bm-pill');
    if (!el) return;
    clearTimeout(bmPillTimer);
    el.classList.toggle('added', !!added);
    const sub = title && title !== 'about:blank' ? String(title) : '';
    el.replaceChildren(icon('star'), h('strong', null, added ? 'Added to Bookmarks' : 'Removed from Bookmarks'), sub ? h('span', null, sub) : null);
    el.hidden = false;
    if (!mirror) bmPillTimer = setTimeout(() => { el.hidden = true; }, 1900);
  }
  function closeCtxMenu() {
    if (!ui.ctxOpen) return;
    ui.ctxOpen = false;
    const m = $('ctxmenu');
    if (m) m.hidden = true;
  }
  function openCtxMenu(ev, items) {
    ev.preventDefault();
    ev.stopPropagation();
    const m = $('ctxmenu');
    if (!m || !items.length) return;
    m.replaceChildren(...items.map((it) => it === 'sep'
      ? h('div', { class: 'ctx-sep', role: 'separator' })
      : h('button', { type: 'button', role: 'menuitem', class: it.danger ? 'danger' : '', on: { click: () => { closeCtxMenu(); it.run(); } } }, it.label)));
    m.hidden = false;
    ui.ctxOpen = true;
    const mw = m.offsetWidth || 204, mh = m.offsetHeight || (items.length * 32);
    const x = Math.max(8, Math.min(ev.clientX, innerWidth - mw - 8));
    const y = Math.max(8, Math.min(ev.clientY, innerHeight - mh - 8));
    m.style.left = x + 'px';
    m.style.top = y + 'px';
  }
  function closeOverlays(keepFind) {
    closeCtxMenu();
    const wasOpen = ui.spot || ui.modal || ui.popover;
    if (ui.spot) { ui.spot = false; hide($('spot')); }
    if (ui.modal) { ui.homeDraft = null; ui.modal = null; ui.install = null; ui.editBm = null; hide($('modal')); }
    if (ui.popover) { ui.popover = null; ui.bmAddFolder = false; ui.sbMore = false; hide($('popover')); }
    if (ui.find && !keepFind) closeFind();
    if (wasOpen) { scrim(); syncOverlay(); render(); }
  }

  // ---------- render ----------
  let knownTabs = new Set();
  function renderTabs() {
    const list = $('tablist');
    const focused = document.activeElement && list.contains(document.activeElement) ? document.activeElement.dataset.key : null;
    const first = knownTabs.size === 0;
    // Nodes are updated in place so a progress tick can never swallow a click.
    const nodes = new Map([...list.children].map((el) => [el.dataset.id, el]));
    state.tabs.forEach((t, index) => {
      const id = String(t.id);
      const title = t.title || bare(t.host) || 'New Tab';
      let el = nodes.get(id);
      nodes.delete(id);
      if (!el) {
        el = h('div', { class: 'tab' + (!first && !knownTabs.has(t.id) ? ' enter' : ''), 'data-id': id },
          h('button', { class: 'tab-main', role: 'tab', 'data-key': 's' + id, on: { click: () => selectTab(t.id), auxclick: (e) => { if (e.button === 1) closeTab(t.id); } } },
            h('span', { class: 'fav' }), h('span', { class: 'tab-title' })),
          h('button', { class: 'btn mini close', title: 'Close Tab (⌘W)', 'data-key': 'c' + id, on: { click: () => closeTab(t.id) } }, icon('x')));
      }
      el.classList.toggle('active', t.id === state.activeTabId);
      el.classList.toggle('loading', !!t.loading);
      const [main, close] = el.children;
      main.setAttribute('aria-selected', String(t.id === state.activeTabId));
      main.title = title;
      close.setAttribute('aria-label', 'Close ' + title);
      if (main.lastElementChild.textContent !== title) main.lastElementChild.textContent = title;
      const resolvedFav = t.isStartPage ? '' : favOf(t.url || t.host, t.favicon);
      const favKey = t.isStartPage ? '__start__' : ((t.host || title) + '|' + (resolvedFav ? resolvedFav.length + ':' + favHostKey(t.url || t.host) : ''));
      if (el.favKey !== favKey) {
        el.favKey = favKey;
        if (t.isStartPage) {
          const mark = h('span', { class: 'fav has-img', 'aria-hidden': 'true' });
          mark.innerHTML = '<svg viewBox="0 0 64 64" style="width:18px;height:18px;border-radius:5px;display:block;stroke:none"><rect width="64" height="64" rx="16" fill="#0c0d10"/><path d="M46.5 46.5A20.5 20.5 0 1 1 46.5 17.5" fill="none" stroke="#ff3b30" stroke-width="8" stroke-linecap="round"/><circle cx="32" cy="32" r="4" fill="#ff5b4d"/><path d="M32 32l13.5-8.5" stroke="#ff756b" stroke-width="3.2" stroke-linecap="round"/></svg>';
          main.firstElementChild.replaceWith(mark);
        } else {
          main.firstElementChild.replaceWith(mono(t.host || title, resolvedFav));
        }
      }
      if (list.children[index] !== el) list.insertBefore(el, list.children[index] || null);
    });
    nodes.forEach((el) => el.remove());
    knownTabs = new Set(state.tabs.map((t) => t.id));
    if (focused && !list.contains(document.activeElement)) { const el = list.querySelector(`[data-key="${CSS.escape(focused)}"]`); if (el) el.focus(); }
    const i = state.tabs.findIndex((t) => t.id === state.activeTabId);
    $('pill').style.opacity = i < 0 ? '0' : '1';
    if (i >= 0) $('pill').style.transform = `translateY(${i * 36}px)`;
  }

  const installable = () => { const a = tab() && tab().installableApp; return a && a.installable && !a.installed ? a : null; };
  const bookmarked = () => state.bookmarks.some((b) => b.url === pageUrl());
  function setDot(id, on) { $(id).querySelector('.dot').classList.toggle('show', !!on); }

  function showUrl() {
    const t = tab();
    $('url').value = t && !t.isStartPage ? (bare(t.host) || t.url) : '';
  }

  function render() {
    const t = tab();
    const b = document.body;
    const rootEl = document.documentElement;
    rootEl.dataset.appearance = state.appearance === 'light' ? 'light' : 'dark';
    rootEl.dataset.occluded = state.occluded ? '1' : '0';
    rootEl.dataset.lowPower = state.lowPower ? '1' : '0';
    rootEl.dataset.reduceTransparency = state.reduceTransparency ? '1' : '0';
    b.classList.toggle('webapp', state.mode === 'webapp');
    b.classList.toggle('compact', !!state.compact);
    b.classList.toggle('fullscreen', !!state.fullscreen);
    if (state.windowLights) {
      if (Number.isFinite(state.windowLights.cy)) document.documentElement.style.setProperty('--lights-cy', state.windowLights.cy + 'px');
      if (Number.isFinite(state.windowLights.right)) document.documentElement.style.setProperty('--lights-right', state.windowLights.right + 'px');
    }
    b.classList.toggle('peek', ui.peek);
    b.classList.toggle('bar-open', ui.appbar || (state.mode === 'webapp' && !!ui.popover));
    if (!state.compact && ui.peek) { ui.peek = false; syncOverlay(); }
    if (state.mode !== 'webapp' && ui.appbar) { ui.appbar = false; syncOverlay(); }

    renderTabs();
    if (document.activeElement !== $('url')) showUrl();
    $('omni-lock').firstElementChild.setAttribute('href', t && /^https:/.test(t.url) ? '#i-lock' : '#i-search');
    const loading = !!(t && t.loading);
    document.querySelectorAll('[data-act="reload"]').forEach((el) => {
      el.firstElementChild.firstElementChild.setAttribute('href', loading ? '#i-x' : '#i-reload');
      el.setAttribute('aria-label', loading ? 'Stop' : 'Reload');
      el.title = loading ? 'Stop' : 'Reload (⌘R)';
    });
    document.querySelectorAll('[data-act="back"]').forEach((el) => { el.disabled = !(t && t.canGoBack); });
    document.querySelectorAll('[data-act="forward"]').forEach((el) => { el.disabled = !(t && t.canGoForward); });
    $('progress').classList.toggle('show', loading);
    $('progress').style.width = loading ? Math.round((t.progress || 0.1) * 100) + '%' : '0';

    const inst = installable();
    $('install-btn').classList.toggle('show', !!inst);
    $('star-btn').hidden = !pageUrl();
    $('star-btn').classList.toggle('on', bookmarked());
    $('star-btn').setAttribute('aria-pressed', String(bookmarked()));

    const host = pageHost();
    const shieldOn = (state.shield.active ?? state.shield.enabled) && !t?.shieldPending && !t?.shieldPaused && !t?.shieldNeedsReload && !t?.shieldFailed;
    const warning = t?.shieldNeedsReload ? 'Reload to apply Shield changes' : t?.shieldFailed || state.shield.status === 'failed' ? 'Shield rules failed' : '';
    for (const id of ['d-shield', 'ab-shield']) {
      $(id).classList.toggle('attention', !!warning);
      $(id).title = warning || (state.shield.status === 'pending' ? 'Preparing Shield rules…' : 'Ad & Tracker Shield');
      $(id).setAttribute('aria-label', $(id).title);
    }
    $('ab-downloads').classList.toggle('attention', state.downloads.some((d) => d.needsSave));
    const darkSitePaused = darkSiteOff();
    const darkOn = state.darkMode.effectiveOn && !darkSitePaused;
    const darkLabel = darkOn
      ? 'Smart Dark Mode: On'
      : state.darkMode.effectiveOn && darkSitePaused
        ? `Smart Dark Mode: Paused on ${bare(host) || 'this site'}`
        : state.darkMode.mode === 'auto'
          ? `Smart Dark Mode: Auto (${osLabel()} Light)`
          : 'Smart Dark Mode: Off';
    setDot('d-shield', shieldOn);
    $('d-shield').querySelector('.count').textContent = shieldOn && t && t.blockedCount ? (t.blockedCount > 99 ? '99+' : String(t.blockedCount)) : '';
    setDot('d-dark', darkOn);
    $('d-dark').title = darkLabel;
    $('d-dark').setAttribute('aria-label', darkLabel);
    $('d-dark').setAttribute('aria-expanded', String(ui.popover === 'darkmode'));
    document.body.classList.toggle('private', !!state.privateMode);
    const pp = $('priv-pill'); if (pp) pp.hidden = !state.privateMode;
    renderDownloads();
    setDot('d-settings', state.update.available);
    for (const p of ['bookmarks', 'shield', 'darkmode']) {
      const el = $({ bookmarks: 'd-bookmarks', shield: 'd-shield', darkmode: 'd-dark' }[p]);
      if (el) el.classList.toggle('on', ui.popover === p);
    }
    $('ab-shield').classList.toggle('on', shieldOn);
    $('ab-dark').classList.toggle('on', darkOn);
    $('ab-dark').setAttribute('aria-pressed', String(darkOn));
    $('ab-dark').title = darkLabel;
    $('ab-dark').setAttribute('aria-label', darkLabel);

    const app = state.webapp || { name: (t && t.title) || 'Web App', host };
    $('ab-name').textContent = app.name;
    $('ab-host').textContent = bare(app.host || host);
    const abIconKey = (app.id || app.name || '') + '|' + (app.iconDataUrl ? app.iconDataUrl.length : 0);
    if ($('ab-icon').iconKey !== abIconKey) {
      $('ab-icon').iconKey = abIconKey;
      $('ab-icon').replaceChildren(mono(app.name, app.iconDataUrl));
    }

    renderCanvas();
    $('qa').hidden = !ui.qa;
    if (ui.qa) renderQa();
    if (ui.popover) renderPopover();
    if (ui.modal && ui.modal !== 'install') renderModal();
    reportLayout();
  }

  function fmtBytes(n) {
    if (!n || n <= 0) return '';
    if (n < 1024) return n + ' B';
    if (n < 1048576) return (n / 1024).toFixed(1) + ' KB';
    if (n < 1073741824) return (n / 1048576).toFixed(1) + ' MB';
    return (n / 1073741824).toFixed(2) + ' GB';
  }
  function fileExt(name) {
    const m = /\.([a-z0-9]{1,4})$/i.exec(String(name || ''));
    return m ? m[1].toUpperCase() : 'FILE';
  }
  function clearDlPulse() {
    ui.dlPulse = false;
    ui.dlPulseKind = '';
  }
  function toggleDownloads() {
    if (state.mode === 'webapp') {
      if (ui.modal === 'downloads') closeOverlays(); else openModal('downloads');
      return;
    }
    ui.downloadsOpen = !ui.downloadsOpen;
    if (!ui.downloadsOpen && $('dl-tray').contains(document.activeElement)) $('d-downloads').focus();
    renderDownloads();
  }
  function openDownloadsFolder() {
    act('native.data', { op: 'revealDownload', path: '' });
  }
  function clearDownloads() {
    clearDlPulse();
    renderDownloads();
    act('native.data', { op: 'clearDownloads' });
  }
  function dlProgress(d) {
    const fraction = d.totalBytes > 0 ? (d.receivedBytes || 0) / d.totalBytes : d.progress;
    return Number.isFinite(fraction) ? Math.min(1, Math.max(0, fraction)) : 0;
  }
  function dlButton(symbol, label, click, disabled = false) {
    return h('button', { type: 'button', class: 'btn mini', title: label, 'aria-label': label, disabled, on: { click } }, icon(symbol));
  }
  // Keep controls mounted through progress ticks and delayed byte corrections.
  function updateDownloadItem(el, d) {
    const key = JSON.stringify([d.state, d.receivedBytes, d.totalBytes, d.progress, d.needsSave, d.error]);
    if (el.statusKey === key) return;
    el.statusKey = key;
    const sub = el.querySelector('.dl-sub');
    const received = fmtBytes(d.receivedBytes), total = fmtBytes(d.totalBytes);
    if (d.state === 'active') {
      const pct = dlProgress(d) * 100;
      const indet = !total && pct === 0;
      const bar = el.querySelector('.dl-bar');
      bar.classList.toggle('indet', indet);
      bar.firstChild.style.width = indet ? '' : pct + '%';
      if (indet) bar.removeAttribute('aria-valuenow');
      else bar.setAttribute('aria-valuenow', String(Math.round(pct)));
      const size = total ? `${received || '0 B'} / ${total}` : received;
      sub.textContent = [size, indet ? (received ? 'Downloading' : 'Starting…') : `${Math.round(pct)}%`].filter(Boolean).join(' · ');
    } else if (d.state === 'done') {
      sub.replaceChildren(icon('check'), [total || received, d.needsSave ? 'Save As…' : 'Complete'].filter(Boolean).join(' · '));
    } else {
      sub.textContent = d.state === 'cancelled' ? 'Cancelled' : (d.error || 'Failed');
    }
    sub.title = sub.textContent;
  }
  function renderDownloadItem(d, opts) {
    const { id, state: status, url, referer } = d;
    const name = d.filename || 'download', path = d.path || '';
    const active = status === 'active', done = status === 'done';
    const hasPath = !!path.trim();
    const save = () => act('native.data', { op: 'saveDownload', id, path });
    const open = () => { if (d.needsSave) save(); else if (hasPath) act('native.data', { op: 'openDownload', path }); };
    const label = (d.needsSave ? 'Save As… ' : 'Open ') + name;
    const suffix = name.match(/\.[a-z0-9]{1,10}$/i)?.[0] || '';
    const item = h('div', { class: `dl-item ${status}`, 'data-id': id },
      h('span', { class: `dl-ext ${status}`, 'aria-hidden': 'true' }, fileExt(name)),
      h(done ? 'button' : 'div', done ? {
        type: 'button', class: 'dl-meta dl-open', title: label, 'aria-label': label,
        disabled: !d.needsSave && !hasPath, on: { click: open }
      } : { class: 'dl-meta' },
        h('span', { class: 'dl-name', title: name }, h('span', null, name.slice(0, name.length - suffix.length)), suffix),
        h('span', { class: 'dl-sub' }),
        active ? h('span', { class: 'dl-bar', role: 'progressbar', 'aria-label': `Downloading ${name}` }, h('i')) : null
      ),
      h('div', { class: 'dl-acts' },
        done ? dlButton('folder', `Reveal in Finder: ${name}`, () => act('native.data', { op: 'revealDownload', path }), !hasPath) : null,
        done && d.needsSave ? dlButton('save', `Save As… ${name}`, save) : null,
        (status === 'failed' || status === 'cancelled') && url ? dlButton('reload', `Retry ${name}`, () => act('native.data', { op: 'retryDownload', id, url, ...(referer ? { referer } : {}) })) : null,
        active ? dlButton('x', `Cancel download: ${name}`, () => act('native.data', { op: 'cancelDownload', id }))
          : dlButton('trash', `Remove ${name} from downloads`, () => act('native.data', { op: 'removeDownload', id }))
      )
    );
    item.renderKey = opts.key;
    updateDownloadItem(item, d);
    return item;
  }
  function syncDownloadList(box, list, hiddenCount = 0) {
    const focused = document.activeElement;
    const focusIndex = box.contains(focused) ? [...box.children].indexOf(focused.closest('.dl-item') || focused) : -1;
    list.forEach((d, i) => {
      const key = JSON.stringify([d.id, d.state, d.filename, d.path, d.needsSave, d.url, d.referer]);
      const el = box.children[i];
      if (el && el.renderKey === key) updateDownloadItem(el, d);
      else if (el) el.replaceWith(renderDownloadItem(d, { key }));
      else box.append(renderDownloadItem(d, { key }));
    });
    while (box.children.length > list.length + 1) box.lastChild.remove();
    const last = box.children[list.length];
    if (hiddenCount) {
      const show = last?.matches('.dl-link') ? last : button('dl-link', 'Show all', () => { ui.dlShowAll = true; renderDownloads(); });
      show.textContent = `Show all (${list.length + hiddenCount})`;
      if (last !== show) { last?.remove(); box.append(show); }
    } else if (!list.length) {
      if (!last?.matches('.dl-empty')) box.replaceChildren(h('div', { class: 'dl-empty' }, 'No downloads yet'));
    } else last?.remove();
    if (focusIndex >= 0 && !focused.isConnected) {
      const next = box.children[focusIndex] || box.lastElementChild;
      (next.querySelector('button:not(:disabled)') || box.previousElementSibling.querySelector('button')).focus();
    }
  }
  function renderDownloads() {
    const list = state.downloads || [];
    const active = list.filter((d) => d.state === 'active');
    const btn = $('d-downloads'), tray = $('dl-tray');
    if (ui.downloadsOpen) clearDlPulse();
    btn.classList.toggle('on', ui.downloadsOpen);
    btn.classList.toggle('busy', active.length > 0);
    btn.setAttribute('aria-pressed', String(ui.downloadsOpen));
    btn.setAttribute('aria-expanded', String(ui.downloadsOpen));
    let got = 0, total = 0;
    for (const d of active) {
      if (!(d.totalBytes > 0)) continue;
      total += d.totalBytes;
      got += dlProgress(d) * d.totalBytes;
    }
    btn.style.setProperty('--dl-pct', String(total ? got / total : 0));
    btn.classList.toggle('indet', !!active.length && !total);
    btn.classList.toggle('err', ui.dlPulseKind === 'err');
    setDot('d-downloads', ui.dlPulse);
    tray.hidden = !ui.downloadsOpen;
    if (!ui.downloadsOpen) { ui.dlShowAll = false; return; }
    if (!tray.firstChild) {
      tray.append(h('div', { class: 'dl-head' },
        h('h3', null, 'Downloads', h('span', { class: 'dl-badge' })),
        dlButton('folder', 'Open Downloads Folder', openDownloadsFolder),
        button('dl-link', 'Clear', clearDownloads),
        dlButton('x', 'Close Downloads', toggleDownloads)
      ), h('div', { class: 'dl-list' }));
    }
    const badge = tray.querySelector('.dl-badge');
    badge.hidden = !active.length;
    badge.textContent = String(active.length);
    tray.querySelector('.dl-head .dl-link').hidden = !list.some((d) => d.state !== 'active' && !d.needsSave);
    const sorted = active.concat(list.filter((d) => d.state !== 'active'));
    const shown = ui.dlShowAll ? sorted : sorted.slice(0, 12);
    syncDownloadList(tray.querySelector('.dl-list'), shown, sorted.length - shown.length);
  }
  function syncSettingsDownloads(toolbar, box) {
    const list = state.downloads || [];
    toolbar.querySelector('.danger').disabled = !list.some((d) => d.state !== 'active' && !d.needsSave);
    syncDownloadList(box, list);
  }

  function updateStartClock() {
    const ck = $('nt-clock'), dt = $('nt-date');
    if (!ck || !dt) return;
    const now = new Date();
    ck.textContent = now.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
    dt.textContent = now.toLocaleDateString([], { weekday: 'long', month: 'long', day: 'numeric' });
  }
  setInterval(() => { const nt = $('newtab'); if (nt && !nt.hidden) updateStartClock(); }, 30000);
  function renderStartUpdate() {
const el = $('nt-update');
if (!el) return;
const u = state.update || {};
const showPill = !state.privateMode && (u.available || u.installing || !!u.error);
el.hidden = !showPill;
if (!showPill) return;
const busy = !!u.installing;
const isErr = !busy && !!u.error;
el.classList.toggle('busy', busy);
el.classList.toggle('err', isErr);
const pct = Math.max(0, Math.min(100, Math.round((u.progress || 0) * 100)));
const ver = u.latest ? ('v' + String(u.latest).replace(/^v/, '')) : '';
const fillBar = h('div', { class: 'nt-upd-fill', style: busy ? `width:${Math.max(8, pct)}%` : 'width:0%' });
const dot = h('span', { class: 'nt-upd-dot', 'aria-hidden': 'true' });
if (busy) {
      const rawLabel = u.status || (u.stage === 'relaunching' ? 'Relaunching Clackium…' : u.stage === 'installing' ? 'Installing update…' : u.stage === 'verifying' ? 'Verifying signature…' : `Downloading ${ver || 'update'}`);
      const label = rawLabel.replace(/\s*·\s*\d+%\s*$/, '');
      el.replaceChildren(fillBar, dot, h('div', { class: 'nt-upd-copy' }, h('span', null, label), pct > 0 ? h('span', { class: 'nt-upd-ver' }, pct + '%') : null));
      return;
    }
if (isErr) {
el.replaceChildren(
fillBar, dot,
h('div', { class: 'nt-upd-copy', title: u.error }, h('span', null, u.error)),
h('button', { type: 'button', class: 'nt-upd-cta', on: { click: () => setUpdate({ op: 'install', version: u.latest }) } }, 'Retry'),
h('button', { type: 'button', class: 'nt-upd-x', title: 'Dismiss', 'aria-label': 'Dismiss', on: { click: () => setUpdate({ op: 'later' }) } }, icon('x'))
);
return;
}
el.replaceChildren(
fillBar, dot,
h('div', { class: 'nt-upd-copy' }, h('span', null, 'Update Available'), ver ? h('span', { class: 'nt-upd-ver' }, ver) : null),
h('button', { type: 'button', class: 'nt-upd-cta', on: { click: () => setUpdate({ op: 'install', version: u.latest }) } }, icon('upcircle'), 'Update & Relaunch'),
h('button', { type: 'button', class: 'nt-upd-x', title: 'Remind later', 'aria-label': 'Remind later', on: { click: () => setUpdate({ op: 'later', version: u.latest }) } }, icon('x'))
);
}
  function tile(name, src, onClick, onCtx) {
    const evs = { click: onClick };
    if (onCtx) evs.contextmenu = onCtx;
    return h('button', { type: 'button', class: 'tile', on: evs }, mono(name, src, 'mid'), h('span', null, name));
  }
  function folderTile(folderName, count, onClick, onCtx) {
    const evs = { click: onClick };
    if (onCtx) evs.contextmenu = onCtx;
    return h('button', { type: 'button', class: 'tile folder-tile', on: evs },
      h('span', { class: 'folder-badge', 'aria-hidden': 'true' }, icon('folder'), h('span', { class: 'folder-cnt' }, String(count))),
      h('span', null, folderName));
  }
  async function copyText(str, label) {
    if (!str) return;
    try {
      const clipboard = (!mirror && bz && bz.clipboard) || navigator.clipboard;
      if (!clipboard?.writeText) throw new Error('Clipboard unavailable');
      await clipboard.writeText(str);
      toast(label || 'Copied', 'success');
    } catch (e) { toast('Copy failed: ' + ((e && e.message) || e), 'error'); }
  }
  function openEditBookmark(m) {
    closeOverlays();
    ui.editBm = { oldUrl: m.url, url: m.url, title: m.title || bare(hostOf(m.url)), folder: m.folder || '' };
    openModal('editBookmark');
  }
  function bookmarkContextItems(m) {
    return [
      { label: 'Open', run: () => go(m.url) },
      { label: 'Open in New Tab', run: () => act('native.tab', { op: 'new', url: m.url }) },
      { label: 'Open in Private Window', run: () => act('native.data', { op: 'newPrivateWindow', url: m.url }) },
      { label: 'Copy Link', run: () => copyText(m.url, 'Link copied') },
      'sep',
      { label: 'Edit Bookmark…', run: () => openEditBookmark(m) },
      { label: 'Remove from Bookmarks', danger: true, run: () => act('native.data', { op: 'toggleBookmark', url: m.url, title: m.title }) }
    ];
  }
  function webappContextItems(a) {
    return [
      { label: 'Open Web App', run: () => act('native.webapp', { op: 'open', id: a.id }) },
      { label: 'Open in New Tab', run: () => act('native.tab', { op: 'new', url: a.url }) },
      { label: 'Copy App URL', run: () => copyText(a.url, 'App URL copied') },
      { label: 'Reveal in Finder', run: () => act('native.webapp', { op: 'reveal', id: a.id }) },
      'sep',
      { label: 'Remove Web App', danger: true, run: () => act('native.webapp', { op: 'remove', id: a.id }) }
    ];
  }
  function folderContextItems(name) {
    const list = state.bookmarks.filter((b) => (b.folder || '') === name);
    return [
      { label: 'Open Folder', run: () => { ui.bmFolder = name; openPopover('bookmarks'); } },
      ...(list.length ? [{ label: `Open All (${list.length}) in Tabs`, run: () => { for (const b of list) act('native.tab', { op: 'new', url: b.url }); } }] : []),
      { label: 'Rename Folder…', run: () => { ui.settingsTab = 'bookmarks'; ui.settingsBmFolder = name; openModal('settings'); } },
      'sep',
      { label: 'Delete Folder', danger: true, run: () => act('native.data', { op: 'deleteBookmarkFolder', name }) }
    ];
  }
  // Rebuild only when the serialized items change.
  function keyed(box, key, build) {
    const next = JSON.stringify(key);
    if (box.renderKey === next) return;
    box.renderKey = next;
    box.replaceChildren(...build());
  }
  function renderCanvas() {
    const t = tab();
    const blank = !t || t.isStartPage;
    $('newtab').hidden = !blank;
    if (blank) {
      updateStartClock();
      renderStartUpdate();
      const pb = $('nt-private-banner'); if (pb) pb.hidden = !state.privateMode;
      const pbtn = $('nt-priv-btn'); if (pbtn) pbtn.hidden = !!state.privateMode;
      $('nt-apps-wrap').hidden = !state.webapps.length;
      keyed($('nt-apps'), state.webapps.map((a) => [a.id, a.name, a.iconDataUrl ? a.iconDataUrl.length : 0]), () =>
        state.webapps.map((a) => tile(a.name, a.iconDataUrl, () => act('native.webapp', { op: 'open', id: a.id }), (e) => openCtxMenu(e, webappContextItems(a)))));
      const folders = state.bookmarkFolders || [];
      const unfiled = state.bookmarks.filter((m) => !m.folder);
      const topMarks = unfiled.slice(0, Math.max(4, 12 - folders.length));
      const hasFavSection = topMarks.length > 0 || folders.length > 0;
      $('nt-marks-wrap').hidden = !hasFavSection;
      const markKey = [
        ...folders.map((f) => ['F', f, state.bookmarks.filter((b) => b.folder === f).length]),
        ...topMarks.map((m) => ['B', m.url, m.title, favOf(m.url, m.favicon) ? favHostKey(m.url) : ''])
      ];
      keyed($('nt-marks'), markKey, () => [
        ...folders.map((f) => {
          const cnt = state.bookmarks.filter((b) => b.folder === f).length;
          return folderTile(f, cnt, () => { ui.bmFolder = f; openPopover('bookmarks'); }, (e) => openCtxMenu(e, folderContextItems(f)));
        }),
        ...topMarks.map((m) => tile(m.title || bare(hostOf(m.url)), favOf(m.url, m.favicon), () => go(m.url), (e) => openCtxMenu(e, bookmarkContextItems(m))))
      ]);
    }
    const mock = $('mock');
    mock.hidden = !mirror || blank;
    if (!mock.hidden) {
      const name = t.title || bare(t.host);
      mock.replaceChildren(
        h('div', { class: 'm-head' }, mono(t.host, favOf(t.url || t.host, t.favicon), 'mid'), h('strong', null, name), h('div', { class: 'm-bar' })),
        h('div', { class: 'm-grid' }, Array.from({ length: 12 }, (_, i) => {
          const art = h('i');
          art.style.background = `linear-gradient(135deg, hsl(${(i * 47 + 200) % 360} 45% 42%), hsl(${(i * 47 + 260) % 360} 50% 22%))`;
          return h('div', { class: 'm-card' }, art, h('b'), h('u'));
        })));
    }
  }

  // ---------- navigation / tabs ----------
  function go(url) {
    const value = String(url || '').trim();
    if (!value) return;
    closeOverlays();
    $('url').blur();
    if (mirror) { toast('Mirror preview is read-only', 'warn'); return; }
    act('native.nav', { op: 'go', url: value, tabId: state.activeTabId });
  }
  function selectTab(id) {
    closeFind();
    if (mirror) { state.activeTabId = id; render(); return; }
    act('native.tab', { op: 'select', id });
  }
  function closeTab(id) {
    if (!id) return;
    if (mirror) {
      state.tabs = state.tabs.filter((t) => t.id !== id);
      if (state.activeTabId === id) state.activeTabId = state.tabs.length ? state.tabs[0].id : '';
      render(); return;
    }
    act('native.tab', { op: 'close', id });
  }
  async function newTab() {
    if (state.mode === 'webapp') return;
    if (state.compact) { openSpot('new'); return; }
    closeOverlays();
    if (mirror) {
      const id = 'm' + Date.now();
      state.tabs = [...state.tabs, { id, title: 'New Tab', url: '', host: '' }];
      state.activeTabId = id;
      render();
    } else await act('native.tab', { op: 'new' });
    $('url').focus();
  }
  function focusUrl() {
    if (state.mode === 'webapp') return;
    if (state.compact) { openSpot('go'); return; }
    closeOverlays();
    const nt = $('nt-input');
    if (!pageUrl() && nt && !$('newtab').hidden) {
      nt.focus();
      nt.select();
      return;
    }
    $('url').focus();
    $('url').select();
  }

  // ---------- compact / peek ----------
  function toggleSidebar() {
    if (state.mode === 'webapp') return;
    closeOverlays();
    state.compact = !state.compact;
    setPeek(false);
    render();
    call('native.data', { op: 'setCompact', compact: state.compact });
  }
  let peekTimer = 0, barTimer = 0;
  function setPeek(on) {
    clearTimeout(peekTimer);
    if (ui.peek === on) return;
    ui.peek = on;
    document.body.classList.toggle('peek', on);
    syncOverlay();
  }
  function setAppBar(on) {
    clearTimeout(barTimer);
    if (state.mode !== 'webapp') on = false;
    if (ui.appbar === on) return;
    ui.appbar = on;
    document.body.classList.toggle('bar-open', on || (state.mode === 'webapp' && !!ui.popover));
    syncOverlay();
  }

  // ---------- spotlight ----------
  function openSpot(intent) {
    if (state.mode === 'webapp') return;
    closeOverlays();
    setPeek(false);
    ui.spot = true;
    ui.spotIntent = intent;
    const input = $('spot-input');
    input.value = intent === 'go' && tab() && !tab().isStartPage ? tab().url : '';
    show($('spot'));
    scrim();
    syncOverlay();
    buildSpot('');
    input.focus();
    input.select();
  }
  function navigateFromSpot(url) {
    const isNew = ui.spotIntent === 'new';
    closeOverlays();
    if (mirror) { toast('Mirror preview is read-only', 'warn'); return; }
    if (isNew) act('native.tab', { op: 'new', url });
    else go(url);
  }
  function buildSpot(query) {
    const q = query.trim().toLowerCase();
    const seen = new Set();
    const items = [];
    const add = (title, url, kind, run, src) => {
      if (q && !`${title} ${url}`.toLowerCase().includes(q)) return;
      if (url && seen.has(url)) return;
      seen.add(url);
      items.push({ title: title || url, url, kind, run, src });
    };
    for (const a of state.webapps) add(a.name, a.url, 'Web App', () => { closeOverlays(); act('native.webapp', { op: 'open', id: a.id }); }, a.iconDataUrl);
    for (const t of state.tabs) if (!t.isStartPage) add(t.title, t.url, 'Tab', () => { closeOverlays(); selectTab(t.id); }, t.favicon || '');
    for (const m of state.bookmarks) add(m.title, m.url, m.folder ? ('Bookmark · ' + m.folder) : 'Bookmark', () => navigateFromSpot(m.url), m.favicon || '');
    for (const m of state.history) add(m.title, m.url, 'History', () => navigateFromSpot(m.url), m.favicon || '');
    items.splice(8);
    for (const it of items) { if (!it.src && it.url) it.src = favOf(it.url, ''); }
    if (q) {
      const text = query.trim();
      const looksUrl = /^[a-z]+:\/\/|^[^\s]+\.[a-z]{2,}(\/|$)|^localhost(:|\/|$)/i.test(text);
      items.unshift({ title: text, url: '', kind: looksUrl ? 'Open' : 'Search', icon: looksUrl ? 'globe' : 'search', run: () => navigateFromSpot(text) });
    }
    ui.spotItems = items;
    ui.spotSel = 0;
    $('spot-list').replaceChildren(...items.map((it, i) => h('button', {
      class: 'opt', role: 'option', id: 'opt' + i, tabindex: '-1', 'aria-selected': String(i === 0),
      on: { click: it.run, mousemove: () => selectSpot(i) }
    }, it.icon ? icon(it.icon) : mono(hostOf(it.url) || it.title, it.src), h('span', { class: 't' }, it.title), h('span', { class: 's' }, it.url), h('span', { class: 'k' }, it.kind))));
    $('spot-input').setAttribute('aria-activedescendant', items.length ? 'opt0' : '');
  }
  function selectSpot(i) {
    const n = ui.spotItems.length;
    if (!n) return;
    ui.spotSel = (i + n) % n;
    [...$('spot-list').children].forEach((el, j) => el.setAttribute('aria-selected', String(j === ui.spotSel)));
    $('spot-list').children[ui.spotSel].scrollIntoView({ block: 'nearest' });
    $('spot-input').setAttribute('aria-activedescendant', 'opt' + ui.spotSel);
  }

  // ---------- popovers ----------
  const header = (title) => h('div', { class: 'head' }, h('h2', null, title),
    h('button', { class: 'btn', title: 'Close', 'aria-label': 'Close', 'data-key': 'close', on: { click: () => closeOverlays() } }, icon('x')));
  const line = (label, value) => h('div', { class: 'line' }, h('span', null, label), typeof value === 'object' ? value : h('span', { class: 'v' }, String(value)));
  function toggle(label, on, fn, disabled) {
    return line(label, h('button', { class: 'switch', role: 'switch', 'aria-checked': String(!!on), 'aria-label': label, 'data-key': 'sw' + label, disabled: !!disabled, on: { click: fn } }));
  }
  function button(cls, label, fn, disabled) {
    return h('button', { class: cls, type: 'button', 'data-key': 'b' + label, disabled: !!disabled, on: { click: fn } }, label);
  }
  // Re-render without losing keyboard focus or scroll position.
  function fill(box, ...kids) {
    const a = document.activeElement;
    const key = a && box.contains(a) ? a.dataset.key : null;
    const caret = key === 'homepage' ? [a.selectionStart, a.selectionEnd] : null;
    const scroll = box.querySelector('.body');
    const top = scroll ? scroll.scrollTop : 0;
    box.replaceChildren(...kids);
    const next = box.querySelector('.body');
    if (next) next.scrollTop = top;
    if (key) {
      const el = box.querySelector(`[data-key="${CSS.escape(key)}"]`);
      el?.focus();
      if (caret) el?.setSelectionRange(...caret);
    }
  }

  function matchingExceptions(host, list) {
    const name = String(host || '').trim().toLowerCase().replace(/^\*\./, '').replace(/^www\./, '');
    return (list || []).filter((rule) => {
      const domain = String(rule).trim().toLowerCase().replace(/^\*\./, '').replace(/^www\./, '');
      return domain && (name === domain || name.endsWith('.' + domain));
    });
  }
  function darkSiteOff() {
    if (Array.isArray(state.darkMode.disabledHosts)) {
      return !!matchingExceptions(pageHost(), state.darkMode.disabledHosts).length;
    }
    return !!tab()?.darkModeSiteOff;
  }
  let darkReqSeq = 0;
  async function setDark(payload) {
    if (mirror) {
      const d = state.darkMode;
      const host = payload.host !== undefined ? payload.host : pageHost();
      if (payload.op === 'setMode') d.mode = payload.mode;
      else if (payload.op === 'toggleSite') {
        if (!host) return null;
        const rules = matchingExceptions(host, d.disabledHosts);
        d.disabledHosts = rules.length ? d.disabledHosts.filter((x) => !rules.includes(x)) : [...d.disabledHosts, host];
      } else if (payload.op === 'removeSite') {
        if (!host) return null;
        const target = String(host).trim().toLowerCase();
        d.disabledHosts = (d.disabledHosts || []).filter((x) => String(x).trim().toLowerCase() !== target);
      }
      d.effectiveOn = d.mode === 'on' || (d.mode === 'auto' && d.systemDark);
      for (const t of state.tabs) {
        const siteOff = !!matchingExceptions(t.host, d.disabledHosts).length;
        t.darkModeSiteOff = siteOff;
        t.darkModeActive = d.effectiveOn && !siteOff;
      }
      render();
      return { darkMode: d, tabs: state.tabs };
    }
    const seq = ++darkReqSeq;
    const res = await call('native.darkmode', payload);
    if (res && seq === darkReqSeq) apply(res);
    return res;
  }
  const SB_CATS_PRIMARY = [
    ['sponsor', 'Sponsor', '#00d400'],
    ['selfpromo', 'Self-Promo', '#ffff00'],
    ['interaction', 'Interaction', '#cc00ff'],
    ['intro', 'Intro', '#00ffff'],
    ['outro', 'Outro', '#0202ed']
  ];
  const SB_CATS_MORE = [
    ['music_offtopic', 'Non-Music', '#ff9900'],
    ['preview', 'Preview', '#008fd6'],
    ['filler', 'Filler', '#7300ff'],
    ['poi_highlight', 'Highlight', '#ff1684', true],
    ['exclusive_access', 'Exclusive', '#008a5c', true]
  ];
  const SB_MODES_STD = ['skip', 'mute', 'manual', 'off'];
  const SB_MODES_POI = ['show', 'off'];
  const SB_MODE_LABEL = { skip: 'Skip', mute: 'Mute', manual: 'Ask', show: 'Show', off: 'Off' };
  const SB_DEFAULT_CATS = {
    sponsor: 'skip', selfpromo: 'skip', interaction: 'skip', intro: 'skip', outro: 'skip',
    preview: 'off', music_offtopic: 'skip', filler: 'off', exclusive_access: 'show', poi_highlight: 'show'
  };
  function sbState(s) {
    const sb = (s && s.sponsorblock) || {};
    const rawCfg = sb.config || {};
    const rawRules = sb.rules || {};
    return {
      config: {
        enabled: rawCfg.enabled !== false,
        showNotice: rawCfg.showNotice !== false,
        autoRefreshRules: rawCfg.autoRefreshRules !== false,
        categories: { ...SB_DEFAULT_CATS, ...(rawCfg.categories || {}) },
        segmentsSkipped: Number(rawCfg.segmentsSkipped || 0),
        timeSavedSec: Number(rawCfg.timeSavedSec || 0)
      },
      rules: {
        source: rawRules.source || 'baseline',
        updatedAt: Number(rawRules.updatedAt || 0),
        adKeys: Number(rawRules.adKeys || 0),
        adRenderers: Number(rawRules.adRenderers || 0),
        adElements: Number(rawRules.adElements || 0)
      }
    };
  }
  function formatSaved(sec) {
    const total = Math.max(0, Math.round(Number(sec) || 0));
    if (total < 60) return total + 's';
    const hr = Math.floor(total / 3600);
    const m = Math.floor((total % 3600) / 60);
    const s = total % 60;
    if (hr > 0) return m > 0 ? hr + 'h ' + m + 'm' : hr + 'h';
    return s > 0 ? m + 'm ' + s + 's' : m + 'm';
  }
  let sbSyncTimer = 0;
  function setShield(payload) {
    if (mirror) {
      const s = state.shield;
      if (!s.sponsorblock || !s.sponsorblock.config || !s.sponsorblock.rules) s.sponsorblock = sbState(s);
      const sb = s.sponsorblock;
      const op = payload.op;
      if (op === 'toggleGlobal') {
        s.enabled = !s.enabled;
        s.desiredEnabled = s.enabled;
        s.active = s.enabled;
        s.status = s.enabled ? 'active' : 'off';
      } else if (op === 'toggleSite') {
        const host = payload.host;
        s.disabledHosts = s.disabledHosts.includes(host) ? s.disabledHosts.filter((x) => x !== host) : [...s.disabledHosts, host];
        for (const t of state.tabs) t.shieldPaused = !!matchingExceptions(t.host, s.disabledHosts).length;
      } else if (op === 'toggleSponsorBlock') {
        sb.config.enabled = !sb.config.enabled;
      } else if (op === 'setSponsorBlockEnabled') {
        sb.config.enabled = !!payload.enabled;
      } else if (op === 'setSponsorCategory') {
        const modes = (payload.category === 'poi_highlight' || payload.category === 'exclusive_access') ? SB_MODES_POI : SB_MODES_STD;
        if (modes.includes(payload.mode)) sb.config.categories[payload.category] = payload.mode;
      } else if (op === 'setSponsorNotice') {
        sb.config.showNotice = !!payload.showNotice;
      } else if (op === 'refreshYoutubeRules') {
        sb.rules.source = 'uAssets';
        sb.rules.updatedAt = Math.floor(Date.now() / 1000);
        toast('YouTube ad rules updated', 'info');
      }
      render(); return;
    }
    if (payload.op === 'refreshYoutubeRules') {
      ui.sbSyncing = true;
      clearTimeout(sbSyncTimer);
      sbSyncTimer = setTimeout(() => { ui.sbSyncing = false; if (ui.popover === 'shield') renderPopover(); }, 10000);
      if (ui.popover === 'shield') renderPopover();
    }
    act('native.shield', payload);
  }

  function webappList() {
    if (!state.webapps.length) return [h('div', { class: 'empty' }, 'No web apps')];
    return state.webapps.map((a) => h('div', { class: 'item' }, mono(a.name, a.iconDataUrl, 'mid'),
      h('div', { class: 'txt' }, h('div', null, a.name), h('div', null, bare(a.host))),
      button('secondary', 'Launch', () => { closeOverlays(); act('native.webapp', { op: 'open', id: a.id }); }),
      h('button', { class: 'btn', title: 'Remove', 'aria-label': 'Remove ' + a.name, 'data-key': 'rm' + a.id, on: { click: () => act('native.webapp', { op: 'remove', id: a.id }) } }, icon('x'))));
  }

  const POPOVERS = {
    bookmarks() {
      const url = pageUrl();
      const existing = url ? state.bookmarks.find((b) => b.url === url) : null;
      const folders = state.bookmarkFolders || [];
      if (ui.bmFolder !== '__all__' && ui.bmFolder !== '__unfiled__' && !folders.includes(ui.bmFolder)) ui.bmFolder = '__all__';
      const chips = [
        h('button', { type: 'button', class: 'bm-chip' + (ui.bmFolder === '__all__' ? ' active' : ''), on: { click: () => { ui.bmFolder = '__all__'; renderPopover(); } } }, 'All', h('span', { class: 'cnt' }, String(state.bookmarks.length))),
        ...(folders.length ? [h('button', { type: 'button', class: 'bm-chip' + (ui.bmFolder === '__unfiled__' ? ' active' : ''), on: { click: () => { ui.bmFolder = '__unfiled__'; renderPopover(); } } }, 'Favorites')] : []),
        ...folders.map((f) => h('button', { type: 'button', class: 'bm-chip' + (ui.bmFolder === f ? ' active' : ''), on: { click: () => { ui.bmFolder = f; renderPopover(); }, contextmenu: (e) => openCtxMenu(e, folderContextItems(f)) } }, icon('folder'), f)),
        h('button', { type: 'button', class: 'bm-chip', title: 'New Folder', on: { click: () => { ui.bmAddFolder = !ui.bmAddFolder; renderPopover(); const inp = $('bm-new-folder'); if (inp) inp.focus(); } } }, '+ Folder')
      ];
      const out = [h('div', { class: 'bm-folders' }, chips)];
      if (ui.bmAddFolder) {
        out.push(h('form', { class: 'bm-add-row', on: { submit: async (e) => {
          e.preventDefault();
          const name = ($('bm-new-folder').value || '').trim();
          if (!name) return;
          ui.bmAddFolder = false;
          if (mirror) { if (!state.bookmarkFolders.includes(name)) state.bookmarkFolders.push(name); ui.bmFolder = name; renderPopover(); return; }
          const r = await act('native.data', { op: 'addBookmarkFolder', name });
          if (r) { ui.bmFolder = name; renderPopover(); }
        } } },
          h('input', { id: 'bm-new-folder', type: 'text', placeholder: 'Folder name…', maxlength: '40' }),
          h('button', { type: 'submit', class: 'secondary' }, 'Add')));
      }
      if (url && !existing) {
        const targetFolder = (ui.bmFolder !== '__all__' && ui.bmFolder !== '__unfiled__') ? ui.bmFolder : '';
        out.push(button('primary', targetFolder ? ('Bookmark to ' + targetFolder) : 'Bookmark This Page', () => act('native.data', { op: 'toggleBookmark', url, title: (tab() || {}).title || url, folder: targetFolder })));
      }
      const filtered = state.bookmarks.filter((m) => ui.bmFolder === '__all__' ? true : ui.bmFolder === '__unfiled__' ? !m.folder : (m.folder || '') === ui.bmFolder);
      if (!filtered.length) {
        out.push(h('div', { class: 'empty' }, ui.bmFolder === '__all__' ? 'No bookmarks yet' : 'No bookmarks in this folder'));
      } else {
        for (const m of filtered.slice(0, 18)) {
          const r = row(m.title || bare(hostOf(m.url)), m.folder ? (m.folder + ' · ' + bare(hostOf(m.url))) : bare(hostOf(m.url)), () => go(m.url),
            h('button', { class: 'btn mini', title: 'Remove', 'aria-label': 'Remove bookmark ' + (m.title || m.url), 'data-key': 'pbm' + m.url, on: { click: () => act('native.data', { op: 'toggleBookmark', url: m.url, title: m.title }) } }, icon('x')),
            favOf(m.url, m.favicon));
          r.addEventListener('contextmenu', (e) => openCtxMenu(e, bookmarkContextItems(m)));
          out.push(r);
        }
      }
      return ['Bookmarks', out];
    },
    shield() {
      const s = state.shield, host = pageHost(), t = tab();
      const rules = matchingExceptions(host, s.disabledHosts);
      const status = t?.shieldFailed ? 'Page script failed' : t?.shieldPending || s.status === 'pending' ? 'Preparing…'
        : s.status === 'failed' ? (s.active ? 'Failed · previous rules active' : 'Failed · unprotected')
        : s.enabled ? 'Active' : 'Off';
      const sb = sbState(s);
      const cfg = sb.config;
      const ytRules = sb.rules;
      const renderSbRow = ([key, label, color, isPoi]) => {
        const modes = isPoi ? SB_MODES_POI : SB_MODES_STD;
        const cur = modes.includes(cfg.categories[key]) ? cfg.categories[key] : modes[0];
        const next = modes[(modes.indexOf(cur) + 1) % modes.length];
        const curLabel = SB_MODE_LABEL[cur] || cur;
        return h('div', { class: 'sb-row' },
          h('span', { class: 'sb-cat' },
            h('i', { class: 'sb-dot', style: 'background:' + color }),
            h('span', { class: 'sb-name' }, label)),
          h('button', {
            type: 'button',
            class: 'sb-pill',
            'data-mode': cur,
            'data-key': 'sb-' + key,
            'aria-label': label + ': ' + curLabel,
            title: modes.map((m) => SB_MODE_LABEL[m]).join(' · '),
            on: { click: () => setShield({ op: 'setSponsorCategory', category: key, mode: next }) }
          }, curLabel));
      };
      const rulesText = ui.sbSyncing ? 'Syncing…' : ytRules.source === 'uAssets' && ytRules.updatedAt > 0 ? 'uAssets · Synced' : 'Built-in';
      const skipped = cfg.segmentsSkipped;
      return ['Ad & Tracker Shield', [
        toggle('Shield', s.desiredEnabled ?? s.enabled, () => setShield({ op: 'toggleGlobal' })),
        toggle(host ? 'On ' + bare(host) : 'On this site', s.enabled && !(t && t.shieldPaused), () => setShield({ op: 'toggleSite', host }), !host || !s.enabled),
        rules.length ? line('Site exceptions', rules.join(', ')) : null,
        line('Rules', status),
        t?.shieldNeedsReload ? h('div', { class: 'shield-notice' },
          h('p', null, 'Save your work before reloading to apply Shield changes.'),
          button('secondary', 'Reload page', () => { closeOverlays(); ACTIONS.reload(); }, t.loading || t.shieldPending || s.status === 'pending')) : null,
        line('Blocked on this page', (t && t.blockedCount) || 0),
        line('Native rules', Number(s.ruleCount || 0).toLocaleString('en-US')),
        h('div', { class: 'pop-sep' }),
        toggle('SponsorBlock', cfg.enabled, () => setShield({ op: 'toggleSponsorBlock' })),
        skipped > 0 ? h('div', { class: 'sb-stats' }, skipped.toLocaleString('en-US') + ' skipped · ' + formatSaved(cfg.timeSavedSec) + ' saved') : null,
        cfg.enabled ? h('div', { class: 'sb-list' },
          ...SB_CATS_PRIMARY.map(renderSbRow),
          ui.sbMore ? SB_CATS_MORE.map(renderSbRow) : null,
          h('button', {
            type: 'button',
            class: 'sb-more',
            'data-key': 'sb-more',
            'aria-expanded': String(ui.sbMore),
            on: { click: () => { ui.sbMore = !ui.sbMore; renderPopover(); } }
          }, h('span', null, ui.sbMore ? 'Less categories' : 'More categories'), icon(ui.sbMore ? 'up' : 'down'))
        ) : null,
        h('div', { class: 'pop-sep' }),
        h('div', { class: 'sb-footer' },
          h('div', { class: 'sb-rules' },
            h('span', { class: 'sb-rules-k' }, 'YouTube rules'),
            h('span', { class: 'sb-rules-v' }, rulesText)),
          h('button', {
            type: 'button',
            class: 'sb-sync' + (ui.sbSyncing ? ' spin' : ''),
            'data-key': 'sb-sync',
            disabled: ui.sbSyncing,
            title: 'Refresh YouTube ad rules',
            on: { click: () => setShield({ op: 'refreshYoutubeRules' }) }
          }, icon('sync'), 'Sync'))
      ]];
    },
    darkmode() {
      const d = state.darkMode, host = pageHost();
      const rules = matchingExceptions(host, d.disabledHosts);
      return ['Smart Dark Mode', [
        h('div', { class: 'seg', role: 'group', 'aria-label': 'Mode' }, [['auto', 'Auto'], ['on', 'Always On'], ['off', 'Off']].map(([mode, label]) =>
          h('button', { type: 'button', 'aria-pressed': String(d.mode === mode), 'data-key': 'm' + mode, on: { click: () => setDark({ op: 'setMode', mode }) } }, label))),
        d.mode === 'auto' ? line(osLabel(), d.systemDark ? 'Dark' : 'Light') : null,
        d.effectiveOn && rules.length ? line('Enabling removes', rules.join(', ')) : null,
        toggle(host ? 'On ' + bare(host) : 'On this site', d.effectiveOn && !darkSiteOff(), () => setDark({ op: 'toggleSite', host }), !host || !d.effectiveOn)
      ]];
    },
    webapps() {
      return ['Web Apps', [...webappList(), button('primary', 'Install Current Site as Web App', () => openInstall(), !pageUrl())]];
    }
  };

  function renderPopover() {
    const pop = $('popover');
    const [title, body] = POPOVERS[ui.popover]();
    fill(pop, header(title), h('div', { class: 'body' }, body));
    const a = ui.anchor && ui.anchor.getBoundingClientRect();
    const w = 296;
    pop.style.left = pop.style.right = pop.style.top = pop.style.bottom = '';
    if (state.mode === 'webapp' || !a || !a.width) {
      if (state.mode === 'webapp') { pop.style.top = '54px'; pop.style.right = '16px'; }
      else { pop.style.left = '12px'; pop.style.bottom = '52px'; }
    } else {
      pop.style.left = Math.max(12, Math.min(a.left - 8, innerWidth - w - 12)) + 'px';
      pop.style.bottom = (innerHeight - a.top + 8) + 'px';
    }
  }
  function openPopover(name, anchor) {
    if (ui.popover === name) { closeOverlays(); return; }
    closeOverlays();
    ui.popover = name;
    ui.anchor = anchor || $({ bookmarks: 'd-bookmarks', shield: state.mode === 'webapp' ? 'ab-shield' : 'd-shield', darkmode: state.mode === 'webapp' ? 'ab-dark' : 'd-dark', webapps: 'd-settings' }[name]);
    show($('popover'));
    scrim();
    syncOverlay();
    render();
    if (name === 'webapps') act('native.webapp', { op: 'list' });
  }

  // ---------- modals ----------
  function openInstall() {
    const url = pageUrl();
    if (!url) { toast('Open a site before installing it as a web app', 'warn'); return; }
    closeOverlays();
    const t = tab() || {};
    const a = t.installableApp || {};
    ui.install = {
      tabId: t.id, pageUrl: url,
      name: a.name || t.title || bare(t.host), url: a.url || url, iconUrl: a.iconUrl || favOf(url, t.favicon) || '',
      scope: a.scope || '', fallbackIcons: a.fallbackIcons || [], themeColor: a.themeColor || '', addToDock: true, openAfter: true, busy: false
    };
    openModal('install');
  }
  function openModal(name) {
    if (name !== 'install') closeOverlays();
    ui.modal = name;
    setPeek(false);
    const box = $('modal');
    box.classList.toggle('wide', name === 'settings');
    box.replaceChildren();
    show(box);
    scrim();
    syncOverlay();
    renderModal();
    const first = box.querySelector(name === 'install' ? '#app-name' : '[data-key]');
    if (first) { first.focus(); if (first.select) first.select(); }
  }
  async function install(form) {
    const d = ui.install;
    const name = d.name.trim();
    if (!name) { toast('Enter an app name', 'warn'); return; }
    if (mirror) { toast('Mirror preview is read-only', 'warn'); return; }
    const submit = form.querySelector('.primary');
    submit.disabled = true;
    submit.textContent = 'Installing…';
    const res = await call('native.webapp', { op: 'install', name, url: d.url, scope: d.scope, fallbackIcons: d.fallbackIcons, iconUrl: d.iconUrl, themeColor: d.themeColor, addToDock: d.addToDock, openAfter: d.openAfter });
    if (res) {
      closeOverlays();
      const t = tab();
      if (t?.installableApp?.url === d.url) t.installableApp.installed = true;
      apply(res);
      toast(name + ' installed', 'success');
    } else if (ui.install === d) {
      submit.disabled = false;
      submit.textContent = 'Install App';
    }
  }
  function setUpdate(payload) {
    if (mirror) {
      if (payload.op === 'setAuto') state.update.autoUpdate = payload.auto;
      if (payload.op === 'skip' || payload.op === 'later') { state.update.available = false; state.update.error = ''; }
      if (payload.op === 'install') { state.update.installing = true; state.update.stage = 'downloading'; state.update.progress = 0.64; state.update.status = 'Downloading v' + (state.update.latest || '0.3.0') + ' · 64%'; }
      render(); return;
    }
    act('native.update', payload);
  }

  function row(title, sub, fn, extra, fav) {
    return h('div', { class: 'item' }, mono(title, fav || ''),
      h('button', { class: 'txt', 'data-key': 'r' + title + sub, on: { click: fn } }, h('div', null, title), h('div', null, sub)), extra || null);
  }
  const SETTINGS = {
    general() {
      const d = state.darkMode;
      return [
        toggle('Compact sidebar', state.compact, () => toggleSidebarInPlace()),
        toggle('Ad & Tracker Shield', state.shield.desiredEnabled ?? state.shield.enabled, () => setShield({ op: 'toggleGlobal' })),
        line('Smart Dark Mode', h('div', { class: 'seg', role: 'group', 'aria-label': 'Smart Dark Mode' }, [['auto', 'Auto'], ['on', 'On'], ['off', 'Off']].map(([mode, label]) =>
          h('button', { type: 'button', 'aria-pressed': String(d.mode === mode), 'data-key': 'g' + mode, on: { click: () => setDark({ op: 'setMode', mode }) } }, label)))),
        (d.disabledHosts && d.disabledHosts.length)
          ? h('div', { class: 'field' }, 'Dark Mode exceptions',
            h('div', { class: 'bm-folders', role: 'group', 'aria-label': 'Dark Mode site exceptions' },
              d.disabledHosts.map((host) => h('button', {
                type: 'button',
                class: 'bm-chip',
                'data-key': 'dmex-' + host,
                title: 'Re-enable Dark Mode on ' + host,
                'aria-label': 'Remove ' + host + ' from Dark Mode exceptions',
                on: { click: () => setDark({ op: 'removeSite', host }) }
              }, host, icon('x')))))
          : null,
        (() => {
          const ic = (state.passwords && state.passwords.icloud) || { entitled: false, authState: 'unentitled' };
          const stLabel = ic.entitled
            ? (ic.authState === 'authorized' ? 'Connected (iCloud Keychain + Touch ID)' : (ic.authState === 'denied' ? 'Denied in System Settings' : 'Ready to enable'))
            : 'Awaiting Apple Browser Profile';
          const btnLabel = ic.entitled
            ? (ic.authState === 'authorized' ? null : (ic.authState === 'denied' ? 'Open System Settings' : 'Enable iCloud Passkeys'))
            : 'Request Apple Profile';
          const pwAvail = ic.systemPasswordsAvailable !== false;
          return h('div', null,
            line('iCloud Passwords & 2FA', h('div', { class: 'actions' },
              h('span', { class: 'status' + (pwAvail ? ' ok' : '') }, pwAvail ? 'Ready (Touch ID · ⇧⌘\\)' : 'macOS 15+ required'),
              button('secondary', 'Open Passwords', () => act('native.passwords', { op: 'openPasswordsApp' })))),
            line('iCloud Passkeys', h('div', { class: 'actions' },
              h('span', { class: 'status' + (ic.entitled && ic.authState === 'authorized' ? ' ok' : '') }, stLabel),
              btnLabel ? button('secondary', btnLabel, () => act('native.passwords', { op: 'requestICloudAccess' })) : null)));
        })(),
        line('Local Touch ID Passkeys', ((state.passwords && state.passwords.passkeys) || 0) + ' saved'),
        line('Saved Passwords (Zero-PIN)', ((state.passwords && state.passwords.count) || 0) + ' logins'),
        h('label', { class: 'field' }, 'Startup Homepage (blank = Start Page)',
          h('input', { id: 'set-homepage', type: 'text', value: ui.homeDraft ?? state.homepage ?? '',
            placeholder: 'Start Page (default) or https://…', 'data-key': 'homepage', on: {
              input: (e) => { ui.homeDraft = e.target.value; },
              keydown: (e) => { if (e.key === 'Enter') { e.preventDefault(); saveHomepage(e.target.value); } }
            } })),
        h('div', { class: 'actions start' },
          button('secondary', 'Save Homepage', () => saveHomepage($('set-homepage').value)),
          button('secondary', 'Use Start Page', () => saveHomepage(''))),
        line('Version', state.version || '—')
      ];
    },
    bridge() {
const b = state.bridge;
const owned = (b.cookieCount || 0) > 0;
const statusTxt = b.syncing ? 'Importing…' : (b.connected ? 'Live sync (Chrome open)' : (owned ? 'Owned locally (works offline)' : 'Ready to import'));
const out = [
line('Chrome Login Bridge', h('span', { class: 'status' + ((b.connected || owned) ? ' ok' : '') }, statusTxt)),
line('Owned logins & cookies', Number(b.cookieCount || 0).toLocaleString('en-US')),
line('Saved Passwords (Zero-PIN)', ((state.passwords && state.passwords.count) || 0) + ' logins')
];
if (b.lastError) out.push(h('div', { class: 'err', role: 'alert' }, b.lastError));
out.push(
h('div', { class: 'actions start' },
button('primary', b.syncing ? 'Importing…' : (owned ? 'Re-import from Chrome' : 'Import from Chrome Now'), async () => {
state.bridge.syncing = true; render();
await act('native.bridge', { op: 'sync' });
state.bridge.syncing = false; render();
}, b.syncing),
button('secondary', 'Import Chrome Passwords', () => act('native.passwords', { op: 'importChrome' })),
button('secondary', 'Import Apple Passwords CSV…', () => act('native.passwords', { op: 'importAppleCSV' }))),
h('ol', null,
h('li', null, 'Import from Chrome works directly from disk even while Chrome is closed.'),
h('li', null, 'For live two-way sync while Chrome is open, load chrome-bridge in chrome://extensions.')),
h('div', { class: 'actions start' },
button('secondary', 'Reveal Extension Folder', () => act('native.bridge', { op: 'revealExtension' })),
button('secondary', 'Copy chrome://extensions', async () => { if (await call('native.bridge', { op: 'copyExtensionsUrl' })) toast('Copied', 'success'); }),
!b.hostInstalled ? button('secondary', 'Install Native Host', () => act('native.bridge', { op: 'installHost' })) : null)
);
return out;
},
bookmarks() {
      const folders = state.bookmarkFolders || [];
      if (ui.settingsBmFolder !== '__all__' && ui.settingsBmFolder !== '__unfiled__' && !folders.includes(ui.settingsBmFolder)) ui.settingsBmFolder = '__all__';
      const out = [
        h('form', { class: 'bm-add-row', on: { submit: async (e) => {
          e.preventDefault();
          const inp = $('st-new-folder');
          const name = (inp && inp.value || '').trim();
          if (!name) return;
          inp.value = '';
          if (mirror) { if (!state.bookmarkFolders.includes(name)) state.bookmarkFolders.push(name); ui.settingsBmFolder = name; renderModal(); return; }
          const r = await act('native.data', { op: 'addBookmarkFolder', name });
          if (r) { ui.settingsBmFolder = name; renderModal(); }
        } } },
          h('input', { id: 'st-new-folder', type: 'text', placeholder: 'New bookmark folder…', maxlength: '40' }),
          h('button', { type: 'submit', class: 'secondary' }, 'Create Folder')),
        h('div', { class: 'bm-folders' },
          h('button', { type: 'button', class: 'bm-chip' + (ui.settingsBmFolder === '__all__' ? ' active' : ''), on: { click: () => { ui.settingsBmFolder = '__all__'; renderModal(); } } }, 'All', h('span', { class: 'cnt' }, String(state.bookmarks.length))),
          h('button', { type: 'button', class: 'bm-chip' + (ui.settingsBmFolder === '__unfiled__' ? ' active' : ''), on: { click: () => { ui.settingsBmFolder = '__unfiled__'; renderModal(); } } }, 'Favorites'),
          ...folders.map((f) => h('button', { type: 'button', class: 'bm-chip' + (ui.settingsBmFolder === f ? ' active' : ''), on: { click: () => { ui.settingsBmFolder = f; renderModal(); } } }, icon('folder'), f, h('span', { class: 'cnt' }, String(state.bookmarks.filter((b) => b.folder === f).length)))))
      ];
      if (ui.settingsBmFolder !== '__all__' && ui.settingsBmFolder !== '__unfiled__') {
        const curF = ui.settingsBmFolder;
        out.push(h('div', { class: 'bm-folder-head' },
          h('span', null, 'Folder: ' + curF),
          h('div', { class: 'actions start' },
            button('danger', 'Delete Folder', () => { ui.settingsBmFolder = '__all__'; act('native.data', { op: 'deleteBookmarkFolder', name: curF }); }))));
      }
      const list = state.bookmarks.filter((m) => ui.settingsBmFolder === '__all__' ? true : ui.settingsBmFolder === '__unfiled__' ? !m.folder : (m.folder || '') === ui.settingsBmFolder);
      if (!list.length) {
        out.push(h('div', { class: 'empty' }, 'No bookmarks'));
      } else {
        for (const m of list) {
          const sel = h('select', { class: 'bm-select', 'aria-label': 'Folder for ' + (m.title || m.url), on: { change: (e) => act('native.data', { op: 'moveBookmark', url: m.url, folder: e.target.value }) } },
            h('option', { value: '', selected: !m.folder }, 'Favorites'),
            ...folders.map((f) => h('option', { value: f, selected: m.folder === f }, f)));
          const r = row(m.title || m.url, m.url, () => go(m.url),
            [sel, h('button', { class: 'btn', title: 'Remove', 'aria-label': 'Remove bookmark ' + (m.title || m.url), 'data-key': 'bm' + m.url, on: { click: () => act('native.data', { op: 'toggleBookmark', url: m.url, title: m.title }) } }, icon('x'))],
            favOf(m.url, m.favicon));
          r.addEventListener('contextmenu', (e) => openCtxMenu(e, bookmarkContextItems(m)));
          out.push(r);
        }
      }
      return out;
    },
    history() {
      if (!state.history.length) return [h('div', { class: 'empty' }, 'No history')];
      return [h('div', { class: 'actions' }, button('danger', 'Clear History', async () => { if (await act('native.data', { op: 'clearHistory' })) { state.history = []; render(); } })),
        ...state.history.slice(0, 100).map((m) => row(m.title || m.url, m.url, () => go(m.url),
          m.ts ? h('span', { class: 'hostpill' }, new Date(m.ts < 1e12 ? m.ts * 1000 : m.ts).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })) : null, favOf(m.url, m.favicon)))];
    },
    downloads() {
      const toolbar = h('div', { class: 'actions dl-toolbar' },
        button('secondary', 'Open Downloads Folder', openDownloadsFolder),
        button('danger', 'Clear Completed', clearDownloads));
      const box = h('div', { class: 'dl-list dl-settings' });
      syncSettingsDownloads(toolbar, box);
      return [toolbar, box];
    },
    updates() {
      const u = state.update;
      return [
        line('Installed', state.version || '—'),
        u.available ? line('Available', u.latest) : line('Status', u.checking ? 'Checking' : u.installing ? 'Installing' : u.status || 'Up to date'),
        u.available && u.status ? line('Status', u.status) : null,
        u.available && u.notes ? h('div', { class: 'issue' }, u.notes) : null,
        h('div', { class: 'actions start' }, u.available ? [
          button('primary', u.installing ? (u.status || 'Updating…') : 'Update & Relaunch', () => setUpdate({ op: 'install', version: u.latest }), u.installing),
          button('secondary', 'Remind Later', () => setUpdate({ op: 'later', version: u.latest }), u.installing),
          button('secondary', 'Skip Version', () => setUpdate({ op: 'skip', version: u.latest }), u.installing)
        ] : button('secondary', 'Check for Updates', () => setUpdate({ op: 'check' }), u.checking)),
        toggle('Automatically check for updates', u.autoUpdate, () => setUpdate({ op: 'setAuto', auto: !state.update.autoUpdate }))
      ];
    }
  };
  function toggleSidebarInPlace() {
    state.compact = !state.compact;
    render();
    call('native.data', { op: 'setCompact', compact: state.compact });
  }

  async function saveHomepage(homepage) {
    const res = await act('native.data', { op: 'setHomepage', homepage });
    if (!res) return;
    ui.homeDraft = null;
    render();
    toast(homepage ? 'Homepage saved' : 'Start Page set as default', 'success');
  }

  function renderModal() {
    const box = $('modal');
    if (ui.modal === 'downloads') {
      box.setAttribute('aria-label', 'Downloads');
      if (box.querySelector('.dl-settings')) syncSettingsDownloads(box.querySelector('.dl-toolbar'), box.querySelector('.dl-settings'));
      else fill(box, header('Downloads'), h('div', { class: 'body' }, SETTINGS.downloads()));
      return;
    }
    if (ui.modal === 'install') {
      const d = ui.install;
      box.setAttribute('aria-label', 'Install Web App');
      const check = (key, label) => h('label', { class: 'check' },
        h('input', { type: 'checkbox', checked: d[key], on: { change: (e) => { d[key] = e.target.checked; } } }), label);
      let preview = mono(d.name, d.iconUrl, 'big');
      box.replaceChildren(header('Install Web App'), h('form', {
        class: 'body', on: { submit: (e) => { e.preventDefault(); install(e.target); } }
      },
        h('div', { class: 'identity' }, preview,
          h('label', { class: 'field' }, 'App Name', h('input', { id: 'app-name', type: 'text', value: d.name, maxlength: '80', required: true, 'data-key': 'name', on: { input: (e) => { d.name = e.target.value; if (!d.iconUrl) { const next = mono(d.name, '', 'big'); preview.replaceWith(next); preview = next; } } } }))),
        h('div', { class: 'urlprev', title: d.url }, d.url),
        check('addToDock', 'Add to Dock'),
        check('openAfter', 'Open after install'),
        h('div', { class: 'actions' }, button('secondary', 'Cancel', () => closeOverlays()), h('button', { class: 'primary', type: 'submit' }, 'Install App'))));
      return;
    }
    if (ui.modal === 'editBookmark' && ui.editBm) {
      const d = ui.editBm;
      const folders = state.bookmarkFolders || [];
      box.setAttribute('aria-label', 'Edit Bookmark');
      box.replaceChildren(header('Edit Bookmark'), h('form', {
        class: 'body', on: { submit: async (e) => {
          e.preventDefault();
          const payload = { op: 'editBookmark', oldUrl: d.oldUrl, url: d.url.trim(), title: d.title.trim(), folder: d.folder.trim() };
          closeOverlays();
          if (!mirror) await act('native.data', payload);
        } }
      },
        h('label', { class: 'field' }, 'Title', h('input', { type: 'text', value: d.title, maxlength: '120', required: true, 'data-key': 'eb-title', on: { input: (e) => { d.title = e.target.value; } } })),
        h('label', { class: 'field' }, 'URL', h('input', { type: 'text', value: d.url, required: true, on: { input: (e) => { d.url = e.target.value; } } })),
        h('label', { class: 'field' }, 'Folder', h('select', { class: 'bm-select', style: 'max-width:none;height:32px;font-size:12.5px', on: { change: (e) => { d.folder = e.target.value; } } },
          h('option', { value: '', selected: !d.folder }, 'Favorites (Top Level)'),
          ...folders.map((f) => h('option', { value: f, selected: d.folder === f }, f)))),
        h('div', { class: 'actions' }, button('secondary', 'Cancel', () => closeOverlays()), h('button', { class: 'primary', type: 'submit' }, 'Save'))));
      return;
    }
    if (ui.settingsTab === 'downloads' && box.querySelector('.dl-settings')) {
      syncSettingsDownloads(box.querySelector('.dl-toolbar'), box.querySelector('.dl-settings'));
      return;
    }
    box.setAttribute('aria-label', 'Settings');
    const tabs = h('div', { class: 'seg', role: 'tablist' }, [['general', 'General'], ['bridge', 'Chrome'], ['bookmarks', 'Bookmarks'], ['history', 'History'], ['downloads', 'Downloads'], ['updates', 'Updates']].map(([id, label]) =>
      h('button', { type: 'button', role: 'tab', 'aria-selected': String(ui.settingsTab === id), 'data-key': 'st' + id, on: { click: () => { ui.settingsTab = id; if (id === 'bridge' && !mirror) act('native.bridge', { op: 'status' }); renderModal(); } } }, label)));
    fill(box, header('Clackium'), h('div', { class: 'body' }, tabs, SETTINGS[ui.settingsTab]()));
    if (tabs.scrollWidth > tabs.clientWidth) {
      const selected = tabs.querySelector('[aria-selected="true"]');
      tabs.scrollLeft = selected.getBoundingClientRect().left - tabs.getBoundingClientRect().left + (selected.offsetWidth - tabs.clientWidth) / 2;
    }
  }

  // ---------- find ----------
  function openFind() {
    closeOverlays(true);
    if (!pageUrl()) return;
    ui.find = true;
    const f = $('find');
    show(f);
    const r = $('canvas').getBoundingClientRect();
    f.style.top = (r.top + 10) + 'px';
    f.style.right = (innerWidth - r.right + 10) + 'px';
    syncOverlay();
    $('find-input').focus();
    $('find-input').select();
  }
  function closeFind() {
    if (!ui.find) return;
    ui.find = false;
    hide($('find'));
    syncOverlay();
  }
  function find(backwards) {
    const query = $('find-input').value;
    if (query) call('native.tab', { op: 'find', id: state.activeTabId, query, backwards: !!backwards });
  }

  // ---------- QA ----------
  function toggleQa() {
    closeOverlays();
    ui.qa = !ui.qa;
    render();
  }
  async function runQa(kind) {
    const url = pageUrl();
    if (!url) { toast('Open a page before running QA', 'warn'); return; }
    if (mirror) { ui.qaResult = sampleQa(kind); renderQa(); return; }
    ui.qaBusy = kind; renderQa();
    const payload = kind === 'audit' ? { op: 'audit', url } : { op: 'screenshot', url, mobile: kind === 'mobile' };
    const res = await call('native.qa', payload);
    ui.qaBusy = '';
    ui.qaResult = res ? { ...res, kind, url } : null;
    renderQa();
  }
  const sampleQa = (kind) => kind === 'audit'
    ? { kind, url: pageUrl(), summary: { errors: 1, warnings: 2, passed: 34 }, issues: [
      { severity: 'error', message: 'Button has no accessible name' },
      { severity: 'warning', message: 'Text contrast 3.9:1 is below 4.5:1' },
      { severity: 'warning', message: 'Heading level skips from h1 to h3' }] }
    : { kind, url: pageUrl(), mock: true };
  function renderQa() {
    document.querySelectorAll('[data-qa]').forEach((el) => { el.disabled = !!ui.qaBusy || !pageUrl(); });
    const out = $('qa-out');
    if (ui.qaBusy) { out.replaceChildren(h('div', { class: 'empty', role: 'status' }, 'Running…')); return; }
    const r = ui.qaResult;
    if (!r) { out.replaceChildren(); return; }
    const kids = [h('div', { class: 'urlprev', title: r.url }, r.url)];
    const stats = Object.entries(r.summary || {}).filter(([, v]) => typeof v === 'number').slice(0, 3);
    if (stats.length) kids.push(h('div', { class: 'stats' }, stats.map(([k, v]) => h('div', null, h('strong', null, String(v)), k))));
    const src = r.pngDataUrl || '';
    if (src) kids.push(h('img', { src, alt: `${r.kind} screenshot of ${r.url}` }));
    else if (r.pngPath) kids.push(h('div', { class: 'issue' }, r.pngPath));
    else if (r.mock) kids.push(h('div', { class: 'shot-mock' + (r.kind === 'mobile' ? ' mobile' : ''), role: 'img', 'aria-label': 'Screenshot preview' }, [90, 100, 70, 100, 85, 55].map((w) => { const i = h('i'); i.style.width = w + '%'; return i; })));
    for (const i of r.issues || []) {
      const sev = i.severity || i.impact || i.level || 'issue';
      kids.push(h('div', { class: 'issue' + (/error|critical|serious/i.test(sev) ? ' bad' : '') }, h('b', null, sev), typeof i === 'string' ? i : i.message || i.title || i.description || i.rule || i.id || ''));
    }
    if (r.kind === 'audit' && !(r.issues || []).length) kids.push(h('div', { class: 'empty' }, 'No issues found'));
    out.replaceChildren(...kids);
  }

  // ---------- toasts ----------
  function toast(message, kind) {
    const where = state.mode === 'webapp' ? 'toasts-bar' : state.compact && !ui.peek ? 'toasts-strip' : 'toasts-side';
    const el = h('div', { class: 'toast ' + (kind || 'info'), role: kind === 'error' ? 'alert' : 'status', title: String(message) }, String(message));
    const box = $(where);
    box.append(el);
    while (box.children.length > (where === 'toasts-side' ? 3 : 1)) box.firstElementChild.remove();
    setTimeout(() => { el.classList.add('leaving'); setTimeout(() => el.remove(), 260); }, kind === 'error' ? 7000 : 2800);
  }

  // ---------- actions ----------
  const ACTIONS = {
    back: () => act('native.nav', { op: 'back', tabId: state.activeTabId }),
    forward: () => act('native.nav', { op: 'forward', tabId: state.activeTabId }),
    reload: () => act('native.nav', { op: tab() && tab().loading ? 'stop' : 'reload', tabId: state.activeTabId }),
    sidebar: toggleSidebar,
    newtab: newTab,
    install: openInstall,
    bookmark: () => { const url = pageUrl(); if (url) act('native.data', { op: 'toggleBookmark', url, title: (tab() || {}).title || url }); },
    downloads: toggleDownloads,
    newprivate: () => act('native.data', { op: 'newPrivateWindow' }),
    qa: toggleQa,
    settings: () => { if (ui.modal === 'settings') closeOverlays(); else openModal('settings'); },
    spotlight: () => openSpot('go'),
    darktoggle: async () => {
      const d = state.darkMode, host = pageHost();
      if (d.effectiveOn) {
        await setDark(host ? { op: 'toggleSite', host } : { op: 'setMode', mode: 'off' });
        return;
      }
      const nextMode = d.mode === 'off' && d.systemDark ? 'auto' : 'on';
      const wasDisabled = !!(host && matchingExceptions(host, d.disabledHosts).length);
      const seqAfterSetMode = darkReqSeq + 1;
      const res = await setDark({ op: 'setMode', mode: nextMode });
      if (wasDisabled && (mirror || (res && darkReqSeq === seqAfterSetMode)) && matchingExceptions(host, state.darkMode.disabledHosts).length) {
        await setDark({ op: 'toggleSite', host });
      }
    },
    copylink: () => copyText(pageUrl(), 'Link copied'),
    openext: () => act('native.nav', { op: 'openExternal', url: pageUrl() }),
    findprev: () => find(true),
    findnext: () => find(false),
    findclose: closeFind
  };
  document.addEventListener('click', (e) => {
    const el = e.target.closest('[data-act]');
    if (el && !el.disabled) {
      const name = el.dataset.act;
      if (name.startsWith('pop:')) openPopover(name.slice(4), el);
      else ACTIONS[name]();
    }
    const qa = e.target.closest('[data-qa]');
    if (qa && !qa.disabled) runQa(qa.dataset.qa);
  });
  $('scrim').addEventListener('click', () => closeOverlays());
  document.addEventListener('mousedown', (e) => {
    if (ui.ctxOpen && !$('ctxmenu').contains(e.target)) closeCtxMenu();
    if (ui.peek && !$('sidebar').contains(e.target) && !ui.spot && !ui.modal && !ui.popover) {
      clearTimeout(peekTimer); ui.peek = false; document.body.classList.remove('peek'); syncOverlay();
    }
    if (ui.appbar && !$('appbar').contains(e.target) && !ui.popover && !ui.modal) {
      clearTimeout(barTimer); ui.appbar = false; document.body.classList.remove('bar-open'); syncOverlay();
    }
  }, true);
  document.addEventListener('wheel', (e) => {
    if (ui.peek && !$('sidebar').contains(e.target) && !ui.spot && !ui.modal && !ui.popover) {
      clearTimeout(peekTimer); ui.peek = false; document.body.classList.remove('peek'); syncOverlay();
    }
    if (ui.appbar && !$('appbar').contains(e.target) && !ui.popover && !ui.modal) {
      clearTimeout(barTimer); ui.appbar = false; document.body.classList.remove('bar-open'); syncOverlay();
    }
  }, { passive: true, capture: true });

  $('omni').addEventListener('submit', (e) => { e.preventDefault(); go($('url').value); });
  const ntForm = $('nt-form');
  if (ntForm) ntForm.addEventListener('submit', (e) => {
    e.preventDefault();
    const v = $('nt-input').value.trim();
    if (v) { $('nt-input').value = ''; go(v); }
  });
  $('url').addEventListener('focus', () => {
    if (state.compact) { openSpot('go'); return; }
    $('url').value = tab() && !tab().isStartPage ? tab().url : '';
    $('url').select();
  });
  // Never render() here: blur fires between mousedown and mouseup of the click that caused it.
  $('url').addEventListener('blur', showUrl);
  $('spot-input').addEventListener('input', (e) => buildSpot(e.target.value));
  $('spot-input').addEventListener('keydown', (e) => {
    if (e.isComposing) return;
    if (e.key === 'ArrowDown') { e.preventDefault(); selectSpot(ui.spotSel + 1); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); selectSpot(ui.spotSel - 1); }
    else if (e.key === 'Enter') { e.preventDefault(); const it = ui.spotItems[ui.spotSel]; if (it) it.run(); }
  });
  $('find-input').addEventListener('input', () => find(false));
  $('find-input').addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); find(e.shiftKey); } });

  $('edge').addEventListener('mouseenter', () => setPeek(true));
  $('sidebar').addEventListener('mouseenter', () => clearTimeout(peekTimer));
  $('sidebar').addEventListener('mouseleave', () => {
    if (!ui.peek) return;
    clearTimeout(peekTimer);
    peekTimer = setTimeout(() => setPeek(false), 180);
  });
  $('webapp-edge').addEventListener('mouseenter', () => setAppBar(true));
  $('appbar').addEventListener('mouseenter', () => clearTimeout(barTimer));
  $('appbar').addEventListener('mouseleave', () => {
    if (!ui.appbar || ui.popover) return;
    clearTimeout(barTimer);
    barTimer = setTimeout(() => setAppBar(false), 200);
  });

  const MENU = {
    'new-tab': newTab,
    'new-window': () => act('native.data', { op: 'newWindow' }),
    'new-private-window': () => act('native.data', { op: 'newPrivateWindow' }),
    downloads: toggleDownloads,
    'close-tab': () => closeTab(state.activeTabId),
    'focus-url': focusUrl,
    reload: () => ACTIONS.reload(),
    back: () => ACTIONS.back(),
    forward: () => ACTIONS.forward(),
    'toggle-sidebar': toggleSidebar,
    bookmark: () => ACTIONS.bookmark(),
    'toggle-dark': () => ACTIONS.darktoggle(),
    'toggle-shield': () => setShield({ op: 'toggleGlobal' }),
    'install-webapp': openInstall,
    'toggle-qa': toggleQa,
    devtools: () => act('native.tab', { op: 'devtools', id: state.activeTabId }),
    'sync-bridge': () => { ui.settingsTab = 'bridge'; openModal('settings'); if (!mirror) act('native.bridge', { op: 'status' }); },
    'check-updates': () => { ui.settingsTab = 'updates'; openModal('settings'); setUpdate({ op: 'check' }); },
    'zoom-in': () => act('native.tab', { op: 'zoom', dir: 'in' }),
    'zoom-out': () => act('native.tab', { op: 'zoom', dir: 'out' }),
    'zoom-reset': () => act('native.tab', { op: 'zoom', dir: 'reset' }),
    print: () => act('native.tab', { op: 'print' }),
    find: openFind,
    settings: () => ACTIONS.settings()
  };
  const SHORTCUTS = { t: 'new-tab', w: 'close-tab', k: 'focus-url', r: 'reload', '[': 'back', ']': 'forward', '\\': 'toggle-sidebar', f: 'find', ',': 'settings', '=': 'zoom-in', '+': 'zoom-in', '-': 'zoom-out', '0': 'zoom-reset', p: 'print' };
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      if (ui.ctxOpen) { e.preventDefault(); closeCtxMenu(); }
      else if (ui.spot || ui.modal || ui.popover || ui.find) { e.preventDefault(); closeOverlays(); }
      else if (ui.downloadsOpen) { e.preventDefault(); toggleDownloads(); }
      else if (ui.peek) setPeek(false);
      else if (ui.appbar) setAppBar(false);
      else if (document.activeElement === $('url')) $('url').blur();
      return;
    }
    if (e.key === 'Tab' && (ui.modal || ui.popover)) {
      const box = $(ui.modal ? 'modal' : 'popover');
      const f = [...box.querySelectorAll('a[href], button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), [tabindex]:not([tabindex="-1"])')].filter(el => el.offsetParent !== null);
      const edge = e.shiftKey ? f[0] : f[f.length - 1];
      if (f.length && (document.activeElement === edge || !box.contains(document.activeElement))) { e.preventDefault(); f[e.shiftKey ? f.length - 1 : 0].focus(); }
      return;
    }
    if (!e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return;
    const k = e.key.toLowerCase();
    if (k === 'd') { e.preventDefault(); ACTIONS.bookmark(); }
    else if (SHORTCUTS[k]) { e.preventDefault(); MENU[SHORTCUTS[k]](); }
  });

  new ResizeObserver(() => { reportLayout(); if (overlayOpen && !(ui.spot || ui.modal || ui.popover)) flushOverlay(true); }).observe($('canvas'));
  addEventListener('resize', () => { reportLayout(); if (ui.popover) renderPopover(); });

  // ---------- mirror preview ----------
  function sample() {
    const tabs = [
      { id: 't1', title: 'YouTube', url: 'https://www.youtube.com/', host: 'www.youtube.com', loading: false, progress: 1, canGoBack: true, canGoForward: false, favicon: '', blockedCount: 12,
        installableApp: { installable: true, name: 'YouTube', url: 'https://www.youtube.com/', host: 'www.youtube.com', iconUrl: '', themeColor: '#0f0f0f', installed: false } },
      { id: 't2', title: 'GitHub', url: 'https://github.com/', host: 'github.com', loading: false, progress: 1, canGoBack: false, canGoForward: false, favicon: '', blockedCount: 1, installableApp: null },
      { id: 't3', title: 'Google', url: 'https://www.google.com/', host: 'www.google.com', loading: false, progress: 1, canGoBack: false, canGoForward: false, favicon: '', blockedCount: 3, installableApp: null }
    ];
    return {
      version: '0.3.0', mode: 'browser', appearance: 'dark', compact: false, tabs, activeTabId: 't1',
      webapp: null,
      shield: {
        enabled: true, active: true, desiredEnabled: true, status: 'active', ruleCount: 148, disabledHosts: [],
        sponsorblock: {
          config: { enabled: true, showNotice: true, autoRefreshRules: true, categories: { ...SB_DEFAULT_CATS }, segmentsSkipped: 12, timeSavedSec: 258 },
          rules: { source: 'uAssets', updatedAt: Math.floor(Date.now() / 1000) - 3600, adKeys: 38, adRenderers: 14, adElements: 19 }
        }
      },
      darkMode: { mode: 'auto', systemDark: true, effectiveOn: true, disabledHosts: [] },
      bridge: { connected: true, hostInstalled: true, cookieCount: 1742, syncing: false, lastError: '' },
      bookmarks: [{ title: 'GitHub', url: 'https://github.com/' }, { title: 'MDN Web Docs', url: 'https://developer.mozilla.org/' }, { title: 'Wikipedia', url: 'https://www.wikipedia.org/' }],
      bookmarkFolders: ['Work', 'Reading'],
      history: [{ title: 'Google', url: 'https://www.google.com/', ts: 1700000000 }, { title: 'WebKit', url: 'https://webkit.org/', ts: 1699990000 }],
      downloads: [{ id: 'd1', filename: 'report.pdf', state: 'done', path: 'report.pdf' }],
      webapps: [{ id: 'maps', name: 'OpenStreetMap', url: 'https://www.openstreetmap.org/', host: 'www.openstreetmap.org', iconDataUrl: '' }],
      update: { available: false, latest: '0.2.0', notes: '', autoUpdate: false, checking: false, installing: false, status: '' }
    };
  }
  function mirrorSet(patch) {
    const p = patch || {};
    const { modal, qaOpen, updateAvailable, mode, compact, peek, barOpen, find: findOpen, settingsTab, ...rest } = p;
    closeOverlays();
    setPeek(false);
    setAppBar(false);
    if (mode) {
      state.mode = mode;
      state.webapp = mode === 'webapp' ? { id: 'youtube', name: 'YouTube', url: 'https://www.youtube.com/', host: 'www.youtube.com', iconDataUrl: '' } : null;
      if (mode === 'webapp') state.activeTabId = 't1';
    }
    if (compact !== undefined) state.compact = !!compact;
    if (updateAvailable !== undefined) state.update = { ...state.update, available: !!updateAvailable, latest: updateAvailable ? '0.2.2' : state.version, notes: updateAvailable ? 'Stability fixes' : '' };
    if (qaOpen !== undefined) { ui.qa = !!qaOpen; ui.qaResult = qaOpen ? sampleQa('audit') : null; }
    if (p.privateMode !== undefined) state.privateMode = !!p.privateMode;
    if (p.startPage) { state.tabs = [{ id: 't1', title: 'New Tab', isStartPage: true, url: 'about:blank', host: '', loading: false, progress: 1, canGoBack: false, canGoForward: false, favicon: '', blockedCount: 0, shieldPaused: false, darkModeActive: true, darkModeSiteOff: false }]; state.activeTabId = 't1'; }
    if (p.downloadsOpen !== undefined) {
      ui.downloadsOpen = !!p.downloadsOpen;
      if (p.downloadsOpen && !p.downloads) {
        rest.downloads = [
          { id: 'd1', filename: 'Clackium-0.5.3-macos-arm64.zip', state: 'active', receivedBytes: 620000, totalBytes: 1450000, progress: 0.43, path: '/Downloads/Clackium-0.5.3-macos-arm64.zip' },
          { id: 'd3', filename: 'report.json', state: 'failed', error: 'Cannot create file', url: 'https://example.org/report.json' },
          { id: 'd2', filename: 'Tools.dmg', state: 'done', receivedBytes: 18400000, totalBytes: 18400000, progress: 1, path: '/Downloads/Tools.dmg' }        ];
      }
    }
    if (p.cornerOpen !== undefined) document.body.classList.toggle('corner-open', !!p.cornerOpen);
    if (p.bmPill) showBookmarkPill(p.bmPill.added !== false, p.bmPill.title || '');
    if (settingsTab) ui.settingsTab = settingsTab;
    apply(rest);
    if (p.ctxPreview === 'favorite') {
      const tileEl = document.querySelector('#nt-marks .tile:not(.folder-tile)');
      const r = tileEl ? tileEl.getBoundingClientRect() : { left: 520, top: 500, width: 40, height: 40 };
      if (tileEl) tileEl.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: Math.round(r.left + r.width * 0.5), clientY: Math.round(r.top + r.height * 0.6) }));
    } else if (p.ctxPreview === 'webapp') {
      const tileEl = document.querySelector('#nt-apps .tile');
      const r = tileEl ? tileEl.getBoundingClientRect() : { left: 460, top: 380, width: 40, height: 40 };
      if (tileEl) tileEl.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: Math.round(r.left + r.width * 0.5), clientY: Math.round(r.top + r.height * 0.6) }));
    }
    if (peek) setPeek(true);
    if (barOpen) setAppBar(true);
    if (findOpen) openFind();
    if (modal === 'spotlight') openSpot('go');
    else if (modal === 'install') openInstall();
    else if (modal === 'settings') openModal('settings');
    else if (POPOVERS[modal]) openPopover(modal);
    return true;
  }
  function enterMirror() {
    mirror = true;
    // No vibrancy and no animation clock off screen: paint a stand-in and freeze motion.
    document.body.classList.add('mirror');
    window.__clackiumMirrorSet = mirrorSet;
    apply(sample());
  }

  async function init() {
    render();
    if (mirror) { enterMirror(); return; }
    bz.on('state', apply);
    bz.on('toast', (t) => toast(t.message, t.kind));
    bz.on('menu', (m) => { if (MENU[m && m.id]) MENU[m.id](); });
    bz.on('edge', (e) => {
      if (!e) return;
      if (e.kind === 'peek') setPeek(!!e.open);
      else if (e.kind === 'appbar') setAppBar(!!e.open);
      else if (e.kind === 'corner') document.body.classList.toggle('corner-open', !!e.open);
      else if (e.kind === 'dismiss') {
        clearTimeout(peekTimer); clearTimeout(barTimer);
        ui.peek = false; ui.appbar = false;
        document.body.classList.remove('peek', 'bar-open');
        syncOverlay();
      }
    });
    try {
      apply(await bz.invoke('native.init', {}));
    } catch (e) {
      const message = String((e && e.message) || e);
      enterMirror();
      if (!/mirror|capabilit|not (allowed|granted|permitted)|refused|denied/i.test(message)) toast('Preview mode, native.init failed: ' + message, 'error');
    }
  }
  init();
})();
