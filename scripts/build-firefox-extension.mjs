#!/usr/bin/env node
// Hasilkan chrome-extension/background-firefox.js dari utils.js + background.js.
//
// Firefox MV3 tidak mendukung `background.service_worker`, jadi service worker
// ES module harus digabung menjadi satu classic script tanpa import/export.
// Jalankan ulang skrip ini setiap kali background.js atau utils.js berubah.
// CI membandingkan hasilnya agar dua file tidak menyimpang.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const ext = join(root, "chrome-extension");

const header = `// GENERATED FILE — jangan edit langsung.
// Sumber: utils.js + background.js. Dibuat untuk Firefox MV3 yang tidak
// mendukung background.service_worker: classic script tanpa import/export.
// Regenerasi setelah mengubah background.js atau utils.js.
`;

// Buang kata kunci `export` di awal baris (classic script tidak mendukungnya).
function stripExports(source) {
  return source.replace(/^export\s+/gm, "");
}

const utils = stripExports(readFileSync(join(ext, "utils.js"), "utf8"));

let background = readFileSync(join(ext, "background.js"), "utf8");
// Buang blok import dari utils.js; isinya sudah digabung di atas.
background = background.replace(/^import\s*\{[\s\S]*?\}\s*from\s*["'][^"']+["'];?[ \t]*\r?\n(?:\r?\n)*/m, "");
background = stripExports(background);

const output = `${header}\n${utils.trimEnd()}\n\n${background.trimStart()}`;
writeFileSync(join(ext, "background-firefox.js"), output, "utf8");
console.log("background-firefox.js diperbarui");
