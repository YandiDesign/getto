// Service worker (ES module): context menu, takeover Native Messaging + HTTP token + fallback URL scheme.
import {
  isHttpUrl,
  normalizeHost,
  resolveSiteRule,
  dedupeUrls,
  isVersionBelow,
  normalizePriority
} from "./utils.js";

const HOST = "com.getto.host";
const TAKEOVER_EXTS = ["zip", "dmg", "pkg", "iso", "mp4", "mkv", "webm"];
const TAKEOVER_MIN_BYTES = 50 * 1024 * 1024; // ambang tetap 50 MB
const TAKEOVER_POLL_MAX = 20;                 // 20 x 500 ms = ~10 detik
const TAKEOVER_POLL_MS = 500;
const TAKEOVER_DONE_STATES = new Set(["downloading", "seeding", "completed"]);
const MIN_APP_VERSION = "1.1";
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

// ---------- log ringkas (untuk diagnosis, bisa disalin dari popup) ----------
async function logEvent(type, detail) {
  try {
    const entry = { t: new Date().toISOString(), type, detail: String(detail || "").slice(0, 300) };
    const cfg = await chrome.storage.local.get({ [LOG_KEY]: [] }).catch(() => ({}));
    const list = cfg[LOG_KEY] || [];
    list.push(entry);
    while (list.length > LOG_MAX) list.shift();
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
  }).catch(() => {});
  return { token, version: status.appVersion };
}

async function getToken() {
  const cfg = await chrome.storage.local.get({ [TOKEN_KEY]: "" }).catch(() => ({}));
  return cfg[TOKEN_KEY] || "";
}

async function setStatus(status) {
  const version = status.appVersion || status.version || (await getAppVersion());
  const out = withVersionInfo(status, version);
  await chrome.storage.local.set({ [STATUS_KEY]: out, [APP_VERSION_KEY]: out.appVersion }).catch(() => {});
  return out;
}

// Badge toolbar: jumlah link yang berhasil dikirim (di-reset saat popup dibuka).
async function updateBadge(delta) {
  try {
    const cfg = await chrome.storage.local.get({ gettoBadge: 0 });
    const next = Math.min(99, Number(cfg.gettoBadge || 0) + delta);
    await chrome.storage.local.set({ gettoBadge: next });
    await chrome.action.setBadgeText({ text: next > 0 ? String(next) : "" });
    await chrome.action.setBadgeBackgroundColor({ color: "#1f6feb" });
  } catch {}
}

async function fetchStatus() {
  const token = await getToken();
  if (!token) return { ok: false, error: "token belum tersedia" };
  try {
    const r = await httpGet("/status", token);
    const active = Number(r.active || 0) + Number(r.queued || 0);
    await chrome.action.setBadgeText({ text: active > 0 ? String(Math.min(99, active)) : "" });
    return { ok: true, ...r };
  } catch (e) {
    return { ok: false, error: String((e && e.message) || e) };
  }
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
      signal: ctrl.signal
    });
    if (!res.ok) throw new Error("http " + res.status);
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
    const res = await fetch(LOCAL_HTTP + "/ping", { headers, signal: ctrl.signal });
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
    return setStatus({
      ok: true,
      version: version || String(p?.version || ""),
      transport: "native + HTTP",
      error: ""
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
  chrome.contextMenus.create({ id: "getto-page", title: "Kirim halaman ini ke Getto", contexts: ["page", "video"] });
}

chrome.runtime.onInstalled.addListener((details) => {
  // `update` bisa mengganti judul/id menu; hapus dulu agar tidak dobel.
  if (details.reason === "update") {
    chrome.contextMenus.removeAll(() => createMenus());
  } else {
    createMenus();
  }
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  const url = info.linkUrl || info.pageUrl;
  if (!url) return;
  if (!isHttpUrl(url)) { await rejectUrl(url, "context-menu"); return; }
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
    accept: String(profile.accept || " ").slice(0, 200),
    acceptLanguage: String(profile.acceptLanguage || "").slice(0, 200),
    hints: {}
  };
  for (const [k, v] of Object.entries(profile.hints || {})) {
    if (/^Sec-CH-UA/i.test(k) && typeof v === "string" && v) clean.hints[k] = v.slice(0, 500);
  }
  await chrome.storage.local.set({ [PROFILE_KEY]: clean }).catch(() => {});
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
async function sendToGetto(url, tab, passedProfile, extraUrls, downloadMeta) {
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
    urls: extraUrls || [],
    cookies,
    referer: tab?.url || "",
    profile,
    priority: await getPriority()
  };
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
        await chrome.storage.local.remove(TOKEN_KEY).catch(() => {});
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
      await updateBadge(Number(resp.count) || 1);
      return { ...resp, transport: "http", cookiesSent: !!cookies, hintsSent: hintsCount };
    }
    if (resp) logEvent("http-error", resp.message || "http gagal");
  } else {
    // Tanpa token: jangan kirim HTTP (tidak ada auth), jangan klaim native terkirim.
    logEvent("token-missing", "hello tidak menghasilkan token — lewati HTTP");
  }

  // 2) Cadangan terakhir: URL scheme SAJA (cookie/UA/client hint sengaja tidak ikut).
  //    Selalu memicu dialog "open with" — itu keamanan browser, tidak bisa dimatikan.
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

