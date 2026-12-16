// GENERATED FILE — jangan edit langsung.
// Sumber: utils.js + background.js. Dibuat untuk Firefox MV3 yang tidak
// mendukung background.service_worker: classic script tanpa import/export.
// Regenerasi setelah mengubah background.js atau utils.js.

// Fungsi murni (tanpa API Chrome / DOM) — dipakai background.js, popup.js, dan node:test.
// Tidak ada dependency eksternal.

// Versi ekstensi (sama dengan `version` di manifest.json) dan versi aplikasi
// Getto minimal yang dibutuhkan untuk fitur takeover penuh.
const APP_VERSION = "1.3.0";
const MIN_APP_VERSION = "1.1";

const HOST_RE = /^[a-z0-9.\-[\]:]+$/i;

// Host yang dianggap valid: localhost, IPv4/IPv6 literal, atau hostname ber-label.
function isSafeHost(host) {
  if (typeof host !== "string" || !host) return false;
  const h = host.toLowerCase();
  if (!HOST_RE.test(h)) return false;
  if (h.startsWith(".") || h.endsWith(".") || h.includes("..")) return false;
  if (h === "localhost" || h.includes(":")) return true; // localhost / IPv6 literal
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(h)) {
    return h.split(".").every((part) => Number(part) >= 0 && Number(part) <= 255);
  }
  if (!h.includes(".")) return false;
  return h.split(".").every((label) =>
    label.length > 0 && label.length <= 63 && !label.startsWith("-") && !label.endsWith("-")
  );
}

