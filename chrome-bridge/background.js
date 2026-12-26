// Clackium Bridge: talks only to the local native messaging host. No network requests.
const HOST = "com.clackium.bridge";
const SAME_SITE_OUT = { strict: "Strict", lax: "Lax", no_restriction: "None", unspecified: "" };
const SAME_SITE_IN = { strict: "strict", lax: "lax", none: "no_restriction", no_restriction: "no_restriction" };

let port = null;
let connected = false;
let lastError = "";
let pending = [];
let flushTimer = null;
let pongWaiters = [];
let initialSynced = false;
const SET_BATCH = 25;
const SNAPSHOT_BATCH = 400;
const PONG_WAIT_MS = 600;

function settlePong() {
  for (const done of pongWaiters.splice(0)) done();
}

// Resolves on the host's pong, on disconnect, or after PONG_WAIT_MS.
const waitForPong = () =>
  new Promise((resolve) => {
    pongWaiters.push(resolve);
    setTimeout(resolve, PONG_WAIT_MS);
  });

// Bi-directional live sync is on by default once installed; toggleable anytime in the popup.
const settings = () => chrome.storage.local.get({ live: true, domain: "", synced: 0 });

function domainIn(domain, list) {
  const d = domain.replace(/^\./, "").toLowerCase();
  const parts = list.split(",").map((p) => p.trim().replace(/^\./, "").toLowerCase()).filter(Boolean);
  return parts.length === 0 || parts.some((p) => d === p || d.endsWith("." + p));
}

const toWire = (c) => ({
  name: c.name,
  value: c.value,
  domain: c.domain,
  path: c.path,
  expires: c.session ? 0 : Math.floor(c.expirationDate || 0),
  secure: c.secure,
  http_only: c.httpOnly,
  same_site: SAME_SITE_OUT[c.sameSite] || "",
});

const cookieUrl = (c) => (c.secure ? "https://" : "http://") + c.domain.replace(/^\./, "") + (c.path || "/");

function toChrome(c) {
  const isHostPrefix = String(c.name || "").startsWith("__Host-");
  const secure = !!c.secure || isHostPrefix || String(c.name || "").startsWith("__Secure-");
  const d = {
    url: (secure ? "https://" : "http://") + c.domain.replace(/^\./, "") + (isHostPrefix ? "/" : (c.path || "/")),
    name: c.name,
    value: c.value,
    path: isHostPrefix ? "/" : (c.path || "/"),
    secure,
    httpOnly: !!c.http_only,
  };
  // A leading dot marks a domain cookie; without one (or for __Host- cookies) it stays bound to its host.
  if (!isHostPrefix && c.domain.startsWith(".")) d.domain = c.domain;
  if (c.expires > 0) d.expirationDate = c.expires;
  const ss = SAME_SITE_IN[String(c.same_site || "").toLowerCase()];
  if (ss && (ss !== "no_restriction" || secure)) d.sameSite = ss;
  return d;
}

async function addSynced(n) {
  if (!n) return;
  const { synced } = await settings();
  await chrome.storage.local.set({ synced: synced + n });
}

async function getAll(domain) {
  const all = await chrome.cookies.getAll({});
  return all.filter((c) => domainIn(c.domain, domain)).map(toWire);
}

async function run(msg) {
  switch (msg.op) {
    case "ping":
      return { pong: true };
    case "cookies.getAll":
      return { cookies: await getAll(msg.domain || "") };
    case "cookies.set": {
      let count = 0;
      let failed = 0;
      const list = msg.cookies || [];
      const setOne = async (c) => {
        try {
          return !!(await chrome.cookies.set(toChrome(c)));
        } catch {
          return false;
        }
      };
      for (let i = 0; i < list.length; i += SET_BATCH) {
        for (const ok of await Promise.all(list.slice(i, i + SET_BATCH).map(setOne))) {
          if (ok) count++;
          else failed++;
        }
      }
      await addSynced(count);
      return { count, failed };
    }
    case "cookies.remove": {
      let count = 0;
      for (const c of msg.cookies || []) {
        if (await chrome.cookies.remove({ url: cookieUrl(c), name: c.name })) count++;
      }
      return { count };
    }
    default:
      throw new Error("unknown operation " + msg.op);
  }
}

