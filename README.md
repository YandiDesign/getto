<div align="center">
  <img src="assets/getto-logo.png" alt="Getto" width="140">
  <h1>Getto — Download Manager Native untuk macOS</h1>
</div>

Getto adalah download manager native untuk macOS (**universal: Intel x86_64
dan Apple Silicon arm64**, macOS 13+). Prinsipnya sederhana: **tempel link →
terunduh**, dengan tampilan dan perilaku khas aplikasi bawaan Apple.

**Privasi:** tidak ada telemetri atau pengiriman data ke server pihak ketiga.

---

## Pembaruan terbaru (Sprint 0–5)

- **Sprint 5 (keamanan & pemulihan):** validasi resume **ETag/Last-Modified**
  (file tidak tercampur versi), **Perbarui Link** untuk URL kedaluwarsa tanpa
  mengulang dari nol, pemulihan setelah **tidur/bangun** dan ganti jaringan,
  **segmentasi dinamis** (fallback satu koneksi bila server tanpa Range),
  **SFTP**, **Metalink mirror** (`.metalink`/`.meta4`), cek ruang disk
  yang sudah ada kini memakai sisa byte, **quarantine Gatekeeper** dipertahankan
  saat ekstraksi, peringatan **sertifikat bermasalah** dan **ekstensi ganda /
  karakter bidi** yang menipu, **tag Finder**, **mode privat**, **hemat daya**
  (baterai/Low Power Mode/hotspot), deteksi **HLS/DASH** (tanpa DRM) diarahkan
  ke yt-dlp, aksi **Shortcut** setelah selesai, dan **aturan folder per domain**.
  Ekstensi kini tahan dimuat di Safari (API yang tidak ada dijaga); skrip
  `scripts/build-safari-extension.mjs` menyiapkan bundel Safari.
- **Keandalan:** header HTTP di-kanonicalisasi (cookie/auth tidak lagi dobel),
  retry tidak menyisakan gid aria2 lama, torrent `seeding` pulih setelah restart,
  yt-dlp punya watchdog (idle 180 s / maks 6 jam), aria2 memakai port bebas dari
  OS dan memvalidasi identitas sebelum mengirim token.
- **Keamanan:** ekstraksi arsip kini menolak `..`, path absolut, dan symlink;
  checksum gagal-baca tidak lagi menghapus file valid; token bisa dirotasi;
  server loopback memvalidasi `Host`, `Origin`, token constant-time, dan rate
  limit; log menyamarkan cookie ganda, userinfo URL, dan kontrol nama file.
- **Antarmuka:** toolbar jendela yang sebenarnya, `.searchable` + panel filter
  lanjutan (situs/tanggal/ukuran), mode **Table** sebagai layout ketiga, Undo
  native (`⌘Z`) untuk semua jalur hapus, panel **Jadwal & Batas** di detail,
  aksesibilitas keyboard/VoiceOver serta Dynamic Type yang diperbaiki.
- **Browser:** prioritas dari popup kini benar-benar berpengaruh (0 = tinggi),
  "Semua" bekerja di situs mana pun, klik kanan video mengirim URL medianya,
  multi-paste di popup, diagnosis koneksi, health check tiap 5 menit, takeover
  tanpa dialog "open with", serta background Firefox yang benar-benar aktif.
- **Tooling:** helper ditandatangani semua dan diverifikasi via hash, skema test
  diperbaiki, CI memblokir bila test < 44, notarisasi memakai keychain profile.
- **Perbaikan regresi:** yt-dlp kini benar-benar mengunduh (prefix `after_move:`
  pada `--print` — tanpa itu yt-dlp masuk mode simulasi), aria2 kembali bisa
  start (token tetap disertakan dalam `getVersion`), video tidak lagi menunggu
  aria2, ekstensi tidak lagi mengirim `urls: []` yang membuat `/add` balas 400,
  dan manifest Chrome/Firefox dipisah agar tidak ditolak Chrome.
- **Dock & skala UI:** ikon Dock menampilkan **progress bar** agregat (berbobot
  ukuran) + badge jumlah unduhan aktif; Pengaturan → Umum punya **Skala
  antarmuka** 75–200%. Teks memakai point size bulat dari Dynamic Type × skala
  (Core Text hinting) — tidak pakai `scaleEffect`, jadi tetap tajam.

---

## Tangkapan layar

<div align="center">
  <img src="screenshot/02-list-utama.png" alt="Daftar unduhan" width="820">
  <br><br>
  <img src="screenshot/06-panel-detail.png" alt="Panel detail unduhan" width="820">
  <br><br>
  <img src="screenshot/05-tampilan-grid.png" alt="Tampilan grid" width="820">
  <br><br>
  <img src="screenshot/08-multi-pilih.png" alt="Mode multi-pilih" width="820">