// Hanya http/https dengan host valid. Menolak data:, blob:, file:, javascript:, ftp:, dll.
function isHttpUrl(raw) {
  if (typeof raw !== "string") return false;
  const s = raw.trim();
  if (!s || /\s/.test(s)) return false;
  if (!/^https?:\/\//i.test(s)) return false;
  let u;
  try { u = new URL(s); } catch { return false; }
  if (u.protocol !== "http:" && u.protocol !== "https:") return false;
  return isSafeHost(u.hostname);
}

// Normalisasi host dari URL maupun input pengguna ("www.Contoh.com" -> "contoh.com").
function normalizeHost(raw) {
  if (typeof raw !== "string") return "";
  const s = raw.trim().toLowerCase();
  if (!s) return "";
  const candidate = /^https?:\/\//i.test(s) ? s : "https://" + s;
  if (!isHttpUrl(candidate)) return "";
  try { return new URL(candidate).hostname.replace(/^www\./, ""); } catch { return ""; }
}

// Resolusi aturan situs: deny > allow > ask (askBeforeTakeover).
function resolveSiteRule(host, rules, askBeforeTakeover) {
  const key = normalizeHost(host) || String(host || "").toLowerCase();
  const rule = rules && typeof rules === "object" && !Array.isArray(rules) ? rules[key] : undefined;
  if (rule === "deny") return "deny";
  if (rule === "allow") return "allow";
  return askBeforeTakeover ? "ask" : "allow";
}

// Filter + dedupe link dari content script / halaman, dengan batas jumlah.
function dedupeUrls(input, limit = 200) {
  if (!Array.isArray(input)) return [];
  const max = Number.isFinite(Number(limit)) ? Math.max(0, Number(limit)) : 200;
  if (max === 0) return [];
  const seen = new Set();
  const out = [];
  for (const raw of input) {
    if (!isHttpUrl(raw)) continue;
    const url = raw.trim();
    if (seen.has(url)) continue;
    seen.add(url);
    out.push(url);
    if (out.length >= max) break;
  }
  return out;
}

// Parse versi "v1.2.3" / 1.2 -> { major, minor, patch }; null bila tidak dikenali.
function parseVersion(raw) {
  if (typeof raw === "number") raw = String(raw);
  if (typeof raw !== "string") return null;
  const m = raw.trim().match(/^v?(\d+)\.(\d+)(?:\.(\d+))?/);
  if (!m) return null;
  return { major: Number(m[1]), minor: Number(m[2]), patch: m[3] ? Number(m[3]) : 0 };
}

// -1 lebih lama, 0 sama/tidak dikenali, 1 lebih baru.
function compareVersion(raw, other) {
  const a = parseVersion(raw);
  const b = parseVersion(other);
  if (!a || !b) return 0;
  if (a.major !== b.major) return a.major < b.major ? -1 : 1;
  if (a.minor !== b.minor) return a.minor < b.minor ? -1 : 1;
  if (a.patch !== b.patch) return a.patch < b.patch ? -1 : 1;
  return 0;
}

// Versi tidak dikenali dianggap aman (tidak memunculkan peringatan palsu).
function isVersionBelow(raw, minimum) {
  return compareVersion(raw, minimum) < 0;
}

function normalizePriority(raw) {
  const v = String(raw || "").toLowerCase();
  if (v === "low" || v === "rendah") return "low";
  if (v === "high" || v === "tinggi") return "high";
  return "normal";
}

// Nilai numerik untuk payload HTTP `/add` (Swift menerima NSNumber, bukan String).
// Konfigurasi di chrome.storage TETAP disimpan sebagai string ("low"/"normal"/"high").
// Konvensi Getto (DownloadItem.swift): 0 = tinggi, 1 = normal, 2 = rendah.
function priorityToNumber(raw) {
  const p = normalizePriority(raw);
  if (p === "high") return 0;
  if (p === "low") return 2;
  return 1;
}

// Validasi JSON impor aturan situs. Mengembalikan null bila tidak valid.
function normalizeSiteRules(input) {
  let data = input;
  if (typeof input === "string") {
    try { data = JSON.parse(input); } catch { return null; }
  }
  if (!data || typeof data !== "object" || Array.isArray(data)) return null;
  if (data.siteRules && typeof data.siteRules === "object" && !Array.isArray(data.siteRules)) {
    data = data.siteRules;
  }
  const out = {};
  for (const [key, value] of Object.entries(data)) {
    const host = normalizeHost(key);
    if (!host || (value !== "allow" && value !== "deny")) return null;
    out[host] = value;
  }
  return out;
}

// Service worker (ES module): context menu, takeover Native Messaging + HTTP token + fallback URL scheme.
const HOST = "com.getto.host";
const TAKEOVER_EXTS = ["zip", "dmg", "pkg", "iso", "mp4", "mkv", "webm"];
const TAKEOVER_MIN_BYTES = 50 * 1024 * 1024; // ambang tetap 50 MB
const TAKEOVER_POLL_MAX = 20;                 // 20 x 500 ms = ~10 detik
const TAKEOVER_POLL_MS = 500;
const TAKEOVER_DONE_STATES = new Set(["downloading", "seeding", "completed"]);
const LOG_KEY = "getto.log";
const LOG_MAX = 120;
const TOKEN_KEY = "getto.token";
const PROFILE_KEY = "getto.profile";
const APP_VERSION_KEY = "getto.appVersion";
const PROFILE_HOSTS_KEY = "getto.profileHosts";
const STATUS_KEY = "getto.status";
const PENDING_KEY = "getto.pending";
const PRIORITY_KEY = "gettoPriority";
const LOCAL_HTTP = "http://127.0.0.1:17842";
const PENDING_TTL_MS = 10 * 60 * 1000;
const MAX_PENDING = 20;
const MAX_HANDLED = 100;
const CANDIDATE_SETTLE_MS = 600;
const CANDIDATE_MAX_WAIT_MS = 3000;
const HEALTH_ALARM = "getto-health";
const HEALTH_INTERVAL_MIN = 5;

// ---------- log ringkas (untuk diagnosis, bisa disalin dari popup) ----------
async function logEvent(type, detail) {
  try {
    const entry = { t: new Date().toISOString(), type, detail: String(detail || "").slice(0, 300) };
    const cfg = await chrome.storage.local.get({ [LOG_KEY]: [] }).catch(() => ({}));
    const list = cfg[LOG_KEY] || [];
    list.push(entry);
    while (list.length > LOG_MAX) list.shift();
    // Sengaja senyap: logEvent tidak boleh memanggil logEvent lagi (rekursi).
    await chrome.storage.local.set({ [LOG_KEY]: list }).catch(() => {});
  } catch {}
}

// ---------- versi aplikasi ----------
// Versi tidak dikenali dianggap aman; hanya flag bila major.minor < 1.1.
function withVersionInfo(status, version) {
  const appVersion = String(version || "");
  return { ...status, appVersion, versionWarning: isVersionBelow(appVersion, MIN_APP_VERSION) };
}

async function getAppVersion() {
  const cfg = await chrome.storage.local.get({ [APP_VERSION_KEY]: "" }).catch(() => ({}));
  return cfg[APP_VERSION_KEY] || "";
}

// ---------- Native Messaging ----------
// MV3 service worker: API bisa tidak ada → kembalikan error terstruktur,
// jangan sampai fallback scheme gagal karena TypeError.
function nativeSend(message) {
  try {
    if (chrome.runtime && typeof chrome.runtime.sendNativeMessage === "function") {
      return chrome.runtime.sendNativeMessage(HOST, message);
    }
  } catch (e) {
    return Promise.reject(e);
  }
  return Promise.reject(new Error("native messaging tidak tersedia di konteks ini"));
}

// `hello` mengembalikan { ok:true, token, version } dari native host.
// Token disimpan di storage.local dipakai HTTP POST /add (header X-Getto-Token).
async function refreshToken() {
  const resp = await nativeSend({ action: "hello" });
  if (!resp || resp.ok === false) throw new Error(resp?.message || "native hello gagal");
  const token = typeof resp.token === "string" ? resp.token.trim() : "";
  const version = String(resp.version || "");
  const status = withVersionInfo({
    ok: !!token,
    version,
    transport: token ? "native + HTTP" : "scheme",
    error: token ? "" : "native host tidak memberikan token — kirim via getto:// tanpa cookie"
  }, version);
  await chrome.storage.local.set({
    [TOKEN_KEY]: token,
    [APP_VERSION_KEY]: status.appVersion,
    [STATUS_KEY]: status
  }).catch((e) => logEvent("storage-error", "simpan token: " + String((e && e.message) || e)));
  return { token, version: status.appVersion };
}

async function getToken() {
  const cfg = await chrome.storage.local.get({ [TOKEN_KEY]: "" }).catch(() => ({}));
  return cfg[TOKEN_KEY] || "";
}

async function setStatus(status) {
  const version = status.appVersion || status.version || (await getAppVersion());
  const out = withVersionInfo(status, version);
  await chrome.storage.local.set({ [STATUS_KEY]: out, [APP_VERSION_KEY]: out.appVersion })
    .catch((e) => logEvent("storage-error", "simpan status: " + String((e && e.message) || e)));
  return out;
}

// Badge toolbar = aktif + antre. Sumber kebenaran adalah STATUS_KEY, jadi
// membuka popup TIDAK boleh meng-reset badge (dulu menimpa status asli).
async function setBadgeCount(n) {
  const count = Math.max(0, Math.min(99, Number(n) || 0));
  await chrome.action.setBadgeText({ text: count > 0 ? String(count) : "" });
  await chrome.action.setBadgeBackgroundColor({ color: "#1f6feb" });
  return count;
}

async function refreshBadge() {
  try {
    const cfg = await chrome.storage.local.get({ [STATUS_KEY]: null });
    const s = cfg[STATUS_KEY];
    const active = s && typeof s === "object" ? Number(s.active || 0) + Number(s.queued || 0) : 0;
    return await setBadgeCount(active);
  } catch (e) {
    logEvent("badge-error", String((e && e.message) || e));
    return 0;
  }
}

async function fetchStatus() {
  const token = await getToken();
  if (!token) {
    await refreshBadge();
    return { ok: false, error: "token belum tersedia" };
  }
  try {
    const r = await httpGet("/status", token);
    await setStatus({ ok: true, ...r });
    await setBadgeCount(Number(r.active || 0) + Number(r.queued || 0));
    return { ok: true, ...r };
  } catch (e) {
    const err = String((e && e.message) || e);
    logEvent("status-error", err);
    await refreshBadge();
    return { ok: false, error: err };
  }
}

// Pemeriksaan kesehatan berkala (alarm): segarkan token + status agar badge
// dan kartu status akurat tanpa harus membuka popup.
async function runHealthCheck() {
  try {
    await refreshToken();
  } catch (e) {
    logEvent("health-hello-error", String((e && e.message) || e));
    return { ok: false, stage: "hello" };
  }
  const token = await getToken();
  if (!token) {
    logEvent("health-token-error", "hello tidak menghasilkan token");
    return { ok: false, stage: "token" };
  }
  const status = await fetchStatus();
  if (!status.ok) {
    logEvent("health-status-error", status.error || "status gagal");
    return { ok: false, stage: "status", error: status.error };
  }
  return { ok: true, status };
}

// Beberapa browser/Firefox mungkin tidak punya alarms — jangan biarkan
// TypeError di module scope menggagalkan registrasi listener lainnya.
if (chrome.alarms && chrome.alarms.create) {
  // Jangan buat ulang tiap service worker bangun: create() dengan nama yang
  // sama dapat mereset periode alarm sehingga health check tak pernah jalan.
  try {
    chrome.alarms.get(HEALTH_ALARM, (existing) => {
      if (!existing) {
        Promise.resolve(chrome.alarms.create(HEALTH_ALARM, { periodInMinutes: HEALTH_INTERVAL_MIN }))
          .catch((e) => logEvent("alarm-error", String((e && e.message) || e)));
      }
    });
  } catch (e) {
    logEvent("alarm-error", String((e && e.message) || e));
  }
  chrome.alarms.onAlarm.addListener((alarm) => {
    if (alarm && alarm.name === HEALTH_ALARM) runHealthCheck();
  });
}

// ---------- jalur HTTP lokal (butuh token dari native hello) ----------
async function httpSend(path, payload, token) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 8000);
  const headers = { "Content-Type": "application/json" };
  if (token) headers["X-Getto-Token"] = token;
  try {
    const res = await fetch(LOCAL_HTTP + path, {
      method: "POST",
      headers,
      body: JSON.stringify(payload || {}),
      cache: "no-store",
      signal: ctrl.signal
    });
    if (!res.ok) {
      const err = new Error("http " + res.status);
      err.status = res.status;
      throw err;
    }
    return await res.json();
  } finally {
    clearTimeout(timer);
  }
}