// Fase 2: /add hanya mengatakan "terantri". Tunggu status nyata sebelum
// membatalkan unduhan Chrome. Timeout/gagal → unduhan Chrome dipertahankan.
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

async function handoffTakeover(item, tab) {
  const result = await sendToGetto(item.url, tab, undefined, undefined, {
    filename: item.filename || "",
    fileSize: item.fileSize || item.totalBytes || 0,
    referrer: item.referrer || ""
  });
  if (!(result && result.ok && !result.fallback)) {
    logEvent("takeover-failed", (item.filename || item.url) + " — " +
      ((result && (result.warning || result.message)) || "ack negatif") + "; unduhan Chrome dipertahankan");
    return result;
  }
  if (!result.id) {
    logEvent("takeover-failed", (item.filename || item.url) + " — ack tanpa id; unduhan Chrome dipertahankan");
    return result;
  }
  const observed = await waitForTakeover(result.id);
  if (!observed.ok) {
    logEvent("takeover-failed", (item.filename || item.url) + " — " + observed.reason +
      "; unduhan Chrome dipertahankan");
    return result;
  }
  // Download bisa sudah selesai saat polling selesai: cancel boleh gagal,
  // erase tetap dilakukan agar tidak tertinggal di riwayat Chrome.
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
  await chrome.storage.local.set({ [PENDING_KEY]: map }).catch(() => {});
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
    await removePending(notificationId).catch(() => {});
    logEvent("takeover-ask-error", String((e && e.message) || e));
  }
}

async function removePending(notificationId) {
  const cfg = await chrome.storage.local.get({ [PENDING_KEY]: {} }).catch(() => ({}));
  const map = cfg[PENDING_KEY] || {};
  if (map[notificationId]) {
    delete map[notificationId];
    await chrome.storage.local.set({ [PENDING_KEY]: map }).catch(() => {});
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
  await chrome.storage.local.set({ [PENDING_KEY]: map }).catch(() => {});
  await chrome.notifications.clear(notificationId).catch(() => {});
  if (!accepted) {
    logEvent("takeover-skipped", pending.item.filename || pending.item.url);
    return;
  }
  const tabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true }).catch(() => []);
  await handoffTakeover(pending.item, tabs[0]);
}

