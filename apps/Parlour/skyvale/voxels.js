/* Skyvale 2.0 - Procedural Stacked-Voxel 3D Pixel-Art Baker (<60ms startup) */
(function (global) {
  'use strict';

  function parseHex(hex) {
    const n = parseInt(hex.slice(1), 16);
    return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
  }

  function clampByte(v) {
    return v < 0 ? 0 : (v > 255 ? 255 : v | 0);
  }

  function shadeRGB(rgb, mult, addR, addG, addB) {
    return [
      clampByte(rgb[0] * mult + (addR || 0)),
      clampByte(rgb[1] * mult + (addG || 0)),
      clampByte(rgb[2] * mult + (addB || 0))
    ];
  }

  class VoxelBuilder {
    constructor(w, h, layers) {
      this.w = w;
      this.h = h;
      this.layers = layers;
      this.data = new Array(layers);
      for (let z = 0; z < layers; z++) {
        this.data[z] = new Array(w * h).fill(null);
      }
      this.paletteCache = new Map();
    }

    rgb(hex) {
      let c = this.paletteCache.get(hex);
      if (!c) {
        c = parseHex(hex);
        this.paletteCache.set(hex, c);
      }
      return c;
    }

    set(x, y, z, hex) {
      const ix = Math.round(x), iy = Math.round(y), iz = Math.round(z);
      if (ix < 0 || iy < 0 || iz < 0 || ix >= this.w || iy >= this.h || iz >= this.layers) return;
      this.data[iz][iy * this.w + ix] = hex ? this.rgb(hex) : null;
    }

    get(x, y, z) {
      if (x < 0 || y < 0 || z < 0 || x >= this.w || y >= this.h || z >= this.layers) return null;
      return this.data[z][y * this.w + x];
    }

    box(x0, y0, z0, x1, y1, z1, hex) {
      const c = hex ? this.rgb(hex) : null;
      const xa = Math.max(0, Math.floor(Math.min(x0, x1)));
      const xb = Math.min(this.w - 1, Math.floor(Math.max(x0, x1)));
      const ya = Math.max(0, Math.floor(Math.min(y0, y1)));
      const yb = Math.min(this.h - 1, Math.floor(Math.max(y0, y1)));
      const za = Math.max(0, Math.floor(Math.min(z0, z1)));
      const zb = Math.min(this.layers - 1, Math.floor(Math.max(z0, z1)));
      for (let z = za; z <= zb; z++) {
        const layer = this.data[z];
        for (let y = ya; y <= yb; y++) {
          const row = y * this.w;
          for (let x = xa; x <= xb; x++) layer[row + x] = c;
        }
      }
    }

    cyl(cx, cy, r, z0, z1, hex) {
      const c = hex ? this.rgb(hex) : null;
      const r2 = r * r;
      const za = Math.max(0, Math.floor(z0));
      const zb = Math.min(this.layers - 1, Math.floor(z1));
      const xa = Math.max(0, Math.floor(cx - r));
      const xb = Math.min(this.w - 1, Math.ceil(cx + r));
      const ya = Math.max(0, Math.floor(cy - r));
      const yb = Math.min(this.h - 1, Math.ceil(cy + r));
      for (let z = za; z <= zb; z++) {
        const layer = this.data[z];
        for (let y = ya; y <= yb; y++) {
          const dy = y - cy;
          const row = y * this.w;
          for (let x = xa; x <= xb; x++) {
            const dx = x - cx;
            if (dx * dx + dy * dy <= r2) layer[row + x] = c;
          }
        }
      }
    }

    cone(cx, cy, r0, r1, z0, z1, hex, hexAlt) {
      const cA = this.rgb(hex);
      const cB = hexAlt ? this.rgb(hexAlt) : cA;
      const za = Math.max(0, Math.floor(z0));
      const zb = Math.min(this.layers - 1, Math.floor(z1));
      const span = Math.max(1, zb - za);
      for (let z = za; z <= zb; z++) {
        const t = (z - za) / span;
        const r = r0 + (r1 - r0) * t;
        const r2 = r * r;
        const layer = this.data[z];
        for (let y = 0; y < this.h; y++) {
          const dy = y - cy;
          const row = y * this.w;
          for (let x = 0; x < this.w; x++) {
            const dx = x - cx;
            if (dx * dx + dy * dy <= r2) {
              const dapple = ((x * 7 + y * 13 + z * 5) & 7) === 0;
              layer[row + x] = dapple ? cB : cA;
            }
          }
        }
      }
    }

    sphere(cx, cy, cz, rx, ry, rz, hex, hexAlt) {
      const cA = hex ? this.rgb(hex) : null;
      const cB = hexAlt ? this.rgb(hexAlt) : cA;
      const za = Math.max(0, Math.floor(cz - rz));
      const zb = Math.min(this.layers - 1, Math.ceil(cz + rz));
      const ya = Math.max(0, Math.floor(cy - ry));
      const yb = Math.min(this.h - 1, Math.ceil(cy + ry));
      const xa = Math.max(0, Math.floor(cx - rx));
      const xb = Math.min(this.w - 1, Math.ceil(cx + rx));
      for (let z = za; z <= zb; z++) {
        const nz = (z - cz) / Math.max(0.5, rz);
        const nz2 = nz * nz;
        const layer = this.data[z];
        for (let y = ya; y <= yb; y++) {
          const ny = (y - cy) / Math.max(0.5, ry);
          const ny2 = ny * ny;
          const row = y * this.w;
          for (let x = xa; x <= xb; x++) {
            const nx = (x - cx) / Math.max(0.5, rx);
            if (nx * nx + ny2 + nz2 <= 1.0) {
              const dapple = ((x * 11 + y * 5 + z * 3) & 7) === 0;
              layer[row + x] = dapple ? cB : cA;
            }
          }
        }
      }
    }

    bake(opts) {
      const o = opts || {};
      const w = this.w, h = this.h, layers = this.layers;
      const sheetW = w * layers;
      const sheet = document.createElement('canvas');
      sheet.width = sheetW;
      sheet.height = h;
      const ctx = sheet.getContext('2d');
      const img = ctx.createImageData(sheetW, h);
      const px = img.data;
      const alpha = o.alpha !== undefined ? o.alpha : 255;
      const outline = o.outline !== false;
      const data = this.data;

      for (let z = 0; z < layers; z++) {
        const layer = data[z];
        const nextLayer = z + 1 < layers ? data[z + 1] : null;
        const zFrac = layers > 1 ? z / (layers - 1) : 1;
        const baseLight = 0.78 + zFrac * 0.28;
        const xOff = z * w;

        for (let y = 0; y < h; y++) {
          const row = y * w;
          const imgRow = y * sheetW + xOff;
          for (let x = 0; x < w; x++) {
            const col = layer[row + x];
            if (!col) continue;
            const above = nextLayer ? nextLayer[row + x] : null;
            let mult = baseLight;
            let warm = 0;
            if (!above) {
              mult += 0.11;
              warm = 8;
            }
            if (outline && z < layers - 1) {
              if (x === 0 || x === w - 1 || y === 0 || y === h - 1 ||
                  !layer[row + x - 1] || !layer[row + x + 1] ||
                  !layer[row - w + x] || !layer[row + w + x]) {
                mult *= 0.80;
              }
            }
            let r = (col[0] * mult + warm) | 0;
            let g = (col[1] * mult + warm * 0.6) | 0;
            let b = (col[2] * mult + (above ? -4 : 4)) | 0;
            const idx = (imgRow + x) << 2;
            px[idx] = r < 0 ? 0 : (r > 255 ? 255 : r);
            px[idx + 1] = g < 0 ? 0 : (g > 255 ? 255 : g);
            px[idx + 2] = b < 0 ? 0 : (b > 255 ? 255 : b);
            px[idx + 3] = alpha;
          }
        }
      }
      ctx.putImageData(img, 0, 0);
      return {
        sheet,
        w,
        h,
        layers,
        sliceStep: o.sliceStep || 1.4,
        scale: o.scale || 2.1
      };
    }
  }

  function buildHero() {
    const v = new VoxelBuilder(16, 16, 16);
    // Boots
    v.box(5, 6, 0, 6, 9, 2, '#5B3A26');
    v.box(9, 6, 0, 10, 9, 2, '#5B3A26');
    // Adventurer tunic (emerald-teal)
    v.cyl(7.5, 7.5, 3.2, 3, 7, '#2A9D8F');
    v.cyl(7.5, 7.5, 2.7, 7, 8, '#34B5A5');
    // Leather belt + gold buckle
    v.cyl(7.5, 7.5, 3.3, 4, 4, '#6A4128');
    v.box(7, 10, 4, 8, 10, 4, '#F7C948');
    // Arms
    v.box(3, 6, 5, 4, 8, 8, '#2E8D82');
    v.box(11, 6, 5, 12, 8, 8, '#2E8D82');
    v.box(3, 7, 4, 4, 8, 4, '#F4CBA8');
    v.box(11, 7, 4, 12, 8, 4, '#F4CBA8');
    // Crimson flowing scarf & tail trailing back (y < 7)
    v.cyl(7.5, 7.5, 3.0, 8, 9, '#E64B55');
    v.box(6, 2, 7, 9, 5, 8, '#D93B47');
    v.box(6, 1, 6, 8, 3, 7, '#F05D66');
    // Head & chestnut hair
    v.sphere(7.5, 7.5, 11, 2.7, 2.7, 2.3, '#F6CEAC');
    v.box(5, 4, 10, 10, 6, 12, '#6A4024');
    // Eyes facing +Y
    v.set(6, 10, 11, '#1A2438');
    v.set(9, 10, 11, '#1A2438');
    // Iconic sky-adventurer hat + gold feather
    v.cyl(7.5, 7.5, 4.3, 12, 12, '#2B6CB0');
    v.cone(7.5, 7.0, 3.0, 0.8, 13, 15, '#357EC7', '#4B97E0');
    v.box(10, 6, 13, 12, 7, 15, '#F9CF50');
    return v.bake({ sliceStep: 1.5, scale: 2.15 });
  }

  function buildGliderWing() {
    const v = new VoxelBuilder(24, 14, 5);
    // Warm cedar wooden crossframe
    v.box(2, 6, 0, 21, 7, 1, '#8D582E');
    v.box(11, 2, 0, 12, 11, 1, '#8D582E');
    // Golden arched sail wings
    for (let x = 1; x <= 22; x++) {
      const dist = Math.abs(x - 11.5);
      const arch = dist < 4 ? 2 : (dist < 8 ? 1 : 0);
      const yMin = Math.floor(3 + dist * 0.25);
      const yMax = Math.floor(11 - dist * 0.12);
      for (let y = yMin; y <= yMax; y++) {
        const stripe = (x === 6 || x === 17 || y === yMax);
        v.set(x, y, 1 + arch, stripe ? '#FFF2B2' : '#F2B632');
        v.set(x, y, 2 + arch, stripe ? '#FFF7CC' : '#FFD65A');
      }
    }
    return v.bake({ sliceStep: 1.3, scale: 2.2 });
  }

  function buildPineTree() {
    const v = new VoxelBuilder(22, 22, 20);
    v.cyl(10.5, 10.5, 2.0, 0, 5, '#6E472B');
    v.cone(10.5, 10.5, 8.6, 4.2, 4, 9, '#237A57', '#339E68');
    v.cone(10.5, 10.5, 6.8, 3.0, 9, 14, '#2E9362', '#4FB874');
    v.cone(10.5, 10.5, 4.8, 0.8, 14, 19, '#49B56F', '#7CD982');
    return v.bake({ sliceStep: 1.75, scale: 2.25 });
  }

  function buildSakuraTree() {
    const v = new VoxelBuilder(24, 24, 19);
    v.cyl(11.5, 11.5, 2.1, 0, 6, '#5E383C');
    v.cyl(10.0, 11.0, 1.4, 5, 9, '#5E383C');
    v.cyl(13.0, 12.0, 1.4, 5, 9, '#5E383C');
    v.sphere(11.5, 11.5, 13, 8.2, 7.6, 5.2, '#F7A1C4', '#FFD4E6');
    v.sphere(7.5, 10.0, 12, 4.8, 4.6, 3.6, '#F48AB7', '#FFC3DD');
    v.sphere(15.5, 12.5, 12, 5.0, 4.6, 3.6, '#FFA8CC', '#FFE4F0');
    v.sphere(11.5, 11.5, 16, 4.5, 4.5, 2.6, '#FFD2E6', '#FFF2F8');
    return v.bake({ sliceStep: 1.7, scale: 2.3 });
  }

  function buildAutumnTree() {
    const v = new VoxelBuilder(22, 22, 18);
    v.cyl(10.5, 10.5, 2.0, 0, 6, '#6B4429');
    v.sphere(10.5, 10.5, 12, 7.4, 7.2, 5.4, '#E88B2D', '#F8C446');
    v.sphere(7.5, 9.0, 11, 4.2, 4.0, 3.4, '#D96426', '#F4A236');
    v.sphere(13.5, 12.0, 13, 4.4, 4.2, 3.4, '#F5B83B', '#FFE074');
    return v.bake({ sliceStep: 1.7, scale: 2.25 });
  }

  function buildCrystalSpire() {
    const v = new VoxelBuilder(16, 16, 18);
    v.cone(7.5, 7.5, 4.2, 0.7, 0, 17, '#58D6F7', '#B6F5FF');
    v.cone(4.5, 9.5, 2.4, 0.5, 0, 10, '#8A7CF6', '#C9BFFF');
    v.cone(11.0, 6.0, 2.3, 0.5, 0, 11, '#5EEAD4', '#C4FFF5');
    return v.bake({ sliceStep: 1.65, scale: 2.15 });
  }

  function buildShrinePillar() {
    const v = new VoxelBuilder(14, 14, 17);
    v.box(2, 2, 0, 11, 11, 2, '#9BA8B4');
    v.box(3, 3, 2, 10, 10, 13, '#C4CFD6');
    // Glowing cyan rune bands
    v.box(3, 3, 6, 10, 10, 6, '#4DF0D4');
    v.box(3, 3, 10, 10, 10, 10, '#4DF0D4');
    // Mossy capital
    v.box(2, 2, 14, 11, 11, 15, '#A9B6C0');
    v.box(2, 3, 15, 7, 8, 16, '#58B368');
    return v.bake({ sliceStep: 1.65, scale: 2.2 });
  }

  function buildShrineArch() {
    const v = new VoxelBuilder(26, 12, 20);
    // Twin pillars
    v.box(2, 3, 0, 6, 8, 15, '#BFCBD4');
    v.box(19, 3, 0, 23, 8, 15, '#BFCBD4');
    v.box(1, 2, 0, 7, 9, 2, '#92A0AC');
    v.box(18, 2, 0, 24, 9, 2, '#92A0AC');
    // Rune bands
    v.box(2, 3, 7, 6, 8, 7, '#58F0D8');
    v.box(19, 3, 7, 23, 8, 7, '#58F0D8');
    // Grand lintel
    v.box(1, 2, 15, 24, 9, 18, '#D2DCE2');
    v.box(4, 3, 18, 21, 8, 19, '#62BA6E');
    v.box(11, 2, 16, 14, 9, 17, '#F7CF52');
    return v.bake({ sliceStep: 1.7, scale: 2.35 });
  }

  function buildWindmillTower() {
    const v = new VoxelBuilder(22, 22, 24);
    v.cone(10.5, 10.5, 8.2, 5.4, 0, 16, '#E4D8C4', '#CBBDA7');
    v.box(8, 15, 0, 13, 19, 6, '#7C4B2B'); // Doorway
    v.box(9, 16, 10, 12, 17, 13, '#FDE07D'); // Warm window
    v.cone(10.5, 10.5, 6.8, 0.8, 16, 23, '#C9543B', '#E06E50');
    return v.bake({ sliceStep: 1.85, scale: 2.4 });
  }

  function buildWindmillRotor() {
    const v = new VoxelBuilder(26, 26, 4);
    v.cyl(12.5, 12.5, 2.0, 0, 3, '#7C4B2B');
    // Four crisp sail blades
    v.box(12, 1, 1, 13, 24, 2, '#8F5B34');
    v.box(1, 12, 1, 24, 13, 2, '#8F5B34');
    v.box(14, 2, 1, 16, 10, 2, '#FFF5DC');
    v.box(9, 15, 1, 11, 23, 2, '#FFF5DC');
    v.box(2, 9, 1, 10, 11, 2, '#FFF5DC');
    v.box(15, 14, 1, 23, 16, 2, '#FFF5DC');
    return v.bake({ sliceStep: 1.3, scale: 2.35 });
  }

  function buildCottage() {
    const v = new VoxelBuilder(26, 22, 20);
    // Stone foundation
    v.box(2, 3, 0, 23, 18, 2, '#8F9AA6');
    // Cream plaster walls & timber corners
    v.box(3, 4, 2, 22, 17, 10, '#F5E9D3');
    v.box(3, 4, 2, 4, 5, 10, '#7B4E2D');
    v.box(21, 4, 2, 22, 5, 10, '#7B4E2D');
    v.box(3, 16, 2, 4, 17, 10, '#7B4E2D');
    v.box(21, 16, 2, 22, 17, 10, '#7B4E2D');
    // Door + glowing amber windows
    v.box(11, 17, 2, 14, 18, 7, '#754424');
    v.box(5, 17, 5, 8, 18, 8, '#FFE17A');
    v.box(17, 17, 5, 20, 18, 8, '#FFE17A');
    // Pitched teal-slate cozy roof
    for (let z = 0; z < 9; z++) {
      v.box(1 + Math.floor(z * 0.4), 2 + z, 11 + z, 24 - Math.floor(z * 0.4), 19 - z, 11 + z, z % 2 ? '#3A7CA5' : '#2E678C');
    }
    // Chimney
    v.box(18, 6, 12, 20, 8, 19, '#A0624D');
    return v.bake({ sliceStep: 1.75, scale: 2.4 });
  }

  function buildObservatoryDome() {
    const v = new VoxelBuilder(26, 26, 22);
    v.cyl(12.5, 12.5, 10.5, 0, 3, '#9BA7B8');
    v.cyl(12.5, 12.5, 9.2, 3, 11, '#E6EDF5');
    v.cyl(12.5, 12.5, 9.6, 10, 11, '#E6B84C');
    v.sphere(12.5, 12.5, 11, 9.0, 9.0, 9.0, '#36588A', '#4A74B0');
    // Brass slit & telescope barrel
    v.box(11, 12, 13, 14, 23, 17, '#F0C04E');
    v.cyl(12.5, 12.5, 1.8, 19, 21, '#FFD96B');
    return v.bake({ sliceStep: 1.75, scale: 2.5 });
  }

  function buildChest(open) {
    const v = new VoxelBuilder(16, 12, 11);
    v.box(2, 2, 0, 13, 9, 5, '#8F5428');
    // Brass bands
    v.box(2, 2, 0, 3, 9, 5, '#F0BF45');
    v.box(12, 2, 0, 13, 9, 5, '#F0BF45');
    v.box(7, 9, 3, 8, 10, 5, '#FFE478');
    if (open) {
      v.box(3, 3, 5, 12, 8, 6, '#FFF08A'); // Glowing treasure inside
      v.box(2, 1, 6, 13, 3, 10, '#A86430'); // Lid flipped back
    } else {
      v.box(2, 2, 6, 13, 9, 8, '#A86430');
      v.box(3, 3, 9, 12, 8, 9, '#C0783C');
      v.box(2, 2, 6, 3, 9, 8, '#F7CA4E');
      v.box(12, 2, 6, 13, 9, 8, '#F7CA4E');
    }
    return v.bake({ sliceStep: 1.5, scale: 2.15 });
  }

  function buildBrazier(lit) {
    const v = new VoxelBuilder(14, 14, 14);
    v.cyl(6.5, 6.5, 4.5, 0, 2, '#7D8B99');
    v.cyl(6.5, 6.5, 2.8, 2, 6, '#9AA8B5');
    v.cyl(6.5, 6.5, 4.8, 6, 8, '#46505E');
    v.cyl(6.5, 6.5, 3.6, 8, 8, lit ? '#FF6B2B' : '#2E3440');
    if (lit) {
      v.cone(6.5, 6.5, 3.4, 0.8, 9, 13, '#FF8833', '#FFE566');
    }
    return v.bake({ sliceStep: 1.5, scale: 2.15 });
  }

  function buildSunMirror() {
    const v = new VoxelBuilder(16, 16, 15);
    v.cyl(7.5, 7.5, 4.8, 0, 2, '#96A4B0');
    v.cyl(7.5, 7.5, 2.2, 2, 7, '#D4A036');
    // Brass ring frame + gleaming golden mirror facing +Y
    v.box(3, 6, 7, 12, 8, 14, '#E8B842');
    v.box(4, 8, 8, 11, 9, 13, '#FFF8C4');
    // Aiming spire pointing +Y
    v.box(7, 9, 6, 8, 13, 7, '#FFE278');
    return v.bake({ sliceStep: 1.5, scale: 2.2 });
  }

  function buildPrismCrystal(lit) {
    const v = new VoxelBuilder(14, 14, 16);
    v.cyl(6.5, 6.5, 4.2, 0, 3, '#9BA7B4');
    const c1 = lit ? '#FFD954' : '#5882B0';
    const c2 = lit ? '#FFF7B8' : '#89BCE8';
    v.cone(6.5, 6.5, 2.0, 3.8, 4, 9, c1, c2);
    v.cone(6.5, 6.5, 3.8, 0.7, 9, 15, c1, c2);
    return v.bake({ sliceStep: 1.55, scale: 2.2 });
  }

  function buildChimePillar(lit) {
    const v = new VoxelBuilder(14, 14, 17);
    v.box(3, 3, 0, 10, 10, 2, '#8796A4');
    v.box(5, 5, 2, 8, 8, 14, '#5B9E96');
    v.box(4, 4, 14, 9, 9, 15, '#E8BA44');
    // Hanging brass chime tubes
    const tubeCol = lit ? '#FFE97A' : '#D6A43E';
    v.box(3, 6, 7, 4, 7, 13, tubeCol);
    v.box(9, 6, 8, 10, 7, 13, tubeCol);
    if (lit) v.sphere(6.5, 6.5, 16, 2.0, 2.0, 1.5, '#92FFE0');
    return v.bake({ sliceStep: 1.55, scale: 2.15 });
  }

  function buildBerryBush() {
    const v = new VoxelBuilder(14, 14, 10);
    v.sphere(6.5, 6.5, 4.5, 5.4, 5.2, 4.2, '#348E54', '#4DB368');
    v.set(4, 9, 6, '#F056A2');
    v.set(9, 8, 7, '#F056A2');
    v.set(6, 4, 7, '#F056A2');
    v.set(8, 10, 5, '#FF8AC4');
    v.set(5, 7, 8, '#F056A2');
    return v.bake({ sliceStep: 1.4, scale: 2.0 });
  }

  function buildBoulder() {
    const v = new VoxelBuilder(16, 16, 11);
    v.sphere(7.5, 7.5, 4.5, 6.2, 5.6, 4.4, '#8A96A2', '#A6B2BC');
    v.sphere(5.5, 6.5, 7.2, 3.2, 3.0, 2.0, '#62B86A');
    return v.bake({ sliceStep: 1.45, scale: 2.1 });
  }

  function buildLanternPost() {
    const v = new VoxelBuilder(12, 12, 15);
    v.box(5, 5, 0, 6, 6, 11, '#6A4428');
    v.box(5, 6, 11, 6, 9, 12, '#6A4428');
    v.box(4, 7, 8, 7, 10, 10, '#FFE47D');
    v.box(4, 7, 11, 7, 10, 11, '#4D5C6E');
    return v.bake({ sliceStep: 1.5, scale: 2.0 });
  }

  function buildUpdraftVent() {
    const v = new VoxelBuilder(18, 18, 5);
    v.cyl(8.5, 8.5, 7.2, 0, 2, '#99A8B6');
    v.cyl(8.5, 8.5, 5.2, 1, 3, '#63EED2');
    v.cyl(8.5, 8.5, 3.2, 2, 4, '#C8FFF2');
    return v.bake({ sliceStep: 1.2, scale: 2.2 });
  }

  function buildSlime(bodyHex, topHex, eyeHex) {
    const v = new VoxelBuilder(14, 14, 11);
    v.sphere(6.5, 6.5, 3.8, 5.4, 5.4, 4.6, bodyHex, topHex);
    v.sphere(6.5, 6.5, 7.5, 2.2, 2.2, 2.0, topHex);
    // Cute eyes facing +Y
    v.set(5, 11, 4, eyeHex);
    v.set(8, 11, 4, eyeHex);
    v.set(4, 9, 6, '#FFFFFF'); // glossy highlight
    return v.bake({ sliceStep: 1.4, scale: 2.05, alpha: 238 });
  }

  function buildBrambleImp() {
    const v = new VoxelBuilder(14, 14, 13);
    v.box(4, 5, 0, 5, 7, 2, '#5C3A22');
    v.box(8, 5, 0, 9, 7, 2, '#5C3A22');
    v.sphere(6.5, 6.5, 5.5, 3.8, 3.6, 3.6, '#588746', '#72A854');
    v.set(5, 10, 6, '#FFE054');
    v.set(8, 10, 6, '#FFE054');
    // Leafy ears + twig hat
    v.box(1, 6, 7, 3, 7, 9, '#4AA858');
    v.box(10, 6, 7, 12, 7, 9, '#4AA858');
    v.cone(6.5, 6.5, 4.6, 0.8, 9, 12, '#7E4D28', '#A66938');
    return v.bake({ sliceStep: 1.45, scale: 2.05 });
  }

  function buildClockworkSentry() {
    const v = new VoxelBuilder(16, 16, 14);
    v.sphere(7.5, 7.5, 7, 4.8, 4.8, 4.8, '#475364', '#65758A');
    v.cyl(7.5, 7.5, 6.4, 6, 7, '#E3B23C'); // Brass ring
    v.box(6, 11, 6, 9, 12, 8, '#FF4D5A'); // Glowing core eye
    v.set(7, 12, 7, '#FFF0B0');
    v.cone(7.5, 7.5, 2.2, 0.6, 11, 13, '#F2C54E');
    return v.bake({ sliceStep: 1.5, scale: 2.15 });
  }

  function buildBossGolem() {
    const v = new VoxelBuilder(26, 24, 22);
    // Heavy granite legs
    v.box(4, 8, 0, 9, 14, 6, '#6E7A84');
    v.box(16, 8, 0, 21, 14, 6, '#6E7A84');
    // Massive torso + glowing emerald rune core
    v.box(4, 6, 6, 21, 17, 16, '#84929C');
    v.box(10, 16, 9, 15, 18, 13, '#4DF5C0');
    v.box(11, 17, 10, 14, 18, 12, '#D2FFF0');
    // Heavy stone fists
    v.box(0, 9, 4, 4, 15, 13, '#72808A');
    v.box(21, 9, 4, 25, 15, 13, '#72808A');
    // Mossy shoulders & stone crown
    v.box(3, 6, 15, 22, 16, 17, '#4BA65C');
    v.box(8, 8, 17, 17, 15, 20, '#99A6B0');
    v.set(10, 16, 19, '#FFE159');
    v.set(15, 16, 19, '#FFE159');
    v.box(9, 9, 20, 16, 14, 21, '#68C772');
    return v.bake({ sliceStep: 1.9, scale: 2.55 });
  }

  function buildBossHarpy() {
    const v = new VoxelBuilder(28, 22, 20);
    // Regal avian torso
    v.sphere(13.5, 10.5, 9, 5.2, 4.8, 6.0, '#2C6FA8', '#4E9DE0');
    v.sphere(13.5, 12.0, 9, 3.4, 3.2, 4.0, '#F5F7FA'); // Silver breast
    // Wide sweeping storm wings
    v.box(1, 7, 8, 9, 12, 13, '#3A8AD1');
    v.box(18, 7, 8, 26, 12, 13, '#3A8AD1');
    v.box(0, 6, 11, 6, 10, 14, '#A8E4FF');
    v.box(21, 6, 11, 27, 10, 14, '#A8E4FF');
    // Golden talons & crest
    v.box(11, 10, 1, 12, 13, 3, '#F2B830');
    v.box(15, 10, 1, 16, 13, 3, '#F2B830');
    v.sphere(13.5, 11.5, 16, 3.4, 3.4, 3.0, '#EBF4FF');
    v.box(12, 15, 15, 15, 16, 16, '#F7C23B'); // Beak
    v.box(11, 8, 18, 16, 11, 19, '#FFE166'); // Gale crown
    return v.bake({ sliceStep: 1.85, scale: 2.5 });
  }

  function buildBossWarden() {
    const v = new VoxelBuilder(28, 28, 24);
    // Floating obsidian & gold celestial sentinel
    v.cone(13.5, 13.5, 3.5, 8.2, 3, 12, '#2B314C', '#40486E');
    v.cone(13.5, 13.5, 8.2, 3.0, 12, 21, '#323A5C', '#4B5682');
    // Glowing starlight core
    v.sphere(13.5, 13.5, 12, 4.2, 4.2, 4.2, '#FFDF6B', '#FFF8CC');
    // Rotating golden astrolabe ring
    v.cyl(13.5, 13.5, 12.2, 11, 12, '#F2C144');
    v.cyl(13.5, 13.5, 9.6, 11, 12, null);
    // Crown pillars
    v.box(12, 12, 20, 15, 15, 23, '#72F0FF');
    return v.bake({ sliceStep: 1.9, scale: 2.55 });
  }

  function buildPet(spec) {
    const v = new VoxelBuilder(14, 14, 11);
    const body = spec.body, accent = spec.accent, belly = spec.belly || '#FFF8EA';
    // Cute compact quadruped/avian voxel buddy facing +Y
    if (spec.shape === 'bird') {
      v.sphere(6.5, 6.5, 4.5, 3.6, 3.8, 3.4, body, accent);
      v.sphere(6.5, 7.6, 4.2, 2.2, 2.4, 2.2, belly);
      v.box(2, 5, 4, 3, 8, 6, accent);
      v.box(10, 5, 4, 11, 8, 6, accent);
      v.sphere(6.5, 7.5, 8.2, 2.6, 2.6, 2.2, body);
      v.box(6, 10, 7, 7, 11, 8, '#F6B93B'); // beak
      v.set(5, 10, 8, '#1B2234');
      v.set(8, 10, 8, '#1B2234');
      v.box(5, 2, 4, 8, 4, 5, accent); // tail
    } else if (spec.shape === 'turtle') {
      v.box(4, 4, 0, 5, 5, 2, accent);
      v.box(8, 4, 0, 9, 5, 2, accent);
      v.box(4, 8, 0, 5, 9, 2, accent);
      v.box(8, 8, 0, 9, 9, 2, accent);
      v.sphere(6.5, 6.2, 4.2, 4.6, 4.8, 3.2, body, '#468E48');
      v.sphere(6.5, 10.5, 3.5, 2.0, 2.0, 1.8, accent);
      v.set(5, 12, 4, '#1B2234');
      v.set(8, 12, 4, '#1B2234');
      v.box(6, 6, 7, 7, 7, 9, '#FFE164'); // tiny blossom on shell
    } else if (spec.shape === 'dragon') {
      v.box(5, 5, 0, 6, 8, 2, body);
      v.box(8, 5, 0, 9, 8, 2, body);
      v.sphere(6.5, 6.5, 4.2, 3.4, 4.2, 2.8, body, accent);
      v.box(1, 5, 5, 4, 7, 8, accent); // wings
      v.box(9, 5, 5, 12, 7, 8, accent);
      v.sphere(6.5, 9.2, 7.2, 2.6, 2.6, 2.2, body);
      v.box(5, 8, 9, 5, 9, 10, '#F7CE52'); // golden horns
      v.box(8, 8, 9, 8, 9, 10, '#F7CE52');
      v.set(5, 11, 7, '#1B2234');
      v.set(8, 11, 7, '#1B2234');
      v.box(5, 1, 3, 8, 4, 5, belly); // cloud tail
    } else {
      // Fox / Bunny / Corgi / Cat / Fawn / Otter / Griffin
      v.box(4, 4, 0, 5, 5, 2, accent);
      v.box(8, 4, 0, 9, 5, 2, accent);
      v.box(4, 8, 0, 5, 9, 2, accent);
      v.box(8, 8, 0, 9, 9, 2, accent);
      v.sphere(6.5, 6.4, 4.0, 3.4, 4.2, 2.6, body, belly);
      v.sphere(6.5, 9.2, 6.8, 2.8, 2.7, 2.4, body);
      // Ears
      const earH = spec.longEars ? 10 : 9;
      v.box(4, 8, 8, 5, 9, earH, accent);
      v.box(8, 8, 8, 9, 9, earH, accent);
      // Eyes & nose
      v.set(5, 11, 7, '#1B2234');
      v.set(8, 11, 7, '#1B2234');
      v.set(6, 12, 6, '#3B2828');
      // Fluffy multi-layer tail
      v.sphere(6.5, 2.2, 5.2, 2.4, 2.4, 2.2, accent, belly);
    }
    return v.bake({ sliceStep: 1.35, scale: 1.85 });
  }

  const VoxelLibrary = {
    models: {},
    bakeMs: 0,

    init() {
      const t0 = performance.now();
      const M = this.models;
      M.hero = buildHero();
      M.glider_wing = buildGliderWing();
      M.pine_tree = buildPineTree();
      M.sakura_tree = buildSakuraTree();
      M.autumn_tree = buildAutumnTree();
      M.crystal_spire = buildCrystalSpire();
      M.shrine_pillar = buildShrinePillar();
      M.shrine_arch = buildShrineArch();
      M.windmill_tower = buildWindmillTower();
      M.windmill_rotor = buildWindmillRotor();
      M.cottage = buildCottage();
      M.observatory_dome = buildObservatoryDome();
      M.chest_closed = buildChest(false);
      M.chest_open = buildChest(true);
      M.brazier_unlit = buildBrazier(false);
      M.brazier_lit = buildBrazier(true);
      M.sun_mirror = buildSunMirror();
      M.prism_crystal = buildPrismCrystal(false);
      M.prism_crystal_lit = buildPrismCrystal(true);
      M.chime_pillar = buildChimePillar(false);
      M.chime_pillar_lit = buildChimePillar(true);
      M.berry_bush = buildBerryBush();
      M.boulder = buildBoulder();
      M.lantern_post = buildLanternPost();
      M.updraft_vent = buildUpdraftVent();

      // Enemies & 3 Bosses
      M.slime_dew = buildSlime('#3CB8F0', '#96E8FF', '#142B44');
      M.slime_ember = buildSlime('#F05232', '#FFB44A', '#3B120C');
      M.bramble_imp = buildBrambleImp();
      M.clockwork_sentry = buildClockworkSentry();
      M.boss_golem = buildBossGolem();
      M.boss_harpy = buildBossHarpy();
      M.boss_warden = buildBossWarden();

      // 12 Stacked-Voxel Companion Pets
      const petSpecs = {
        pet_cloud_fox: { body: '#F6FAFF', accent: '#7FD6FA', belly: '#FFFFFF' },
        pet_moss_turtle: { shape: 'turtle', body: '#5AB864', accent: '#A6D678' },
        pet_petal_bunny: { body: '#FFC4DC', accent: '#F28AB6', belly: '#FFF2F8', longEars: true },
        pet_lantern_owl: { shape: 'bird', body: '#B87A48', accent: '#804E2A', belly: '#FFE384' },
        pet_dewdrop_otter: { body: '#4FA8C8', accent: '#2D7294', belly: '#D8F5FF' },
        pet_crystal_fawn: { body: '#C8B8F6', accent: '#7AE8F5', belly: '#F4F0FF', longEars: true },
        pet_gale_corgi: { body: '#EE9E42', accent: '#5FE8C2', belly: '#FFF8EA' },
        pet_starlight_cat: { body: '#363E6E', accent: '#FFD95A', belly: '#5C669E' },
        pet_ember_finch: { shape: 'bird', body: '#EE543C', accent: '#FFA83E', belly: '#FFE28A' },
        pet_frost_moth: { shape: 'bird', body: '#E8F7FF', accent: '#7ED8FA', belly: '#FFFFFF' },
        pet_sunbeam_griffin: { shape: 'dragon', body: '#F0B642', accent: '#FFF2B0', belly: '#FFF8DE' },
        pet_nimbus_dragon: { shape: 'dragon', body: '#46A4E6', accent: '#96E4FF', belly: '#FFF4C8' }
      };
      for (const k in petSpecs) {
        M[k] = buildPet(petSpecs[k]);
      }

      this.bakeMs = Math.round((performance.now() - t0) * 10) / 10;
      return this;
    },

    drawStack(ctx, modelName, sx, sy, rot, zoom, opts) {
      if (global.SkyvaleDioramaSprites && modelName && modelName.startsWith('pet_')) {
        const o = opts || {};
        global.SkyvaleDioramaSprites.drawVivariumPet(ctx, modelName, sx, sy + 12, 0, rot, o.alpha);
        return;
      }
      const m = this.models[modelName];
      if (!m) return;
      const o = opts || {};
      const pitch = o.pitch || 0.62;
      const sc = (o.scaleMul || 1) * m.scale * zoom;
      const step = (o.stepMul || 1) * m.sliceStep * zoom * (o.squashZ || 1);
      const ca = Math.cos(rot) * sc;
      const sa = Math.sin(rot) * sc;
      const hw = m.w * 0.5;
      const hh = m.h * 0.5;
      const dpr = o.dpr || 1;
      const alpha = o.alpha !== undefined ? o.alpha : 1;

      if (alpha < 1) ctx.globalAlpha = alpha;
      ctx.imageSmoothingEnabled = false;

      const sheet = m.sheet;
      const w = m.w, h = m.h, n = m.layers;
      for (let s = 0; s < n; s++) {
        const fy = sy - s * step;
        ctx.setTransform(
          ca * dpr,
          sa * pitch * dpr,
          -sa * dpr,
          ca * pitch * dpr,
          sx * dpr,
          fy * dpr
        );
        ctx.drawImage(sheet, s * w, 0, w, h, -hw, -hh, w, h);
      }

      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      if (alpha < 1) ctx.globalAlpha = 1;
    },

    renderPreview(canvas, modelName, yaw, zoom, extraY) {
      if (global.SkyvaleDioramaSprites) {
        global.SkyvaleDioramaSprites.drawPreview(canvas, modelName, yaw || 0);
        return;
      }
      const ctx = canvas.getContext('2d');
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      const cx = canvas.width * 0.5;
      const cy = canvas.height * 0.72 + (extraY || 0);
      // Soft ground shadow
      ctx.fillStyle = 'rgba(18, 32, 48, 0.28)';
      ctx.beginPath();
      ctx.ellipse(cx, cy + 4, 14 * zoom, 8 * zoom, 0, 0, Math.PI * 2);
      ctx.fill();
      this.drawStack(ctx, modelName, cx, cy, yaw, zoom, { dpr: 1, pitch: 0.64 });
    }
  };

  global.SkyvaleVoxels = VoxelLibrary;
})(window);