async function httpGet(path, token) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 5000);
  try {
    const res = await fetch(LOCAL_HTTP + path, {
      headers: token ? { "X-Getto-Token": token } : {},
      cache: "no-store",
      signal: ctrl.signal
    });
    if (!res.ok) {
      const err = new Error("http " + res.status);
      err.status = res.status;
      throw err;
    }
    return await res.json();
  } finally {
    clearTimeout(timer);
  }
}

// Helper untuk takeover: selalu memakai token yang sama dengan POST /add.
async function httpGetWithToken(path) {
  const token = await getToken();
  if (!token) throw new Error("token tidak tersedia untuk GET " + path);
  return httpGet(path, token);
}

async function httpPing(token) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 4000);
  const headers = token ? { "X-Getto-Token": token } : {};
  try {
    const res = await fetch(LOCAL_HTTP + "/ping", { headers, cache: "no-store", signal: ctrl.signal });
    if (!res.ok) {
      const err = new Error("http " + res.status);
      err.status = res.status;
      throw err;
    }
    return await res.json();
  } finally {
    clearTimeout(timer);
  }
}

async function checkConnection() {
  let version = "";
  let helloOk = false;
  try {
    const h = await refreshToken();
    version = h.version;
    helloOk = true;
  } catch (e) {
    logEvent("hello-error", String((e && e.message) || e));
  }
  const token = await getToken();
  if (!token) {
    // Host lama mungkin hanya punya `ping`: tetap laporkan versinya, tapi
    // status koneksi TIDAK ok karena tanpa token HTTP tidak bisa dipakai.
    try {
      const p = await nativeSend({ action: "ping" });
      if (p && p.ok !== false) version = version || String(p.version || "");
    } catch {}
    return setStatus({
      ok: false,
      version,
      transport: "scheme",
      error: helloOk
        ? "host tidak memberikan token — kirim via getto:// (tanpa cookie/UA)"
        : "native host tidak merespon — kirim via getto:// (tanpa cookie/UA)"
    });
  }
  try {
    const p = await httpPing(token);
    // /ping sengaja ringan (tanpa auth) — cukup untuk versi, tapi TIDAK
    // membuktikan /add akan diterima. Probe /status yang memakai token,
    // Host, dan Origin yang sama dengan /add agar kartu status jujur.
    let addViable = true;
    try { await httpGetWithToken("/status"); } catch (e) { addViable = false; }
    return setStatus({
      ok: addViable,
      version: version || String(p?.version || ""),
      transport: "native + HTTP",
      error: addViable ? "" : "HTTP /add tidak tersedia — periksa izin Host/token di Log"
    });
  } catch (e) {
    const err = String((e && e.message) || e);
    logEvent("http-error", "ping: " + err);
    return setStatus({ ok: false, version, transport: "native + HTTP", error: "HTTP tidak merespon: " + err });
  }
}

// ---------- validasi URL terpusat ----------
async function rejectUrl(raw, source) {
  logEvent("url-rejected", source + ": " + String(raw || "").slice(0, 160));
  try {
    await chrome.notifications.create(
      "getto-url-rejected-" + Date.now() + "-" + Math.random().toString(36).slice(2, 6),
      {
        type: "basic",
        iconUrl: "icons/icon-128.png",
        title: "Tautan tidak didukung",
        message: "Getto hanya menerima alamat http/https."
      }
    );
  } catch {}
  return { ok: false, message: "URL tidak didukung — hanya http/https dengan host valid." };
}

// ---------- menu ----------
function createMenus() {
  chrome.contextMenus.create({ id: "getto-link", title: "Download dengan Getto", contexts: ["link"] });
  chrome.contextMenus.create({ id: "getto-page", title: "Kirim halaman ini ke Getto", contexts: ["page"] });
  chrome.contextMenus.create({ id: "getto-media", title: "Download video/gambar dengan Getto", contexts: ["video", "image"] });
  chrome.contextMenus.create({ id: "getto-selection", title: "Kirim link terpilih", contexts: ["selection"] });
}

chrome.runtime.onInstalled.addListener((details) => {
  // `update` bisa mengganti judul/id menu; hapus dulu agar tidak dobel.
  if (details.reason === "update") {
    Promise.resolve(chrome.contextMenus.removeAll()).then(createMenus, (e) => {
      logEvent("menu-error", String((e && e.message) || e));
      createMenus();
    });
  } else {
    createMenus();
  }
});

// Fungsi ini di-serialize oleh chrome.scripting.executeScript: tidak boleh
// menutup variabel dari scope module.
function collectLinksInPage(selectedOnly) {
  const out = [];
  const seen = new Set();
  const push = (href) => {
    if (typeof href !== "string" || !/^https?:\/\//i.test(href) || seen.has(href)) return;
    seen.add(href);
    out.push(href);
  };
  if (selectedOnly) {
    const sel = window.getSelection && window.getSelection();
    if (sel && sel.rangeCount) {
      for (let i = 0; i < sel.rangeCount; i++) {
        const range = sel.getRangeAt(i);
        if (range.cloneContents && range.cloneContents().querySelectorAll) {
          range.cloneContents().querySelectorAll("a[href]").forEach((a) => push(a.href));
        }
        let node = range.commonAncestorContainer;
        while (node && node !== document) {
          if (node.nodeType === 1 && node.tagName === "A" && node.href) push(node.href);
          node = node.parentNode;
        }
      }
    }
  } else {
    document.querySelectorAll("a[href]").forEach((a) => push(a.href));
  }
  return out.slice(0, 200);
}

// Scripting bekerja di tab mana pun (dengan activeTab); content script statis
// hanya dipakai sebagai fallback untuk halaman yang sudah di-whitelist.
async function collectPageLinks(tab, selectedOnly) {
  if (tab && tab.id != null && chrome.scripting && typeof chrome.scripting.executeScript === "function") {
    try {
      const res = await chrome.scripting.executeScript({
        target: { tabId: tab.id },
        func: collectLinksInPage,
        args: [!!selectedOnly]
      });
      const links = dedupeUrls(res && res[0] && res[0].result, 200);
      if (links.length) return links;
    } catch (e) {
      logEvent("scripting-error", (selectedOnly ? "selection: " : "page: ") + String((e && e.message) || e));
    }
  }
  if (selectedOnly) return [];
  try {
    const raw = await chrome.tabs.sendMessage(tab.id, { type: "page-links" });
    return dedupeUrls(raw, 200);
  } catch (e) {
    logEvent("content-script-error", String((e && e.message) || e));
    return [];
  }
}

async function sendAllLinks(links, tab, profile) {
  const clean = dedupeUrls(links, 200);
  if (!clean.length) return { ok: false, message: "Tidak ada link http(s) yang valid" };
  const r = await sendToGetto(clean[0], tab, profile, clean.slice(1));
  return { ...r, count: clean.length };
}

// `srcUrl` adalah URL media asli untuk konteks video/image — jangan dibuang.
function contextUrl(info) {
  return info && (info.srcUrl || info.linkUrl || info.pageUrl) || "";
}

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  if (!info) return;
  if (info.menuItemId === "getto-selection") {
    const links = await collectPageLinks(tab, true);
    if (!links.length) {
      await rejectUrl("(seleksi)", "context-menu:selection");
      return;
    }
    const r = await sendAllLinks(links, tab, undefined);
    logEvent("context-menu-selection", r.ok ? links.length + " link" : "gagal");
    return;
  }
  const url = contextUrl(info);
  if (!url) return;
  if (!isHttpUrl(url)) { await rejectUrl(url, "context-menu"); return; }
  logEvent("context-menu", contextUrl(info).slice(0, 120));
  await sendToGetto(url, tab);
});

