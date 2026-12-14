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

$("#form").onsubmit = e => { e.preventDefault(); save(); };
$("#restart").onclick = restart;
$("#nokey").onchange = () => { if ($("#nokey").checked) { $("#key").value = ""; $("#network").checked = false; } };
call("GET", "api/settings").then(fill).catch(e => show("#err", e.message));
