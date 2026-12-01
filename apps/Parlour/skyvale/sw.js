/* Skyvale 2.0: Isles of the Wind - Offline Service Worker (Painted Diorama Edition) */
const CACHE_NAME = 'skyvale-v3-diorama';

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
  './apple-touch-icon.png',
  './assets/manifest.json',
  './assets/autumn_tree.webp',
  './assets/berry_bush.webp',
  './assets/boss_golem.webp',
  './assets/boulder.webp',
  './assets/bramble_imp.webp',
  './assets/brazier_lit.webp',
  './assets/brazier_unlit.webp',
  './assets/chest_closed.webp',
  './assets/chest_open.webp',
  './assets/cottage.webp',
  './assets/glider_wing.webp',
  './assets/hero.webp',
  './assets/lantern_post.webp',
  './assets/observatory_dome.webp',
  './assets/path_flagstone_a.webp',
  './assets/path_flagstone_b.webp',
  './assets/pet_cloud_fox.webp',
  './assets/pet_gale_corgi.webp',
  './assets/pine_tree.webp',
  './assets/sakura_tree.webp',
  './assets/shrine_arch.webp',
  './assets/shrine_pillar.webp',
  './assets/slime_dew.webp',
  './assets/slime_ember.webp',
  './assets/tex_cliff.webp',
  './assets/tex_meadow.webp',
  './assets/tex_sky.webp',
  './assets/windmill_tower.webp'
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