// ---------- profil browser ----------
// MV3 worker tidak bisa diandalkan untuk `navigator.userAgentData`: popup dan
// content script mengirim profil (termasuk Sec-CH-UA) lewat pesan, lalu
// disimpan di storage.local. Hanya header yang benar-benar ada yang dikirim.
async function saveProfile(profile) {
  if (!profile || typeof profile !== "object") return 0;
  const clean = {
    userAgent: String(profile.userAgent || "").slice(0, 500),
    accept: String(profile.accept || "*/*").slice(0, 200),
    acceptLanguage: String(profile.acceptLanguage || "").slice(0, 200),
    hints: {}
  };
  for (const [k, v] of Object.entries(profile.hints || {})) {
    if (/^Sec-CH-UA/i.test(k) && typeof v === "string" && v) clean.hints[k] = v.slice(0, 500);
  }
  await chrome.storage.local.set({ [PROFILE_KEY]: clean })
    .catch((e) => logEvent("storage-error", "simpan profil: " + String((e && e.message) || e)));
  return Object.keys(clean.hints).length;
}

async function browserProfile(passed) {
  const cfg = await chrome.storage.local.get({ [PROFILE_KEY]: {} }).catch(() => ({}));
  const cached = cfg[PROFILE_KEY] || {};
  const nav = (typeof navigator !== "undefined") ? navigator : {};
  const ua = (passed?.userAgent) || cached.userAgent || nav.userAgent || "";
  const langs = (passed?.acceptLanguage) || cached.acceptLanguage ||
    ((nav.languages && nav.languages.length ? nav.languages : [nav.language || "en"]).slice(0, 3).join(","));
  const accept = (passed?.accept) || cached.accept || "*/*";
  const rawHints = (passed?.hints && Object.keys(passed.hints).length) ? passed.hints : (cached.hints || {});
  const hints = {};
  for (const [k, v] of Object.entries(rawHints)) {
    if (/^Sec-CH-UA/i.test(k) && typeof v === "string" && v) hints[k] = v;
  }
  return { userAgent: ua, accept, acceptLanguage: langs, hints };
}

async function getCookies(url) {
  try {
    const list = await chrome.cookies.getAll({ url });
    return list.map(c => `${c.name}=${c.value}`).join("; ");
  } catch { return ""; }
}

// Toggle per host: false = jangan kirim cookie, User-Agent, atau client hint.
async function profileAllowedForHost(url) {
  const host = normalizeHost(url);
  if (!host) return true;
  const cfg = await chrome.storage.sync.get({ [PROFILE_HOSTS_KEY]: {} }).catch(() => ({}));
  const map = cfg[PROFILE_HOSTS_KEY] || {};
  return map[host] !== false;
}

async function getPriority() {
  const cfg = await chrome.storage.sync.get({ [PRIORITY_KEY]: "normal" }).catch(() => ({}));
  return normalizePriority(cfg[PRIORITY_KEY]);
}

// downloadMeta (opsional) berasal dari chrome.downloads: filename / fileSize / referrer.
// allowFallback=false dipakai takeover: jangan pernah membuka getto:// (dialog "open with").
async function sendToGetto(url, tab, passedProfile, extraUrls, downloadMeta, allowFallback = true) {
  if (!isHttpUrl(url)) return rejectUrl(url, "internal");
  const enabled = await chrome.storage.sync.get({ gettoEnabled: true })
    .then((c) => c.gettoEnabled !== false).catch(() => true);
  if (!enabled) return { ok: false, message: "Getto nonaktif" };

  const allowProfile = await profileAllowedForHost(url);
  if (!allowProfile) logEvent("profile-excluded", normalizeHost(url) + " — cookie/UA/hints tidak dikirim");
  const [cookies, rawProfile] = await Promise.all([
    allowProfile ? getCookies(url).catch(() => "") : Promise.resolve(""),
    browserProfile(passedProfile).catch(() => ({ hints: {} }))
  ]);
  const profile = allowProfile ? rawProfile : { userAgent: "", accept: "*/*", acceptLanguage: "", hints: {} };
  const hintsCount = Object.keys(profile.hints || {}).length;
  const payload = {
    action: "add",
    url,
    cookies,
    referer: tab?.url || "",
    profile,
    // Swift meng-cast `obj["priority"] as? NSNumber` → harus angka, bukan string.
    priority: priorityToNumber(await getPriority()),
    // Server menolak request tanpa flag ini; payload lama tidak pernah mengirimnya.
    gettoEnabled: true
  };
  // Hanya sertakan `urls` bila memang ada >1 link. Server lama menganggap
  // array kosong sebagai "daftar lengkap" dan mengabaikan `url` tunggal.
  if (Array.isArray(extraUrls) && extraUrls.length) payload.urls = extraUrls;
  if (downloadMeta) {
    if (downloadMeta.filename) payload.filename = String(downloadMeta.filename).slice(0, 500);
    payload.fileSize = Math.max(0, Number(downloadMeta.fileSize || 0) || 0);
    payload.referrer = String(downloadMeta.referrer || tab?.url || "").slice(0, 2000);
  }
  const idInfo = (cookies ? " [+cookies]" : "") + (hintsCount ? " [+" + hintsCount + " hints]" : "")
    + (extraUrls && extraUrls.length ? " [+" + extraUrls.length + " links]" : "");

  // 1) hello native → token → HTTP POST /add dengan X-Getto-Token.
  let token = await getToken();
  let resp = null;
  if (token) {
    try {
      resp = await httpSend("/add", payload, token);
    } catch (e) {
      if (e.status === 401 || e.status === 403) {
        logEvent("token-invalid", "HTTP " + e.status + " — hello ulang");
        await chrome.storage.local.remove(TOKEN_KEY)
          .catch((e) => logEvent("storage-error", "hapus token: " + String((e && e.message) || e)));
        try {
          const fresh = await refreshToken();
          if (fresh.token) {
            token = fresh.token;
            resp = await httpSend("/add", payload, token);
          }
        } catch (e2) {
          logEvent("http-error", String((e2 && e2.message) || e2));
        }
      } else {
        logEvent("http-error", String((e && e.message) || e));
      }
    }
    if (resp && resp.ok !== false) {
      logEvent("http-ok", url + idInfo);
      // Badge mengikuti status sebenarnya (aktif + antre), bukan counter lokal.
      await fetchStatus();
      return { ...resp, transport: "http", cookiesSent: !!cookies, hintsSent: hintsCount };
    }
    if (resp) logEvent("http-error", resp.message || "http gagal");
  } else {
    // Tanpa token: jangan kirim HTTP (tidak ada auth), jangan klaim native terkirim.
    logEvent("token-missing", "hello tidak menghasilkan token — lewati HTTP");
  }

  // 2) Cadangan terakhir: URL scheme SAJA (cookie/UA/client hint sengaja tidak ikut).
  //    Selalu memicu dialog "open with" — untuk takeover jalur ini DIMATIKAN.
  if (!allowFallback) {
    logEvent("fallback-suppressed", url + " (takeover — tanpa getto://)");
    return { ok: false, message: "Getto tidak merespon — unduhan Chrome dipertahankan" };
  }
  await chrome.tabs.create({ url: "getto://add?url=" + encodeURIComponent(url) });
  logEvent("fallback-used", url + " (cookies/UA/hints tidak dikirim)");
  return {
    ok: true,
    fallback: true,
    transport: "scheme",
    cookiesSent: false,
    hintsSent: 0,
    warning: "Terkirim via getto:// — cookie, User-Agent, dan client hint TIDAK ikut."
  };
}