async function onMessage(msg) {
  if (msg.event === "pong") {
    connected = true;
    lastError = "";
    settlePong();
    if (!initialSynced) {
      initialSynced = true;
      const { live } = await settings();
      if (live) syncNow().catch(() => {});
    }
  } else if (msg.event === "changesSaved" || msg.event === "snapshotSaved") {
    await addSynced(msg.count || 0);
  } else if (typeof msg.op === "string") {
    let reply;
    try {
      reply = { id: msg.id, ok: true, ...(await run(msg)) };
    } catch (e) {
      reply = { id: msg.id, ok: false, error: String((e && e.message) || e) };
    }
    // id 0 is a live push that expects no answer.
    if (msg.id > 0 && port) port.postMessage(reply);
  }
}

async function hello() {
  const { live, domain } = await settings();
  if (port) port.postMessage({ event: "hello", live, domain });
}

function connect() {
  if (port) {
    try {
      port.postMessage({ op: "ping" });
      return;
    } catch {
      port = null;
      connected = false;
    }
  }
  let opened;
  try {
    opened = chrome.runtime.connectNative(HOST);
    opened.onMessage.addListener(onMessage);
    opened.onDisconnect.addListener(() => {
      const reason = chrome.runtime.lastError?.message || "native host disconnected";
      // A late event of an earlier port must not drop the current one.
      if (port !== opened) return;
      lastError = reason;
      connected = false;
      port = null;
      initialSynced = false;
      settlePong();
    });
    port = opened;
    opened.postMessage({ op: "ping" });
  } catch (e) {
    lastError = String(e.message || e);
    connected = false;
    port = null;
    return;
  }
  hello();
}

function flush() {
  flushTimer = null;
  const changes = pending;
  pending = [];
  if (port && changes.length) port.postMessage({ event: "cookiesChanged", changes });
}

chrome.cookies.onChanged.addListener(async ({ removed, cookie, cause }) => {
  // An overwrite is reported as a removal followed by the new value; only the new value matters.
  if (removed && cause === "overwrite") return;
  const { live, domain } = await settings();
  if (!live || !domainIn(cookie.domain, domain)) return;
  connect();
  pending.push({ removed, cause, cookie: toWire(cookie) });
  if (pending.length >= 200) flush();
  else if (!flushTimer) flushTimer = setTimeout(flush, 500);
});

async function syncNow() {
  connect();
  if (port && !connected) await waitForPong();
  if (!port || !connected) return { ok: false, error: lastError || "not connected" };
  const { domain } = await settings();
  const cookies = await getAll(domain);
  for (let i = 0; i < cookies.length; i += SNAPSHOT_BATCH) {
    if (!port) return { ok: false, error: lastError || "disconnected during sync" };
    port.postMessage({ event: "snapshot", cookies: cookies.slice(i, i + SNAPSHOT_BATCH) });
  }
  return { ok: true, sent: cookies.length };
}

chrome.runtime.onMessage.addListener((msg, sender, respond) => {
  if (sender.id !== chrome.runtime.id) return false;
  (async () => {
    if (msg.type === "syncNow") {
      respond(await syncNow());
    } else if (msg.type === "settingsChanged") {
      connect();
      await hello();
      respond({ ok: true });
    } else {
      connect();
      if (port && !connected) await waitForPong();
      respond({ ok: true, connected, error: lastError });
    }
  })().catch((e) => respond({ ok: false, error: String(e.message || e) }));
  return true;
});

// Creating it again on every worker start would keep pushing the next retry back.
chrome.alarms.get("reconnect").then((alarm) => {
  if (!alarm) chrome.alarms.create("reconnect", { periodInMinutes: 1 });
});
chrome.alarms.onAlarm.addListener(connect);
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(() => {
  initialSynced = false;
  connect();
});
connect();
