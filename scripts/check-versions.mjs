#!/usr/bin/env node
// Satu sumber kebenaran versi: MARKETING_VERSION di project.pbxproj.
// Info.plist memakai variabel build, sedangkan manifest ekstensi dan
// utils.js harus disamakan manual. Skrip ini gagal bila ada yang menyimpang.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const read = (rel) => readFileSync(join(root, rel), "utf8");
// Hentikan segera: jika hanya `exitCode` yang diset, eksekusi lanjut dan
// error berikutnya (mis. marketing[0] undefined) menyesatkan.
const fail = (msg) => {
  console.error("::error::" + msg);
  process.exit(1);
};

const pbx = read("Getto.xcodeproj/project.pbxproj");
const marketing = [...pbx.matchAll(/MARKETING_VERSION = ([^;]+);/g)].map((m) => m[1].trim());
const build = [...pbx.matchAll(/CURRENT_PROJECT_VERSION = ([^;]+);/g)].map((m) => m[1].trim());
if (!marketing.length || new Set(marketing).size !== 1) {
  fail("MARKETING_VERSION tidak konsisten di project.pbxproj: " + marketing.join(", "));
}
if (!build.length || new Set(build).size !== 1) {
  fail("CURRENT_PROJECT_VERSION tidak konsisten di project.pbxproj: " + build.join(", "));
}
const version = marketing[0];
const buildNumber = build[0];

const plist = read("Getto/Info.plist");
if (!plist.includes("<string>$(MARKETING_VERSION)</string>")) {
  fail("Info.plist harus memakai $(MARKETING_VERSION), bukan versi hardcoded");
}
if (!plist.includes("<string>$(CURRENT_PROJECT_VERSION)</string>")) {
  fail("Info.plist harus memakai $(CURRENT_PROJECT_VERSION), bukan versi hardcoded");
}
// Duplikat key: plist memakai yang terakhir, jadi nilai hardcoded bisa menang
// diam-diam meski `includes` di atas lolos.
for (const key of ["CFBundleVersion", "CFBundleShortVersionString"]) {
  const count = plist.split(`<key>${key}</key>`).length - 1;
  if (count !== 1) fail(`Info.plist punya ${count} entri ${key}; harus tepat 1`);
}

for (const rel of ["chrome-extension/manifest.json", "chrome-extension/manifest-firefox.json"]) {
  const manifest = JSON.parse(read(rel));
  if (manifest.version !== version) {
    fail(`${rel}: version ${manifest.version} != ${version}`);
  }
}

const utils = read("chrome-extension/utils.js");
const appVersion = utils.match(/export const APP_VERSION = "([^"]+)"/)?.[1];
if (appVersion !== version) {
  fail(`chrome-extension/utils.js: APP_VERSION ${appVersion} != ${version}`);
}

const nativeHost = read("Getto/NativeHost/main.swift");
if (/private let appVersion = "\d/.test(nativeHost)) {
  fail("NativeHost/main.swift masih punya versi hardcoded; baca dari Info.plist");
}

if (!process.exitCode) {
  console.log(`Versi konsisten: ${version} (build ${buildNumber})`);
}