// ---------- takeover unduhan ----------
function hostOf(url) {
  return normalizeHost(url) || "";
}

async function takeoverDecision(url) {
  const cfg = await chrome.storage.sync.get({ siteRules: {}, askBeforeTakeover: false })
    .then((c) => c).catch(() => ({ siteRules: {}, askBeforeTakeover: false }));
  const decision = resolveSiteRule(url, cfg.siteRules, cfg.askBeforeTakeover);
  if (decision === "deny") logEvent("takeover-denied", hostOf(url) + " — aturan situs");
  return decision;
}

// Daftar takeover yang sedang berjalan (ditampilkan popup). Bersih sendiri
// supaya tidak bocor memori di service worker.
const inflight = new Map();
function pruneInflight() {
  const now = Date.now();
  for (const [key, v] of inflight) {
    if (now - (v.updatedAt || v.startedAt || 0) > PENDING_TTL_MS) inflight.delete(key);
  }
}
function setInflight(id, patch) {
  if (id == null) return;
  const now = Date.now();
  const prev = inflight.get(id) || { id, startedAt: now, phase: "mengirim" };
  inflight.set(id, { ...prev, ...patch, updatedAt: now });
  pruneInflight();
}
function clearInflight(id) { inflight.delete(id); }
function listInflight() {
  pruneInflight();
  return Array.from(inflight.values(), (v) => ({ ...v }));
}

// Fase 2: /add hanya mengatakan "terantri". Tunggu status nyata sebelum
// membatalkan unduhan Chrome. Timeout/gagal → unduhan Chrome dipertahankan.
// 404 dari /status?id= adalah kegagalan FINAL — jangan diulang 20 kali.
async function waitForTakeover(itemId) {
  if (!itemId) return { ok: false, reason: "ack /add tanpa id item" };
  if (!(await getToken())) return { ok: false, reason: "token tidak tersedia untuk GET /status" };
  let lastStatus = "";
  for (let i = 0; i < TAKEOVER_POLL_MAX; i++) {
    await new Promise((resolve) => setTimeout(resolve, TAKEOVER_POLL_MS));
    let data;
    try {
      data = await httpGetWithToken("/status?id=" + encodeURIComponent(String(itemId)));
    } catch (e) {
      if (e && e.status === 404) {
        logEvent("takeover-404", "id=" + String(itemId) + " — item tidak ditemukan, hentikan polling");
        return { ok: false, reason: "item Getto tidak ditemukan (404)" };
      }
      // Error sementara (app masih mulai) — lanjut polling.
      lastStatus = "http-error: " + String((e && e.message) || e);
      continue;
    }
    lastStatus = String(data?.status || "").toLowerCase();
    if (TAKEOVER_DONE_STATES.has(lastStatus)) return { ok: true, status: lastStatus };
    if (lastStatus === "failed" || lastStatus === "missing") {
      return { ok: false, reason: "status Getto: " + lastStatus };
    }
    // queued / paused / status lain: tunggu sampai batas waktu.
  }
  return { ok: false, reason: "timeout " + (TAKEOVER_POLL_MAX * TAKEOVER_POLL_MS) + " ms (status: " + (lastStatus || "?") + ")" };
}

// Takeover batal SETELAH /add diterima: item sudah ada di Getto, jadi harus
// dibatalkan di sana. Tanpa ini berkas yang sama terunduh dua kali (Chrome
// dipertahankan + Getto melanjutkan).
async function cancelRemote(itemId) {
  if (!itemId) return;
  const token = await getToken();
  if (!token) return;
  try {
    await httpSend("/cancel", { id: String(itemId) }, token);
    logEvent("takeover-cancelled", "id=" + String(itemId));
  } catch (e) {
    logEvent("takeover-cancel-error", String((e && e.message) || e));
  }
}

async function handoffTakeover(item, tab) {
  setInflight(item.id, { filename: item.filename || item.url, url: item.url, phase: "mengirim ke Getto" });
  try {
    const result = await sendToGetto(item.url, tab, undefined, undefined, {
      filename: item.filename || "",
      fileSize: item.fileSize || item.totalBytes || 0,
      referrer: item.referrer || ""
    }, false /* allowFallback: jangan buka getto:// */);
    if (!(result && result.ok && !result.fallback)) {
      logEvent("takeover-failed", (item.filename || item.url) + " — " +
        ((result && (result.warning || result.message)) || "ack negatif") + "; unduhan Chrome dipertahankan");
      return result;
    }
    if (!result.id) {
      logEvent("takeover-failed", (item.filename || item.url) + " — ack tanpa id; unduhan Chrome dipertahankan");
      return result;
    }
    setInflight(item.id, { phase: "menunggu status Getto", remoteId: result.id });
    const observed = await waitForTakeover(result.id);
    if (!observed.ok) {
      logEvent("takeover-failed", (item.filename || item.url) + " — " + observed.reason +
        "; unduhan Chrome dipertahankan");
      // Bersihkan item yang sudah terlanjur masuk antrean Getto.
      await cancelRemote(result.id);
      return result;
    }
    // Download bisa sudah selesai saat polling selesai: cancel boleh gagal,
    // erase tetap dilakukan agar tidak tertinggal di riwayat Chrome.
    setInflight(item.id, { phase: "membersihkan unduhan Chrome" });
    try {
      await chrome.downloads.cancel(item.id);
    } catch (e) {
      logEvent("takeover-cancel-skip", String((e && e.message) || e));
    }
    try {
      await chrome.downloads.erase({ id: item.id });
      logEvent("takeover-ok", (item.filename || item.url) + " via " +
        (result.transport || "?") + " (status: " + observed.status + ")");
    } catch (e) {
      logEvent("takeover-cleanup-error", String((e && e.message) || e));
    }
    return result;
  } finally {
    clearInflight(item.id);
  }
}

