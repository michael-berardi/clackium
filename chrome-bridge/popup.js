const $ = (id) => document.getElementById(id);
const send = (type) => chrome.runtime.sendMessage({ type });

async function refresh() {
  const res = await send("status");
  $("state").textContent = res?.connected ? "Connected" : "Not connected";
  $("note").title = res?.error || "";
  if (!res?.connected && res?.error) $("note").textContent = res.error;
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
    $("note").textContent = res?.ok ? `Sent ${res.sent} cookies` : res?.error || "Sync failed";
    setTimeout(refresh, 800);
  });
  await refresh();
  setInterval(refresh, 2000);
}

init();
