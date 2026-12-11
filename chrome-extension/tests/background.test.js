// Tes murni tanpa dependency: node --test chrome-extension/tests/background.test.js
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  isHttpUrl,
  isSafeHost,
  normalizeHost,
  resolveSiteRule,
  dedupeUrls,
  parseVersion,
  compareVersion,
  isVersionBelow,
  normalizePriority,
  normalizeSiteRules,
  priorityToNumber,
  APP_VERSION,
  MIN_APP_VERSION
} from "../utils.js";

test("isHttpUrl: menerima hanya http/https dengan host valid", () => {
  for (const url of [
    "http://example.com",
    "https://example.com/path?x=1#y",
    "https://www.contoh.co.id/unduh.mp4",
    "http://localhost:8080/file",
    "http://127.0.0.1:17842/status?id=abc"
  ]) {
    assert.equal(isHttpUrl(url), true, url);
  }
  for (const url of [
    "data:text/plain,halo",
    "blob:https://example.com/uuid",
    "file:///Users/me/movie.mp4",
    "javascript:alert(1)",
    "ftp://example.com/file.zip",
    "mailto:me@example.com",
    "getto://add?url=x",
    "chrome://settings",
    "http:/example.com",
    "https://",
    "https://-bad.example.com",
    "https://bad..example.com",
    "https://256.1.1.1",
    "https://example .com",
    "",
    null,
    123
  ]) {
    assert.equal(isHttpUrl(url), false, String(url));
  }
});

test("isSafeHost: localhost, IPv4, IPv6, dan hostname ber-label", () => {
  assert.equal(isSafeHost("localhost"), true);
  assert.equal(isSafeHost("127.0.0.1"), true);
  assert.equal(isSafeHost("[::1]"), true);
  assert.equal(isSafeHost("example.com"), true);
  assert.equal(isSafeHost("exa_mple.com"), false);
  assert.equal(isSafeHost("999.1.1.1"), false);
  assert.equal(isSafeHost("a..b"), false);
});

test("normalizeHost: lowercase, buang www dan protokol", () => {
  assert.equal(normalizeHost("https://WWW.Contoh.com/path"), "contoh.com");
  assert.equal(normalizeHost("contoh.com"), "contoh.com");
  assert.equal(normalizeHost("data:text/plain,x"), "");
  assert.equal(normalizeHost("  "), "");
});

test("resolveSiteRule: deny > allow > ask", () => {
  const rules = { "a.com": "deny", "b.com": "allow" };
  assert.equal(resolveSiteRule("https://www.a.com/x", rules, true), "deny");
  assert.equal(resolveSiteRule("b.com", rules, true), "allow");
  assert.equal(resolveSiteRule("c.com", rules, true), "ask");
  assert.equal(resolveSiteRule("c.com", rules, false), "allow");
  assert.equal(resolveSiteRule("c.com", null, false), "allow");
});

test("dedupeUrls: buang URL tidak valid, duplikat, dan batasi jumlah", () => {
  const links = [
    "https://a.com/1",
    "javascript:alert(1)",
    "https://a.com/1",
    " http://b.com/2 ",
    "data:image/png,xxx",
    "https://c.com/3",
    "https://d.com/4"
  ];
  assert.deepEqual(dedupeUrls(links), ["https://a.com/1", "http://b.com/2", "https://c.com/3", "https://d.com/4"]);
  assert.deepEqual(dedupeUrls(links, 2), ["https://a.com/1", "http://b.com/2"]);
  assert.deepEqual(dedupeUrls(null), []);
});

test("parseVersion / compareVersion / isVersionBelow", () => {
  assert.deepEqual(parseVersion("1.1"), { major: 1, minor: 1, patch: 0 });
  assert.deepEqual(parseVersion("v2.3.4 (build 9)"), { major: 2, minor: 3, patch: 4 });
  assert.equal(parseVersion("unknown"), null);
  assert.equal(compareVersion("1.0.9", "1.1"), -1);
  assert.equal(compareVersion("1.1", "1.1"), 0);
  assert.equal(compareVersion("1.2", "1.1"), 1);
  assert.equal(isVersionBelow("1.0", "1.1"), true);
  assert.equal(isVersionBelow("1.1", "1.1"), false);
  assert.equal(isVersionBelow("2.0", "1.1"), false);
  assert.equal(isVersionBelow("??", "1.1"), false);
});