// Pending tersimpan sebagai MAP di storage.local, keyed by notificationId,
// sehingga notifikasi lama tidak menimpa notifikasi baru.
async function addPending(pending) {
  const cfg = await chrome.storage.local.get({ [PENDING_KEY]: {} }).catch(() => ({}));
  const raw = cfg[PENDING_KEY];
  const map = (raw && typeof raw === "object" && !Array.isArray(raw)) ? { ...raw } : {};
  const now = Date.now();
  for (const [key, value] of Object.entries(map)) {
    if (now - (value?.createdAt || 0) > PENDING_TTL_MS) delete map[key];
  }
  map[pending.notificationId] = pending;
  const keys = Object.keys(map).sort((a, b) => (map[a].createdAt || 0) - (map[b].createdAt || 0));
  while (keys.length > MAX_PENDING) {
    delete map[keys.shift()];
  }
  await chrome.storage.local.set({ [PENDING_KEY]: map })
    .catch((e) => logEvent("storage-error", "simpan pending: " + String((e && e.message) || e)));
}

async function askBeforeTakeover(item) {
  const notificationId = "getto-takeover-" + Date.now() + "-" + item.id;
  const pending = {
    notificationId,
    createdAt: Date.now(),
    item: {
      id: item.id,
      url: item.url,
      filename: item.filename || "",
      fileSize: item.fileSize || item.totalBytes || 0,
      referrer: item.referrer || ""
    }
  };
  await addPending(pending);
  try {
    await chrome.notifications.create(notificationId, {
      type: "basic",
      iconUrl: "icons/icon-128.png",
      title: "Alihkan unduhan ke Getto?",
      message: (pending.item.filename || pending.item.url) + " • " + hostOf(item.url),
      buttons: [{ title: "Kirim ke Getto" }, { title: "Biarkan Chrome" }]
    });
    logEvent("takeover-ask", pending.item.filename || pending.item.url);
  } catch (e) {
    await removePending(notificationId)
      .catch((e2) => logEvent("storage-error", "hapus pending: " + String((e2 && e2.message) || e2)));
    logEvent("takeover-ask-error", String((e && e.message) || e));
  }
}

async function removePending(notificationId) {
  const cfg = await chrome.storage.local.get({ [PENDING_KEY]: {} }).catch(() => ({}));
  const map = cfg[PENDING_KEY] || {};
  if (map[notificationId]) {
    delete map[notificationId];
    await chrome.storage.local.set({ [PENDING_KEY]: map })
    .catch((e) => logEvent("storage-error", "simpan pending: " + String((e && e.message) || e)));
  }
}

// Set dibatasi dan dibersihkan: onButtonClicked + onClosed bisa dipicu bersamaan.
const handledAsks = new Map(); // notificationId -> timestamp
function rememberHandled(id) {
  const now = Date.now();
  for (const [key, at] of handledAsks) {
    if (now - at > PENDING_TTL_MS) handledAsks.delete(key);
  }
  handledAsks.set(id, now);
  while (handledAsks.size > MAX_HANDLED) {
    handledAsks.delete(handledAsks.keys().next().value);
  }
}

async function resolveAsk(accepted, notificationId) {
  if (!notificationId) return;
  if (handledAsks.has(notificationId)) return;
  rememberHandled(notificationId);
  const cfg = await chrome.storage.local.get({ [PENDING_KEY]: {} }).catch(() => ({}));
  const map = cfg[PENDING_KEY] || {};
  const pending = map[notificationId];
  if (!pending) return;
  delete map[notificationId];
  await chrome.storage.local.set({ [PENDING_KEY]: map })
    .catch((e) => logEvent("storage-error", "simpan pending: " + String((e && e.message) || e)));
  await chrome.notifications?.clear?.(notificationId)
    ?.catch((e) => logEvent("notification-error", String((e && e.message) || e)));
  if (!accepted) {
    logEvent("takeover-skipped", pending.item.filename || pending.item.url);
    return;
  }
  const tabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true }).catch(() => []);
  await handoffTakeover(pending.item, tabs[0]);
}

// Safari Web Extension tidak menyediakan chrome.notifications. Daftarkan
// listener hanya bila API-nya ada agar ekstensi tetap termuat.
chrome.notifications?.onButtonClicked?.addListener((notificationId, index) => {
  resolveAsk(index === 0, notificationId);
});
chrome.notifications?.onClicked?.addListener((notificationId) => {
  resolveAsk(true, notificationId);
});
chrome.notifications?.onClosed?.addListener((notificationId) => {
  resolveAsk(false, notificationId);
});

// Metadata (fileSize/filename) sering belum tersedia di onCreated. Kumpulkan
// kandidat, lalu evaluasi setelah onChanged menyediakan metadata final.
const candidates = new Map();        // downloadId -> { item, decided }
const candidateTimers = new Map();   // downloadId -> timeout
const candidateFirstSeen = new Map();

function pruneCandidates() {
  const now = Date.now();
  for (const [id, entry] of candidates) {
    if (entry.decided || now - (candidateFirstSeen.get(id) || 0) > CANDIDATE_MAX_WAIT_MS + 2000) {
      const timer = candidateTimers.get(id);
      if (timer) clearTimeout(timer);
      candidates.delete(id);
      candidateTimers.delete(id);
      candidateFirstSeen.delete(id);
    }
  }
}

function scheduleCandidate(id) {
  const existing = candidateTimers.get(id);
  if (existing) clearTimeout(existing);
  const first = candidateFirstSeen.get(id) || Date.now();
  const remaining = Math.max(0, CANDIDATE_MAX_WAIT_MS - (Date.now() - first));
  const delay = Math.min(CANDIDATE_SETTLE_MS, remaining);
  const timer = setTimeout(() => evaluateCandidate(id), delay);
  candidateTimers.set(id, timer);
}

function isTakeoverCandidate(item, cfg) {
  const ext = String(item.filename || "").split(".").pop().toLowerCase();
  const size = Number(item.fileSize || item.totalBytes || 0) || 0;
  const min = Number(cfg.minBytes) || TAKEOVER_MIN_BYTES;
  return TAKEOVER_EXTS.includes(ext) || size >= min;
}

