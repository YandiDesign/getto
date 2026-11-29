// Popup Getto: kirim tab, daftar media, tempel manual, pengaturan, status, salin ID.
const toastEl = document.getElementById("toast");
let toastTimer = null;
let gettoEnabled = true;

function toast(msg, kind) {
  toastEl.textContent = msg;
  toastEl.className = "show" + (kind ? " " + kind : "");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { toastEl.className = ""; }, 3500);
}

function guardEnabled() {
  if (!gettoEnabled) {
    toast("Getto nonaktif — nyalakan dulu untuk mengirim.", "err");
    return false;
  }
  return true;
}

// ---------- profil browser asli (client hint dari konteks popup) ----------
// Worker MV3 tidak bisa diandalkan memiliki navigator.userAgentData.
function browserProfile() {
  const nav = navigator;
  const uad = nav.userAgentData;
  const hints = {};
  if (uad && uad.brands && uad.brands.length) {
    hints["Sec-CH-UA"] = uad.brands.map((b) => `"${b.brand}";v="${b.version}"`).join(", ");
    hints["Sec-CH-UA-Mobile"] = uad.mobile ? "?1" : "?0";
    if (uad.platform) hints["Sec-CH-UA-Platform"] = `"${uad.platform}"`;
  }
  return {
    userAgent: nav.userAgent || "",
    accept: "*/*",
    acceptLanguage: (nav.languages && nav.languages.length ? nav.languages : [nav.language || "en"]).slice(0, 3).join(","),
    hints
  };
}

const currentProfile = browserProfile();
chrome.runtime.sendMessage({ type: "save-profile", profile: currentProfile }, () => void chrome.runtime.lastError);

function reportSend(r) {
  if (chrome.runtime.lastError) { toast("Gagal: " + chrome.runtime.lastError.message, "err"); return; }
  if (r && r.fallback) {
    toast(r.warning || "Terkirim via getto:// — cookie & UA tidak ikut. Perbaiki koneksi native.", "err");
    return;
  }
  const extra = [];
  if (r && r.cookiesSent) extra.push("+ cookies ✓");
  if (r && r.hintsSent > 0) extra.push("+ " + r.hintsSent + " client hint ✓");
  toast(r && r.ok
    ? "Terkirim ke Getto ✓" + (extra.length ? " " + extra.join(" ") : "")
    : "Gagal: " + ((r && (r.message || r.error)) || "?"), r && r.ok ? "ok" : "err");
}

// ---------- master switch ----------
const enabledChk = document.getElementById("enabledChk");
chrome.storage.sync.get({ gettoEnabled: true }, (cfg) => {
  gettoEnabled = cfg.gettoEnabled !== false;
  enabledChk.checked = gettoEnabled;
});
enabledChk.onchange = () => {
  gettoEnabled = enabledChk.checked;
  chrome.storage.sync.set({ gettoEnabled }, () => {
    toast(gettoEnabled ? "Getto aktif ✓" : "Getto nonaktif — Chrome download manual", "ok");
  });
};

// ---------- kirim tab aktif ----------
document.getElementById("sendTabBtn").onclick = () => {
  if (!guardEnabled()) return;
  chrome.runtime.sendMessage({ type: "send-tab", profile: currentProfile }, reportSend);
};

// ---------- status koneksi nyata ----------
const statusCard = document.getElementById("statusCard");
const statusIcon = document.getElementById("statusIcon");
const statusTitle = document.getElementById("statusTitle");
const statusDetail = document.getElementById("statusDetail");

function renderStatus(r) {
  statusCard.classList.remove("ok", "bad");
  statusIcon.classList.remove("ok", "bad");
  if (r && r.ok) {
    statusCard.classList.add("ok");
    statusIcon.classList.add("ok");
    statusIcon.textContent = "●";
    statusTitle.textContent = "Terhubung ke Getto ✓";
    statusDetail.textContent = "v" + (r.version || "?") + " • " + (r.transport || "native");
  } else {
    statusCard.classList.add("bad");
    statusIcon.classList.add("bad");
    statusIcon.textContent = "○";
    statusTitle.textContent = "Belum terhubung ke Getto";
    statusDetail.textContent = (r && r.error) || "Native host tidak merespon — kirim via getto:// (tanpa cookie/UA).";
  }
}

chrome.runtime.sendMessage({ type: "ping-host" }, (r) => {
  if (chrome.runtime.lastError || !r) {
    renderStatus({ ok: false, error: "Status tidak tersedia: " + ((chrome.runtime.lastError || {}).message || "?") });
    return;
  }
  renderStatus(r);
  if (!r.ok) toast("Getto belum terhubung — pengiriman lewat cadangan.", "err");
});

// Ringkasan antrean + badge toolbar.
const queueStat = document.getElementById("queueStat");
chrome.runtime.sendMessage({ type: "status" }, (r) => {
  if (chrome.runtime.lastError || !r || !r.ok) { queueStat.textContent = ""; return; }
  queueStat.textContent = `Aktif ${r.active || 0} • Antre ${r.queued || 0} • Selesai ${r.completed || 0} • Riwayat ${r.history || 0}`;
  chrome.runtime.sendMessage({ type: "reset-badge" }, () => void chrome.runtime.lastError);
});

