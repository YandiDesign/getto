#!/usr/bin/env node
// Siapkan bundel ekstensi Safari dari sumber chrome-extension/.
//
// Safari tidak memakai manifest yang sama: `key`/`nativeMessaging` tidak
// didukung, dan ekstensi harus dibungkus ke dalam aplikasi macOS lewat
// `safari-web-extension-converter`. Skrip ini menyalin sumber ke
// build/safari-extension/ dengan manifest yang disesuaikan, lalu mencetak
// perintah konversinya. Kode JS tetap satu sumber (tidak diduplikasi).

import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const source = join(root, "chrome-extension");
const output = join(root, "build", "safari-extension");

const manifest = JSON.parse(readFileSync(join(source, "manifest.json"), "utf8"));

// Buang yang tidak dikenal Safari Web Extension.
delete manifest.key;
manifest.permissions = (manifest.permissions ?? []).filter((p) =>
  ["contextMenus", "activeTab", "cookies", "storage", "scripting", "alarms"]
    .includes(p)
);

rmSync(output, { recursive: true, force: true });
mkdirSync(output, { recursive: true });
cpSync(source, output, {
  recursive: true,
  filter: (path) => {
    const name = path.split("/").pop();
    if (["manifest.json", "manifest-firefox.json", "background-firefox.js",
         "package.json", "tests"].includes(name)) return false;
    return !name.startsWith(".getto");
  }
});
writeFileSync(join(output, "manifest.json"), JSON.stringify(manifest, null, 2) + "\n");

console.log(`Bundel Safari siap: ${output}`);
console.log("Konversi ke proyek Xcode (butuh Xcode):");
console.log(`  xcrun safari-web-extension-converter "${output}" \\`);
console.log("    --app-name Getto --bundle-identifier com.getto.app.safari \\");
console.log("    --macos-only --swift --no-open --no-prompt --force");
