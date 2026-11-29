// Popup Getto: kirim tab, daftar media, tempel manual, pengaturan, status, salin ID.
import {
  isVersionBelow,
  normalizePriority,
  normalizeSiteRules,
  normalizeHost,
  dedupeUrls,
  APP_VERSION,
  MIN_APP_VERSION
} from "./utils.js";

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
document.getElementById("extVersion").textContent = "v" + APP_VERSION;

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
const versionWarn = document.getElementById("versionWarn");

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
  const old = (r && (r.versionWarning || isVersionBelow(r.version, MIN_APP_VERSION))) || false;
  versionWarn.textContent = old
    ? "⚠ Aplikasi Getto v" + (r.version || "?") + " — minimal v" + MIN_APP_VERSION + " diperlukan untuk takeover penuh."
    : "";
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
  // Jangan kirim "reset-badge": badge mencerminkan aktif + antre asli dan
  // tidak boleh berubah hanya karena popup dibuka.
  queueStat.textContent = `Aktif ${r.active || 0} • Antre ${r.queued || 0} • Selesai ${r.completed || 0} • Riwayat ${r.history || 0}`;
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

// Hanya raster aman untuk thumbnail: http/https dan data:image/(png|jpeg|gif|webp).
// SVG / XML / HTML di data: sengaja ditolak (bisa memuat skrip saat dirender <img>).
function safePoster(raw) {
  if (!raw || typeof raw !== "string") return "";
  try {
    if (/^data:image\/(?:png|jpeg|gif|webp)[;,]/i.test(raw)) return raw;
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
  box.replaceChildren();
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
      // Jangan mengirim URL halaman ke server gambar pihak ketiga.
      img.setAttribute("referrerpolicy", "no-referrer");
      img.setAttribute("loading", "lazy");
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
    btn.textContent = "⬇ Unduh";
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

// Background memakai scripting di tab mana pun; content script statis tetap
// jadi fallback. Popup tidak perlu tahu halaman mana yang di-whitelist.
chrome.runtime.sendMessage({ type: "list-media" }, (r) => {
  if (chrome.runtime.lastError || !r || !r.ok) { renderMedia([]); return; }
  renderMedia(r.list || []);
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

// ---------- tempel banyak URL (satu per baris) ----------
const pasteUrlsEl = document.getElementById("pasteUrls");
document.getElementById("pasteClipboardBtn").onclick = async () => {
  try {
    pasteUrlsEl.value = await navigator.clipboard.readText();
    toast("URL ditempel — periksa lalu kirim.", "ok");
  } catch {
    toast("Clipboard tidak bisa dibaca — tempel manual saja.", "err");
  }
};

document.getElementById("sendPastedBtn").onclick = async () => {
  if (!guardEnabled()) return;
  const raw = (pasteUrlsEl.value || "").split(/[\s,;]+/).filter(Boolean);
  const urls = dedupeUrls(raw, 200);
  if (!urls.length) { toast("Tidak ada URL http/https yang valid.", "err"); return; }
  toast(`Mengirim ${urls.length} URL…`, "");
  let ok = 0;
  let failed = 0;
  for (const url of urls) {
    // Lewati jalur send-url yang sama: background mengambil cookie/UA dari tab aktif.
    const r = await new Promise((resolve) => {
      chrome.runtime.sendMessage({ type: "send-url", url, profile: currentProfile }, (res) => {
        resolve(chrome.runtime.lastError ? { ok: false, message: chrome.runtime.lastError.message } : res);
      });
    });
    if (r && r.ok && !r.fallback) ok++; else failed++;
  }
  if (ok) pasteUrlsEl.value = "";
  toast(failed
    ? `Terkirim ${ok} URL, gagal ${failed}.`
    : `Terkirim ${ok} URL ke Getto ✓`, failed && !ok ? "err" : "ok");
};

// ---------- pengaturan (gear) ----------
const settingsCard = document.getElementById("settingsCard");
const takeoverChk = document.getElementById("takeoverChk");
const askChk = document.getElementById("askChk");
const rulesBox = document.getElementById("siteRules");
const hostInput = document.getElementById("siteHostInput");
const actionSel = document.getElementById("siteActionSel");
const prioritySel = document.getElementById("prioritySel");
const profileHostsBox = document.getElementById("profileHosts");
const profileHostInput = document.getElementById("profileHostInput");
const rulesIO = document.getElementById("rulesIO");

document.getElementById("gearBtn").onclick = () => {
  settingsCard.classList.toggle("open");
};

function renderRules(rules) {
  rulesBox.replaceChildren();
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

// Toggle kirim cookie/UA per host. true = izinkan, false = dikecualikan.
function renderProfileHosts(map) {
  profileHostsBox.replaceChildren();
  const hosts = Object.keys(map).sort();
  if (!hosts.length) {
    const d = document.createElement("div");
    d.className = "empty";
    d.textContent = "Semua host menerima cookie/UA (default).";
    profileHostsBox.appendChild(d);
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
    tag.className = "tag privacy";
    tag.textContent = map[host] === false ? "Dikecualikan" : "Cookie/UA ✓";
    const toggle = document.createElement("input");
    toggle.type = "checkbox";
    toggle.checked = map[host] !== false;
    toggle.title = "Kirim cookie & User-Agent ke " + host;
    toggle.onchange = () => {
      const next = { ...map, [host]: toggle.checked };
      chrome.storage.sync.set({ [HOST_PREFERENCE_KEY]: next }, () => {
        tag.textContent = toggle.checked ? "Cookie/UA ✓" : "Dikecualikan";
        toast((toggle.checked ? "Diizinkan: " : "Dikecualikan: ") + host, "ok");
      });
    };
    const del = document.createElement("button");
    del.textContent = "✕";
    del.title = "Hapus pengecualian " + host;
    del.onclick = () => {
      const next = { ...map };
      delete next[host];
      chrome.storage.sync.set({ [HOST_PREFERENCE_KEY]: next }, () => renderProfileHosts(next));
    };
    row.appendChild(h);
    row.appendChild(tag);
    row.appendChild(toggle);
    row.appendChild(del);
    profileHostsBox.appendChild(row);
  });
}

const HOST_PREFERENCE_KEY = "getto.profileHosts";

function loadSettings() {
  chrome.storage.sync.get(
    { takeover: true, askBeforeTakeover: false, siteRules: {}, gettoPriority: "normal", [HOST_PREFERENCE_KEY]: {} },
    (cfg) => {
      takeoverChk.checked = cfg.takeover !== false;
      askChk.checked = !!cfg.askBeforeTakeover;
      prioritySel.value = normalizePriority(cfg.gettoPriority);
      renderRules(cfg.siteRules || {});
      renderProfileHosts(cfg[HOST_PREFERENCE_KEY] || {});
    }
  );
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
prioritySel.onchange = () => {
  const priority = normalizePriority(prioritySel.value);
  chrome.storage.sync.set({ gettoPriority: priority }, () => toast("Prioritas: " + priority + " ✓", "ok"));
};
document.getElementById("siteRuleAddBtn").onclick = () => {
  const host = normalizeHost(hostInput.value.trim());
  if (!host) { toast("Host tidak valid", "err"); return; }
  chrome.storage.sync.get({ siteRules: {} }, (cfg) => {
    const rules = { ...(cfg.siteRules || {}), [host]: actionSel.value };
    chrome.storage.sync.set({ siteRules: rules }, () => {
      hostInput.value = "";
      renderRules(rules);
      toast("Aturan " + host + " tersimpan ✓", "ok");
    });
  });
};
document.getElementById("profileHostAddBtn").onclick = () => {
  const host = normalizeHost(profileHostInput.value.trim());
  if (!host) { toast("Host tidak valid", "err"); return; }
  chrome.storage.sync.get({ [HOST_PREFERENCE_KEY]: {} }, (cfg) => {
    const map = { ...(cfg[HOST_PREFERENCE_KEY] || {}), [host]: true };
    chrome.storage.sync.set({ [HOST_PREFERENCE_KEY]: map }, () => {
      profileHostInput.value = "";
      renderProfileHosts(map);
      toast("Preferensi " + host + " tersimpan ✓", "ok");
    });
  });
};

// ---------- impor / ekspor aturan situs (JSON) ----------
document.getElementById("exportRulesBtn").onclick = () => {
  chrome.storage.sync.get({ siteRules: {} }, (cfg) => {
    const text = JSON.stringify(cfg.siteRules || {}, null, 2);
    rulesIO.value = text;
    navigator.clipboard?.writeText(text).catch(() => {});
    toast("Aturan diekspor ke kotak teks ✓", "ok");
  });
};
document.getElementById("importRulesBtn").onclick = () => {
  const rules = normalizeSiteRules(rulesIO.value);
  if (!rules) { toast("JSON tidak valid — format: {\"host.com\":\"allow\"|\"deny\"}", "err"); return; }
  chrome.storage.sync.set({ siteRules: rules }, () => {
    renderRules(rules);
    toast("Aturan situs diimpor ✓", "ok");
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

// ---------- wizard diagnosis ----------
const diagnoseResult = document.getElementById("diagnoseResult");
document.getElementById("diagnoseBtn").onclick = () => {
  diagnoseResult.textContent = "Memeriksa hello → token → ping → status…";
  chrome.runtime.sendMessage({ type: "diagnose" }, (r) => {
    if (chrome.runtime.lastError || !r || !Array.isArray(r.stages)) {
      diagnoseResult.textContent = "Diagnosis tidak tersedia: " +
        ((chrome.runtime.lastError || {}).message || (r && r.message) || "?");
      return;
    }
    diagnoseResult.replaceChildren();
    r.stages.forEach((s) => {
      const row = document.createElement("div");
      row.className = "diagstage " + (s.ok ? "ok" : "bad");
      const dot = document.createElement("span");
      dot.className = "dot";
      const name = document.createElement("span");
      name.className = "dname";
      name.textContent = s.name;
      const detail = document.createElement("span");
      detail.className = "ddetail";
      detail.textContent = s.detail || (s.ok ? "✓" : "gagal");
      detail.title = s.detail || "";
      row.append(dot, name, detail);
      diagnoseResult.appendChild(row);
    });
    const summary = document.createElement("div");
    summary.style.marginTop = "6px";
    summary.textContent = r.ok
      ? "Semua tahap OK ✓"
      : "Gagal di tahap " + r.failedStage + ". " +
        (r.failedStage === "hello" || r.failedStage === "token"
          ? "Periksa ID ekstensi lalu pasang ulang native host."
          : "Pastikan aplikasi Getto berjalan.");
    diagnoseResult.appendChild(summary);
  });
};

document.getElementById("copyIdGuideBtn").onclick = async () => {
  const id = chrome.runtime.id || "";
  const guide = "ID ekstensi Getto: " + id +
    "\n\nPasang ulang:\n1. Buka Getto → Browser.\n2. Hapus ID lama, tempel ID di atas, klik Pasang.\n3. Jalankan Diagnosis lagi.";
  try {
    await navigator.clipboard.writeText(guide);
    toast("ID & petunjuk tersalin ✓", "ok");
  } catch {
    toast("ID: " + id, "");
  }
};

// ---------- takeover yang sedang berjalan ----------
const takeoverList = document.getElementById("takeoverList");
function renderTakeover(items) {
  takeoverList.replaceChildren();
  if (!items || !items.length) {
    const d = document.createElement("div");
    d.className = "empty";
    d.textContent = "Tidak ada pengalihan berjalan.";
    takeoverList.appendChild(d);
    return;
  }
  items.forEach((it) => {
    const row = document.createElement("div");
    row.className = "rule";
    const h = document.createElement("span");
    h.className = "host";
    h.textContent = it.filename || it.url || "#" + it.id;
    h.title = it.url || "";
    const tag = document.createElement("span");
    tag.className = "tag";
    tag.textContent = it.phase || "berjalan";
    row.append(h, tag);
    takeoverList.appendChild(row);
  });
}
function refreshTakeover() {
  chrome.runtime.sendMessage({ type: "takeover-list" }, (r) => {
    if (chrome.runtime.lastError || !r || !r.ok) return;
    renderTakeover(r.items || []);
  });
}
document.getElementById("refreshTakeoverBtn").onclick = refreshTakeover;
refreshTakeover();
setInterval(refreshTakeover, 3000);
