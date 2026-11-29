// Content script: hanya deteksi media untuk popup (tanpa tombol melayang agar tidak mengganggu tampilan web).
// Halaman saat ini SENGaja tidak dimasukkan sebagai item "video" — tombol Kirim sudah ada di popup.

// MV3 service worker tidak bisa dipercaya memiliki navigator.userAgentData.
// Kumpulkan client hint di sini (konteks halaman) lalu kirim ke background.
function browserProfile() {
  const nav = navigator;
  const uad = nav.userAgentData;
  const hints = {};
  if (uad && uad.brands && uad.brands.length) {
    hints["Sec-CH-UA"] = uad.brands.map((b) => `"${b.brand}";v="${b.version}"`).join(", ");
    hints["Sec-CH-UA-Mobile"] = uad.mobile ? "?1" : "?0";
    if (uad.platform) hints["Sec-CH-UA-Platform"] = `"${uad.platform}"`;
  }
  return {
    userAgent: nav.userAgent || "",
    accept: "*/*",
    acceptLanguage: (nav.languages && nav.languages.length ? nav.languages : [nav.language || "en"]).slice(0, 3).join(","),
    hints
  };
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg?.type === "list-media") {
    chrome.runtime.sendMessage({ type: "save-profile", profile: browserProfile() }, () => void chrome.runtime.lastError);
    const seen = new Set();
    const out = [];
    const push = (url, poster, title, kind) => {
      if (!url || seen.has(url)) return;
      seen.add(url);
      out.push({ url, poster: poster || "", title: title || "", kind });
    };
    document.querySelectorAll("video").forEach((v) => {
      const src = v.currentSrc || v.src || (v.querySelector("source") || {}).src || "";
      if (src) push(src, v.poster || "", document.title || "", "video");
    });
    document.querySelectorAll("img").forEach((img) => {
      const src = img.currentSrc || img.src || "";
      if (src && (img.naturalWidth || 0) >= 120)
        push(src, src, img.alt || document.title || "", "image");
    });
    document.querySelectorAll("a[href]").forEach((el) => {
      const u = el.href || "";
      if (/(\.mp4|\.webm|\.mov|\.mkv|\.mp3|\.zip|\.pdf|\.dmg|\.pkg|\.iso)($|[?#])/i.test(u))
        push(u, "", (el.textContent || "").trim().slice(0, 80) || document.title || "", "file");
    });
    sendResponse(out.slice(0, 20));
  }
  if (msg?.type === "page-links") {
    const links = [];
    const seen = new Set();
    document.querySelectorAll("a[href]").forEach((el) => {
      const url = el.href || "";
      if (!/^https?:\/\//i.test(url) || seen.has(url)) return;
      seen.add(url);
      links.push(url);
    });
    sendResponse(links.slice(0, 200));
  }
});
