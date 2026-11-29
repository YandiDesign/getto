// Service worker: context menu, takeover downloads Native Messaging + HTTP token + fallback URL scheme.
const HOST = "com.getto.host";
const TAKEOVER_EXTS = ["zip", "dmg", "pkg", "iso", "mp4", "mkv", "webm"];
const TAKEOVER_MIN_BYTES = 50 * 1024 * 1024;
const LOG_KEY = "getto.log";
const LOG_MAX = 120;
const TOKEN_KEY = "getto.token";
const PROFILE_KEY = "getto.profile";
const STATUS_KEY = "getto.status";
const PENDING_KEY = "getto.pending";
const LOCAL_HTTP = "http://127.0.0.1:17842";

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
  const status = {
    ok: !!token,
    version,
    transport: token ? "native + HTTP" : "scheme",
    error: token ? "" : "native host tidak memberikan token — kirim via getto:// tanpa cookie"
  };
  await chrome.storage.local.set({ [TOKEN_KEY]: token, [STATUS_KEY]: status }).catch(() => {});
  return { token, version };
}

async function getToken() {
  const cfg = await chrome.storage.local.get({ [TOKEN_KEY]: "" }).catch(() => ({}));
  return cfg[TOKEN_KEY] || "";
}

async function setStatus(status) {
  await chrome.storage.local.set({ [STATUS_KEY]: status }).catch(() => {});
  return status;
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
  if (url) await sendToGetto(url, tab);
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

async function sendToGetto(url, tab, passedProfile, extraUrls) {
  const enabled = await chrome.storage.sync.get({ gettoEnabled: true })
    .then((c) => c.gettoEnabled !== false).catch(() => true);
  if (!enabled) return { ok: false, message: "Getto nonaktif" };
  const [cookies, profile] = await Promise.all([
    getCookies(url).catch(() => ""),
    browserProfile(passedProfile).catch(() => ({ hints: {} }))
  ]);
  const hintsCount = Object.keys(profile.hints || {}).length;
  const payload = { action: "add", url, urls: extraUrls || [], cookies, referer: tab?.url || "", profile };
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
  try { return new URL(url).hostname.replace(/^www\./, ""); } catch { return ""; }
}

async function takeoverDecision(url) {
  const cfg = await chrome.storage.sync.get({ siteRules: {}, askBeforeTakeover: false })
    .then((c) => c).catch(() => ({ siteRules: {}, askBeforeTakeover: false }));
  const host = hostOf(url);
  const rule = (cfg.siteRules || {})[host];
  if (rule === "deny") return "deny";
  if (rule === "allow") return "allow";
  return cfg.askBeforeTakeover ? "ask" : "allow";
}

// Hanya hapus unduhan Chrome SETELAH Getto memberi ack positif (bukan fallback).
async function handoffTakeover(item, tab) {
  const result = await sendToGetto(item.url, tab);
  if (result && result.ok && !result.fallback) {
    try {
      await chrome.downloads.cancel(item.id);
      await chrome.downloads.erase({ id: item.id });
      logEvent("takeover-ok", (item.filename || item.url) + " via " + (result.transport || "?"));
    } catch (e) {
      logEvent("takeover-cleanup-error", String((e && e.message) || e));
    }
  } else {
    logEvent("takeover-failed", (item.filename || item.url) +
      " — " + ((result && result.warning) || (result?.message || "ack negatif")) + "; unduhan Chrome dipertahankan");
  }
  return result;
}

async function askBeforeTakeover(item) {
  const notificationId = "getto-takeover-" + Date.now() + "-" + item.id;
  const pending = {
    notificationId,
    item: { id: item.id, url: item.url, filename: item.filename || "", fileSize: item.fileSize || 0 }
  };
  await chrome.storage.local.set({ [PENDING_KEY]: pending }).catch(() => {});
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
    await chrome.storage.local.remove(PENDING_KEY).catch(() => {});
    logEvent("takeover-ask-error", String((e && e.message) || e));
  }
}

const handledAsks = new Set();

async function resolveAsk(accepted, notificationId) {
  // onButtonClicked dan onClosed bisa ikut dipicai untuk notifikasi yang sama.
  if (notificationId && handledAsks.has(notificationId)) return;
  if (notificationId) handledAsks.add(notificationId);
  const cfg = await chrome.storage.local.get({ [PENDING_KEY]: null }).catch(() => ({}));
  const pending = cfg[PENDING_KEY];
  if (!pending) return;
  if (notificationId && pending.notificationId !== notificationId) return;
  await chrome.storage.local.remove(PENDING_KEY).catch(() => {});
  await chrome.notifications.clear(pending.notificationId).catch(() => {});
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

chrome.downloads.onCreated.addListener(async (item) => {
  const cfg = await chrome.storage.sync.get({ takeover: true, gettoEnabled: true, minBytes: TAKEOVER_MIN_BYTES })
    .catch(() => ({ takeover: true, gettoEnabled: true, minBytes: TAKEOVER_MIN_BYTES }));
  if (cfg.gettoEnabled === false) return;
  if (!cfg.takeover || !item.url || item.url.startsWith("blob:")) return;
  const ext = (item.filename?.split(".").pop() || "").toLowerCase();
  const big = (item.fileSize || 0) >= (cfg.minBytes || TAKEOVER_MIN_BYTES);
  if (!(TAKEOVER_EXTS.includes(ext) || big)) return;

  const decision = await takeoverDecision(item.url);
  if (decision === "deny") {
    logEvent("takeover-denied", hostOf(item.url) + " — aturan situs");
    return;
  }
  if (decision === "ask") {
    await askBeforeTakeover(item);
    return;
  }
  const tabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true }).catch(() => []);
  await handoffTakeover(item, tabs[0]);
});

// Shortcut keyboard: kirim halaman aktif tanpa membuka popup.
chrome.commands.onCommand.addListener(async (command) => {
  if (command !== "send-page") return;
  const tabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true }).catch(() => []);
  if (tabs[0]) await sendToGetto(tabs[0].url || "", tabs[0]);
});

// Dipanggil popup.js: kirim tab / URL, profil browser, dan status koneksi.
chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg?.type === "save-profile") {
    saveProfile(msg.profile).then((n) => sendResponse({ ok: true, hints: n }));
    return true;
  }
  if (msg?.type === "send-tab") {
    saveProfile(msg.profile).then(() => chrome.tabs.query({ active: true, lastFocusedWindow: true })).then(async (tabs) => {
      const r = await sendToGetto(tabs[0]?.url || "", tabs[0], msg.profile);
      sendResponse(r);
    });
    return true;
  }
  if (msg?.type === "send-url" && msg.url) {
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
      let links = [];
      try { links = (await chrome.tabs.sendMessage(tab.id, { type: "page-links" })) || []; } catch {}
      links = [...new Set(links.filter((u) => /^https?:\/\//i.test(u)))].slice(0, 200);
      if (!links.length) { sendResponse({ ok: false, message: "Tidak ada link di halaman ini" }); return; }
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
