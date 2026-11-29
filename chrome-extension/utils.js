// Fungsi murni (tanpa API Chrome / DOM) — dipakai background.js, popup.js, dan node:test.
// Tidak ada dependency eksternal.

// Versi ekstensi (sama dengan `version` di manifest.json) dan versi aplikasi
// Getto minimal yang dibutuhkan untuk fitur takeover penuh.
export const APP_VERSION = "1.1.0";
export const MIN_APP_VERSION = "1.1";

const HOST_RE = /^[a-z0-9.\-[\]:]+$/i;

// Host yang dianggap valid: localhost, IPv4/IPv6 literal, atau hostname ber-label.
export function isSafeHost(host) {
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
export function isHttpUrl(raw) {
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
export function normalizeHost(raw) {
  if (typeof raw !== "string") return "";
  const s = raw.trim().toLowerCase();
  if (!s) return "";
  const candidate = /^https?:\/\//i.test(s) ? s : "https://" + s;
  if (!isHttpUrl(candidate)) return "";
  try { return new URL(candidate).hostname.replace(/^www\./, ""); } catch { return ""; }
}

// Resolusi aturan situs: deny > allow > ask (askBeforeTakeover).
export function resolveSiteRule(host, rules, askBeforeTakeover) {
  const key = normalizeHost(host) || String(host || "").toLowerCase();
  const rule = rules && typeof rules === "object" && !Array.isArray(rules) ? rules[key] : undefined;
  if (rule === "deny") return "deny";
  if (rule === "allow") return "allow";
  return askBeforeTakeover ? "ask" : "allow";
}

// Filter + dedupe link dari content script / halaman, dengan batas jumlah.
export function dedupeUrls(input, limit = 200) {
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
export function parseVersion(raw) {
  if (typeof raw === "number") raw = String(raw);
  if (typeof raw !== "string") return null;
  const m = raw.trim().match(/^v?(\d+)\.(\d+)(?:\.(\d+))?/);
  if (!m) return null;
  return { major: Number(m[1]), minor: Number(m[2]), patch: m[3] ? Number(m[3]) : 0 };
}

// -1 lebih lama, 0 sama/tidak dikenali, 1 lebih baru.
export function compareVersion(raw, other) {
  const a = parseVersion(raw);
  const b = parseVersion(other);
  if (!a || !b) return 0;
  if (a.major !== b.major) return a.major < b.major ? -1 : 1;
  if (a.minor !== b.minor) return a.minor < b.minor ? -1 : 1;
  if (a.patch !== b.patch) return a.patch < b.patch ? -1 : 1;
  return 0;
}

// Versi tidak dikenali dianggap aman (tidak memunculkan peringatan palsu).
export function isVersionBelow(raw, minimum) {
  return compareVersion(raw, minimum) < 0;
}

export function normalizePriority(raw) {
  const v = String(raw || "").toLowerCase();
  if (v === "low" || v === "rendah") return "low";
  if (v === "high" || v === "tinggi") return "high";
  return "normal";
}

// Nilai numerik untuk payload HTTP `/add` (Swift menerima NSNumber, bukan String).
// Konfigurasi di chrome.storage TETAP disimpan sebagai string ("low"/"normal"/"high").
// Konvensi Getto (DownloadItem.swift): 0 = tinggi, 1 = normal, 2 = rendah.
export function priorityToNumber(raw) {
  const p = normalizePriority(raw);
  if (p === "high") return 0;
  if (p === "low") return 2;
  return 1;
}

// Validasi JSON impor aturan situs. Mengembalikan null bila tidak valid.
export function normalizeSiteRules(input) {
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
