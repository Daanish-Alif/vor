"use strict";
// VÖR settings: GET/POST /api/settings change the server's config file; restart applies them.
const $ = s => document.querySelector(s);
let apiKey = (() => { try { return localStorage.getItem("vor.key") || ""; } catch { return ""; } })();
let S = null;
const headers = () => ({ "Content-Type": "application/json", ...(apiKey ? { Authorization: `Bearer ${apiKey}` } : {}) });
const show = (id, text) => { const e = $(id); e.textContent = text || ""; e.hidden = !text; };

async function call(method, path, body) {
  const r = await fetch(path, { method, headers: headers(), body: body ? JSON.stringify(body) : undefined });
  let j = {}; try { j = await r.json(); } catch { }
  if (r.status === 401) {
    const k = prompt("This server asks for its API key:");
    if (k) { apiKey = k.trim(); try { localStorage.setItem("vor.key", apiKey); } catch { } return call(method, path, body); }
  }
  if (!r.ok) throw new Error((j.error && j.error.message) || `HTTP ${r.status}`);
  return j;
}

function fill(s) {
  S = s;
  $("#where").textContent = s.config ? `Saved to ${s.config}. Changes take effect when VÖR restarts.` : "";
  show("#ro", s.read_only ? `Read only: ${s.read_only}.` : "");
  const box = $("#profiles"); box.textContent = "";
  for (const p of s.profiles) {
    const l = document.createElement("label"); l.className = "choice";
    const i = document.createElement("input"); i.type = "radio"; i.name = "profile"; i.value = p.variant; i.checked = p.variant === s.profile;
    const t = document.createElement("span");
    t.innerHTML = `<b></b> <span class="tag"></span><br><span class="dim small"></span>`;
    t.querySelector("b").textContent = p.variant;
    t.querySelector(".tag").textContent = p.status;
    t.querySelector(".tag").dataset.status = p.status;
    t.querySelector(".dim").textContent = `${p.hardware}${p.hardware ? ". " : ""}${p.note}`;
    l.append(i, t); box.append(l);
  }
  const ctx = $("#ctx"); ctx.textContent = "";
  const prof = s.profiles.find(p => p.variant === s.profile);
  const o0 = document.createElement("option"); o0.value = "";
  o0.textContent = `The profile's own (${prof ? Math.round(prof.max_context / 1024) + "K" : "?"})`; ctx.append(o0);
  for (const c of s.contexts) { const o = document.createElement("option"); o.value = c; o.textContent = `${Math.round(c / 1024)}K tokens`; ctx.append(o); }
  ctx.value = s.max_context || "";
  const ram = $("#ram"); ram.value = s.ram_budget_gib ?? "";
  ram.placeholder = prof && prof.ram_budget_gib != null ? `${prof.ram_budget_gib} (profile)` : "auto (profile)";
  $("#effort").value = s.reasoning_effort || "";
  $("#temp").value = s.temperature ?? "";
  $("#network").checked = !!s.network;
  $("#key").value = ""; $("#nokey").checked = false;
  $("#keystate").textContent = s.api_key_file ? "The API key comes from a file named in the config; change it there."
    : s.api_key ? "An API key is set. Type a new one to replace it, or tick No API key to remove it." : "No API key is set.";
  $("#key").disabled = $("#nokey").disabled = !!s.api_key_file;
  for (const e of document.querySelectorAll("#form input, #form select, #form button")) if (s.read_only) e.disabled = true;
}

function change() {
  const c = {};
  const p = document.querySelector("input[name=profile]:checked");
  if (p && p.value !== S.profile) c.profile = p.value;
  const ctx = $("#ctx").value === "" ? null : +$("#ctx").value;
  if (ctx !== (S.max_context ?? null)) c.max_context = ctx;
  const ram = $("#ram").value === "" ? null : +$("#ram").value;
  if (ram !== (S.ram_budget_gib ?? null)) c.ram_budget_gib = ram;
  const eff = $("#effort").value || null;
  if (eff !== (S.reasoning_effort ?? null)) c.reasoning_effort = eff;
  const t = $("#temp").value === "" ? null : +$("#temp").value;
  if (t !== (S.temperature ?? null)) c.temperature = t;
  if (!S.api_key_file) {
    if ($("#nokey").checked) { if (S.api_key) c.api_key = null; }
    else if ($("#key").value.trim()) c.api_key = $("#key").value.trim();
  }
  if ($("#network").checked !== !!S.network) c.network = $("#network").checked;
  return c;
}

async function save() {
  show("#err", "");
  const c = change();
  if (!Object.keys(c).length) { $("#saved").textContent = "Nothing changed."; return false; }
  try {
    const s = await call("POST", "api/settings", c);
    if ("api_key" in c) { apiKey = c.api_key || ""; try { localStorage.setItem("vor.key", apiKey); } catch { } }
    fill(s); $("#saved").textContent = "Saved. Restart VÖR for the changes to take effect."; return true;
  } catch (e) { show("#err", e.message); return false; }
}

