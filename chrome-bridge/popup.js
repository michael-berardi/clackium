const $ = (id) => document.getElementById(id);
const send = (type) => chrome.runtime.sendMessage({ type });

// Chrome's wording for a missing host manifest and for one that names another extension.
function help(error) {
  if (/host not found/i.test(error)) return "Host not installed. In a terminal run: clackium bridge install-host";
  if (/forbidden/i.test(error)) return "Host is registered for another extension. Run: clackium bridge install-host";
  return error;
}

async function refresh() {
  const res = await send("status");
  const state = $("state");
  state.textContent = res?.connected ? "Connected" : "Not connected";
  state.dataset.on = String(!!res?.connected);
  // Only rewrite the hint when it changes, so screen readers hear it once and sync results stay visible.
  const hint = res?.connected ? "" : help(res?.error || "");
  if ($("hint").textContent !== hint) $("hint").textContent = hint;
  const { synced } = await chrome.storage.local.get({ synced: 0 });
  $("count").textContent = synced;
}

async function save() {
  await chrome.storage.local.set({ live: $("live").checked, domain: $("domain").value.trim() });
  await send("settingsChanged");
}

async function init() {
  const { live, domain } = await chrome.storage.local.get({ live: false, domain: "" });
  $("live").checked = live;
  $("domain").value = domain;
  $("id").textContent = chrome.runtime.id;
  $("live").addEventListener("change", save);
  $("domain").addEventListener("change", save);
  $("sync").addEventListener("click", async () => {
    await save();
    const res = await send("syncNow");
    $("note").textContent = res?.ok ? `Sent ${res.sent} cookies` : help(res?.error || "Sync failed");
    setTimeout(refresh, 800);
  });
  await refresh();
  setInterval(refresh, 2000);
}

init();