async function evaluateCandidate(id) {
  const entry = candidates.get(id);
  if (!entry || entry.decided) return;
  entry.decided = true;
  candidates.delete(id);
  const timer = candidateTimers.get(id);
  if (timer) clearTimeout(timer);
  candidateTimers.delete(id);
  candidateFirstSeen.delete(id);

  const item = entry.item;
  if (!isHttpUrl(item.url)) { await rejectUrl(item.url, "download"); return; }
  const cfg = await chrome.storage.sync.get({ takeover: true, gettoEnabled: true, minBytes: TAKEOVER_MIN_BYTES })
    .catch(() => ({ takeover: true, gettoEnabled: true, minBytes: TAKEOVER_MIN_BYTES }));
  if (cfg.gettoEnabled === false || !cfg.takeover) return;
  if (!isTakeoverCandidate(item, cfg)) {
    logEvent("takeover-skip", "metadata final: " + (item.filename || item.url) +
      " (" + (item.fileSize || item.totalBytes || 0) + " B)");
    return;
  }

  const decision = await takeoverDecision(item.url);
  if (decision === "ask") { await askBeforeTakeover(item); return; }
  if (decision === "deny") return;
  const tabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true }).catch(() => []);
  await handoffTakeover(item, tabs[0]);
}

chrome.downloads?.onCreated?.addListener(async (item) => {
  try {
    const cfg = await chrome.storage.sync.get({ takeover: true, gettoEnabled: true, minBytes: TAKEOVER_MIN_BYTES })
      .catch(() => ({ takeover: true, gettoEnabled: true, minBytes: TAKEOVER_MIN_BYTES }));
    if (cfg.gettoEnabled === false || !cfg.takeover) return;
    if (!item || item.id == null || !isHttpUrl(item.url)) return;
    pruneCandidates();
    candidates.set(item.id, {
      decided: false,
      item: {
        id: item.id,
        url: item.url,
        filename: item.filename || "",
        fileSize: Number(item.fileSize || item.totalBytes || 0) || 0,
        totalBytes: Number(item.totalBytes || 0) || 0,
        referrer: item.referrer || ""
      }
    });
    candidateFirstSeen.set(item.id, Date.now());
    scheduleCandidate(item.id);
  } catch (e) {
    logEvent("takeover-created-error", String((e && e.message) || e));
  }
});

// onDeterminingFilename dipakai untuk melengkapi metadata kandidat lebih awal
// (nama akhir sering baru tersedia di sini). Nama file tetap dikembalikan apa
// adanya — perilaku download Chrome tidak diubah.
// Listener ini sinkron: `suggest` harus dipanggil sebelum listener kembali
// (Chrome mensyaratkan return true untuk pemanggilan asinkron).
chrome.downloads?.onDeterminingFilename?.addListener((item, suggest) => {
  try {
    if (item && item.id != null) {
      const entry = candidates.get(item.id);
      if (entry && !entry.decided && item.filename) {
        entry.item.filename = item.filename;
        scheduleCandidate(item.id);
      }
    }
    suggest(item && item.filename ? { filename: item.filename } : {});
  } catch (e) {
    logEvent("takeover-filename-error", String((e && e.message) || e));
    try { suggest(); } catch {}
  }
});

// Filter: hanya perubahan metadata yang relevan dengan keputusan takeover.
chrome.downloads?.onChanged?.addListener((delta) => {
  if (!delta || delta.id == null) return;
  const entry = candidates.get(delta.id);
  if (!entry || entry.decided) return;
  const watched = ["filename", "fileSize", "totalBytes", "currentBytes", "referrer", "url"];
  if (!watched.some((key) => Object.prototype.hasOwnProperty.call(delta, key))) return;
  const item = entry.item;
  if (typeof delta.filename === "string") item.filename = delta.filename;
  if (delta.totalBytes && delta.totalBytes.current != null) item.totalBytes = Number(delta.totalBytes.current) || 0;
  if (delta.fileSize && delta.fileSize.current != null) item.fileSize = Number(delta.fileSize.current) || 0;
  if (delta.currentBytes && delta.currentBytes.current != null) {
    item.fileSize = Math.max(item.fileSize, Number(delta.currentBytes.current) || 0);
  }
  if (delta.referrer && typeof delta.referrer.current === "string") item.referrer = delta.referrer.current;
  if (delta.url && typeof delta.url.current === "string") item.url = delta.url.current;
  scheduleCandidate(delta.id);
});

// Shortcut keyboard: kirim halaman aktif tanpa membuka popup.
chrome.commands?.onCommand?.addListener(async (command) => {
  if (command !== "send-page") return;
  const tabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true }).catch(() => []);
  const url = tabs[0]?.url || "";
  if (!isHttpUrl(url)) { await rejectUrl(url, "shortcut-send-page"); return; }
  await sendToGetto(url, tabs[0]);
});

// Wizard diagnosis: tiap tahap dicatat memakai marker logEvent yang sama
// dengan log harian, lalu popup menampilkan tahap mana yang gagal.
async function runDiagnostics() {
  const stages = [];
  const add = (name, ok, detail) => {
    const text = String(detail || "").slice(0, 200);
    stages.push({ name, ok: !!ok, detail: text });
    logEvent("diagnose-" + name, (ok ? "ok" : "gagal") + (text ? " — " + text.slice(0, 120) : ""));
    return !!ok;
  };
  const finish = () => ({
    ok: stages.length === 4 && stages.every((s) => s.ok),
    stages,
    failedStage: (stages.find((s) => !s.ok) || {}).name || null,
    extensionVersion: APP_VERSION
  });

  let version = "";
  try {
    const h = await nativeSend({ action: "hello" });
    version = String(h?.version || "");
    add("hello", h && h.ok !== false, (h && h.message) || "native host merespon");
  } catch (e) {
    add("hello", false, String((e && e.message) || e));
  }

  const token = await getToken();
  add("token", !!token, token ? "token tersedia" : "token kosong — periksa hello / ID ekstensi");
  if (!token) return finish();

  try {
    const p = await httpPing(token);
    add("ping", true, "v" + (version || p?.version || "?"));
  } catch (e) {
    add("ping", false, String((e && e.message) || e));
    return finish();
  }

  try {
    const s = await httpGet("/status", token);
    add("status", true, "aktif " + Number(s.active || 0) + " • antre " + Number(s.queued || 0));
    await refreshBadge();
  } catch (e) {
    add("status", false, String((e && e.message) || e));
  }
  return finish();
}