</div>

| Tampilan | Isi |
|---|---|
| [Daftar unduhan](screenshot/02-list-utama.png) | Sidebar + filter, kartuGlass dengan progres/kecepatan, panel detail, kartu kecepatan live. |
| [Panel detail](screenshot/06-panel-detail.png) | Statistik, aksi (Finder / Quick Look / Salin Link), dan sumber (situs, link berkas, file lokal). |
| [Tampilan grid](screenshot/05-tampilan-grid.png) | Grid dua kolom untuk daftar yang panjang. |
| [Urutan](screenshot/04-urutkan.png) | Urutkan: terbaru, terlama, A–Z, Z–A, ukuran terbesar/terkecil. |
| [Multi-pilih](screenshot/08-multi-pilih.png) | Centang beberapa unduhan lalu hapus sekaligus (pilih hapus file atau hanya dari daftar). |
| [Menu kartu](screenshot/07-menu-konteks.png) | Klik kanan / tombol `…`: pause, resume, unduh ulang, salin link, Quick Look, buka file, tampilkan di Finder, hapus. |

---

## Daftar Isi

- [Pembaruan terbaru](#pembaruan-terbaru-sprint-05)
- [Tangkapan layar](#tangkapan-layar)
- [Fitur utama](#fitur-utama)
- [Cara memakai](#cara-memakai)
- [Jendela utama](#jendela-utama)
- [Pengaturan](#pengaturan)
- [Ekstensi Chrome](#ekstensi-chrome)
- [Pintasan keyboard](#pintasan-keyboard)
- [Troubleshooting](#troubleshooting)
- [Untuk developer](#untuk-developer)
- [Batasan yang diketahui](#batasan-yang-diketahui)
- [Lisensi](#lisensi)

---

## Fitur utama

### 1. Download file langsung (HTTP/HTTPS/FTP/SFTP)
- Tempel satu atau banyak link sekaligus (satu link per baris).
- Nama file, ukuran, dan tipe dideteksi otomatis dari server sebelum mulai.
- **Multi-koneksi** per file (default 8 segmen, bisa 1–16) agar cepat, dengan
  **segmentasi dinamis** — file kecil memakai lebih sedikit koneksi, dan server
  yang tidak mendukung Range otomatis diunduh dengan satu koneksi.
- **Pause, resume, retry**, dan unduhan lanjut otomatis setelah aplikasi
  ditutup/dibuka lagi, setelah komputer tidur, atau saat jaringan berganti.
- **Validasi resume (ETag/Last-Modified):** bila isi file di server berubah,
  unduhan dimulai ulang alih-alih menyambung byte dari dua versi berbeda.
- **Perbarui Link…**: ganti URL yang kedaluwarsa (link bertanda tangan) tanpa
  kehilangan data yang sudah terunduh; validator dipakai untuk memastikan file
  yang sama. Header per-item dibuang bila host berubah agar cookie tidak bocor.
- **Metalink / mirror:** buka `.metalink`/`.meta4`; setiap `<file>` menjadi
  item dengan URL cadangan yang dicoba aria2.
- **Antrean** dengan batas unduhan bersamaan + batas kecepatan global opsional.
- Dukungan header kustom, cookie, dan basic auth (bagian *Lanjutan*) untuk
  link yang butuh login.
- Deteksi file duplikat: timpa, ganti nama otomatis, atau lewati.
- **Jadwal mulai unduhan** dan **batas kecepatan per item** di sheet Tambah →
  *Lanjutan* (tidak mengubah batas global).
- Filter sidebar **Dalam Antrean** (queued) untuk melihat unduhan yang menunggu
  giliran.
- **Aksi massal** untuk beberapa unduhan sekaligus: pause, resume, retry, ubah
  prioritas, dan atur jadwal mulai.
- **Undo delete**: setelah menghapus item ada kesempatan membatalkan (item/file
  dikembalikan dari Sampah).

### 2. Download video & audio (YouTube, TikTok, Instagram, X, Facebook, Vimeo, …)
- Mesin ekstraksi **yt-dlp** + **ffmpeg** dibundel di dalam aplikasi
  (tanpa perlu Python/instal tambahan).
- **Pratinjau** otomatis: thumbnail besar, judul, kanal, durasi.
- Pilihan kualitas (Terbaik s.d. 360p), format (MP4/MKV/WEBM), atau
  **audio saja** (MP3/M4A/OPUS/FLAC).
- Pilihan **codec H.264 (kompatibel)** agar hasil bisa diputar dan
  di-Quick Look di Mac Intel (kualitas Best/4K YouTube umumnya AV1).
- Playlist/kanal, subtitle (embed atau `.srt` terpisah), embed
  thumbnail & metadata.
- Opsi media (kualitas/format/codec/audio) **per-unduhan** kini tidak lagi
  mengubah default global.
- Tombol **Perbarui mesin yt-dlp** di Pengaturan (situs video sering berubah;
  tanpa perlu update aplikasi).

### 3. Torrent & magnet link
- Buka file `.torrent` (drag & drop / dialog / dari Finder) dan magnet link.
- Pilih file di dalam torrent (checkbox) sebelum mengunduh.
- Statistik live: progres, kecepatan unduh/unggah, seeds/peers, rasio, ETA.
- **Seeding status aktif** setelah unduhan selesai (status `seeding`) sampai
  rasio/batas seeding tercapai; bisa dijeda/dilanjutkan seperti unduhan lain.
- Kontrol pause, resume, hapus (+opsi hapus file), dan pengaturan lanjutan
  (port, batas upload/download, DHT, PEX, enkripsi, rasio seeding).

### 4. Mode lambat 🐢 (1 KB/s)
- Tombol kura-kura di toolbar (atau menu *Unduhan*, `⌥⌘L`).
- Membatasi **semua** unduhan menjadi 1 KB/s secara realtime — unduhan tetap
  jalan tapi sangat lemot. Berguna sebagai "pause semu" untuk server yang
  tidak mendukung pause/resume.
- Berlaku langsung tanpa restart unduhan (video dilanjutkan otomatis dari
  `.part`).

### 5. Matikan / tidurkan komputer otomatis
- Pengaturan → Umum → **"Matikan komputer saat semua unduhan selesai"** atau
  **"Tidurkan komputer…"**, atau tombol power ⏻ di toolbar.
- Komputer dimatikan/ditidurkan **60 detik** setelah semua unduhan
  selesai/gagal, didahului notifikasi. Menambah unduhan baru membatalkan jadwal.
- Butuh izin **Aksesibilitas** sekali
  (Pengaturan Sistem → Privasi & Keamanan → Aksesibilitas).

### 6. Pengalaman khas macOS
- Tiga kolom: sidebar → daftar kartu kaca → panel info (atau tampilan awal).
- Mode daftar **dan grid**, sortir (terbaru, terlama, A–Z, Z–A, ukuran),
  pencarian instan.
- **Multi-pilih & hapus massal:** tombol centang di toolbar atau `⌘A` untuk
  mencentang semua, lalu hapus beberapa unduhan sekaligus. Saat menghapus,
  pilihannya: **Hapus File** (berkas ke Sampah) atau **Hapus dari Daftar Saja**
  (berkas tetap di folder unduhan).
- **Quick Look**: klik file lalu tekan **Space**; atau klik kanan → Quick Look.
- **Menu bar extra**: ringkasan kecepatan + unduhan aktif + tempel cepat.
- Badge progres di Dock, notifikasi selesai/gagal (dengan aksi
  *Tampilkan di Finder*), Dark/Light Mode + tampilan manual
  (sistem/terang/gelap), VoiceOver dan **navigasi keyboard penuh** (`⌘F` cari,
  `Space` Quick Look, `⌘A` pilih semua, `Esc` keluar mode pilih).
- **Statistik & empty state kontekstual**: kartu ringkasan di tampilan awal dan
  pesan berbeda untuk antrean kosong, semua selesai, pencarian tanpa hasil, atau
  filter yang tidak cocok. **Filter lanjutan** (status, kategori, situs,
  rentang tanggal/ukuran) melengkapi filter sidebar.
- **Dua bahasa**: Indonesia & Inggris — mengikuti sistem, atau dikunci di
  Pengaturan → Umum → Bahasa.
- **Jalankan saat login** memakai `SMAppService` (Pengaturan → Umum).
- **App Intents / Shortcuts**: *Add Download with Getto*, *Pause All Downloads*,
  *Resume All Downloads*, *Toggle Slow Mode*, *Get Download Status*,
  *Cancel All Downloads*, *Set Speed Limit*, *Schedule Downloads*. Juga tersedia
  di Spotlight.

### 7. Riwayat, prioritas & penjadwalan lanjutan
- **Riwayat** terpisah dari antrean: item selesai diarsipkan otomatis (maks 500
  entri) dan bisa dihapus tanpa mengganggu unduhan aktif.
- **Prioritas antrean** (Tinggi/Normal/Rendah) lewat menu kartu atau panel detail;
  unduhan bisa diurutkan berdasarkan prioritas dan di-*drag* untuk mengatur urutan.
- **Bandwidth scheduler**: batasi kecepatan hanya pada rentang jam tertentu
  (mis. 23.00–07.00, lintas tengah malam didukung).
- **Retry otomatis** untuk gagal jaringan dengan backoff, plus retry saat mesin
  aria2 gagal dinyalakan. Jika mesin tetap gagal, banner di daftar memberi
  tombol *Coba Lagi* — unduhan tidak lagi diam tanpa penjelasan.
- **Verifikasi checksum** (MD5/SHA-256) pada kolom Lanjutan sheet Tambah.
- **Aksi pasca unduhan** opsional: buka file, ekstrak arsip (zip/tar), rapikan
  ke folder per kategori, dan **jalankan Shortcut** pilihan.
- **Aturan folder per domain** (`youtube.com=Video`, satu per baris) di
  Pengaturan → Unduhan; subdomain ikut cocok dengan domain induknya.
- **Tag Finder** (kategori + "Getto") pada file selesai dan **mode privat**
  yang tidak menulis Riwayat.
- **Hemat daya otomatis:** unduhan bersamaan dibatasi menjadi 1 saat memakai
  baterai, Low Power Mode, atau tethering/hotspot.
- **Template nama file** dengan placeholder `{filename}`, `{title}`, `{site}`,
  `{date}`, `{quality}`, `{id}` (Pengaturan → Lanjutan).

### 8. Ekstensi browser lanjutan
- Tombol **Semua** di popup mengirim semua link http(s) di halaman sekaligus
  (dedupe, maks 200).
- Badge toolbar menampilkan jumlah link yang dikirim; ringkasan antrean
  (aktif/antre/selesai/riwayat) ditampilkan di kartu status.
- Shortcut: `⌘⇧G` membuka popup, `⌘⇧U` mengirim halaman aktif langsung.
- **Firefox** didukung lewat ID `moz-extension://` (`browser_specific_settings`
  / `getto@getto.app`); native host Firefox turut dipasang saat **Pasang
  integrasi**.
- **Edge / Chromium lain** memakai ekstensi dan native host yang sama (manifest
  ditulis ke folder Edge, Brave, Chromium, Arc).
- **Safari** (16.4+, Web Extension MV3): jalankan
  `node scripts/build-safari-extension.mjs`, lalu konversi bundelnya dengan
  `safari-web-extension-converter` (perintah lengkap dicetak skrip). Safari
  tidak menyediakan native messaging untuk Web Extension, jadi pengiriman
  memakai HTTP lokal atau skema `getto://`; API yang tidak ada (downloads,
  notifications, commands) dijaga agar ekstensi tetap termuat.

---

## Cara memakai

1. Klik **+** (atau `⌘N`) — isi clipboard otomatis terbaca.
2. Tempel link (boleh banyak, satu per baris) → untuk video muncul pratinjau
   + pilihan kualitas/format → klik **Unduh**.
3. Pantau progres di kartu (bar, ukuran, kecepatan, ETA).
4. Klik kartu untuk melihat detail kanan: statistik, aksi
   (Finder/Buka/Quick Look/Coba Lagi), dan sumber
   (situs web, link berkas, file lokal — semuanya bisa diklik).
5. Klik kanan kartu untuk menu lengkap; seret file `.torrent`/link ke
   jendela atau ikon Dock.
6. Hapus banyak sekaligus: klik tombol centang di toolbar, centang kartu yang
   mau dihapus (`⌘A` = pilih semua, `Esc` = keluar mode pilih), lalu klik
   tong sampah di baris bawah → pilih **Hapus File** atau **Hapus dari Daftar
   Saja**.

---

## Jendela utama

| Area | Isi |
|---|---|
| Sidebar | Semua Unduhan, **Dalam Antrean**, Sedang Berjalan, Selesai, Torrent, Video & Audio, Gagal + Kategori (Dokumen, Arsip, Gambar, Musik, Video, Aplikasi). Angka = jumlah item. |
| Tengah | Kolom cari, judul + ringkasan, toggle daftar/grid + tombol pilih, kartu unduhan (pause/resume sekali klik, menu `…` di tepi), dan baris aksi bawah saat mode pilih aktif. |
| Kanan | Toolbar (+, tempel-cepat, mode lambat, shutdown otomatis, pengaturan, tampilan), panel info item terpilih, atau tampilan awal (ikon, tombol Tempel Link, kartu kecepatan live + grafik). |

---

## Pengaturan (`⌘,`)

| Tab | Isi |
|---|---|
| Umum | Folder unduhan, tampilan, **bahasa**, notifikasi selesai/gagal, aksi pasca unduhan (buka/ekstrak/rapikan/**Shortcut**), **tag Finder**, **mode privat**, **shutdown/tidur otomatis**, **jalankan saat login** (`SMAppService`), catatan privasi. |
| Unduhan | Unduhan bersamaan, segmen per file, batas kecepatan global (bisa dioverride per item), **bandwidth scheduler per jam**, retry otomatis, **validasi resume ETag**, **hemat daya otomatis**, jadwal mulai, **aturan folder per domain**, perilaku duplikat. |
| Video | Kualitas/format/codec/audio default, audio saja, **ID video di nama file (opsional)**, perbarui yt-dlp. |
| Torrent | Port, batas unduh/unggah, DHT, PEX, enkripsi, rasio seeding, handler magnet/`.torrent`. |
| Jaringan | Cookie, username/password basic auth, **proxy HTTP/SOCKS**. |
| Browser | Status ekstensi, ID ekstensi, pasang integrasi, buka folder ekstensi. |
| Lanjutan | **Penampil log di aplikasi** + log eksternal (diredaksi), **template nama file**, **hapus riwayat**, **reset antrean** (hapus semua dengan konfirmasi), info keamanan bundle. |

---

## Ekstensi Chrome

1. Buka `chrome://extensions` → nyalakan **Developer mode** → **Load unpacked**
   → pilih folder `chrome-extension/`.
   Izin **`nativeMessaging` wajib** tercantum di `permissions` manifest — tanpa
   izin ini `hello` ke native host gagal dan pengiriman jatuh ke URL scheme
   (cookie/User-Agent/client hint tidak ikut).
2. Klik ikon puzzle 🧩 → pin 📌 Getto. Salin **ID ekstensi** (32 karakter `a`–`p`).
3. Getto → **Pengaturan (`⌘,`) → Browser** → tempel ID → **Pasang integrasi**
   (status harus *Terpasang*).
4. Uji: klik ikon Getto → kartu status harus **"Terhubung ke Getto ✓"**
   (dengan versi dan transport `native + HTTP`) → klik kanan link →
   **Download dengan Getto**. Kalau belum terhubung, kartu menampilkan
   alasannya dan pengiriman jatuh ke URL scheme.

Urutan jalur pengiriman ekstensi (otomatis, tercatat di Log popup):
`hello` via native messaging → `token` disimpan di `chrome.storage.local` →
HTTP POST `127.0.0.1:17842/add` dengan header `X-Getto-Token` (app harus
berjalan; tanpa dialog, tanpa manifest). Tanpa token, HTTP **dilewati** dan
ekstensi membuka `getto://add?url=<encoded-url>` — **cookie, User-Agent, dan
client hint sengaja TIDAK dikirim**; popup menampilkan peringatan ini. URL
scheme selalu memicu dialog "open with" — itu keamanan browser, tidak bisa
dimatikan dari kode. Baca Log di popup (`hello-error`, `token-missing`,
`http-error`, `fallback-used`) bila status tidak hijau.

### Takeover unduhan & aturan situs

Pengambilalihan unduhan besar (≥ 50 MB atau zip/dmg/pkg/iso/mp4) hanya
membatalkan unduhan Chrome **setelah Getto memberi ack positif**. Bersama URL,
ekstensi meneruskan **filename dan ukuran file** (`fileSize`) agar Getto bisa
memutuskan takeover dan menyiapkan entri antrean.

Alurnya **dua fase**:

1. Kirim item ke Getto → tunggu ack **`accepted`** (bukan sekadar HTTP 200;
   fallback `getto://` tidak dihitung sebagai ack).
2. Setelah ack, ekstensi **mem-poll `/status`** sampai item benar-benar masuk
   antrean/berjalan; baru unduhan Chrome dibatalkan dan dihapus.

Kalau pengiriman gagal, ack negatif, polling tidak mencapai status aktif, atau
cuma sampai ke URL scheme, unduhan Chrome dibiarkan utuh dan kejadiannya
dicatat di Log.

Pengaturan (⚙ di popup) → **Tanya dulu sebelum alihkan** memunculkan
notifikasi konfirmasi; sampai kamu setuju, Chrome tetap mengunduh. **Aturan
situs** berisi `Izinkan` (selalu alihkan) atau `Jangan alihkan` (selalu
biarkan Chrome, mengalahkan opsi tanya).

### Cookie & login otomatis

Ekstensi membaca cookie + referer situs aktif (`chrome.cookies`,
butuh izin eksplisit saat instal) dan mengirimnya ke aplikasi. Aplikasi
meneruskannya sebagai header HTTP (`Cookie`/`Referer`) ke aria2 maupun
yt-dlp — jadi link yang butuh login (milikmu, saat kamu login di Chrome)
tetap bisa diunduh Getto. Cookie tersimpan per-item di antrean lokal dan
tidak dikirim ke mana pun selain situs tujuannya. Cara cek: kirim link dari
Chrome → unduhan yang tadinya 401/403/private menjadi jalan.

### User-Agent asli ikut terkirim (penting untuk situs ketat)

Cookie sesi tidak cukup sendiri: situs seperti Cloudflare mengikat
`cf_clearance` pada **User-Agent + client hint** browser yang menerbitkannya.
Kalau pemunduh memakai UA generik, situs membalas *“Access denied”* /
*“you may need login/cookies”* walau cookie sudah benar.

Karena itu ekstensi mengirim profil browser aslinya bersama cookie:
`User-Agent`, `Accept`, `Accept-Language`, dan — **bila browser
menyediakannya di konteks popup/content script** — `Sec-CH-UA` /
`Sec-CH-UA-Mobile` / `Sec-CH-UA-Platform`. Service worker MV3 tidak bisa
diandalkan memiliki `navigator.userAgentData`, jadi client hint dikumpulkan
di popup/content lalu disimpan ke storage untuk diteruskan ke background.
Header yang tidak tersedia **tidak dikirim** dan popup hanya menampilkan
"+ N client hint ✓" bila benar-benar ikut. Semuanya diteruskan apa adanya ke
aria2 dan yt-dlp per-item (kecuali jalur URL scheme, yang hanya membawa URL).
Tautan yang butuh login tidak perlu UA generik — link yang sama bisa gagal di
browser dan sukses di Getto (atau sebaliknya).

Kalau muncul “Situs memverifikasi browser (Cloudflare)”: buka tautan itu di
browser sampai verifikasi selesai, lalu kirim ulang dari browser (klik kanan →
Download dengan Getto). Cookie dan UA yang baru ikut terkirim. Getto
mendeteksi halaman verifikasi tersebut secara otomatis (status 403/503/429
+ penanda Cloudflare) dan tidak menyimpannya sebagai file unduhan.

Untuk link yang **ditempel manual**, cookie tidak bisa diambil dari browser
oleh Getto — pakai **Pengaturan → Video → Cookie browser otomatis**
(`--cookies-from-browser`, sekali izin Keychain), atau isi cookie manual di
**Pengaturan → Jaringan → Cookie**.

---

## Pintasan keyboard

| Pintasan | Aksi |
|---|---|
| `⌘N` | Tambah unduhan |
| `⌘F` | Cari |
| `⌘,` | Pengaturan |
| `Space` | Quick Look file selesai yang dipilih |
| `Esc` | Tutup panel detail (kembali ke tampilan awal) / keluar mode multi-pilih / tutup dialog hapus |
| `⌘A` | Pilih semua unduhan (saat mode multi-pilih aktif) |
| `⌥⌘P` / `⌥⌘R` | Jeda / lanjutkan semua |
| `⌥⌘L` | Mode lambat on/off |
| `⇧⌘D` | Tampilkan/sembunyikan panel detail |

---

## Troubleshooting

- **Ikon Dock tidak ikut berubah** (cache ikon macOS): lepas tile lama dari
  Dock, lalu:
  ```bash
  touch /Applications/Getto.app && killall Dock
  ```
- **Tombol pengaturan toolbar tidak membuka apa-apa**: pakai `⌘,` (selalu
  bisa). Tombol toolbar memakai selector `showSettingsWindow:` (Ventura+).
- **Pratinjau Space tidak muncul untuk video AV1** (YouTube Best/4K di Intel):
  pilih Codec H.264 saat mengunduh, atau buka dengan IINA/VLC.
- **YouTube minta verifikasi anti-bot**: tunggu sebentar lalu coba lagi, atau
  isi cookie login di Pengaturan → Jaringan.
- **Membuka pertama kali** (ad-hoc sign, tanpa akun Developer): klik kanan
  `Getto.app` → **Buka**, atau:
  ```bash
  xattr -dr com.apple.quarantine /Applications/Getto.app
  ```

---

## Untuk developer

### Persyaratan

- Mac Intel (x86_64) **atau** Apple Silicon (arm64), macOS 13+.
- Xcode 14.3+ (Swift 5.8, deployment target 13.0).
- Koneksi internet (mengambil binary pendukung saat build).

### Universal (Intel + Apple Silicon)

- `Getto` dan `GettoNativeHost` dibangun universal (`ARCHS = arm64 x86_64`,
  `lipo`-verified). Tanpa Rosetta.
- Helper binary dibundel **per-arch** di `Getto/Resources/bin/{x86_64,arm64}/`
  dan dipilih otomatis sesuai slice yang berjalan (`#if arch()`):
  | Helper | x86_64 | arm64 |
  |---|---|---|
  | yt-dlp | universal (satu file) | universal (satu file) |
  | ffmpeg | evermeet static 6.1 | osxexperts static 9.1 |
  | aria2c | conda-forge + 10 dylib | conda-forge + 10 dylib |
- `scripts/fetch-binaries.sh` mengisi kedua arch; `scripts/build.sh`
  membangun universal penuh.
- Slice ARM **terverifikasi struktur** (Mach-O arm64, rpath `@loader_path`,
  codesign) di mesin Intel; uji jalan pertama di Mac Apple Silicon akan
  mengonfirmasi runtime ARM.

### Cara build

```bash
# 1. Ambil binary pendukung (kedua arch)
bash scripts/fetch-binaries.sh

# 2. Build Release universal + codesign ad-hoc
bash scripts/build.sh
# hasil: build/Getto.app

# 3. Buat DMG
bash scripts/make-dmg.sh
# hasil: build/Getto.dmg
```

Build manual:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project Getto.xcodeproj -scheme Getto -configuration Release build
```

Semua helper unduhan ditandatangani ad-hoc + hardened runtime oleh
`fetch-binaries.sh` (ffmpeg juga), lalu ditandatangani ulang di dalam `.app`
oleh `build.sh` — termasuk semua executable di `Contents/Resources/bin/`.

### Notarisasi (opsional)

Butuh akun Apple Developer dan `.app`/DMG yang ditandatangani dengan sertifikat
**Developer ID Application** (build ad-hoc di atas hanya untuk lokal):

```bash
# Opsi A: Apple ID + app-specific password
export APPLE_ID="you@example.com" APPLE_TEAM_ID="XXXXXXXXXX" APPLE_APP_PASSWORD="xxxx-xxxx-xxxx-xxxx"
# Opsi B: App Store Connect API key
# export APPLE_API_KEY="KEYID" APPLE_API_ISSUER="ISSUERID" APPLE_API_KEY_PATH="/path/AuthKey_KEYID.p8"

bash scripts/notarize.sh Getto.dmg
# default bila tanpa argumen: build/Getto.dmg
```

Skrip mengirim via `xcrun notarytool submit --wait`, men-staple tiket dengan
`xcrun stapler staple`, lalu memverifikasi `.app` di DMG dengan
`spctl -a -vv -t install`. Kredensial dibaca dari environment saja — jangan
disimpan di repository.

### CI

`.github/workflows/ci.yml` berjalan pada push dan pull request (macOS, memilih
Xcode 15/14.3 bila tersedia): mengambil helper binary, menjalankan test Swift
(`GettoTests`), build Release, dan test Node ekstensi bila
`chrome-extension/tests/` tersedia.
Workflow tidak meng-upload artefak atau memakai rahasia.

### Arsitektur kode

```
Getto/            # App, Models, Engines, Services, Views, ViewModels, NativeHost, Resources
chrome-extension/ # ekstensi MV3 (background, popup, content, icons)
scripts/          # fetch-binaries.sh, build.sh, make-dmg.sh, notarize.sh
.github/workflows/ # ci.yml (push + pull request)
```

- Protokol `DownloadEngine` memisahkan UI dari mesin HTTP/FTP/torrent;
  `MediaEngine` memakai siklus proses yt-dlp yang dijalankan lewat
  `EngineProcessManager` (progres streaming + watchdog), bukan RPC.
- Satu mesin `aria2c` via JSON-RPC untuk HTTP/FTP/Torrent/magnet
  (alternatif libtorrent ditolak karena butuh wrapper C++).
- `MediaEngine` membungkus yt-dlp + ffmpeg (pratinjau, kualitas, playlist,
  subtitle, limit-rate, embed metadata).
- State JSON di `~/Library/Application Support/Getto/` (antrean pulih
  setelah restart); debug via menu Bantuan → Tampilkan Log.
- Keamanan: HTTP server hanya di **loopback** `127.0.0.1:17842`, memvalidasi
  `Host` dan `Origin`, dilindungi token 256-bit dari native messaging (header
  `X-Getto-Token`, perbandingan constant-time, rate limit 24 req/10 detik).
  Cookie dan kredensial HTTP disimpan di **Keychain**; token koneksi disimpan
  dalam file mode `0600` yang di-*lock* lintas-proses (`flock`) dan selalu
  di-`fchmod` saat dibaca (bisa dirotasi lewat `/rotate-token`). Log otomatis
  **diredaksi** (query URL, userinfo, cookie ganda, dan header sensitif).
- Unit test: **68 test** di `GettoTests/GettoCoreTests.swift` (58) dan
  `GettoSecurityTests.swift` (10) memakai `@testable import Getto`, mencakup
  sanitasi/kanonicalisasi header, redaksi log (cookie ganda & userinfo URL),
  normalisasi Google Drive, checksum (termasuk penolakan hex pendek), bandwidth
  scheduler (lintas tengah malam), validasi ID ekstensi, filter skema URL,
  sanitasi riwayat dan nama file, status takeover, retry, template nama file,
  keputusan resume ETag/Last-Modified, segmentasi dinamis, peringatan ekstensi
  menipu/bidi, parser Metalink, aturan folder domain, tag Finder, dan
  preservasi atribut quarantine. Ekstensi memiliki **18 test Node** dengan mock `chrome.*` untuk
  `sendToGetto`, payload `/add`, `srcUrl`, takeover 404, dan diagnosis.
  File sementara test dibuat di direktori unik di bawah
  `~/tmp/scratch/getto-tests/` dan dibersihkan setelah tiap test. Jalankan lewat
  `xcodebuild -project Getto.xcodeproj -scheme GettoTests -configuration Debug
  test` (atau `⌘U` di Xcode) dan `npm test` di folder `chrome-extension/`.
- `scripts/verify-helpers.sh` memverifikasi ke-26 helper (hash + codesign +
  universal `yt-dlp`); `scripts/build.sh` menjalankannya otomatis sebelum build
  dan memverifikasi `lipo -archs` pada `Getto` dan `GettoNativeHost`.
- State `QueueManager` diisolasi penuh ke `@MainActor`; helper murni bersifat
  `nonisolated`. Penyimpanan dapat disuntik via protokol `PersistenceStoring`.
- Lihat rencana awal di `prompt.md`.

---

## Batasan yang diketahui

- **HTTP/2 dan HTTP/3** tersedia opsional lewat engine URLSession
  (Pengaturan → Unduhan → *Engine URLSession untuk HTTP(S)*). Default tetap
  `aria2c` yang hanya berbicara HTTP/1.1; FTP/SFTP/torrent selalu aria2.
- **Safari** memerlukan Safari 16.4+ dan konversi bundel via Xcode
  (`safari-web-extension-converter`); tanpa native messaging, pengiriman dari
  Safari memakai HTTP lokal atau skema `getto://`.
- **Widget & Share Extension** sudah disertakan (App Group
  `group.com.getto.app`). **Focus filter** belum ada. Shortcuts/Spotlight dan
  URL scheme tetap tersedia.
- Binary `aria2c` tidak punya rilis resmi static macOS; diambil dari
  conda-forge (atau build dari source — butuh clang).
- Notarisasi Apple butuh akun Developer (opsional) — lihat bagian
  [Notarisasi](#notarisasi-opsional) di atas.
- Tanpa fitur melewati DRM. Pengguna bertanggung jawab atas hak mengunduh
  konten dan kepatuhan pada ketentuan layanan situs & hukum hak cipta.
- Mac Intel tidak bisa memutar/preview video **AV1** (YouTube Best/4K) lewat
  Quick Look/QuickTime — pilih **Codec H.264** atau buka dengan IINA/VLC.

---

## Lisensi

Kode Getto (Swift, JavaScript, skrip build) berlisensi **MIT** — lihat
[LICENSE](LICENSE).

Binary pendukung yang di-bundle saat distribusi (`aria2c`, `ffmpeg`, `yt-dlp`)
berlisensi berlainan: **yt-dlp** = Unlicense (domain publik), **aria2c** dan
**ffmpeg** = GPL-2.0-or-later. Inventaris lengkap + cara memenuhi kewajiban
GPL ada di [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Binary tersebut
dijalankan sebagai proses terpisah (bukan di-link), jadi kode Getto tetap MIT.

### Penggunaan yang bertanggung jawab

Getto adalah alat teknis: ia mengunduh apa pun URL yang kamu berikan. Getto
tidak menyediakan akses ke konten berhak-cipta, **tidak menyediakan tautan
atau daftar menuju konten tertentu**, dan tidak memuat konten apa pun —
semuanya berasal dari URL yang kamu sendiri tempel atau klik.

Kamu bertanggung jawab penuh atas:

- **Memegang hak** atas konten yang kamu unduh (karya sendiri, berlisensi,
  atau dengan izin).
- **Menaati ketentuan layanan** situs asal. Mengunduh dari YouTube, TikTok,
  Instagram, X, atau Facebook secara automate melanggar ToS situs tersebut
  bagi sebagian besar pengguna.
- **Menaati hukum hak cipta** di yurisdiksi kamu. Getto sengaja tidak
  menyediakan fitur untuk melewati DRM, menangkap stream terproteksi, atau
  membongkar proteksi apa pun.

Penyalahgunaan untuk mengunduh konten tanpa hak bukan tanggung jawab Getto
maupun penulisnya.

**Tanpa DRM, tanpa pembongkolan proteksi, tanpa bypass.** Hanya unduhan
konvensional dari URL.