test("normalizePriority: nilai dikenali, sisanya normal", () => {
  assert.equal(normalizePriority("high"), "high");
  assert.equal(normalizePriority("Tinggi"), "high");
  assert.equal(normalizePriority("rendah"), "low");
  assert.equal(normalizePriority(""), "normal");
  assert.equal(normalizePriority("acak"), "normal");
});

test("normalizeSiteRules: validasi JSON impor aturan situs", () => {
  const json = '{"www.A.com":"deny","b.com":"allow"}';
  assert.deepEqual(normalizeSiteRules(json), { "a.com": "deny", "b.com": "allow" });
  assert.deepEqual(normalizeSiteRules({ siteRules: { "a.com": "allow" } }), { "a.com": "allow" });
  assert.equal(normalizeSiteRules("{ bukan json"), null);
  assert.equal(normalizeSiteRules({ "a.com": "bukan-aturan" }), null);
  assert.equal(normalizeSiteRules({ "data:x": "allow" }), null);
  assert.equal(normalizeSiteRules([]), null);
});

test("priorityToNumber: angka untuk payload HTTP (storage tetap string)", () => {
  assert.equal(priorityToNumber("low"), 2);
  assert.equal(priorityToNumber("normal"), 1);
  assert.equal(priorityToNumber("high"), 0);
  assert.equal(priorityToNumber("rendah"), 2);
  assert.equal(priorityToNumber("Tinggi"), 0);
  assert.equal(priorityToNumber("acak"), 1);
});

test("versi ekstensi konsisten dengan manifest (tanpa hardcode)", () => {
  for (const rel of ["../manifest.json", "../manifest-firefox.json"]) {
    const manifest = JSON.parse(readFileSync(new URL(rel, import.meta.url), "utf8"));
    assert.equal(APP_VERSION, manifest.version, rel);
  }
  assert.match(MIN_APP_VERSION, /^\d+\.\d+$/);
});

// ---------- Chrome API palsu supaya background.js bisa diimpor di Node ----------
const events = Object.create(null);
function mockEvent(name) {
  return {
    addListener(fn) { (events[name] || (events[name] = [])).push(fn); },
    fire(...args) { return Promise.all((events[name] || []).map((fn) => fn(...args))); }
  };
}
function storageArea() {
  const data = Object.create(null);
  return {
    data,
    async get(defaults) {
      const out = {};
      for (const [k, v] of Object.entries(defaults || {})) {
        out[k] = Object.prototype.hasOwnProperty.call(data, k) ? data[k] : v;
      }
      return out;
    },
    async set(obj) { Object.assign(data, obj); },
    async remove(key) { delete data[key]; }
  };
}
const localStore = storageArea();
const syncStore = storageArea();

function jsonResponse(body, status = 200) {
  return { ok: status >= 200 && status < 300, status, json: async () => body };
}
const fetchCalls = [];
let fetchHandler = null;
async function defaultFetch(url) {
  const u = new URL(url);
  const key = u.pathname + u.search;
  if (key.startsWith("/status?")) return jsonResponse({ ok: true, status: "completed" });
  const map = {
    "/add": { ok: true, id: "item-1", count: 1 },
    "/status": { ok: true, active: 2, queued: 1, completed: 3 },
    "/ping": { ok: true, version: "1.2" },
    "/open-sheet": { ok: true }
  };
  if (Object.prototype.hasOwnProperty.call(map, key)) return jsonResponse(map[key]);
  return jsonResponse({ ok: false }, 404);
}
globalThis.fetch = async (url, opts) => {
  fetchCalls.push({ url, opts });
  return fetchHandler ? fetchHandler(url, opts, defaultFetch) : defaultFetch(url);
};