// Kirim semua link http(s) di halaman (maks 200, dedupe di background).
document.getElementById("sendAllBtn").onclick = () => {
  if (!guardEnabled()) return;
  toast("Mengirim semua link…", "");
  chrome.runtime.sendMessage({ type: "send-all", profile: currentProfile }, (r) => {
    if (chrome.runtime.lastError || !r) { toast("Gagal mengirim link", "err"); return; }
    if (!r.ok) { toast(r.message || "Tidak ada link", "err"); return; }
    toast(`Terkirim ${r.count || 1} link ke Getto ✓`, "ok");
  });
};

// ---------- daftar media ----------
function extOf(u) {
  try {
    const p = new URL(u).pathname.split("/").pop() || "";
    const m = p.match(/\.([a-z0-9]{2,5})$/i);
    return m ? m[1].toUpperCase() : "";
  } catch { return ""; }
}
function hostOf(u) {
  try { return new URL(u).hostname.replace(/^www\./, ""); } catch { return ""; }
}
function fileNameOf(u) {
  try {
    const p = decodeURIComponent(new URL(u).pathname.split("/").pop() || "");
    return p || u.slice(0, 48);
  } catch { return u.slice(0, 48); }
}

// Hanya skema aman untuk thumbnail: http/https dan data:image/*
function safePoster(raw) {
  if (!raw || typeof raw !== "string") return "";
  try {
    if (/^data:image\//i.test(raw)) return raw;
    const u = new URL(raw);
    if (u.protocol === "http:" || u.protocol === "https:") return raw;
  } catch {}
  return "";
}

function sendUrl(u) {
  if (!guardEnabled()) return;
  chrome.runtime.sendMessage({ type: "send-url", url: u, profile: currentProfile }, reportSend);
}

function renderMedia(list) {
  const box = document.getElementById("mediaList");
  document.getElementById("mediaCount").textContent = list.length;
  box.innerHTML = "";
  if (!list.length) {
    const d = document.createElement("div");
    d.className = "empty";
    d.textContent = "Tidak ada media terdeteksi di halaman ini.";
    box.appendChild(d);
    return;
  }
  list.slice(0, 10).forEach((item, i) => {
    const u = typeof item === "string" ? item : item.url;
    const poster = safePoster((item && item.poster) || "");
    const kind = (item && item.kind) || (/(\.mp4|\.webm|\.mov|\.mkv|\.m3u8)($|[?#])/i.test(u) ? "video" : "file");
    const row = document.createElement("div");
    row.className = "mrow";
    const tw = document.createElement("div");
    tw.className = "thumbwrap";
    if (poster) {
      const img = document.createElement("img");
      img.className = "thumb";
      img.src = poster;
      img.onerror = () => { img.replaceWith(iconBox(kind)); };
      tw.appendChild(img);
    } else {
      tw.appendChild(iconBox(kind));
    }
    if (kind === "video") {
      const pb = document.createElement("span");
      pb.className = "playbadge";
      pb.textContent = "▶";
      tw.appendChild(pb);
    }
    const info = document.createElement("div");
    info.className = "minfo";
    const t = document.createElement("b");
    t.textContent = (item && item.title) || fileNameOf(u);
    t.title = u;
    const meta = document.createElement("span");
    const ext = extOf(u) || (kind === "video" ? "VIDEO" : "FILE");
    meta.textContent = ext + (hostOf(u) ? " • " + hostOf(u) : "");
    info.appendChild(t);
    info.appendChild(meta);
    const btn = document.createElement("button");
    btn.className = "btn " + (i === 0 ? "btn-primary" : "btn-outline");
    btn.innerHTML = "⬇ Unduh";
    btn.onclick = () => sendUrl(u);
    row.appendChild(tw);
    row.appendChild(info);
    row.appendChild(btn);
    box.appendChild(row);
  });
}

function iconBox(kind) {
  const d = document.createElement("div");
  d.className = "thumbicon";
  d.textContent = kind === "video" ? "🎬" : (kind === "image" ? "🖼" : "📄");
  return d;
}

chrome.tabs.query({ active: true, lastFocusedWindow: true }, (tabs) => {
  const id = tabs && tabs[0] && tabs[0].id;
  if (!id) { renderMedia([]); return; }
  chrome.tabs.sendMessage(id, { type: "list-media" }, (list) => {
    if (chrome.runtime.lastError || !list) { renderMedia([]); return; }
    renderMedia(list);
  });
});

// ---------- ciutkan daftar ----------
document.getElementById("collapseBtn").onclick = (e) => {
  const box = document.getElementById("mediaList");
  box.classList.toggle("hidden");
  e.currentTarget.textContent = box.classList.contains("hidden") ? "▸" : "▾";
};

// ---------- tempel manual ----------
document.getElementById("pasteBtn").onclick = () => {
  if (!guardEnabled()) return;
  chrome.runtime.sendMessage({ type: "open-sheet" }, (r) => {
    if (chrome.runtime.lastError || !r || !r.ok) {
      toast("Gagal membuka Getto", "err");
    } else if (r.fallback) {
      toast(r.warning || "Dibuka via getto:// — tanpa cookie/UA.", "err");
    } else {
      toast("Membuka Getto…", "ok");
    }
  });
};

// ---------- pengaturan (gear) ----------
const settingsCard = document.getElementById("settingsCard");
const takeoverChk = document.getElementById("takeoverChk");
const askChk = document.getElementById("askChk");
const rulesBox = document.getElementById("siteRules");
const hostInput = document.getElementById("siteHostInput");
const actionSel = document.getElementById("siteActionSel");

document.getElementById("gearBtn").onclick = () => {
  settingsCard.classList.toggle("open");
};

function renderRules(rules) {
  rulesBox.innerHTML = "";
  const hosts = Object.keys(rules).sort();
  if (!hosts.length) {
    const d = document.createElement("div");
    d.className = "empty";
    d.textContent = "Belum ada aturan situs.";
    rulesBox.appendChild(d);
    return;
  }
  hosts.forEach((host) => {
    const row = document.createElement("div");
    row.className = "rule";
    const h = document.createElement("span");
    h.className = "host";
    h.textContent = host;
    h.title = host;
    const tag = document.createElement("span");
    tag.className = "tag" + (rules[host] === "deny" ? " deny" : "");
    tag.textContent = rules[host] === "deny" ? "Chrome" : "Getto";
    const del = document.createElement("button");
    del.textContent = "✕";
    del.title = "Hapus aturan " + host;
    del.onclick = () => {
      const next = { ...rules };
      delete next[host];
      chrome.storage.sync.set({ siteRules: next }, () => renderRules(next));
    };
    row.appendChild(h);
    row.appendChild(tag);
    row.appendChild(del);
    rulesBox.appendChild(row);
  });
}

function loadSettings() {
  chrome.storage.sync.get({ takeover: true, askBeforeTakeover: false, siteRules: {} }, (cfg) => {
    takeoverChk.checked = cfg.takeover !== false;
    askChk.checked = !!cfg.askBeforeTakeover;
    renderRules(cfg.siteRules || {});
  });
}
loadSettings();

takeoverChk.onchange = () => {
  chrome.storage.sync.set({ takeover: takeoverChk.checked }, () => {
    toast(takeoverChk.checked ? "Pengambilalihan aktif ✓" : "Pengambilalihan mati", "ok");
  });
};
askChk.onchange = () => {
  chrome.storage.sync.set({ askBeforeTakeover: askChk.checked }, () => {
    toast(askChk.checked ? "Tanya dulu aktif ✓" : "Tanya dulu mati", "ok");
  });
};
document.getElementById("siteRuleAddBtn").onclick = () => {
  let host = hostInput.value.trim().toLowerCase();
  try { host = new URL(host.includes("://") ? host : "https://" + host).hostname.replace(/^www\./, ""); }
  catch { toast("Host tidak valid", "err"); return; }
  if (!host || !host.includes(".")) { toast("Host tidak valid", "err"); return; }
  chrome.storage.sync.get({ siteRules: {} }, (cfg) => {
    const rules = { ...(cfg.siteRules || {}), [host]: actionSel.value };
    chrome.storage.sync.set({ siteRules: rules }, () => {
      hostInput.value = "";
      renderRules(rules);
      toast("Aturan " + host + " tersimpan ✓", "ok");
    });
  });
};

// ---------- salin ID ekstensi (pin) ----------
document.getElementById("copyIdBtn").onclick = async () => {
  const id = chrome.runtime.id || "";
  try {
    await navigator.clipboard.writeText(id);
    toast("ID tersalin — tempel di Getto → Browser ✓", "ok");
  } catch {
    toast("ID: " + id, "");
  }
};

// ---------- log diagnosis ----------
const logCard = document.getElementById("logCard");
const logPre = document.getElementById("logPre");
document.getElementById("logBtn").onclick = () => {
  const open = logCard.classList.toggle("open");
  if (open) refreshLog();
};
document.getElementById("copyLogBtn").onclick = async () => {
  try {
    await navigator.clipboard.writeText(logPre.textContent || "");
    toast("Log tersalin ✓", "ok");
  } catch {
    toast("Gagal menyalin log", "err");
  }
};
document.getElementById("clearLogBtn").onclick = () => {
  chrome.runtime.sendMessage({ type: "clear-log" }, () => refreshLog());
};
function refreshLog() {
  logPre.textContent = "Memuat…";
  chrome.runtime.sendMessage({ type: "get-log" }, (r) => {
    if (chrome.runtime.lastError || !r || !r.ok) {
      logPre.textContent = "Log tidak tersedia: " + ((r && r.error) || (chrome.runtime.lastError || {}).message || "?");
      return;
    }
    const list = r.log || [];
    logPre.textContent = list.length
      ? list.map((e) => `${e.t || ""} [${e.type || ""}] ${e.detail || ""}`).join("\n")
      : "(belum ada kejadian — coba kirim link lalu buka lagi)";
  });
}