// Versi "universal" dari list-media: scripting dulu, content script fallback.
function collectMediaInPage() {
  const seen = new Set();
  const out = [];
  const push = (url, poster, title, kind) => {
    if (!url || seen.has(url) || !/^https?:\/\//i.test(url)) return;
    seen.add(url);
    out.push({ url, poster: poster || "", title: title || "", kind });
  };
  document.querySelectorAll("video").forEach((v) => {
    const src = v.currentSrc || v.src || (v.querySelector("source") || {}).src || "";
    if (src) push(src, v.poster || "", document.title || "", "video");
  });
  document.querySelectorAll("img").forEach((img) => {
    const src = img.currentSrc || img.src || "";
    if (src && (img.naturalWidth || 0) >= 120) push(src, src, img.alt || document.title || "", "image");
  });
  document.querySelectorAll("a[href]").forEach((el) => {
    const u = el.href || "";
    if (/(\.mp4|\.webm|\.mov|\.mkv|\.mp3|\.zip|\.pdf|\.dmg|\.pkg|\.iso)($|[?#])/i.test(u))
      push(u, "", (el.textContent || "").trim().slice(0, 80) || document.title || "", "file");
  });
  return out.slice(0, 20);
}

async function collectMedia(tab) {
  if (tab && tab.id != null && chrome.scripting && typeof chrome.scripting.executeScript === "function") {
    try {
      const res = await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: collectMediaInPage });
      const list = res && res[0] && Array.isArray(res[0].result) ? res[0].result : [];
      if (list.length) return list;
    } catch (e) {
      logEvent("scripting-error", "media: " + String((e && e.message) || e));
    }
  }
  try {
    return (await chrome.tabs.sendMessage(tab.id, { type: "list-media" })) || [];
  } catch (e) {
    logEvent("content-script-error", "media: " + String((e && e.message) || e));
    return [];
  }
}

function fail(e) {
  return { ok: false, message: String((e && e.message) || e) };
}

// Dipanggil popup.js: kirim tab / URL, profil browser, dan status koneksi.
chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  // Tolak pesan dari ekstensi / halaman lain yang mendapatkan runtime.sendMessage.
  if (!sender || sender.id !== chrome.runtime.id) return;

  if (msg?.type === "save-profile") {
    saveProfile(msg.profile).then((n) => sendResponse({ ok: true, hints: n }), (e) => sendResponse(fail(e)));
    return true;
  }
  if (msg?.type === "send-tab") {
    saveProfile(msg.profile)
      .then(() => chrome.tabs.query({ active: true, lastFocusedWindow: true }))
      .then(async (tabs) => {
        const url = tabs[0]?.url || "";
        if (!isHttpUrl(url)) { sendResponse(await rejectUrl(url, "send-tab")); return; }
        sendResponse(await sendToGetto(url, tabs[0], msg.profile));
      })
      .catch((e) => { logEvent("send-tab-error", String((e && e.message) || e)); sendResponse(fail(e)); });
    return true;
  }
  if (msg?.type === "send-url") {
    if (!isHttpUrl(msg.url)) { rejectUrl(msg.url, "send-url").then(sendResponse); return true; }
    saveProfile(msg.profile)
      .then(() => chrome.tabs.query({ active: true, lastFocusedWindow: true }))
      .then(async (tabs) => sendResponse(await sendToGetto(msg.url, tabs[0], msg.profile)))
      .catch((e) => { logEvent("send-url-error", String((e && e.message) || e)); sendResponse(fail(e)); });
    return true;
  }
  if (msg?.type === "send-urls") {
    // Batch: satu panggilan /add dengan `urls` alih-alih N request berurutan.
    const urls = dedupeUrls(Array.isArray(msg.urls) ? msg.urls : [], 200);
    if (!urls.length) { rejectUrl("(batch)", "send-urls").then(sendResponse); return true; }
    saveProfile(msg.profile)
      .then(() => chrome.tabs.query({ active: true, lastFocusedWindow: true }))
      .then(async (tabs) => {
        const tab = tabs && tabs[0];
        const r = await sendToGetto(urls[0], tab, msg.profile, urls.slice(1));
        sendResponse({ ...r, count: urls.length });
      })
      .catch((e) => { logEvent("send-urls-error", String((e && e.message) || e)); sendResponse(fail(e)); });
    return true;
  }
  if (msg?.type === "ping-host") {
    checkConnection().then(sendResponse, (e) => sendResponse(fail(e)));
    return true;
  }
  if (msg?.type === "status") {
    fetchStatus().then(sendResponse, (e) => sendResponse(fail(e)));
    return true;
  }
  if (msg?.type === "diagnose") {
    runDiagnostics().then(sendResponse, (e) => sendResponse(fail(e)));
    return true;
  }
  if (msg?.type === "takeover-list") {
    sendResponse({ ok: true, items: listInflight() });
    return true;
  }
  if (msg?.type === "list-media") {
    chrome.tabs.query({ active: true, lastFocusedWindow: true })
      .then((tabs) => collectMedia(tabs && tabs[0]))
      .then((list) => sendResponse({ ok: true, list }), (e) => sendResponse(fail(e)));
    return true;
  }
  if (msg?.type === "send-all") {
    chrome.tabs.query({ active: true, lastFocusedWindow: true }).then(async (tabs) => {
      const tab = tabs && tabs[0];
      if (!tab) { sendResponse({ ok: false, message: "Tidak ada tab aktif" }); return; }
      const links = await collectPageLinks(tab, false);
      if (!links.length) {
        sendResponse(await rejectUrl(tab.url, "page-links"));
        return;
      }
      sendResponse(await sendAllLinks(links, tab, msg.profile));
    }).catch((e) => { logEvent("send-all-error", String((e && e.message) || e)); sendResponse(fail(e)); });
    return true;
  }
  if (msg?.type === "open-sheet") {
    getToken().then(async (token) => {
      if (!token) {
        await chrome.tabs.create({ url: "getto://add" });
        logEvent("fallback-used", "open-sheet (tanpa token)");
        return { ok: true, fallback: true, transport: "scheme", warning: "Tidak ada token — getto:// dibuka tanpa cookie/UA." };
      }
      try {
        await httpSend("/open-sheet", {}, token);
        return { ok: true, transport: "http" };
      } catch (e) {
        logEvent("http-error", "open-sheet: " + String((e && e.message) || e));
        await chrome.tabs.create({ url: "getto://add" });
        return { ok: true, fallback: true, transport: "scheme", warning: "HTTP gagal — getto:// dibuka tanpa cookie/UA." };
      }
    }).then(sendResponse, (e) => { logEvent("open-sheet-error", String((e && e.message) || e)); sendResponse(fail(e)); });
    return true;
  }
  if (msg?.type === "get-log") {
    chrome.storage.local.get({ [LOG_KEY]: [] }).then(
      (cfg) => sendResponse({ ok: true, log: cfg[LOG_KEY] || [] }),
      (e) => sendResponse({ ok: false, error: String(e) })
    );
    return true;
  }
  if (msg?.type === "clear-log") {
    chrome.storage.local.set({ [LOG_KEY]: [] }).then(
      () => sendResponse({ ok: true }),
      (e) => sendResponse({ ok: false, error: String(e) })
    );
    return true;
  }
});

// Hook kecil untuk node:test (tidak dipakai browser). Memungkinkan pengujian
// perilaku nyata tanpa mem-bundel ulang service worker.
const __test = {
  sendToGetto,
  waitForTakeover,
  runDiagnostics,
  collectLinksInPage,
  contextUrl,
  listInflight,
  APP_VERSION,
  MIN_APP_VERSION
};
