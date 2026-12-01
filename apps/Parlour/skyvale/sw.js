/* Skyvale 2.0: Isles of the Wind - Cloudflare-Safe Offline Service Worker */
const CACHE_NAME = 'skyvale-v2.0.0';

/* IMPORTANT: Never include './index.html' (Cloudflare Pages 308 redirects break cache.addAll) */
const PRECACHE_ASSETS = [
  './',
  './styles.css',
  './voxels.js',
  './renderer.js',
  './world.js',
  './combat.js',
  './puzzles.js',
  './pets.js',
  './audio.js',
  './game.js',
  './manifest.webmanifest',
  './icon-192.png',
  './icon-512.png',
  './apple-touch-icon.png'
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then((cache) => cache.addAll(PRECACHE_ASSETS))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(
        keys.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k))
      ))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;

  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  event.respondWith(
    caches.match(req, { ignoreSearch: true }).then((cached) => {
      if (cached) return cached;
      return fetch(req).then((networkRes) => {
        if (networkRes && networkRes.status === 200 && networkRes.type === 'basic') {
          const clone = networkRes.clone();
          caches.open(CACHE_NAME).then((cache) => cache.put(req, clone));
        }
        return networkRes;
      }).catch(() => {
        if (req.mode === 'navigate') {
          return caches.match('./');
        }
        return new Response('Offline', { status: 503, statusText: 'Offline' });
      });
    })
  );
});
