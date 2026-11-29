// Tes murni tanpa dependency: node --test chrome-extension/tests/background.test.js
import test from "node:test";
import assert from "node:assert/strict";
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
  normalizeSiteRules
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