let executeScriptResult = [{ result: [] }];
globalThis.chrome = {
  runtime: {
    id: "test-ext-id",
    onInstalled: mockEvent("onInstalled"),
    onMessage: mockEvent("onMessage"),
    async sendNativeMessage() { return { ok: true, token: "tok", version: "1.2" }; }
  },
  contextMenus: { create() {}, removeAll() {}, onClicked: mockEvent("onClicked") },
  notifications: {
    async create() { return "nid"; },
    async clear() {},
    onButtonClicked: mockEvent("onButtonClicked"),
    onClicked: mockEvent("onNotifClicked"),
    onClosed: mockEvent("onNotifClosed")
  },
  downloads: {
    async cancel() {},
    async erase() {},
    onCreated: mockEvent("onCreated"),
    onChanged: mockEvent("onChanged"),
    onDeterminingFilename: mockEvent("onDeterminingFilename")
  },
  commands: { onCommand: mockEvent("onCommand") },
  alarms: { async create() {}, onAlarm: mockEvent("onAlarm") },
  action: { async setBadgeText() {}, async setBadgeBackgroundColor() {} },
  storage: { local: localStore, sync: syncStore },
  tabs: {
    async query() { return [{ id: 1, url: "https://tab.example/page" }]; },
    async create() {},
    async sendMessage() { throw new Error("tidak ada content script"); }
  },
  cookies: { async getAll() { return [{ name: "sid", value: "abc" }]; } },
  scripting: { async executeScript() { return executeScriptResult; } }
};

const bg = await import("../background.js");

function resetState() {
  for (const k of Object.keys(localStore.data)) delete localStore.data[k];
  for (const k of Object.keys(syncStore.data)) delete syncStore.data[k];
  fetchCalls.length = 0;
  fetchHandler = null;
  executeScriptResult = [{ result: [] }];
}
function addBodies() {
  return fetchCalls
    .filter((c) => new URL(c.url).pathname === "/add")
    .map((c) => JSON.parse(c.opts.body));
}
function sendMessage(msg) {
  return new Promise((resolve) => {
    const fn = (events.onMessage || [])[0];
    fn(msg, { id: "test-ext-id" }, resolve);
  });
}
function fireEvent(name, ...args) {
  return Promise.all((events[name] || []).map((fn) => fn(...args)));
}

test("background: payload /add memuat priority angka dan gettoEnabled", async () => {
  for (const [raw, num] of [["low", 2], ["normal", 1], ["high", 0]]) {
    resetState();
    localStore.data["getto.token"] = "tok";
    syncStore.data["gettoPriority"] = raw;
    const r = await bg.__test.sendToGetto("https://a.example/f.mp4", { id: 1, url: "https://tab.example/" });
    assert.equal(r.ok, true, raw);
    const bodies = addBodies();
    assert.equal(bodies.length, 1, raw);
    assert.equal(typeof bodies[0].priority, "number", raw);
    assert.equal(bodies[0].priority, num, raw);
    assert.equal(bodies[0].gettoEnabled, true, raw);
    // Konfigurasi di chrome.storage TETAP string.
    assert.equal(syncStore.data["gettoPriority"], raw);
  }
});

test("background: single link TIDAK mengirim kunci urls kosong", async () => {
  resetState();
  localStore.data["getto.token"] = "tok";
  const r = await bg.__test.sendToGetto("https://a.example/f.mp4", { id: 1, url: "https://tab.example/" });
  assert.equal(r.ok, true);
  const body = addBodies()[0];
  assert.equal(Object.prototype.hasOwnProperty.call(body, "urls"), false);
  assert.equal(body.url, "https://a.example/f.mp4");
});