async function restart() {
  if (Object.keys(change()).length && !(await save())) return;
  if (!confirm("Restart VÖR now? A running answer is cut off, and the model loads again (a minute or more).")) return;
  try { await call("POST", "api/settings/restart", {}); } catch (e) { show("#err", e.message); return; }
  $("#saved").textContent = "Restarting…";
  const t0 = Date.now();
  await new Promise(r => setTimeout(r, 3000));
  for (;;) {
    try {
      const h = await (await fetch("health", { cache: "no-store" })).json();
      if (h.loaded === true && !h.loading) { $("#saved").textContent = `VÖR is running with the new settings (${Math.round((Date.now() - t0) / 1000)} s).`; break; }
      $("#saved").textContent = `Loading the model${h.percent != null ? ` ${Math.round(h.percent)}%` : ""}…`;
    } catch { $("#saved").textContent = "Restarting…"; }
    if (Date.now() - t0 > 30 * 60e3) { show("#err", "VÖR did not come back within 30 minutes; check the window it runs in."); break; }
    await new Promise(r => setTimeout(r, 2000));
  }
  call("GET", "api/settings").then(fill).catch(() => { });
}

// --- Devices and apps ---
let devicesData = null;
let devicesCountdown = null;

function relativeTime(when) {
  if (!when) return "never";
  const epoch = typeof when === "string" ? Date.parse(when) / 1000 : when;   // the server sends ISO 8601
  const diff = Math.floor(Date.now() / 1000) - epoch;
  if (diff < 60) return "just now";
  if (diff < 3600) return `${Math.floor(diff / 60)} min ago`;
  if (diff < 86400) return `${Math.floor(diff / 3600)} hr ago`;
  return `${Math.floor(diff / 86400)} d ago`;
}

function formatFingerprint(fp) {
  const hex = fp.replace("sha256:", "");
  return hex.slice(0, 16).match(/.{4}/g).join(":");
}

function renderDevices(data) {
  devicesData = data;
  const section = $("#devices-section");
  section.hidden = false;

  $("#devices-https-note").hidden = !!data.https;

  if (data.fingerprint) {
    $("#devices-fingerprint").hidden = false;
    $("#devices-fp").textContent = formatFingerprint(data.fingerprint);
  } else {
    $("#devices-fingerprint").hidden = true;
  }

  const list = $("#devices-list");
  list.textContent = "";
  if (data.devices.length) {
    const table = document.createElement("table");
    table.style.width = "100%";
    const thead = document.createElement("thead");
    thead.innerHTML = "<tr><th>Name</th><th>Type</th><th>Last used</th><th></th></tr>";
    table.append(thead);
    const tbody = document.createElement("tbody");
    for (const d of data.devices) {
      const tr = document.createElement("tr");
      const tdName = document.createElement("td"); tdName.textContent = d.name;
      const tdKind = document.createElement("td"); tdKind.textContent = d.kind === "device" ? "computer" : "app";
      const tdSeen = document.createElement("td"); tdSeen.textContent = relativeTime(d.last_seen);
      const tdBtn = document.createElement("td");
      const btn = document.createElement("button");
      btn.type = "button"; btn.className = "btn"; btn.textContent = "Remove";
      btn.onclick = async () => {
        if (!confirm(`Remove ${d.name}? It loses access at once.`)) return;
        try { await call("POST", "api/devices/remove", { id: d.id }); } catch (e) { show("#err", e.message); }
        loadDevices();
      };
      tdBtn.append(btn);
      tr.append(tdName, tdKind, tdSeen, tdBtn);
      tbody.append(tr);
    }
    table.append(tbody);
    list.append(table);
  }
}

async function loadDevices() {
  try {
    const r = await fetch("api/devices", { headers: headers() });
    if (r.status === 404) { $("#devices-section").hidden = true; return; }
    if (!r.ok) return;
    const data = await r.json();
    renderDevices(data);
  } catch { }
}

function startCountdown(expires) {
  if (devicesCountdown) clearInterval(devicesCountdown);
  const timerEl = $("#devices-code-timer");
  function tick() {
    const left = Math.max(0, expires - Math.floor(Date.now() / 1000));
    if (left <= 0) {
      timerEl.textContent = "expired";
      clearInterval(devicesCountdown);
      devicesCountdown = null;
      return;
    }
    const m = Math.floor(left / 60);
    const s = left % 60;
    timerEl.textContent = `${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}`;
  }
  tick();
  devicesCountdown = setInterval(tick, 1000);
}

$("#devices-add-device").onclick = async () => {
  show("#err", "");
  try {
    const res = await call("POST", "api/devices/code", {});
    $("#devices-code").hidden = false;
    $("#devices-app-key").hidden = true;
    $("#devices-code-display").textContent = res.code;
    $("#devices-code-info").textContent = "Valid for 10 minutes, once. On the other computer run the VÖR installer, choose Client only, and type this code.";
    startCountdown(res.expires);
  } catch (e) { show("#err", e.message); }
};

$("#devices-add-app").onclick = async () => {
  show("#err", "");
  const name = prompt("App name:", "App");
  if (!name) return;
  try {
    const res = await call("POST", "api/devices/app", { name });
    $("#devices-code").hidden = true;
    $("#devices-app-key").hidden = false;
    $("#devices-app-key-value").value = res.key;
    const base = `${location.protocol}//${location.hostname}:${location.port || (location.protocol === "https:" ? 443 : 80)}/v1`;
    $("#devices-app-key-info").textContent = `Shown once. In the app use base URL ${base} (or http://127.0.0.1:18094/v1 through the VÖR client link) and this key.`;
    loadDevices();
  } catch (e) { show("#err", e.message); }
};

$("#devices-app-key-copy").onclick = () => {
  navigator.clipboard.writeText($("#devices-app-key-value").value);
};

$("#form").onsubmit = e => { e.preventDefault(); save(); };
$("#restart").onclick = restart;
$("#nokey").onchange = () => { if ($("#nokey").checked) { $("#key").value = ""; $("#network").checked = false; } };
call("GET", "api/settings").then(fill).catch(e => show("#err", e.message));
loadDevices();
