/* Skyvale 2.0 - 6 Floating 3D Islands, 3 Islets, Sky-Bridges, Updrafts & Waterfalls */
(function (global) {
  'use strict';

  function makeOrganicPoly(cx, cy, rx, ry, count, seed) {
    const pts = [];
    for (let i = 0; i < count; i++) {
      const a = (i / count) * Math.PI * 2;
      const wobble =
        1 +
        0.11 * Math.sin(a * 3 + seed) +
        0.07 * Math.cos(a * 5 + seed * 1.7);
      pts.push({
        x: cx + Math.cos(a) * rx * wobble,
        y: cy + Math.sin(a) * ry * wobble
      });
    }
    return pts;
  }

  function pointInPoly(px, py, poly) {
    let inside = false;
    for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      const xi = poly[i].x, yi = poly[i].y;
      const xj = poly[j].x, yj = poly[j].y;
      const intersect = ((yi > py) !== (yj > py)) &&
        (px < (xj - xi) * (py - yi) / (yj - yi + 0.00001) + xi);
      if (intersect) inside = !inside;
    }
    return inside;
  }

  function distToSegment(px, py, x1, y1, x2, y2) {
    const dx = x2 - x1, dy = y2 - y1;
    const len2 = dx * dx + dy * dy || 1;
    let t = ((px - x1) * dx + (py - y1) * dy) / len2;
    t = Math.max(0, Math.min(1, t));
    const cx = x1 + t * dx, cy = y1 + t * dy;
    return { dist: Math.hypot(px - cx, py - cy), t };
  }

  function makeDecals(cx, cy, rx, ry, count, seed, colors) {
    const out = [];
    for (let i = 0; i < count; i++) {
      const a = ((i * 137.5 + seed * 31) % 360) * Math.PI / 180;
      const r = 0.22 + ((i * 53 + seed * 17) % 62) / 100;
      out.push({
        x: cx + Math.cos(a) * rx * r,
        y: cy + Math.sin(a) * ry * r,
        s: 3 + (i % 3) * 1.5,
        col: colors[i % colors.length]
      });
    }
    return out;
  }

  function createWorld() {
    const islands = [
      {
        id: 'sunmeadow',
        name: 'Sunmeadow Sanctuary',
        x: 0, y: 0, z: 0,
        radius: 335,
        cliffDepth: 72,
        seed: 1,
        spawn: { x: 0, y: 42, z: 0 },
        grassTop: '#64BE63',
        grassRim: '#43964D',
        grassHighlight: '#96E27E',
        cliffLight: '#A87C5B',
        cliffDark: '#735340',
        poly: makeOrganicPoly(0, 0, 320, 275, 18, 1.1),
        plaza: { x: 225, y: -15, r: 78, col: '#D6D0BE' },
        ponds: [{ x: -165, y: 125, r: 46 }],
        decals: makeDecals(0, 0, 270, 225, 36, 1, ['#FFF18A', '#FFA8C8', '#8EE67E', '#FFFFFF'])
      },
      {
        id: 'cherry',
        name: 'Whispering Cherry Shrine',
        x: -640, y: -420, z: 22,
        radius: 265,
        cliffDepth: 68,
        seed: 2,
        spawn: { x: -570, y: -360, z: 22 },
        grassTop: '#76BF7B',
        grassRim: '#4E9460',
        grassHighlight: '#B4EA9A',
        cliffLight: '#9C7E76',
        cliffDark: '#685050',
        poly: makeOrganicPoly(-640, -420, 255, 220, 16, 2.3),
        plaza: { x: -640, y: -420, r: 70, col: '#E4D8D2' },
        ponds: [{ x: -755, y: -350, r: 38 }],
        decals: makeDecals(-640, -420, 210, 180, 30, 2, ['#FFB6D4', '#FFE2EE', '#FFF5A6'])
      },
      {
        id: 'sapphire',
        name: 'Sapphire Falls',
        x: -610, y: 440, z: -12,
        radius: 265,
        cliffDepth: 74,
        seed: 3,
        spawn: { x: -535, y: 390, z: -12 },
        grassTop: '#56B882',
        grassRim: '#378C68',
        grassHighlight: '#8AE3AA',
        cliffLight: '#7E8F9C',
        cliffDark: '#526272',
        poly: makeOrganicPoly(-610, 440, 255, 215, 16, 3.7),
        plaza: { x: -620, y: 440, r: 60, col: '#C8D6DE' },
        ponds: [
          { x: -680, y: 495, r: 62 },
          { x: -520, y: 485, r: 44 }
        ],
        decals: makeDecals(-610, 440, 200, 170, 24, 3, ['#9EEAFF', '#FFFFFF', '#A8F2A0'])
      },
      {
        id: 'windmill',
        name: 'Windmill Ridge',
        x: 680, y: -110, z: 32,
        radius: 270,
        cliffDepth: 74,
        seed: 4,
        spawn: { x: 560, y: -90, z: 32 },
        grassTop: '#96BE58',
        grassRim: '#6A8F3A',
        grassHighlight: '#C9E274',
        cliffLight: '#B8895C',
        cliffDark: '#825B3C',
        poly: makeOrganicPoly(680, -110, 260, 225, 16, 4.9),
        plaza: { x: 710, y: -95, r: 82, col: '#DFD2B8' },
        ponds: [],
        decals: makeDecals(680, -110, 210, 180, 28, 4, ['#FFD866', '#F4A24E', '#EBF59E'])
      },
      {
        id: 'observatory',
        name: 'Starlight Observatory',
        x: 30, y: -790, z: 54,
        radius: 265,
        cliffDepth: 80,
        seed: 5,
        spawn: { x: 30, y: -650, z: 54 },
        grassTop: '#6C98C2',
        grassRim: '#4B6F99',
        grassHighlight: '#9BC4E6',
        cliffLight: '#7D88A8',
        cliffDark: '#4D5574',
        poly: makeOrganicPoly(30, -790, 255, 220, 16, 5.4),
        plaza: { x: 30, y: -790, r: 108, col: '#D8E2F0' },
        ponds: [],
        decals: makeDecals(30, -790, 200, 175, 24, 5, ['#C2F0FF', '#FFE98A', '#BFA8FF'])
      },
      {
        id: 'cloudcrown',
        name: 'Cloudcrown Peak',
        x: 640, y: 490, z: 72,
        radius: 225,
        cliffDepth: 86,
        seed: 6,
        spawn: { x: 550, y: 450, z: 72 },
        grassTop: '#7EC8A4',
        grassRim: '#519A7C',
        grassHighlight: '#B6F2CC',
        cliffLight: '#9FAAB8',
        cliffDark: '#6A7688',
        poly: makeOrganicPoly(640, 490, 215, 190, 16, 6.2),
        plaza: { x: 650, y: 490, r: 74, col: '#EFEAD6' },
        ponds: [{ x: 715, y: 535, r: 34 }],
        decals: makeDecals(640, 490, 165, 145, 22, 6, ['#FFF29C', '#9CF5E6', '#FFFFFF'])
      },
      // 3 Floating Stepping-Stone Islets
      {
        id: 'islet_nw',
        name: 'Petal Stepping Islet',
        x: -330, y: -230, z: 12,
        radius: 82,
        cliffDepth: 46,
        seed: 7,
        grassTop: '#6EC26D',
        grassRim: '#4A9652',
        grassHighlight: '#A4E88D',
        cliffLight: '#9F7C60',
        cliffDark: '#6E5242',
        poly: makeOrganicPoly(-330, -230, 78, 68, 12, 7.1),
        decals: []
      },
      {
        id: 'islet_n',
        name: 'Starstep Islet',
        x: 20, y: -430, z: 30,
        radius: 88,
        cliffDepth: 50,
        seed: 8,
        grassTop: '#6DB69A',
        grassRim: '#4A8976',
        grassHighlight: '#9DE6C4',
        cliffLight: '#8B90A4',
        cliffDark: '#5C6278',
        poly: makeOrganicPoly(20, -430, 84, 72, 12, 8.2),
        decals: []
      },
      {
        id: 'islet_se',
        name: 'Gale Arch Islet',
        x: 420, y: 270, z: 46,
        radius: 86,
        cliffDepth: 52,
        seed: 9,
        grassTop: '#86C472',
        grassRim: '#5A964D',
        grassHighlight: '#B8EC98',
        cliffLight: '#A88A66',
        cliffDark: '#755B42',
        poly: makeOrganicPoly(420, 270, 82, 70, 12, 9.3),
        decals: []
      }
    ];

    const bridges = [
      { x1: -235, y1: -155, z1: 0, x2: -445, y2: -295, z2: 22, width: 32 },
      { x1: -225, y1: 170, z1: 0, x2: -425, y2: 315, z2: -12, width: 32 },
      { x1: 285, y1: -35, z1: 0, x2: 455, y2: -75, z2: 32, width: 32 }
    ];

    // 15 Updraft Geysers across archipelago
    const updrafts = [
      { x: 40, y: 170, z: 0, r: 34, height: 155, power: 165 },
      { x: 18, y: -235, z: 0, r: 34, height: 150, power: 170 },
      { x: 20, y: -430, z: 30, r: 36, height: 165, power: 180 },
      { x: -330, y: -230, z: 12, r: 32, height: 145, power: 165 },
      { x: -460, y: -420, z: 22, r: 34, height: 155, power: 170 },
      { x: -790, y: -490, z: 22, r: 32, height: 150, power: 165 },
      { x: -480, y: 390, z: -12, r: 36, height: 165, power: 180 },
      { x: -690, y: 330, z: -12, r: 34, height: 155, power: 170 },
      { x: 525, y: -15, z: 32, r: 34, height: 160, power: 175 },
      { x: 760, y: 20, z: 32, r: 36, height: 175, power: 190 },
      { x: 420, y: 270, z: 46, r: 36, height: 175, power: 190 },
      { x: 210, y: 210, z: 0, r: 34, height: 165, power: 180 },
      { x: 30, y: -600, z: 54, r: 34, height: 150, power: 165 },
      { x: 530, y: 425, z: 72, r: 34, height: 150, power: 165 },
      { x: 770, y: 470, z: 72, r: 34, height: 165, power: 175 }
    ];

    // 5 Animated Waterfalls pouring off floating rims
    const waterfalls = [
      { islIdx: 0, x: -200, y: 175, z: 0, width: 28, height: 115 },
      { islIdx: 2, x: -725, y: 565, z: -12, width: 34, height: 130 },
      { islIdx: 2, x: -535, y: 550, z: -12, width: 26, height: 120 },
      { islIdx: 1, x: -790, y: -320, z: 22, width: 24, height: 110 },
      { islIdx: 5, x: 755, y: 580, z: 72, width: 24, height: 135 }
    ];

    // Rich 3D Stacked-Voxel World Props
    const props = [
      // Sunmeadow Sanctuary (Home Hub!)
      { model: 'cottage', x: -112, y: -88, z: 0, yaw: 0.25, shadowR: 32, collR: 32 },
      { model: 'shrine_arch', x: 130, y: -85, z: 0, yaw: 0.45, shadowR: 28, collR: 12 },
      { model: 'shrine_pillar', x: 195, y: -95, z: 0, yaw: 0, shadowR: 14, collR: 13 },
      { model: 'shrine_pillar', x: 265, y: -90, z: 0, yaw: 0, shadowR: 14, collR: 13 },
      { model: 'shrine_pillar', x: 270, y: 65, z: 0, yaw: 0, shadowR: 14, collR: 13 },
      { model: 'pine_tree', x: -210, y: -105, z: 0, yaw: 0.4, shadowR: 22, collR: 14 },
      { model: 'pine_tree', x: -245, y: 10, z: 0, yaw: 1.2, shadowR: 22, collR: 14 },
      { model: 'sakura_tree', x: -55, y: -155, z: 0, yaw: 0.8, shadowR: 24, collR: 14 },
      { model: 'sakura_tree', x: 65, y: -170, z: 0, yaw: 2.1, shadowR: 24, collR: 14 },
      { model: 'pine_tree', x: -50, y: 195, z: 0, yaw: 0.2, shadowR: 22, collR: 14 },
      { model: 'pine_tree', x: 145, y: 175, z: 0, yaw: 1.9, shadowR: 22, collR: 14 },
      { model: 'lantern_post', x: -65, y: -40, z: 0, yaw: 0, shadowR: 9, collR: 7 },
      { model: 'lantern_post', x: 48, y: -18, z: 0, yaw: 0, shadowR: 9, collR: 7 },
      { model: 'berry_bush', x: -45, y: 78, z: 0, yaw: 0, shadowR: 12, collR: 10 },
      { model: 'berry_bush', x: 92, y: 122, z: 0, yaw: 0.9, shadowR: 12, collR: 10 },
      { model: 'boulder', x: -205, y: 65, z: 0, yaw: 0.5, shadowR: 15, collR: 14 },

      // Whispering Cherry Shrine
      { model: 'shrine_arch', x: -640, y: -510, z: 22, yaw: 0, shadowR: 28, collR: 12 },
      { model: 'sakura_tree', x: -755, y: -495, z: 22, yaw: 0.5, shadowR: 24, collR: 14 },
      { model: 'sakura_tree', x: -520, y: -515, z: 22, yaw: 1.8, shadowR: 24, collR: 14 },
      { model: 'sakura_tree', x: -795, y: -415, z: 22, yaw: 2.4, shadowR: 24, collR: 14 },
      { model: 'sakura_tree', x: -510, y: -335, z: 22, yaw: 0.9, shadowR: 24, collR: 14 },
      { model: 'lantern_post', x: -690, y: -475, z: 22, yaw: 0, shadowR: 9, collR: 7 },
      { model: 'lantern_post', x: -590, y: -475, z: 22, yaw: 0, shadowR: 9, collR: 7 },
      { model: 'berry_bush', x: -555, y: -425, z: 22, yaw: 0, shadowR: 12, collR: 10 },

      // Sapphire Falls
      { model: 'pine_tree', x: -775, y: 390, z: -12, yaw: 0.3, shadowR: 22, collR: 14 },
      { model: 'pine_tree', x: -505, y: 315, z: -12, yaw: 1.4, shadowR: 22, collR: 14 },
      { model: 'pine_tree', x: -640, y: 290, z: -12, yaw: 2.2, shadowR: 22, collR: 14 },
      { model: 'shrine_pillar', x: -620, y: 385, z: -12, yaw: 0, shadowR: 14, collR: 13 },
      { model: 'boulder', x: -745, y: 460, z: -12, yaw: 0.7, shadowR: 15, collR: 14 },
      { model: 'berry_bush', x: -560, y: 375, z: -12, yaw: 0, shadowR: 12, collR: 10 },

      // Windmill Ridge (3D Rotating Windmills!)
      { model: 'windmill_tower', x: 605, y: -215, z: 32, yaw: 0.2, shadowR: 28, collR: 24, isWindmill: true },
      { model: 'windmill_tower', x: 815, y: -185, z: 32, yaw: -0.3, shadowR: 28, collR: 24, isWindmill: true },
      { model: 'autumn_tree', x: 525, y: -155, z: 32, yaw: 0.4, shadowR: 23, collR: 14 },
      { model: 'autumn_tree', x: 845, y: -35, z: 32, yaw: 1.5, shadowR: 23, collR: 14 },
      { model: 'autumn_tree', x: 640, y: 55, z: 32, yaw: 2.1, shadowR: 23, collR: 14 },
      { model: 'boulder', x: 735, y: 35, z: 32, yaw: 0.8, shadowR: 15, collR: 14 },

      // Starlight Observatory
      { model: 'observatory_dome', x: 30, y: -885, z: 54, yaw: 0, shadowR: 36, collR: 32 },
      { model: 'crystal_spire', x: -110, y: -855, z: 54, yaw: 0.4, shadowR: 15, collR: 12 },
      { model: 'crystal_spire', x: 170, y: -855, z: 54, yaw: 1.1, shadowR: 15, collR: 12 },
      { model: 'crystal_spire', x: -135, y: -735, z: 54, yaw: 2.0, shadowR: 15, collR: 12 },
      { model: 'crystal_spire', x: 185, y: -730, z: 54, yaw: 0.7, shadowR: 15, collR: 12 },
      { model: 'shrine_pillar', x: -45, y: -690, z: 54, yaw: 0, shadowR: 14, collR: 13 },
      { model: 'shrine_pillar', x: 105, y: -690, z: 54, yaw: 0, shadowR: 14, collR: 13 },

      // Cloudcrown Peak
      { model: 'shrine_arch', x: 650, y: 405, z: 72, yaw: 0, shadowR: 28, collR: 12 },
      { model: 'crystal_spire', x: 540, y: 525, z: 72, yaw: 0.6, shadowR: 15, collR: 12 },
      { model: 'crystal_spire', x: 755, y: 440, z: 72, yaw: 1.8, shadowR: 15, collR: 12 },
      { model: 'sakura_tree', x: 580, y: 580, z: 72, yaw: 0.9, shadowR: 24, collR: 14 },
      { model: 'pine_tree', x: 740, y: 565, z: 72, yaw: 2.2, shadowR: 22, collR: 14 }
    ];

    // Add 3D updraft vent stones onto the world props
    for (let i = 0; i < updrafts.length; i++) {
      const u = updrafts[i];
      props.push({ model: 'updraft_vent', x: u.x, y: u.y, z: u.z, yaw: 0, shadowR: 16, collR: 0 });
    }

    function getGroundAt(x, y, currentZ, icePads) {
      let best = null;

      // Check ice pads first (walkable frozen water!)
      if (icePads) {
        for (let i = 0; i < icePads.length; i++) {
          const pad = icePads[i];
          if (Math.hypot(x - pad.x, y - pad.y) <= pad.r) {
            return { supported: true, z: pad.z + 1, island: pad.island, inWater: false };
          }
        }
      }

      // Check bridges
      for (let i = 0; i < bridges.length; i++) {
        const b = bridges[i];
        const seg = distToSegment(x, y, b.x1, b.y1, b.x2, b.y2);
        if (seg.dist <= b.width) {
          const bz = b.z1 + (b.z2 - b.z1) * seg.t + Math.sin(seg.t * Math.PI) * 8;
          if (!best || bz > best.z) {
            best = { supported: true, z: bz, island: islands[0], inWater: false };
          }
        }
      }

      // Check floating islands
      for (let i = 0; i < islands.length; i++) {
        const isl = islands[i];
        if (Math.hypot(x - isl.x, y - isl.y) > isl.radius + 20) continue;
        if (pointInPoly(x, y, isl.poly)) {
          let inWater = false;
          if (isl.ponds) {
            for (let k = 0; k < isl.ponds.length; k++) {
              if (Math.hypot(x - isl.ponds[k].x, y - isl.ponds[k].y) < isl.ponds[k].r - 6) {
                inWater = true;
                break;
              }
            }
          }
          if (!best || isl.z > best.z) {
            best = { supported: true, z: isl.z, island: isl, inWater };
          }
        }
      }

      if (best) return best;
      return { supported: false, z: -180, island: null, inWater: false };
    }

    function getUpdraftAt(x, y, z) {
      for (let i = 0; i < updrafts.length; i++) {
        const u = updrafts[i];
        if (Math.hypot(x - u.x, y - u.y) <= u.r + 12 && z >= u.z - 15 && z <= u.z + u.height) {
          return u;
        }
      }
      return null;
    }

    function getNearestSpawn(x, y) {
      let best = islands[0];
      let bestD = Infinity;
      for (let i = 0; i < 6; i++) {
        const d = Math.hypot(x - islands[i].x, y - islands[i].y);
        if (d < bestD) {
          bestD = d;
          best = islands[i];
        }
      }
      return { x: best.spawn.x, y: best.spawn.y, z: best.spawn.z, name: best.name };
    }

    return {
      islands,
      bridges,
      updrafts,
      waterfalls,
      props,
      getGroundAt,
      getUpdraftAt,
      getNearestSpawn
    };
  }

  global.SkyvaleWorld = { createWorld };
})(window);