chrome.notifications.onButtonClicked.addListener((notificationId, index) => {
  resolveAsk(index === 0, notificationId);
});
chrome.notifications.onClicked.addListener((notificationId) => {
  resolveAsk(true, notificationId);
});
chrome.notifications.onClosed.addListener((notificationId) => {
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

chrome.downloads.onCreated.addListener(async (item) => {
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

// Filter: hanya perubahan metadata yang relevan dengan keputusan takeover.
chrome.downloads.onChanged.addListener((delta) => {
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
chrome.commands.onCommand.addListener(async (command) => {
  if (command !== "send-page") return;
  const tabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true }).catch(() => []);
  const url = tabs[0]?.url || "";
  if (!isHttpUrl(url)) { await rejectUrl(url, "shortcut-send-page"); return; }
  await sendToGetto(url, tabs[0]);
});

// Dipanggil popup.js: kirim tab / URL, profil browser, dan status koneksi.
chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg?.type === "save-profile") {
    saveProfile(msg.profile).then((n) => sendResponse({ ok: true, hints: n }));
    return true;
  }
  if (msg?.type === "send-tab") {
    saveProfile(msg.profile).then(() => chrome.tabs.query({ active: true, lastFocusedWindow: true })).then(async (tabs) => {
      const url = tabs[0]?.url || "";
      if (!isHttpUrl(url)) { sendResponse(await rejectUrl(url, "send-tab")); return; }
      const r = await sendToGetto(url, tabs[0], msg.profile);
      sendResponse(r);
    });
    return true;
  }
  if (msg?.type === "send-url") {
    if (!isHttpUrl(msg.url)) { rejectUrl(msg.url, "send-url").then(sendResponse); return true; }
    saveProfile(msg.profile).then(() => chrome.tabs.query({ active: true, lastFocusedWindow: true })).then(async (tabs) => {
      const r = await sendToGetto(msg.url, tabs[0], msg.profile);
      sendResponse(r);
    });
    return true;
  }
  if (msg?.type === "ping-host") {
    checkConnection().then(sendResponse);
    return true;
  }
  if (msg?.type === "status") {
    fetchStatus().then(sendResponse);
    return true;
  }
  if (msg?.type === "reset-badge") {
    chrome.storage.local.set({ gettoBadge: 0 })
      .then(() => chrome.action.setBadgeText({ text: "" }))
      .then(() => sendResponse({ ok: true }));
    return true;
  }
  if (msg?.type === "send-all") {
    chrome.tabs.query({ active: true, lastFocusedWindow: true }).then(async (tabs) => {
      const tab = tabs && tabs[0];
      if (!tab) { sendResponse({ ok: false, message: "Tidak ada tab aktif" }); return; }
      let rawLinks = [];
      try { rawLinks = (await chrome.tabs.sendMessage(tab.id, { type: "page-links" })) || []; } catch {}
      // Link berasal dari content script → validasi + dedupe terpusat di sini.
      const links = dedupeUrls(rawLinks, 200);
      if (!links.length) {
        sendResponse(await rejectUrl(rawLinks[0] || tab.url, "content-script:page-links"));
        return;
      }
      const result = await sendToGetto(links[0], tab, msg.profile, links.slice(1));
      sendResponse({ ...result, count: links.length });
    }).catch((e) => sendResponse({ ok: false, message: String(e) }));
    return true;
  }
  if (msg?.type === "open-sheet") {
    getToken().then(async (token) => {
      if (!token) {
        await chrome.tabs.create({ url: "getto://add" });
        logEvent("fallback-used", "open-sheet (tanpa token)");
        return { ok: true, fallback: true, transport: "scheme", warning: "Tidak ada token — getto:// dibuka tanpa cookie/UA." };
      }
      return httpSend("/open-sheet", {}, token).then(
        () => ({ ok: true, transport: "http" }),
        async (e) => {
          logEvent("http-error", "open-sheet: " + String((e && e.message) || e));
          await chrome.tabs.create({ url: "getto://add" });
          return { ok: true, fallback: true, transport: "scheme", warning: "HTTP gagal — getto:// dibuka tanpa cookie/UA." };
        }
      );
    }).then(sendResponse);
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
