"use strict";
// VÖR chat: streams /v1/chat/completions; chats are kept in this browser's localStorage only.
const $ = s => document.querySelector(s);
const store = {
  get(k, d) { try { const v = localStorage.getItem(k); return v === null ? d : JSON.parse(v); } catch { return d; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch { /* full or blocked: the chat still works */ } },
};
let apiKey = (() => { try { return localStorage.getItem("vor.key") || ""; } catch { return ""; } })();
let chats = store.get("vor.chats", []);
let current = store.get("vor.chat.current", null);
let maxContext = 0, modelName = "vor", busy = null;

// ---------------------------------------------------------------------------------------------- markdown (safe)
const esc = s => s.replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
function inline(s) {
  s = esc(s);
  const codes = [];
  s = s.replace(/`([^`\n]+)`/g, (_, c) => `\u0000${codes.push(c) - 1}\u0000`);
  s = s.replace(/\*\*([^*\n]+)\*\*/g, "<strong>$1</strong>").replace(/(^|[^*])\*([^*\n]+)\*/g, "$1<em>$2</em>");
  s = s.replace(/\[([^\]\n]+)\]\((https?:\/\/[^\s)]+)\)/g, '<a href="$2" target="_blank" rel="noopener noreferrer">$1</a>');
  return s.replace(/\u0000(\d+)\u0000/g, (_, i) => `<code>${codes[+i]}</code>`);
}
function markdown(src) {
  const out = [], lines = src.replace(/\r/g, "").split("\n");
  let i = 0, para = [], list = null;
  const flushPara = () => { if (para.length) out.push(`<p>${inline(para.join("\n")).replace(/\n/g, "<br>")}</p>`); para = []; };
  const flushList = () => { if (list) out.push(`<${list.tag}>${list.items.map(x => `<li>${inline(x)}</li>`).join("")}</${list.tag}>`); list = null; };
  while (i < lines.length) {
    const l = lines[i];
    const fence = l.match(/^\s*```\s*([\w+#.-]*)/);
    if (fence) {
      flushPara(); flushList();
      const code = []; i++;
      while (i < lines.length && !/^\s*```\s*$/.test(lines[i])) code.push(lines[i++]);
      i++;
      out.push(`<div class="code"><div class="code-h"><span>${esc(fence[1] || "code")}</span><button type="button" class="copy">Copy</button></div><pre><code>${esc(code.join("\n"))}</code></pre></div>`);
      continue;
    }
    const h = l.match(/^(#{1,4})\s+(.*)/);
    const li = l.match(/^\s*(?:[-*]|(\d+)[.)])\s+(.*)/);
    if (h) { flushPara(); flushList(); out.push(`<h${h[1].length + 2}>${inline(h[2])}</h${h[1].length + 2}>`); }
    else if (li) {
      flushPara();
      const tag = li[1] ? "ol" : "ul";
      if (!list || list.tag !== tag) { flushList(); list = { tag, items: [] }; }
      list.items.push(li[2]);
    } else if (!l.trim()) { flushPara(); flushList(); }
    else { flushList(); para.push(l); }
    i++;
  }
  flushPara(); flushList();
  return out.join("");
}

// ---------------------------------------------------------------------------------------------- chats
const chat = () => chats.find(c => c.id === current);
function save() { store.set("vor.chats", chats); store.set("vor.chat.current", current); }
function newChat() {
  const c = { id: Date.now().toString(36) + Math.random().toString(36).slice(2, 6), title: "New chat", messages: [], tokens: 0 };
  chats.unshift(c); current = c.id; save(); render();
}
function renderList() {
  const ul = $("#chats"); ul.textContent = "";
  for (const c of chats) {
    const li = document.createElement("li");
    li.className = c.id === current ? "on" : "";
    const b = document.createElement("button"); b.type = "button"; b.className = "pick"; b.textContent = c.title;
    b.onclick = () => { if (busy) return; current = c.id; save(); render(); };
    const x = document.createElement("button"); x.type = "button"; x.className = "del"; x.title = "Delete this chat"; x.textContent = "×";
    x.onclick = () => {
      if (busy && c.id === current) return;
      chats = chats.filter(y => y.id !== c.id);
      if (current === c.id) current = chats[0] ? chats[0].id : null;
      save(); render();
    };
    li.append(b, x); ul.append(li);
  }
}
function bubble(m) {
  const d = document.createElement("div"); d.className = `msg ${m.role}`;
  if (m.role === "assistant" && m.reasoning) {
    const t = document.createElement("details"); t.className = "think";
    const s = document.createElement("summary"); s.textContent = "Thinking";
    const p = document.createElement("div"); p.className = "think-t"; p.textContent = m.reasoning;
    t.append(s, p); d.append(t);
  }
  const body = document.createElement("div"); body.className = "body";
  if (m.role === "assistant") body.innerHTML = markdown(m.content || ""); else body.textContent = m.content;
  d.append(body);
  if (m.note) { const n = document.createElement("div"); n.className = "note"; n.textContent = m.note; d.append(n); }
  return d;
}
function renderLog() {
  const log = $("#talk-log"), c = chat();
  log.querySelectorAll(".msg").forEach(e => e.remove());
  $("#empty").hidden = !!(c && c.messages.length);
  if (c) for (const m of c.messages) log.append(bubble(m));
  log.scrollTop = log.scrollHeight;
  meter(c ? c.tokens : 0);
}
function render() { if (!chat()) { if (chats.length) current = chats[0].id; else return newChat(); } renderList(); renderLog(); }
function meter(used) {
  const pct = maxContext ? Math.min(100, used / maxContext * 100) : 0;
  $("#meter-fill").style.width = `${pct}%`;
  $("#meter-t").textContent = maxContext ? `${(used / 1000).toFixed(1)}K / ${Math.round(maxContext / 1024)}K` : "";
}

// ---------------------------------------------------------------------------------------------- sending
const headers = () => ({ "Content-Type": "application/json", ...(apiKey ? { Authorization: `Bearer ${apiKey}` } : {}) });
function askKey() {
  return new Promise(res => { const d = $("#keydlg"); d.onclose = () => { apiKey = $("#key").value.trim(); try { localStorage.setItem("vor.key", apiKey); } catch { } res(); }; d.showModal(); });
}
async function send(text) {
  const c = chat();
  c.messages.push({ role: "user", content: text });
  if (c.title === "New chat") c.title = text.replace(/\s+/g, " ").slice(0, 48);
  const m = { role: "assistant", content: "", reasoning: "" };
  c.messages.push(m); save(); renderList(); renderLog();
  const el = $("#talk-log").lastElementChild, body = el.querySelector(".body");
  let think = null;
  const sys = $("#system").value.trim();
  const req = { model: modelName, stream: true, stream_options: { include_usage: true },
    messages: [...(sys ? [{ role: "system", content: sys }] : []), ...c.messages.slice(0, -1).map(x => ({ role: x.role, content: x.content }))],
    max_tokens: Math.max(16, +$("#maxtok").value || 4096) };
  if ($("#think").value) req.reasoning_effort = $("#think").value;
  if ($("#temp").value !== "") req.temperature = +$("#temp").value;
  busy = new AbortController();
  $("#send").hidden = true; $("#stop").hidden = false; $("#status").textContent = "reading the prompt…";
  const t0 = performance.now(); let first = 0, n = 0;
  try {
    let r = await fetch("v1/chat/completions", { method: "POST", headers: headers(), body: JSON.stringify(req), signal: busy.signal });
    if (r.status === 401) { await askKey(); r = await fetch("v1/chat/completions", { method: "POST", headers: headers(), body: JSON.stringify(req), signal: busy.signal }); }
    if (!r.ok) { let msg = `HTTP ${r.status}`; try { msg = (await r.json()).error.message || msg; } catch { } throw new Error(msg); }
    const reader = r.body.getReader(), dec = new TextDecoder();
    let buf = "", paint = 0;
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      buf += dec.decode(value, { stream: true });
      let k;
      while ((k = buf.indexOf("\n\n")) >= 0) {
        const block = buf.slice(0, k); buf = buf.slice(k + 2);
        for (const line of block.split("\n")) {
          if (!line.startsWith("data: ")) continue;
          const data = line.slice(6).trim();
          if (data === "[DONE]") continue;
          let j; try { j = JSON.parse(data); } catch { continue; }
          if (j.error) throw new Error(j.error.message || "error");
          if (j.usage) { c.tokens = (j.usage.prompt_tokens || 0) + (j.usage.completion_tokens || 0); meter(c.tokens); }
          const d = j.choices && j.choices[0] && j.choices[0].delta;
          if (!d) continue;
          if (d.reasoning_content) {
            if (!think) { think = document.createElement("details"); think.className = "think"; think.open = true;
              think.innerHTML = '<summary>Thinking</summary><div class="think-t"></div>'; el.insertBefore(think, body); }
            m.reasoning += d.reasoning_content; think.lastChild.textContent = m.reasoning;
          }
          if (d.content) { if (think && think.open) think.open = false; m.content += d.content; }
          if (d.content || d.reasoning_content) {
            n++; if (!first) first = performance.now();
            $("#status").textContent = `${(n / Math.max(.001, (performance.now() - first) / 1000)).toFixed(1)} tok/s`;
          }
        }
      }
      const now = performance.now();
      if (now - paint > 60) { body.innerHTML = markdown(m.content); paint = now; const log = $("#talk-log"); if (log.scrollHeight - log.scrollTop - log.clientHeight < 160) log.scrollTop = log.scrollHeight; }
    }
    $("#status").textContent = first ? `${((first - t0) / 1000).toFixed(1)} s to the first token · ${n} tokens` : "";
  } catch (e) {
    if (e.name === "AbortError") m.note = "stopped";
    else { m.note = `error: ${e.message}`; $("#status").textContent = ""; }
  } finally {
    body.innerHTML = markdown(m.content);
    if (m.note) { const nn = document.createElement("div"); nn.className = "note"; nn.textContent = m.note; el.append(nn); }
    busy = null; $("#send").hidden = false; $("#stop").hidden = true; save();
  }
}

// ---------------------------------------------------------------------------------------------- wiring
$("#form").onsubmit = e => {
  e.preventDefault();
  const t = $("#input").value.trim();
  if (!t || busy) return;
  $("#input").value = ""; send(t);
};
$("#input").onkeydown = e => { if (e.key === "Enter" && !e.shiftKey && !e.isComposing) { e.preventDefault(); $("#form").requestSubmit(); } };
$("#stop").onclick = () => busy && busy.abort();
$("#new").onclick = () => { if (!busy) newChat(); };
$("#talk-log").addEventListener("click", e => {
  const b = e.target.closest(".copy"); if (!b) return;
  navigator.clipboard.writeText(b.closest(".code").querySelector("code").textContent).then(() => { b.textContent = "Copied"; setTimeout(() => b.textContent = "Copy", 1200); });
});
for (const [id, k] of [["#system", "vor.chat.system"], ["#think", "vor.chat.think"], ["#temp", "vor.chat.temp"], ["#maxtok", "vor.chat.maxtok"]]) {
  const v = store.get(k, null); if (v !== null) $(id).value = v;
  $(id).addEventListener("change", () => store.set(k, $(id).value));
}
fetch("health").then(r => r.json()).then(h => {
  maxContext = h.max_context || 0; modelName = h.model || "vor";
  $("#model-name").textContent = modelName; render();
}).catch(() => render());
render();
