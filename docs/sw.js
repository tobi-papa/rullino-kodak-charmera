// Keeps a copy of the page so Rullino also opens without a connection.
const CACHE = "rullino", FILES = ["./", "style.css", "strings.js", "core.js", "video.js", "app.js", "manifest.webmanifest", "icon-180.png", "icon-192.png", "icon-512.png"];

self.addEventListener("install", event => {
  self.skipWaiting();
  event.waitUntil(caches.open(CACHE).then(cache => cache.addAll(FILES)));
});
self.addEventListener("activate", event => event.waitUntil(self.clients.claim()));

// Newest version first, the copy when offline.
self.addEventListener("fetch", event => {
  if (event.request.method !== "GET" || new URL(event.request.url).origin !== location.origin) return;
  event.respondWith((async () => {
    const cache = await caches.open(CACHE);
    try {
      const fresh = await fetch(event.request, { cache: "no-cache" });
      if (fresh.ok) await cache.put(event.request, fresh.clone());
      return fresh;
    } catch {
      return await cache.match(event.request, { ignoreSearch: true }) ?? Response.error();
    }
  })());
});
