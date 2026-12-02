const offlineCache = "bakery-offline-v1";
const fallback = new URL("bakery-offline.html", self.registration.scope);

self.addEventListener("install", (event) => {
  event.waitUntil(caches.open(offlineCache)
    .then((cache) => cache.add(fallback))
    .then(() => self.skipWaiting()));
});

self.addEventListener("activate", (event) => {
  event.waitUntil(caches.keys()
    .then((keys) => Promise.all(keys
      .filter((key) => key.startsWith("bakery-offline-") && key !== offlineCache)
      .map((key) => caches.delete(key))))
    .then(() => self.clients.claim()));
});

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET" || request.mode !== "navigate" ||
      new URL(request.url).origin !== self.location.origin) return;

  // Personal and checkout data remain governed by the online app and backend.
  event.respondWith(fetch(request).catch(async () =>
    await caches.match(fallback) ??
      new Response("Reconnect to open the bakery.", { status: 503 })));
});