test("manifest: Chrome & Firefox hanya punya satu background solution", async () => {
  const fs = await import("node:fs");
  const dir = new URL("../", import.meta.url);
  const chrome = JSON.parse(fs.readFileSync(new URL("manifest.json", dir), "utf8"));
  const firefox = JSON.parse(fs.readFileSync(new URL("manifest-firefox.json", dir), "utf8"));
  assert.ok(chrome.background.service_worker, "Chrome butuh service_worker");
  assert.equal(chrome.background.scripts, undefined, "Chrome MV3 menolak background.scripts");
  assert.ok(Array.isArray(firefox.background.scripts), "Firefox butuh background.scripts");
  assert.equal(firefox.background.service_worker, undefined, "Firefox menolak service_worker");
  assert.equal(chrome.key, firefox.key, "ID ekstensi harus stabil di kedua manifest");
});

test("background: srcUrl dipakai untuk konteks video/image", async () => {
  resetState();
  localStore.data["getto.token"] = "tok";
  await fireEvent("onClicked", {
    menuItemId: "getto-media",
    srcUrl: "https://cdn.example/video.mp4",
    linkUrl: "",
    pageUrl: "https://page.example/"
  }, { id: 1, url: "https://page.example/" });
  assert.equal(addBodies().length, 1);
  assert.equal(addBodies()[0].url, "https://cdn.example/video.mp4");
  assert.equal(addBodies()[0].referer, "https://page.example/");

  resetState();
  localStore.data["getto.token"] = "tok";
  await fireEvent("onClicked", {
    menuItemId: "getto-page",
    pageUrl: "https://page.example/",
    srcUrl: ""
  }, { id: 1, url: "https://page.example/" });
  assert.equal(addBodies()[0].url, "https://page.example/");

  // srcUrl tidak valid harus ditolak, bukan dikirim.
  resetState();
  localStore.data["getto.token"] = "tok";
  await fireEvent("onClicked", {
    menuItemId: "getto-media",
    srcUrl: "javascript:alert(1)",
    pageUrl: "https://page.example/"
  }, { id: 1, url: "https://page.example/" });
  assert.equal(addBodies().length, 0);
});

test("background: 404 /status?id= gagal final (tanpa 20x retry)", async () => {
  resetState();
  localStore.data["getto.token"] = "tok";
  let calls = 0;
  fetchHandler = async (url, opts, fallback) => {
    const u = new URL(url);
    if (u.pathname === "/status" && u.search === "?id=missing") {
      calls++;
      return jsonResponse({ ok: false }, 404);
    }
    return fallback(url);
  };
  const started = Date.now();
  const out = await bg.__test.waitForTakeover("missing");
  const elapsed = Date.now() - started;
  assert.equal(out.ok, false);
  assert.match(out.reason, /404/);
  assert.equal(calls, 1);
  assert.ok(elapsed < 2000, "tidak boleh retry ~10 detik; dapat " + elapsed + " ms");
});

test("background: send-all memakai scripting di tab mana pun", async () => {
  resetState();
  localStore.data["getto.token"] = "tok";
  executeScriptResult = [{
    result: ["https://b.example/1", "https://b.example/1", "javascript:alert(1)", "https://b.example/2"]
  }];
  const r = await sendMessage({ type: "send-all", profile: undefined });
  assert.equal(r.ok, true);
  assert.equal(r.count, 2);
  const bodies = addBodies();
  assert.equal(bodies[0].url, "https://b.example/1");
  assert.deepEqual(bodies[0].urls, ["https://b.example/2"]);
});

test("background: diagnosis hello → token → ping → status", async () => {
  resetState();
  localStore.data["getto.token"] = "tok";
  const r = await sendMessage({ type: "diagnose" });
  assert.deepEqual(r.stages.map((s) => s.name), ["hello", "token", "ping", "status"]);
  assert.equal(r.ok, true);
  assert.equal(r.failedStage, null);
});

test("background: onMessage menolak pesan dari ekstensi lain", async () => {
  resetState();
  let called = false;
  events.onMessage[0]({ type: "status" }, { id: "penyusup" }, () => { called = true; });
  await new Promise((resolve) => setTimeout(resolve, 5));
  assert.equal(called, false);
});
