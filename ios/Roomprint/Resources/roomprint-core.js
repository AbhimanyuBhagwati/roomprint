// Roomprint core. One file, no dependencies. It runs unchanged in three places:
// the iPhone app (inside JavaScriptCore), the Mac viewer (browser) and the tools (Node).
//
// What it does:
//   fromRoomPlan(raw)      a raw scan from the phone  ->  a room in plan coordinates
//   brief(room)            the room as Markdown that any language model can read
//   plan(room) / svg(plan) a labelled floor plan, as drawing primitives and as SVG
//   drawing(room)          the same plan for a screen a person touches: metres, roles, ids
//   applyEdits(room, e)    carries out a list of changes (move, rotate, add, remove ...)
//   check(room, ids)       warnings: overlaps, outside the floor, blocked doors
//   measures(room, tape)   every size, with how it is known: tape, LiDAR points, photos or the scanner
//   edgesJob(raw, lined)   what there is to measure again in the photos (for PhotoEdges.swift)
//   project / unproject    the camera maths for the photos and depth maps
//
// Room coordinates (all metres):
//   x runs to the right on the plan, z runs down the plan, y is height above the floor.
//   The origin is the top-left corner of the room's bounding box, at floor level.
//   yaw is in degrees, counter-clockwise when seen from above. At yaw 0 the width of a
//   thing runs along +x and its depth along +z.

(function (root, factory) {
  var api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.Roomprint = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  var FORMAT = 'roomprint';
  var VERSION = '0.1';
  var RAD = Math.PI / 180;

  // ---------- small maths ----------

  function r3(v) { return Math.round(v * 1000) / 1000 + 0; }      // + 0 turns -0 into 0
  function r2(v) { return Math.round(v * 100) / 100; }
  function r1(v) { return Math.round(v * 10) / 10; }
  function r4(v) { return Math.round(v * 1e4) / 1e4; }
  function fmt(v) { return r2(v).toFixed(2); }
  function normDeg(d) { d = ((d % 360) + 360) % 360; return d > 180 ? d - 360 : d; }
  function median(a) {
    if (!a.length) return 0;
    var s = a.slice().sort(function (p, q) { return p - q; });
    var m = s.length >> 1;
    return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
  }

  // 4x4 matrices are arrays of 16 numbers, column by column (the order ARKit uses).
  function mul(a, b) {
    var o = new Array(16);
    for (var c = 0; c < 4; c++) for (var r = 0; r < 4; r++) {
      var s = 0;
      for (var k = 0; k < 4; k++) s += a[k * 4 + r] * b[c * 4 + k];
      o[c * 4 + r] = s;
    }
    return o;
  }
  function xf(m, p) {
    return [m[0] * p[0] + m[4] * p[1] + m[8] * p[2] + m[12],
            m[1] * p[0] + m[5] * p[1] + m[9] * p[2] + m[13],
            m[2] * p[0] + m[6] * p[1] + m[10] * p[2] + m[14]];
  }
  function rotY(rad) {
    var c = Math.cos(rad), s = Math.sin(rad);
    return [c, 0, -s, 0, 0, 1, 0, 0, s, 0, c, 0, 0, 0, 0, 1];
  }
  function translation(x, y, z) { return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1]; }
  // Inverse of a rotation-plus-translation matrix.
  function invRigid(m) {
    var t = [m[12], m[13], m[14]];
    return [m[0], m[4], m[8], 0, m[1], m[5], m[9], 0, m[2], m[6], m[10], 0,
            -(m[0] * t[0] + m[1] * t[1] + m[2] * t[2]),
            -(m[4] * t[0] + m[5] * t[1] + m[6] * t[2]),
            -(m[8] * t[0] + m[9] * t[1] + m[10] * t[2]), 1];
  }
  function yawOfMatrix(m) { return Math.atan2(-m[2], m[0]); }

  // ---------- footprints (2D, on the plan) ----------

  // Corners of a rectangle centred on (cx, cz): w along the yaw direction, d across it.
  function rectCorners(cx, cz, w, d, yawDeg) {
    var a = yawDeg * RAD, c = Math.cos(a), s = Math.sin(a);
    var ux = c * w / 2, uz = -s * w / 2, vx = s * d / 2, vz = c * d / 2;
    return [[cx - ux - vx, cz - uz - vz], [cx + ux - vx, cz + uz - vz],
            [cx + ux + vx, cz + uz + vz], [cx - ux + vx, cz - uz + vz]];
  }
  function footprint(o) { return rectCorners(o.center[0], o.center[2], o.size[0], o.size[2], o.yaw); }
  function wallEnds(w) {
    var a = w.yaw * RAD, dx = Math.cos(a) * w.width / 2, dz = -Math.sin(a) * w.width / 2;
    return [[w.center[0] - dx, w.center[2] - dz], [w.center[0] + dx, w.center[2] + dz]];
  }
  function polyArea(p) {
    var s = 0;
    for (var i = 0; i < p.length; i++) { var q = p[(i + 1) % p.length]; s += p[i][0] * q[1] - q[0] * p[i][1]; }
    return Math.abs(s) / 2;
  }
  function inPoly(pt, poly) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      var a = poly[i], b = poly[j];
      if ((a[1] > pt[1]) !== (b[1] > pt[1]) &&
          pt[0] < (b[0] - a[0]) * (pt[1] - a[1]) / (b[1] - a[1]) + a[0]) inside = !inside;
    }
    return inside;
  }
  function distPointSeg(p, a, b) {
    var dx = b[0] - a[0], dz = b[1] - a[1], l2 = dx * dx + dz * dz;
    var t = l2 ? ((p[0] - a[0]) * dx + (p[1] - a[1]) * dz) / l2 : 0;
    t = Math.max(0, Math.min(1, t));
    return Math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dz));
  }
  function segsCross(a, b, c, d) {
    function o(p, q, r) { return (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]); }
    var o1 = o(a, b, c), o2 = o(a, b, d), o3 = o(c, d, a), o4 = o(c, d, b);
    return (o1 > 0) !== (o2 > 0) && (o3 > 0) !== (o4 > 0);
  }
  // Do two convex polygons overlap by more than `slack` metres? (separating axis test)
  function polysOverlap(p, q, slack) {
    var polys = [p, q];
    for (var k = 0; k < 2; k++) {
      var poly = polys[k];
      for (var i = 0; i < poly.length; i++) {
        var a = poly[i], b = poly[(i + 1) % poly.length];
        var nx = b[1] - a[1], nz = a[0] - b[0], len = Math.hypot(nx, nz) || 1;
        nx /= len; nz /= len;
        var pmin = Infinity, pmax = -Infinity, qmin = Infinity, qmax = -Infinity, j, v;
        for (j = 0; j < p.length; j++) { v = p[j][0] * nx + p[j][1] * nz; pmin = Math.min(pmin, v); pmax = Math.max(pmax, v); }
        for (j = 0; j < q.length; j++) { v = q[j][0] * nx + q[j][1] * nz; qmin = Math.min(qmin, v); qmax = Math.max(qmax, v); }
        if (Math.min(pmax, qmax) - Math.max(pmin, qmin) <= slack) return false;
      }
    }
    return true;
  }
  function distRectToSeg(corners, a, b) {
    var best = Infinity;
    for (var i = 0; i < corners.length; i++) best = Math.min(best, distPointSeg(corners[i], a, b));
    return best;
  }
  function convexHull(pts) {
    var p = pts.slice().sort(function (a, b) { return a[0] - b[0] || a[1] - b[1]; });
    if (p.length < 3) return p;
    function cross(o, a, b) { return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]); }
    var lower = [], upper = [], i;
    for (i = 0; i < p.length; i++) {
      while (lower.length >= 2 && cross(lower[lower.length - 2], lower[lower.length - 1], p[i]) <= 0) lower.pop();
      lower.push(p[i]);
    }
    for (i = p.length - 1; i >= 0; i--) {
      while (upper.length >= 2 && cross(upper[upper.length - 2], upper[upper.length - 1], p[i]) <= 0) upper.pop();
      upper.push(p[i]);
    }
    lower.pop(); upper.pop();
    return lower.concat(upper);
  }

  // ---------- names ----------

  var KIND_NAMES = {
    television: 'tv', washerDryer: 'washer', refrigerator: 'fridge'
  };
  function slug(s) {
    return String(s || 'item').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || 'item';
  }
  function labelFor(kind, attrs) {
    attrs = attrs || {};
    function known(v) { return v && v !== 'unidentified'; }
    if (kind === 'chair') {
      if (attrs.ChairType === 'dining') return 'dining chair';
      if (attrs.ChairType === 'stool') return 'stool';
      if (attrs.ChairType === 'swivel') return 'swivel chair';
      return 'chair';
    }
    if (kind === 'sofa') {
      if (attrs.SofaType === 'lShaped' || attrs.SofaType === 'lShapedExtension') return 'L-shaped sofa';
      if (attrs.SofaType === 'singleSeat') return 'armchair';
      return 'sofa';
    }
    if (kind === 'table') {
      var shape = attrs.TableShapeType === 'circularElliptic' ? 'round ' : '';
      if (attrs.TableType === 'coffee') return shape + 'coffee table';
      if (attrs.TableType === 'dining') return shape + 'dining table';
      return shape + 'table';
    }
    if (kind === 'storage') {
      if (known(attrs.StorageType)) return attrs.StorageType === 'shelf' ? 'shelves' : 'cabinet';
      return 'storage unit';
    }
    if (kind === 'washerDryer') return 'washer or dryer';
    if (kind === 'television') return 'television';
    if (kind === 'refrigerator') return 'refrigerator';
    return kind;
  }

  // ---------- raw scan -> room ----------

  // Whether a wall or a thing has a place and a size that a room can have. In a damaged file one
  // number may be anything: a wall a thousand kilometres long would make all that follows endless.
  function isSound(e) {
    function are(list, least, most) { return Array.isArray(list) && list.every(function (v) { return typeof v === 'number' && v >= least && v <= most; }); }
    return !!e && are(e.transform, -1000, 1000) && e.transform.length === 16 && are(e.dimensions, 0, 100) && e.dimensions.length >= 2 && e.dimensions[0] > 0.001 && e.dimensions[1] > 0.001;
  }

  // A plan shows one storey. Where somebody went up or down the stairs while scanning, it is the one
  // with the most wall; the others are left out, and the description says so. Null when there is only one.
  function storeyOf(surfaces) {
    var long = {};
    surfaces.forEach(function (s) { if (s.category === 'wall') { var k = s.story || 0; long[k] = (long[k] || 0) + s.dimensions[0]; } });
    var all = Object.keys(long).sort(function (a, b) { return long[b] - long[a]; });
    return all.length > 1 ? { on: Number(all[0]), others: all.length - 1 } : null;
  }

  function fromRoomPlan(raw) {
    var surfaces = (raw.surfaces || []).filter(isSound), objects = (raw.objects || []).filter(isSound), i;
    var storey = storeyOf(surfaces);
    function here(e) { return !storey || (e.story || 0) === storey.on; }
    surfaces = surfaces.filter(here); objects = objects.filter(here);
    var rawWalls = surfaces.filter(function (s) { return s.category === 'wall'; });

    // 1. Which way do the walls run? Fold every wall direction into 0-90 degrees and
    //    take the length-weighted average, so the plan comes out square to the page.
    var sx = 0, sy = 0;
    var forAngle = rawWalls.length ? rawWalls : objects;
    forAngle.forEach(function (e) {
      var a = yawOfMatrix(e.transform), len = e.dimensions[0] || 1;
      sx += len * Math.cos(4 * a); sy += len * Math.sin(4 * a);
    });
    var theta = forAngle.length ? Math.atan2(sy, sx) / 4 : 0;

    // 2. Floor level: the bottom of the walls (or the floor surface, or the lowest object).
    var bottoms = rawWalls.map(function (w) { return w.transform[13] - w.dimensions[1] / 2; });
    var rawFloors = surfaces.filter(function (s) { return s.category === 'floor'; });
    var floorY = bottoms.length ? median(bottoms)
      : rawFloors.length ? rawFloors[0].transform[13]
      : objects.length ? Math.min.apply(null, objects.map(function (o) { return o.transform[13] - o.dimensions[1] / 2; }))
      : 0;

    // 3. Try the four square orientations; keep the one where the room is wider than deep,
    //    then put the top-left corner of the bounding box at the origin.
    function boundsFor(rot) {
      var R = rotY(rot), pts = [];
      rawWalls.forEach(function (w) {
        var hw = w.dimensions[0] / 2;
        pts.push(xf(mul(R, w.transform), [-hw, 0, 0]), xf(mul(R, w.transform), [hw, 0, 0]));
      });
      if (!pts.length) surfaces.concat(objects).forEach(function (e) {
        var hx = e.dimensions[0] / 2, hz = (e.dimensions[2] || 0) / 2, T = mul(R, e.transform);
        pts.push(xf(T, [-hx, 0, -hz]), xf(T, [hx, 0, -hz]), xf(T, [hx, 0, hz]), xf(T, [-hx, 0, hz]));
      });
      if (!pts.length) pts.push([0, 0, 0]);
      var b = { minX: Infinity, maxX: -Infinity, minZ: Infinity, maxZ: -Infinity };
      pts.forEach(function (p) {
        b.minX = Math.min(b.minX, p[0]); b.maxX = Math.max(b.maxX, p[0]);
        b.minZ = Math.min(b.minZ, p[2]); b.maxZ = Math.max(b.maxZ, p[2]);
      });
      return b;
    }
    var rot = -theta, b = boundsFor(rot);
    if (b.maxZ - b.minZ > b.maxX - b.minX + 1e-6) { rot += Math.PI / 2; b = boundsFor(rot); }
    var M = mul(translation(-b.minX, -floorY, -b.minZ), rotY(rot));
    var rotDeg = rot / RAD;

    // 4. Carry every element across.
    var byScanId = {};
    function surfaceOf(s) {
      var T = mul(M, s.transform);
      var out = {
        id: null, kind: s.category,
        width: r3(s.dimensions[0]), height: r3(s.dimensions[1]),
        center: [r3(T[12]), r3(T[13]), r3(T[14])],
        yaw: r1(normDeg(yawOfMatrix(s.transform) / RAD + rotDeg)),
        confidence: s.confidence || 'unknown'
      };
      if (s.category === 'door') out.isOpen = !!s.isOpen;
      if (s.curve) out.curved = true;
      if (s.edges) out.edgesSeen = s.edges;
      out.scanId = s.id; out._parent = s.parent; out._T = T; out._raw = s;
      return out;
    }
    var all = surfaces.map(surfaceOf);
    var walls = all.filter(function (s) { return s.kind === 'wall'; });
    var openings = all.filter(function (s) { return s.kind === 'door' || s.kind === 'window' || s.kind === 'opening'; });
    var floorSurfaces = all.filter(function (s) { return s.kind === 'floor'; });

    var mid = [(b.maxX - b.minX) / 2, (b.maxZ - b.minZ) / 2];
    // Walls are numbered clockwise on the plan, starting from the top.
    walls.forEach(function (w) {
      w._key = (Math.atan2(w.center[2] - mid[1], w.center[0] - mid[0]) / RAD + 90 + 360) % 360;
    });
    walls.sort(function (p, q) { return p._key - q._key; });
    walls.forEach(function (w, n) { w.id = 'wall-' + (n + 1); byScanId[w.scanId] = w.id; });

    var counters = {};
    function nextId(kind) { counters[kind] = (counters[kind] || 0) + 1; return kind + '-' + counters[kind]; }
    function readingOrder(p, q) { return (p.center[2] - q.center[2]) || (p.center[0] - q.center[0]); }
    openings.sort(readingOrder);
    openings.forEach(function (o) {
      o.id = nextId(o.kind); byScanId[o.scanId] = o.id;
    });
    openings.forEach(function (o) {
      var host = byScanId[o._parent] || null;
      if (!host && walls.length) {
        var best = null, bestD = 0.5;
        walls.forEach(function (w) {
          var e = wallEnds(w), d = distPointSeg([o.center[0], o.center[2]], e[0], e[1]);
          if (d < bestD) { bestD = d; best = w.id; }
        });
        host = best;
      }
      o.wall = host;
    });

    var objs = objects.map(function (o) {
      var T = mul(M, o.transform), kind = o.category;
      var out = {
        id: null, kind: kind === 'sofa' && (o.attributes || {}).SofaType === 'singleSeat' ? 'armchair' : (KIND_NAMES[kind] || kind),
        label: labelFor(kind, o.attributes),
        size: [r3(o.dimensions[0]), r3(o.dimensions[1]), r3(o.dimensions[2])],
        center: [r3(T[12]), r3(T[13]), r3(T[14])],
        yaw: r1(normDeg(yawOfMatrix(o.transform) / RAD + rotDeg)),
        confidence: o.confidence || 'unknown'
      };
      if (o.attributes && Object.keys(o.attributes).length) out.attributes = o.attributes;
      out.scanId = o.id; out._parent = o.parent;
      return out;
    });
    objs.sort(function (p, q) { return p.kind < q.kind ? -1 : p.kind > q.kind ? 1 : readingOrder(p, q); });
    objs.forEach(function (o) { o.id = nextId(o.kind); byScanId[o.scanId] = o.id; });
    objs.forEach(function (o) { if (byScanId[o._parent]) o.on = byScanId[o._parent]; delete o._parent; });

    // 5. The floor outline. Apple gives corner points for a floor; whether they are in the
    //    floor's own frame or the scan's frame is checked here by which lands on the floor.
    var outline = null, outlineSource = null;
    floorSurfaces.forEach(function (f) {
      var s = f._raw, cand = [];
      if (s.corners && s.corners.length >= 3) {
        var local = s.corners.map(function (c) { return xf(f._T, c); });
        var world = s.corners.map(function (c) { return xf(M, c); });
        function off(a) { return a.reduce(function (t, p) { return t + Math.abs(p[1]); }, 0) / a.length; }
        cand = off(local) <= off(world) ? [local, 'floor corners (floor frame)'] : [world, 'floor corners (scan frame)'];
      } else {
        var hx = s.dimensions[0] / 2, hy = s.dimensions[1] / 2;
        cand = [[[-hx, -hy, 0], [hx, -hy, 0], [hx, hy, 0], [-hx, hy, 0]].map(function (c) { return xf(f._T, c); }), 'floor rectangle'];
      }
      var poly = cand[0].map(function (p) { return [r3(p[0]), r3(p[2])]; });
      if (!outline || polyArea(poly) > polyArea(outline)) { outline = poly; outlineSource = cand[1]; }
    });
    if (!outline || polyArea(outline) < 0.5) {
      var ends = [];
      walls.forEach(function (w) { var e = wallEnds(w); ends.push(e[0], e[1]); });
      if (ends.length >= 3) {
        outline = convexHull(ends).map(function (p) { return [r3(p[0]), r3(p[1])]; });
        outlineSource = 'outer hull of the wall ends';
      } else {
        var W = b.maxX - b.minX, D = b.maxZ - b.minZ;
        outline = [[0, 0], [r3(W), 0], [r3(W), r3(D)], [0, r3(D)]];
        outlineSource = 'bounding box';
      }
    }

    all.forEach(function (s) { delete s._parent; delete s._T; delete s._raw; delete s._key; });

    var room = {
      format: FORMAT, version: VERSION,
      id: raw.id || null,
      name: raw.name || 'Room',
      capturedAt: raw.capturedAt || null,
      source: {
        device: raw.device || null, system: raw.system || null,
        method: raw.method || 'Apple RoomPlan (LiDAR + camera)', app: raw.app || null
      },
      units: 'metres',
      axes: 'x right on the plan, z down the plan, y up from the floor; origin at the top-left corner of the bounding box, floor level; yaw in degrees, counter-clockwise seen from above',
      scanToRoom: M.map(function (v) { return Math.round(v * 1e6) / 1e6; }),
      floor: { id: 'floor', outline: outline, outlineSource: outlineSource },
      walls: walls, openings: openings, objects: objs,
      sections: (raw.sections || []).filter(here).map(function (s) {
        var p = xf(M, s.center); return { label: s.label, center: [r3(p[0]), r3(p[2])] };
      }),
      photos: [], sensors: raw.sensors || {}
    };

    // `alignment` (worked out by roomprint-lidar.js) turns and shifts groups of photos so
    // that what they measured lands on the finished plan.
    var groups = (raw.alignment || {}).groups || [];
    var high = room.walls.length ? median(room.walls.map(function (w) { return w.height; })) : 2.5;
    if (storey) room.otherStoreys = storey.others;
    (raw.photos || []).forEach(function (p, n) {
      var T = mul(M, p.transform);
      var g = groups.filter(function (q) { return n + 1 >= q.first && n + 1 <= q.last; })[0];
      if (g && g.matrix) T = mul(g.matrix, T);
      room.photos.push({
        id: 'photo-' + String(n + 1).padStart(2, '0'),
        file: p.file,
        cameraToRoom: T.map(function (v) { return Math.round(v * 1e6) / 1e6; }),
        intrinsics: p.intrinsics, imageSize: p.imageSize,
        rotation: p.rotation || 0,
        time: p.time == null ? null : r2(p.time),
        turning: isNum(p.turning) ? p.turning : null,
        depth: placedDepth(p.depth, DEPTH_OFFSET[raw.device])
      });
      // Out of place, or taken on another storey: kept, but not used to colour, describe or measure the room.
      if (g && !g.matrix || storey && !(T[13] > -0.3 && T[13] < high + 0.3)) room.photos[room.photos.length - 1].unplaced = true;
    });
    applyLidar(room, raw.lidar);
    applyEdges(room, raw.edges);
    describePhotos(room);
    return room;
  }

  // A phone's depth map does not lie exactly on its photo. `offset` says by how much, in depth
  // pixels along the sensor's long and short sides: what the map has at (u, v), the photo has
  // at (u, v) + offset. Measured with tools/depth-offset.js on an iPhone 17 Pro, from 1119
  // edges in two scans: the same in both, to a tenth of a pixel. At two metres it is 9 mm.
  // A phone that has not been measured gets none.
  var DEPTH_OFFSET = { 'iPhone18,1': [-0.8, -0.1] };
  function placedDepth(depth, offset) {
    if (!depth) return null;
    var out = {}, k; for (k in depth) out[k] = depth[k];
    if (offset && !out.offset) out.offset = offset;
    return out;
  }

  // `lidar` (worked out by roomprint-lidar.js) holds what the depth points measured again.
  // Sizes from it replace the scanner's own: the scanner draws its box around a thing and
  // whatever stands on it or at it, and gives every wall one height. The scanner's figure is
  // kept beside each one that is replaced.
  function applyLidar(room, L) {
    if (!L || L.version !== 1) return;
    room.lidar = { photos: L.photos, points: L.points, walls: L.walls || {} };
    var c = L.ceiling;
    if (c && c.places >= 3) {
      // One figure for a ceiling that is not level: the ± has to reach its lowest and highest.
      room.ceiling = { height: c.m, low: c.low, high: c.high, places: c.places, by: 'lidar', pm: plusMinus(Math.max(c.spread, c.high - c.m, c.m - c.low)), scan: c.scan };
      room.lidar.cells = c.cells || [];
      wallHeights(room, c);
    }
    room.objects.forEach(function (o) {
      var t = (L.tops || {})[o.id];
      if (!t) return;
      // The top was measured from the floor. A box that begins a little above or below it stands on it.
      var bottom = o.center[1] - o.size[1] / 2; if (Math.abs(bottom) < 0.1) bottom = 0;
      var h = r3(t.m - bottom);
      if (!(h > 0.05)) return;
      o.measured = { height: { by: 'lidar', pm: plusMinus(t.spread), scan: o.size[1], photos: t.photos } };
      o.size[1] = h; o.center[1] = r3(bottom + h / 2);
      // How wide and deep the top is, and where its middle is from the middle of the box.
      [['width', 0], ['depth', 2]].forEach(function (q) {
        var s = t[q[0]];
        if (!s) return;
        o.measured[q[0]] = { by: 'lidar', pm: plusMinus(s.error), scan: o.size[q[1]], photos: s.photos };
        if (s.wall) o.measured[q[0]].wall = s.wall;
        o.size[q[1]] = s.m;
      });
      if (t.shift) {
        var a = o.yaw * RAD, c = Math.cos(a), s = Math.sin(a);
        o.center[0] = r3(o.center[0] + c * t.shift[0] + s * t.shift[1]); o.center[2] = r3(o.center[2] - s * t.shift[0] + c * t.shift[1]);
      }
    });
  }

  // The scanner gives every wall of a scan one and the same height. The depth points say how high the
  // ceiling is where a photo saw it, so each wall gets that of the room it faces: with a plus-or-minus
  // where that room's ceiling was seen, and without one where it was not.
  function wallHeights(room, c) {
    var sp = spaces(room), all = (c.cells || []).concat(c.others || []), pm = plusMinus(c.spread), own = {}, common = c.scan;
    // Each room's own: the level most of its ceiling has.
    all.forEach(function (q) { var f = sp.at([q[0], q[1]], 0.3); if (f) (own[f.id] = own[f.id] || []).push(q); });
    Object.keys(own).forEach(function (id) {
      var m = median(own[id].map(function (q) { return q[2]; })), on = own[id].filter(function (q) { return Math.abs(q[2] - m) < 0.15; }), hs = on.map(function (q) { return q[2]; }).sort(function (a, b) { return a - b; });
      if (on.length < 3 || on.length < 0.6 * own[id].length) { delete own[id]; return; }          // too little of it, or it slopes
      var low = hs[Math.floor((hs.length - 1) * 0.1)], high = hs[Math.ceil((hs.length - 1) * 0.9)], mid = median(hs);
      // Rooms under one ceiling get one figure for it.
      own[id] = Math.abs(mid - c.m) <= Math.max(0.03, c.high - c.m, c.m - c.low) ? { m: c.m, pm: room.ceiling.pm } : { m: r3(mid), pm: plusMinus(Math.max(c.spread, high - mid, mid - low)), places: on.length, low: low, high: high, apart: true };
    });
    room.walls.forEach(function (w) {
      var a = w.yaw * RAD, nx = Math.sin(a) * 0.3, nz = Math.cos(a) * 0.3, ux = Math.cos(a) * w.width * 0.3, uz = -Math.sin(a) * w.width * 0.3, f = null;
      [0, -1, 1].forEach(function (k) { f = f || sp.at([w.center[0] + nx + ux * k, w.center[2] + nz + uz * k], 0.12); });
      var got = f && own[f.id], m = got ? got.m : c.m, bottom = w.center[1] - w.height / 2;
      // A wall that the scanner itself told apart from the others, and that ends well below or above the ceiling: a low wall, or one under a slope.
      if (Math.abs(w.height - common) > 0.03 && Math.abs(w.height - m) > 0.2) return;
      w.scanHeight = w.height; w.height = m; w.center[1] = r3(bottom + m / 2);
      if (got) w.heightPm = got.pm;
    });
    // For the list and the description: the rooms whose ceiling is another one, and those whose ceiling nobody saw.
    var apart = [], unseen = [];
    sp.list.forEach(function (f) {
      var got = own[f.id];
      if (!got) unseen.push(f.name); else if (got.apart) apart.push({ name: f.name, height: got.m, pm: got.pm, places: got.places });
    });
    if (apart.length) room.ceiling.apart = apart;
    if (unseen.length && sp.list.length > 1) room.ceiling.unseen = unseen;
  }

  // `edges` (worked out by PhotoEdges.swift) holds what was measured again in the photos: doors,
  // windows and open doorways from jamb to jamb, kitchen appliances across their front. The
  // scanner's figure is kept beside each one here too. A size the LiDAR settled already stays
  // the LiDAR's; when the photos say otherwise it goes back to the scanner's, marked to be checked.
  function applyEdges(room, E) {
    if (!E || E.version !== 1) return;
    // The size `key` of an opening or a thing; `m` puts another one there.
    function size(o, key, m) {
      var all = o.size || o, k = o.size ? { width: 0, height: 1, depth: 2 }[key] : key;
      if (m != null) all[k] = m;
      return all[k];
    }
    function take(o, key, got) {
      if (!got || !(got.m > 0.1) || !(got.error > 0)) return false;
      var known = o.measured = o.measured || {}, had = known[key], pm = plusMinus(got.error), now = size(o, key);
      if (had) {
        if (Math.abs(now - got.m) > had.pm + pm) { known[key] = { by: 'scan', lidar: now, photos: r3(got.m), doubt: true }; size(o, key, had.scan); }
        return false;
      }
      known[key] = { by: 'photos', pm: pm, scan: now, photos: got.photos };
      size(o, key, r3(got.m));
      return true;
    }
    [[room.openings, E.openings], [room.objects, E.boxes]].forEach(function (q) {
      q[0].forEach(function (o) {
        var e = (q[1] || {})[o.id];
        if (!e) return;
        // `along`: how far the middle lies from the scanner's, the way the width runs.
        if (take(o, 'width', e.width) && isNum(e.along)) {
          o.center[0] = r3(o.center[0] + Math.cos(o.yaw * RAD) * e.along); o.center[2] = r3(o.center[2] - Math.sin(o.yaw * RAD) * e.along);
        }
        // What stands on the floor stays there; a window's lower edge (`foot`) was measured too.
        var bottom = e.foot > 0 ? e.foot : o.center[1] - size(o, 'height') / 2;
        if (take(o, 'height', e.height)) o.center[1] = r3(bottom + size(o, 'height') / 2);
      });
    });
  }

  // What PhotoEdges.swift needs to measure a scan in its photos, as text: where each photo was
  // taken from, and every opening and thing as the scanner alone drew it. `alignment` is
  // alignment.json, as an object or as text. Empty when there is nothing to measure with.
  function edgesJob(rawJson, alignment) {
    var raw = typeof rawJson === 'string' ? JSON.parse(rawJson) : Object.assign({}, rawJson);
    if (typeof alignment === 'string') alignment = alignment.trim() ? JSON.parse(alignment) : null;
    delete raw.lidar; delete raw.edges; delete raw.alignment;
    if (alignment) raw.alignment = alignment;
    var room = fromRoomPlan(raw), groups = (alignment || {}).groups || [];
    if (room.photos.length < 3 || !room.photos.some(function (p) { return p.depth; }) || !(room.openings.length + room.objects.length)) return '';
    return JSON.stringify({
      version: 1, device: raw.device || '',
      photos: room.photos.map(function (p, n) {
        // Photos in one group were lined up with the plan together. -1: not lined up, not used.
        var g = groups.length ? -1 : 0, d = p.depth;
        groups.forEach(function (q, k) { if (g < 0 && n + 1 >= q.first && n + 1 <= q.last) g = k; });
        return { file: p.file, size: p.imageSize, k: p.intrinsics, m: p.cameraToRoom, group: p.unplaced ? -1 : g,
          depth: d ? { file: d.file, sure: d.confidenceFile || null, size: d.size, offset: d.offset || [0, 0] } : null };
      }),
      openings: room.openings.map(function (o) { return { id: o.id, kind: o.kind, center: o.center, yaw: o.yaw, width: o.width, height: o.height }; }),
      boxes: room.objects.map(function (o) { return { id: o.id, kind: o.kind, center: o.center, yaw: o.yaw, size: o.size }; })
    });
  }

  // A scatter in metres as a plus-or-minus: whole centimetres, rounded up so that it never
  // promises more than was found, and never under one.
  function plusMinus(v) { return Math.max(1, Math.ceil((v || 0) * 100 - 1e-6)) / 100; }

  // ---------- cameras ----------

  // A photo's camera looks along its own -z axis, with +x to the right and +y up, in the
  // sensor's native (landscape) frame. `intrinsics` = [fx, fy, cx, cy] for `imageSize`.
  // `rotation` says how many degrees clockwise the saved picture was turned to be upright.
  function project(photo, p) {
    var c = xf(invRigid(photo.cameraToRoom), p), d = -c[2];
    if (d <= 0) return null;
    var k = photo.intrinsics;
    return { u: k[0] * c[0] / d + k[2], v: k[3] - k[1] * c[1] / d, depth: d };
  }
  function unproject(photo, u, v, depth) {
    var k = photo.intrinsics;
    return xf(photo.cameraToRoom, [(u - k[2]) / k[0] * depth, -(v - k[3]) / k[1] * depth, -depth]);
  }
  var EIGHT = ['right', 'top-right', 'top', 'top-left', 'left', 'bottom-left', 'bottom', 'bottom-right'];
  function describePhotos(room) {
    var wallSegs = room.walls.map(wallEnds);
    room.photos.forEach(function (ph) {
      var T = ph.cameraToRoom;
      var pos = [T[12], T[13], T[14]], f = [-T[8], -T[9], -T[10]];
      ph.position = [r2(pos[0]), r2(pos[1]), r2(pos[2])];
      var ang = Math.atan2(-f[2], f[0]) / RAD;       // 0 = right of the plan, 90 = top
      ph.lookingDeg = Math.round(normDeg(ang));
      ph.pitchDeg = Math.round(Math.asin(Math.max(-1, Math.min(1, f[1]))) / RAD);
      ph.looking = Math.abs(ph.pitchDeg) > 65 ? (ph.pitchDeg > 0 ? 'up at the ceiling' : 'down at the floor')
        : 'toward the ' + EIGHT[((Math.round(ang / 45) % 8) + 8) % 8] + ' of the plan';
      var W = ph.imageSize[0], H = ph.imageSize[1], sees = [];
      function visible(target) {
        var q = project(ph, target);
        if (!q || q.depth > 7) return false;
        if (q.u < W * 0.04 || q.u > W * 0.96 || q.v < H * 0.04 || q.v > H * 0.96) return false;
        var a = [pos[0], pos[2]];
        var e = [a[0] + (target[0] - a[0]) * 0.93, a[1] + (target[2] - a[1]) * 0.93];
        for (var i = 0; i < wallSegs.length; i++) if (segsCross(a, e, wallSegs[i][0], wallSegs[i][1])) return false;
        return true;
      }
      room.objects.concat(room.openings).forEach(function (o) { if (visible(o.center)) sees.push(o.id); });
      ph.sees = ph.unplaced ? [] : sees;
    });
  }
  // A small set of photos that between them look at different parts of the room.
  function pickPhotos(room, n) {
    var photos = room.photos.filter(function (p) { return Math.abs(p.pitchDeg) < 60 && !p.unplaced; });
    if (photos.length <= n) return photos;
    function dist(a, b) {
      var dp = Math.hypot(a.position[0] - b.position[0], a.position[2] - b.position[2]);
      var da = Math.abs(normDeg(a.lookingDeg - b.lookingDeg)) / 45;
      return dp + da;
    }
    var chosen = [photos.slice().sort(function (a, b) { return b.sees.length - a.sees.length; })[0]];
    while (chosen.length < n) {
      var best = null, bestD = -1;
      photos.forEach(function (p) {
        if (chosen.indexOf(p) >= 0) return;
        var d = Math.min.apply(null, chosen.map(function (c) { return dist(p, c); })) + p.sees.length * 0.05;
        if (d > bestD) { bestD = d; best = p; }
      });
      chosen.push(best);
    }
    return chosen.sort(function (a, b) { return a.id < b.id ? -1 : 1; });
  }

  // ---------- facts worked out from the room ----------

  function find(room, id) {
    if (id === 'floor') return room.floor;
    var lists = [room.objects, room.openings, room.walls];
    for (var l = 0; l < lists.length; l++) for (var i = 0; i < lists[l].length; i++) if (lists[l][i].id === id) return lists[l][i];
    return null;
  }
  function wallSide(room, w) {
    var bb = bounds(room), horizontal = Math.abs(Math.cos(w.yaw * RAD)) > 0.7;
    if (horizontal) return w.center[2] < (bb.minZ + bb.maxZ) / 2 ? 'top' : 'bottom';
    return w.center[0] < (bb.minX + bb.maxX) / 2 ? 'left' : 'right';
  }
  function bounds(room) {
    var b = { minX: Infinity, maxX: -Infinity, minZ: Infinity, maxZ: -Infinity };
    function add(p) {
      b.minX = Math.min(b.minX, p[0]); b.maxX = Math.max(b.maxX, p[0]);
      b.minZ = Math.min(b.minZ, p[1]); b.maxZ = Math.max(b.maxZ, p[1]);
    }
    room.floor.outline.forEach(add);
    room.walls.forEach(function (w) { wallEnds(w).forEach(add); });
    if (b.minX === Infinity) add([0, 0]);
    return b;
  }
  function nearestWall(room, o) {
    var fp = footprint(o), best = null;
    room.walls.forEach(function (w) {
      var e = wallEnds(w), d = distRectToSeg(fp, e[0], e[1]);
      if (!best || d < best.gap) best = { id: w.id, gap: d };
    });
    return best;
  }
  // What a scan is called on a screen: the name somebody gave it or, while it has only the date
  // the scanner put there, what is in it ("Dining room", "Kitchen and living room", "Home").
  function title(room) {
    var name = String(room.name || 'Room'), seen = [];
    if (!/^Room, /.test(name)) return name;
    (room.sections || []).forEach(function (s) { var n = SPACE_NAMES[s.label]; if (n && seen.indexOf(n) < 0) seen.push(n); });
    return seen.length > 2 ? 'Home' : seen.length ? capital(listed(seen)) : 'Room';
  }

  function summary(room) {
    var bb = bounds(room), kinds = {};
    room.objects.forEach(function (o) { kinds[o.label || o.kind] = (kinds[o.label || o.kind] || 0) + 1; });
    return {
      title: title(room),
      floorArea: r2(polyArea(room.floor.outline)),
      width: r2(bb.maxX - bb.minX), depth: r2(bb.maxZ - bb.minZ),
      ceilingHeight: room.ceiling ? r2(room.ceiling.height) : room.walls.length ? r2(median(room.walls.map(function (w) { return w.height; }))) : null,
      walls: room.walls.length,
      doors: room.openings.filter(function (o) { return o.kind === 'door'; }).length,
      windows: room.openings.filter(function (o) { return o.kind === 'window'; }).length,
      openings: room.openings.filter(function (o) { return o.kind === 'opening'; }).length,
      objects: room.objects.length, objectCounts: kinds, photos: room.photos.length
    };
  }

  // ---------- measurements ----------

  // Feet and inches the way a tape is read out: to the nearest inch, or to the half inch
  // when `fine` (for sizes that are known well enough to deserve it).
  function feet(m, fine) {
    var step = fine ? 2 : 1, n = Math.round(m * 39.3701 * step), whole = Math.floor(n / step), half = fine && n % 2 ? '½' : '';
    var f = Math.floor(whole / 12), i = whole % 12;
    return (f ? f + "'" : '') + (f || i || !half ? i : '') + half + '"';
  }
  // A length, and a plus-or-minus, for a person: units is 'm' or 'ft'.
  function shown(m, units, fine) { return units === 'ft' ? feet(m, fine) : fmt(m) + ' m'; }
  function shownPm(pm, units) { return '±' + (units === 'ft' ? feet(Math.ceil(pm * 39.3701 * 2 - 1e-6) / 2 / 39.3701, true) : Math.round(pm * 100) + ' cm'); }
  var SPACE_NAMES = { livingRoom: 'living room', diningRoom: 'dining room', bedroom: 'bedroom', kitchen: 'kitchen', bathroom: 'bathroom' };
  function capital(s) { s = String(s); return s.charAt(0).toUpperCase() + s.slice(1); }
  function listed(a) { return a.length < 2 ? a.join('') : a.slice(0, -1).join(', ') + ' and ' + a[a.length - 1]; }

  // The floor divided wherever walls (with their doors taken as shut) close a space off.
  // Spaces with a wide gap between them stay one space: the scan has no line to cut along.
  function spaces(room) {
    var poly = room.floor.outline, b = bounds(room), W = b.maxX - b.minX, D = b.maxZ - b.minZ;
    if (poly.length < 3 || !(W > 0) || !(D > 0)) return { list: [], at: function () { return null; } };
    var c = W * D > 250 ? 0.1 : 0.05, nx = Math.ceil(W / c), nz = Math.ceil(D / c), n = nx * nz, i, x, z;
    var cell = [], right = {}, down = {};
    function mid(x, z) { return [b.minX + (x + 0.5) * c, b.minZ + (z + 0.5) * c]; }
    for (z = 0; z < nz; z++) for (x = 0; x < nx; x++) cell.push(inPoly(mid(x, z), poly) ? 0 : -1);
    room.walls.forEach(function (w) {
      // A little longer than measured, so corners that do not quite meet are closed.
      var e = wallEnds(w), l = Math.hypot(e[1][0] - e[0][0], e[1][1] - e[0][1]) || 1, k = 0.06 / l;
      var dx = (e[1][0] - e[0][0]) * k, dz = (e[1][1] - e[0][1]) * k, p = [e[0][0] - dx, e[0][1] - dz], q = [e[1][0] + dx, e[1][1] + dz];
      var x0 = Math.max(0, Math.floor((Math.min(p[0], q[0]) - b.minX) / c) - 1), x1 = Math.min(nx - 1, Math.ceil((Math.max(p[0], q[0]) - b.minX) / c) + 1);
      var z0 = Math.max(0, Math.floor((Math.min(p[1], q[1]) - b.minZ) / c) - 1), z1 = Math.min(nz - 1, Math.ceil((Math.max(p[1], q[1]) - b.minZ) / c) + 1);
      for (var zz = z0; zz <= z1; zz++) for (var xx = x0; xx <= x1; xx++) {
        var m = mid(xx, zz);
        if (segsCross(m, mid(xx + 1, zz), p, q)) right[zz * nx + xx] = 1;
        if (segsCross(m, mid(xx, zz + 1), p, q)) down[zz * nx + xx] = 1;
      }
    });
    var found = [], total = 0;
    for (i = 0; i < n; i++) {
      if (cell[i] !== 0) continue;
      var mark = found.length + 1, stack = [i], count = 0, box = [Infinity, -Infinity, Infinity, -Infinity];
      cell[i] = mark;
      while (stack.length) {
        var j = stack.pop(); x = j % nx; z = (j - x) / nx; count++;
        box = [Math.min(box[0], x), Math.max(box[1], x), Math.min(box[2], z), Math.max(box[3], z)];
        if (x + 1 < nx && !right[j] && cell[j + 1] === 0) { cell[j + 1] = mark; stack.push(j + 1); }
        if (x > 0 && !right[j - 1] && cell[j - 1] === 0) { cell[j - 1] = mark; stack.push(j - 1); }
        if (z + 1 < nz && !down[j] && cell[j + nx] === 0) { cell[j + nx] = mark; stack.push(j + nx); }
        if (z > 0 && !down[j - nx] && cell[j - nx] === 0) { cell[j - nx] = mark; stack.push(j - nx); }
      }
      total += count;
      found.push({ mark: mark, count: count, box: box, labels: [] });
    }
    function markAt(p, reach) {
      var cx = Math.floor((p[0] - b.minX) / c), cz = Math.floor((p[1] - b.minZ) / c), best = 0, bestD = Infinity, r = Math.ceil(reach / c);
      for (var zz = Math.max(0, cz - r); zz <= Math.min(nz - 1, cz + r); zz++) for (var xx = Math.max(0, cx - r); xx <= Math.min(nx - 1, cx + r); xx++) {
        var d = Math.hypot(xx - cx, zz - cz), v = cell[zz * nx + xx];
        if (v > 0 && d < bestD && big[v]) { bestD = d; best = v; }
      }
      return best;
    }
    var scale = polyArea(poly) / (total || 1), big = {};
    found = found.filter(function (f) { f.area = f.count * scale; return f.area >= 0.5; });
    found.forEach(function (f) { big[f.mark] = f; });
    (room.sections || []).forEach(function (s) {
      var f = big[markAt(s.center, 0.3)], name = SPACE_NAMES[s.label];
      if (f && name && f.labels.indexOf(name) < 0) f.labels.push(name);
    });
    found.sort(function (p, q) { return q.area - p.area; });
    var used = {};
    // The grid only finds the space; its size comes from the walls beside its edges.
    var lines = [[], []];
    poly.concat.apply(poly, room.walls.map(wallEnds)).forEach(function (p) { lines[0].push(p[0]); lines[1].push(p[1]); });
    function snap(v, axis) {
      var best = v, bestD = 1.6 * c;
      lines[axis].forEach(function (q) { var e = Math.abs(q - v); if (e < bestD) { bestD = e; best = q; } });
      return best;
    }
    found.forEach(function (f, k) {
      var x0 = snap(b.minX + f.box[0] * c, 0), x1 = snap(b.minX + (f.box[1] + 1) * c, 0);
      var z0 = snap(b.minZ + f.box[2] * c, 1), z1 = snap(b.minZ + (f.box[3] + 1) * c, 1), w = x1 - x0, d = z1 - z0;
      f.id = 'space-' + (k + 1);
      f.name = f.labels.length ? capital(listed(f.labels)) : f.area < 3 ? 'Small space' : 'Other space';
      used[f.name] = (used[f.name] || 0) + 1; if (used[f.name] > 1) f.name += ' ' + used[f.name];
      f.x0 = r3(x0); f.x1 = r3(x1); f.z0 = r3(z0); f.z1 = r3(z1); f.along = w >= d ? 'x' : 'z';
      f.length = r2(Math.max(w, d)); f.width = r2(Math.min(w, d)); f.area = r2(f.area);
      f.uneven = f.area < 0.9 * w * d;
    });
    return { list: found, at: function (p, reach) { return big[markAt(p, reach || 1)] || null; } };
  }

  // The scanner's figure and the LiDAR's count as agreeing when this close.
  var AGREE = 0.025;

  // Every size in the room, grouped and named for a person to read, each with how it is
  // known. Four sources, best first:
  //   tape    the person measured it by hand. `tape` is { id: { key: { m: metres or null, at } } }
  //   lidar   measured again from the depth points, with a plus-or-minus
  //   photos  measured again in the photos, with a plus-or-minus
  //   scan    the scanner's own figure; `agrees` says whether the depth points back it
  // A size reads { key, m, by, sure, pm?, scan?, lidar?, photos?, tape?, off?, agrees?, range?, note }:
  // `m` is the best figure, `scan` and `lidar` are the other sources' figures when `m` is
  // not theirs, `off` is how far the app was from the tape, and `sure` is one word for the
  // lot: tape, lidar (measured again, by either of the two), agrees, differs, scan or design.
  function measures(room, tape) {
    tape = tape || {};
    var sp = spaces(room), groups = [], offs = [], gaps = [], tally = { tape: 0, lidar: 0, agrees: 0, differs: 0, scan: 0, design: 0 }, inPhotos = 0;
    function dim(id, key, m, more, fixed) {
      more = more || {};
      var d = { key: key, m: r3(m), by: fixed ? 'design' : more.by || 'scan' }, t = (tape[id] || {})[key];
      if (d.by === 'lidar' || d.by === 'photos') {
        d.pm = more.pm; d.scan = r3(more.scan);
        if (!more.shared) gaps.push(Math.abs(d.scan - d.m));
        if (more.range) d.range = more.range;
        if (more.wall) d.wall = more.wall;
      } else if (!fixed && isNum(more.lidar)) {
        var gap = Math.abs(d.m - more.lidar);
        d.lidar = r3(more.lidar); d.agrees = gap <= AGREE && !more.doubt; gaps.push(gap);
        if (d.agrees) d.pm = plusMinus(Math.max(gap, more.spread || 0));
      }
      if (t && isNum(t.m) && !fixed) {
        d.off = r3(d.m - t.m); offs.push(d.off);
        if (d.by === 'lidar') d.lidar = d.m; else if (d.by === 'photos') d.photos = d.m; else d.scan = d.m;
        d.m = d.tape = r3(t.m); d.by = 'tape';
        delete d.pm; delete d.agrees; delete d.range; delete d.wall;
      }
      d.sure = d.by === 'photos' ? 'lidar' : d.by !== 'scan' ? d.by : d.agrees === true ? 'agrees' : d.agrees === false ? 'differs' : 'scan';
      if (more.shared && d.sure === 'lidar') d.shared = true; else tally[d.sure]++;
      if (d.by === 'photos') inPhotos++;
      d.note = sizeNote(d, 'm'); d.noteFt = sizeNote(d, 'ft');
      return d;
    }
    function row(id, name, dims, more) {
      var r = { id: id, name: name, dims: dims };
      r.metres = dims.map(function (d) { return fmt(d.m); }).join(' × ') + ' m';
      r.feet = dims.map(function (d) { return feet(d.m, d.sure !== 'scan' && d.sure !== 'differs'); }).join(' × ');
      r.means = dims.map(function (d) { return d.key; }).join(' × ');
      r.known = dims.filter(function (d) { return d.sure !== 'scan' && d.sure !== 'design' && !d.shared; }).map(function (d) {
        return d.key + ' ' + (d.sure === 'tape' ? 'by tape (the app ' + (Math.abs(d.off) < 0.005 ? 'agreed' : 'said ' + fmt(d.m + d.off)) + ')' 
          : d.sure === 'lidar' ? '±' + cm(d.pm) + (d.by === 'photos' ? ' in the photos' : ' by LiDAR') + ' (the scanner said ' + fmt(d.scan) + ')'
          : d.sure === 'agrees' ? '±' + cm(d.pm) + ', LiDAR agrees' : 'unsure, LiDAR says ' + fmt(d.lidar));
      }).join('; ');
      Object.keys(more || {}).forEach(function (k) { if (more[k]) r[k] = more[k]; });
      return r;
    }
    function group(title, rows, note) { if (rows.length) groups.push({ title: title, note: note || null, rows: rows }); }
    // What the depth points say about the distance between two walls. A wall's surface
    // counts only when several photos saw a good stretch of it and agreed on where it is.
    var faces = (room.lidar || {}).walls || {};
    function surface(list, toward) {
      var found = [];
      list.forEach(function (w) {
        var a = w.yaw * RAD, side = (toward[0] - w.center[0]) * Math.sin(a) + (toward[1] - w.center[2]) * Math.cos(a) > 0 ? 'front' : 'back';
        var f = (faces[w.id] || {})[side];
        if (f && f.photos >= 4 && f.spread <= 0.02 && f.cover >= 0.4) found.push(f);
      });
      return found.length ? { off: median(found.map(function (f) { return f.off; })), spread: Math.max.apply(null, found.map(function (f) { return f.spread; })) } : null;
    }
    function between(scan, wallsA, wallsB, toward) {
      var A = surface(wallsA, toward), B = surface(wallsB, toward);
      return A && B ? { lidar: scan - A.off - B.off, spread: Math.max(A.spread, B.spread) } : null;
    }
    // Walls lying on the line x = v (axis 0) or z = v (axis 1), beside the stretch lo to hi.
    function onLine(axis, v, lo, hi) {
      return room.walls.filter(function (w) {
        var runs = Math.abs(Math.cos(w.yaw * RAD)) > 0.98 ? 0 : Math.abs(Math.sin(w.yaw * RAD)) > 0.98 ? 1 : -1;
        if (runs !== 1 - axis || Math.abs(w.center[axis * 2] - v) > 0.06) return false;
        var e = wallEnds(w), a0 = Math.min(e[0][runs], e[1][runs]), a1 = Math.max(e[0][runs], e[1][runs]);
        return Math.min(a1, hi) - Math.max(a0, lo) >= 0.5;
      });
    }
    // A wall's length is the distance between the walls that meet its two ends squarely.
    function lengthOf(w) {
      var e = wallEnds(w), a = w.yaw * RAD, ux = Math.cos(a), uz = -Math.sin(a), meet = [[], []];
      room.walls.forEach(function (x) {
        if (x === w || Math.abs(Math.cos((x.yaw - w.yaw) * RAD)) > 0.2) return;
        var xe = wallEnds(x);
        e.forEach(function (p, k) { if (distPointSeg(p, xe[0], xe[1]) < 0.15) meet[k].push(x); });
      });
      if (!meet[0].length || !meet[1].length) return null;
      function along(x) { return (x.center[0] - w.center[0]) * ux + (x.center[2] - w.center[2]) * uz; }
      var span = Math.abs(median(meet[1].map(along)) - median(meet[0].map(along)));
      if (Math.abs(span - w.width) > 0.03) return null;
      var got = between(span, meet[0], meet[1], [w.center[0], w.center[2]]);
      return got ? { lidar: got.lidar + w.width - span, spread: got.spread } : null;
    }

    var s = summary(room), rooms = sp.list.map(function (f) {
      var mid = [(f.x0 + f.x1) / 2, (f.z0 + f.z1) / 2];
      var acrossX = between(f.x1 - f.x0, onLine(0, f.x0, f.z0, f.z1), onLine(0, f.x1, f.z0, f.z1), mid);
      var acrossZ = between(f.z1 - f.z0, onLine(1, f.z0, f.x0, f.x1), onLine(1, f.z1, f.x0, f.x1), mid);
      return row(f.id, f.name, [dim(f.id, 'length', f.length, f.along === 'x' ? acrossX : acrossZ), dim(f.id, 'width', f.width, f.along === 'x' ? acrossZ : acrossX)], {
        area: f.area, uneven: f.uneven, detail: fmt(f.area) + ' m² · ' + Math.round(f.area * 10.7639) + ' sq ft' + (f.uneven ? ' · not a plain rectangle, so these are its longest and widest' : '') });
    });
    var cl = room.ceiling;
    if (cl) {
      var unseen = (cl.unseen || []).map(function (n) { return n.toLowerCase(); });
      rooms.push(row('ceiling', 'Ceiling', [dim('ceiling', 'height', cl.height, { by: 'lidar', pm: cl.pm, scan: cl.scan, range: [cl.low, cl.high] })], {
        detail: 'Height above the floor, measured in ' + cl.places + ' places' + (cl.apart || []).map(function (q) { return '. In the ' + q.name.toLowerCase() + ' it is ' + fmt(q.height) + ' m ± ' + cm(q.pm); }).join('') +
          (unseen.length ? '. No photo saw enough of the ceiling of the ' + listed(unseen) : '') }));
    } else if (s.ceilingHeight) rooms.push(row('ceiling', 'Ceiling', [dim('ceiling', 'height', s.ceilingHeight)]));
    group('Rooms', rooms, 'Rooms that open into each other without a door are measured as one.');

    var openName = numbered(room.openings, openingWord);
    group('Doors and windows', room.openings.map(function (o) {
      var nx = Math.sin(o.yaw * RAD) * 0.25, nz = Math.cos(o.yaw * RAD) * 0.25, sides = [];
      [1, -1].forEach(function (k) {
        var f = sp.at([o.center[0] + nx * k, o.center[2] + nz * k], 0.12);
        if (f && sides.indexOf(f.name) < 0) sides.push(f.name);
      });
      var known = o.measured || {};
      return row(o.id, capital(openName(o)), [dim(o.id, 'width', o.width, known.width), dim(o.id, 'height', o.height, known.height)], { unsure: o.confidence === 'low',
        detail: sides.length === 2 ? sides[0] + ' to ' + sides[1].toLowerCase() : sides[0] || '' });
    }));

    var thingName = numbered(room.objects, thingWord), byPlace = {}, order = sp.list.map(function (f) { return f.name; });
    room.objects.forEach(function (o) {
      var f = sp.at([o.center[0], o.center[2]]), place = f ? f.name : 'Elsewhere', fixed = !!o.added || !!o.resized, known = o.measured || {};
      (byPlace[place] = byPlace[place] || []).push(row(o.id, capital(thingName(o)), [dim(o.id, 'width', o.size[0], known.width, fixed), dim(o.id, 'depth', o.size[2], known.depth, fixed),
        dim(o.id, 'height', o.size[1], known.height, fixed)],
        { unsure: o.confidence === 'low', added: !!o.added, fixed: fixed }));
    });
    order.concat('Elsewhere').forEach(function (p) {
      group(sp.list.length > 1 ? 'Furniture: ' + p.toLowerCase() : 'Furniture', byPlace[p] || [], 'A width or depth without a ± is the box the scanner drew around the thing and whatever stands at it.');
    });
    group('Walls', room.walls.map(function (w) {
      return row(w.id, 'Wall ' + w.id.replace('wall-', ''), [dim(w.id, 'length', w.width, w.curved ? null : lengthOf(w)),
        dim(w.id, 'height', w.height, cl && w.heightPm ? { by: 'lidar', pm: w.heightPm, scan: w.scanHeight, shared: true } : null)],
        { unsure: w.confidence === 'low', detail: capital(wallSide(room, w)) + ' side of the plan' + (w.curved ? ' · curved, drawn straight' : '') });
    }));

    var abs = offs.map(Math.abs), backed = tally.lidar + tally.agrees;
    var accuracy = { checked: offs.length, lidar: tally.lidar, agrees: tally.agrees, differs: tally.differs, rough: tally.scan, photos: inPhotos };
    if (offs.length) { accuracy.typical = r3(median(abs)); accuracy.worst = r3(Math.max.apply(null, abs)); }
    if (gaps.length) { accuracy.scannerTypical = r3(median(gaps)); accuracy.scannerWorst = r3(Math.max.apply(null, gaps)); }
    function message(cm, least) {
      var said = [];
      if (offs.length === 1) said.push('One size checked with a tape: the app was ' + cm(abs[0]) + ' off.');
      else if (offs.length) said.push(offs.length + ' sizes checked with a tape: the app was typically ' + cm(accuracy.typical) + ' off, ' + cm(accuracy.worst) + ' at worst.');
      if (backed) said.push((backed === 1 ? 'One size is' : backed + ' sizes are') + (!inPhotos ? ' backed by the LiDAR points and carry' + (backed === 1 ? 's' : '') + ' a ±.'
        : inPhotos === backed ? ' measured in the photos and carry' + (backed === 1 ? 's' : '') + ' a ±.' : ' backed by the LiDAR points or measured in the photos, and carry a ±.'));
      if (gaps.length >= 3) said.push('Where ' + (inPhotos ? 'they' : 'those points') + ' could check the scanner\'s own figures, the scanner was ' +
        (cm(accuracy.scannerWorst) === least ? least + ' off every time.' : cm(accuracy.scannerTypical) + ' off typically and ' + cm(accuracy.scannerWorst) + ' at worst.'));
      if (!offs.length && !backed) said.push('Straight from the scan, not yet checked. Expect ' + (cm(0.03) === '3 cm' ? 'a few centimetres' : 'an inch or two') + ' either way, and measure by hand before buying or cutting anything.');
      else if (tally.scan + tally.differs) said.push('The rest are the scanner\'s estimates: measure by hand before buying or cutting anything.');
      return said.join(' ');
    }
    accuracy.message = message(function (m) { return m < 0.01 ? 'under 1 cm' : cm(m); }, 'under 1 cm');
    accuracy.messageFt = message(function (m) { return m < 0.0064 ? 'under ½"' : feet(m, true); }, 'under ½"');
    return { groups: groups, accuracy: accuracy };
  }
  function cm(m) { return r1(m * 100) + ' cm'; }
  // How one size is known, in a few plain words, in metres or in feet and inches.
  function sizeNote(d, units) {
    function len(m) { return units === 'ft' ? feet(m, true) : fmt(m) + ' m'; }
    var pm = d.pm == null ? '' : units === 'ft' ? shownPm(d.pm, 'ft') : '±' + cm(d.pm), same = d.off != null && Math.abs(d.off) < 0.005;
    return d.sure === 'tape' ? 'by tape' + (same ? ', and the app agreed' : ', the app said ' + len(d.m + d.off))
      : d.sure === 'lidar' ? pm + (d.shared ? ', the ceiling\'s height' : d.by === 'photos' ? ', measured in the photos' : ', measured from the LiDAR points' + (d.wall ? ', up to the wall behind it' : '')) +
          (d.range ? ' (' + (units === 'ft' ? feet(d.range[0], true) + ' to ' + feet(d.range[1], true) : fmt(d.range[0]) + ' to ' + fmt(d.range[1]) + ' m') + ')' : '')
      : d.sure === 'agrees' ? pm + ', the LiDAR points agree'
      : d.sure === 'differs' ? 'the LiDAR points say ' + len(d.lidar) + ': measure this one by hand'
      : d.sure === 'design' ? 'set in this design' : 'the scanner\'s estimate';
  }
  function measuresText(room, tape) {
    var m = measures(room, tape), out = [room.name + ': sizes', '', m.accuracy.message];
    m.groups.forEach(function (g) {
      out.push('', g.title.toUpperCase());
      g.rows.forEach(function (r) {
        out.push(r.name + ': ' + r.metres + ' (' + r.feet + '), ' + r.means + (r.area ? ', ' + fmt(r.area) + ' m²' : '') +
          (r.unsure ? ', scanner was unsure' : '') + (r.known ? '; ' + r.known : ''));
      });
    });
    return out.join('\n') + '\n';
  }
  // What the phone calls.
  function measuresPackage(roomJson, tapeJson) {
    var room = typeof roomJson === 'string' ? JSON.parse(roomJson) : roomJson, tape = tapeJson ? JSON.parse(tapeJson) : {};
    var m = measures(room, tape); m.text = measuresText(room, tape);
    m.groups.forEach(function (g) { g.rows.forEach(function (r) { r.dims.forEach(function (d) {
      var fine = d.sure !== 'scan' && d.sure !== 'differs';
      d.shown = fmt(d.m) + ' m'; d.shownFt = feet(d.m, fine);
      if (d.pm != null) { d.pmShown = shownPm(d.pm, 'm'); d.pmShownFt = shownPm(d.pm, 'ft'); }
    }); }); });
    return JSON.stringify(m);
  }

  // ---------- sizes typed in from a tape ----------

  var EIGHTHS = ['', '⅛', '¼', '⅜', '½', '⅝', '¾', '⅞'];
  // What a person types while reading a tape, as metres; null when it is not a size.
  //   units 'm':  centimetres ("208", "207.5", "207,5"), or metres or millimetres when it
  //               says so ("2.08 m", "2075 mm")
  //   units 'ft': inches ("81.5", "81⅞", "81 7/8"), or feet and inches when it has a feet
  //               mark ("6' 9⅞", "6'9 7/8\"", "6 ft 9.5 in", "12'")
  function tapeParse(text, units) {
    // A number pad set to another script types its own digits and decimal mark: the same size.
    var s = String(text == null ? '' : text).replace(/[\u0660-\u0669\u06f0-\u06f9\u0966-\u096f\u09e6-\u09ef\uff10-\uff19]/g, function (d) {
      var c = d.charCodeAt(0);
      return String(c - (c >= 0xff10 ? 0xff10 : c >= 0x09e6 ? 0x09e6 : c >= 0x0966 ? 0x0966 : c >= 0x06f0 ? 0x06f0 : 0x0660));
    }).toLowerCase().replace(/[,\u066b]/g, '.').replace(/\s+/g, ' ').trim(), m, v;
    if (!s) return null;
    if (units !== 'ft') {
      m = /^(\d+(?:\.\d*)?|\.\d+) ?(cm|mm|m)?$/.exec(s);
      if (!m) return null;
      v = parseFloat(m[1]) * (m[2] === 'm' ? 1 : m[2] === 'mm' ? 0.001 : 0.01);
      return v > 0 ? r4(v) : null;
    }
    s = s.replace(/[′’‘`]/g, "'").replace(/ ?(feet|foot|ft)\.? ?/g, "' ").replace(/[″”“"]| ?(inches|inch|in)\.?$/g, '').trim();
    var feetPart = null, rest = s, at = s.indexOf("'");
    if (at >= 0) {
      if (s.indexOf("'", at + 1) >= 0 || !/^\d+$/.test(s.slice(0, at).trim())) return null;
      feetPart = parseFloat(s.slice(0, at)); rest = s.slice(at + 1).trim();
    }
    // The inches: a fraction, or a number with a fraction after it. A written-out fraction
    // needs a gap before it, or "11/16" could be read as 1 and 1/16.
    var inches = 0;
    if (rest) {
      var whole = null, glyph = null, top = null, bottom = null;
      if ((m = /^(\d+)\/(\d+)$/.exec(rest))) { top = +m[1]; bottom = +m[2]; }
      else if ((m = /^([⅛¼⅜½⅝¾⅞])$/.exec(rest))) glyph = m[1];
      else if ((m = /^(\d+(?:\.\d*)?|\.\d+)(?:[ -]?([⅛¼⅜½⅝¾⅞])|[ -](\d+)\/(\d+))?$/.exec(rest))) {
        whole = m[1]; glyph = m[2] || null;
        if (m[3] != null) { top = +m[3]; bottom = +m[4]; }
      } else return null;
      // "9.5 1/2" is a slip, and so is a fraction that is not less than one.
      if (whole != null && whole.indexOf('.') >= 0 && (glyph || top != null)) return null;
      if (top != null && !(bottom > 0 && top < bottom)) return null;
      inches = (whole != null ? parseFloat(whole) : 0) + (glyph ? EIGHTHS.indexOf(glyph) / 8 : 0) + (top != null ? top / bottom : 0);
      if (feetPart != null && inches >= 12) return null;        // 6' 13 is a slip of the finger, not a size
    } else if (feetPart == null) return null;
    v = ((feetPart || 0) * 12 + inches) * 0.0254;
    return v > 0 ? r4(v) : null;
  }
  // The same size as it would be typed: centimetres to the millimetre ("208", "207.5"), or
  // feet and inches to the sixteenth, the way a tape is marked ("6' 9⅞", "9 11/16", "12'").
  function tapeText(m, units) {
    if (!isNum(m) || !(m > 0)) return '';
    if (units !== 'ft') return String(r1(m * 100));
    var n = Math.round(m / 0.0254 * 16), ft = Math.floor(n / 192), whole = Math.floor((n - ft * 192) / 16), part = n % 16;
    var frac = !part ? '' : part % 2 ? (whole ? ' ' : '') + part + '/16' : EIGHTHS[part / 2];
    var inch = whole || !part ? (whole || !ft ? String(whole) : '') + frac : frac;
    return (ft ? ft + "'" + (inch ? ' ' : '') : '') + inch;
  }
  // A typed size that is less than half or more than twice what the app measured is more
  // often a slip (metres for centimetres, the wrong row) than a discovery, so it is asked about.
  function tapeDoubt(m, app) { return isNum(m) && isNum(app) && app > 0 && (m < app / 2 || m > app * 2); }

  // The day a scan was made, where it was made: 2026-12-25. A time that carries its own offset
  // (…T21:26:31-05:00) says it itself. Older scans have universal time (…Z), in which an
  // evening in America is already the next day; those are read in this device's own time.
  function dayOf(iso) {
    var s = String(iso), t = new Date(s);
    if (!/Z$/.test(s) || isNaN(t.getTime())) return s.slice(0, 10);
    return t.getFullYear() + '-' + ('0' + (t.getMonth() + 1)).slice(-2) + '-' + ('0' + t.getDate()).slice(-2);
  }

  // ---------- what things are called ----------

  function thingWord(o) { return o.label || o.kind; }
  function openingWord(o) { return o.kind === 'opening' ? 'open doorway' : o.kind; }
  // Where several are called the same, each gets a number: the one in its id, so it matches the plan.
  function numbered(items, wordOf) {
    var all = {};
    items.forEach(function (o) { var k = wordOf(o); all[k] = (all[k] || 0) + 1; });
    return function (o) { var k = wordOf(o); return k + (all[k] > 1 ? ' ' + o.id.split('-').pop() : ''); };
  }
  // A thing's name on a screen: "Sofa", "Dining chair 2".
  function namer(room) { var name = numbered(room.objects, thingWord); return function (o) { return capital(name(o)); }; }
  // An id, said the way a person would in the middle of a sentence: "the sofa", "dining chair 2",
  // "wall 7". Null for an id the room does not have.
  function speaker(room) {
    var thing = null, open = null;
    return function (id) {
      if (id === 'floor') return 'the floor';
      var o = find(room, id), name;
      if (!o) return null;
      if (room.objects.indexOf(o) >= 0) name = (thing = thing || numbered(room.objects, thingWord))(o);
      else if (room.openings.indexOf(o) >= 0) name = (open = open || numbered(room.openings, openingWord))(o);
      else name = String(id).replace(/-/g, ' ');
      return /\d$/.test(name) ? name : 'the ' + name;
    };
  }
  // The same sentence with its lengths in metres and in feet. `make` is given a function that
  // letters a length.
  function sayBoth(into, make) {
    into.say = capital(make(function (m) { return fmt(m) + ' m'; }));
    into.sayFt = capital(make(function (m) { return feet(m, true); }));
    return into;
  }

  // ---------- warnings ----------

  // Looks at the listed object ids (or every object) and reports what a person would
  // want to know before accepting a layout. Scans themselves often have a chair box that
  // overlaps its table, which is why edits are checked against only what they touched.
  // Each comes twice: `message` has the ids, for a model; `say` (`sayFt` in feet) is for a person.
  function check(room, ids) {
    var out = [], objs = room.objects, name = speaker(room);
    function warn(w, make) { out.push(sayBoth(w, make)); }
    var focus = ids ? objs.filter(function (o) { return ids.indexOf(o.id) >= 0; }) : objs;
    var seen = {};
    focus.forEach(function (o) {
      var fp = footprint(o), bottom = o.center[1] - o.size[1] / 2, top = o.center[1] + o.size[1] / 2;
      var inner = fp.map(function (c) {
        var dx = o.center[0] - c[0], dz = o.center[2] - c[1], l = Math.hypot(dx, dz) || 1, k = Math.min(0.06, l) / l;
        return [c[0] + dx * k, c[1] + dz * k];
      });
      if (room.floor.outline.length >= 3 && !inner.every(function (c) { return inPoly(c, room.floor.outline); }))
        warn({ id: o.id, type: 'outside', message: o.id + ' reaches outside the floor outline' }, function () { return name(o.id) + ' reaches outside the room'; });
      if (bottom < -0.05) warn({ id: o.id, type: 'below-floor', message: o.id + ' sits ' + fmt(-bottom) + ' m below the floor' }, function (len) { return name(o.id) + ' sits ' + len(-bottom) + ' below the floor'; });
      objs.forEach(function (p) {
        if (p === o || p.on === o.id || o.on === p.id || top < 0.04 || p.center[1] + p.size[1] / 2 < 0.04) return;
        var key = o.id < p.id ? o.id + '|' + p.id : p.id + '|' + o.id;
        if (seen[key]) return;
        var pb = p.center[1] - p.size[1] / 2, pt = p.center[1] + p.size[1] / 2;
        if (Math.min(top, pt) - Math.max(bottom, pb) <= 0.02) return;
        if (polysOverlap(fp, footprint(p), 0.03)) {
          seen[key] = 1;
          warn({ id: o.id, other: p.id, type: 'overlap', message: o.id + ' overlaps ' + p.id }, function () { return name(o.id) + ' overlaps ' + name(p.id); });
        }
      });
      room.openings.forEach(function (d) {
        var ob = d.center[1] - d.height / 2;
        if (d.kind === 'door' || d.kind === 'opening') {
          if (top > 0.04 && bottom < ob + d.height && polysOverlap(fp, rectCorners(d.center[0], d.center[2], d.width, 1.4, d.yaw), 0.03))
            warn({ id: o.id, other: d.id, type: 'blocks-door', message: o.id + ' stands in the way of ' + d.id + ' (less than 0.7 m clear)' },
              function (len) { return name(o.id) + ' stands in the way of ' + name(d.id) + ' (less than ' + len(0.7) + ' clear)'; });
        } else if (!/curtain|blind/.test(o.kind) && top > ob + 0.1 && polysOverlap(fp, rectCorners(d.center[0], d.center[2], d.width, 0.6, d.yaw), 0.03)) {
          warn({ id: o.id, other: d.id, type: 'covers-window', message: o.id + ' covers part of ' + d.id }, function () { return name(o.id) + ' covers part of ' + name(d.id); });
        }
      });
    });
    return out;
  }

  // ---------- edits ----------

  function clone(v) { return JSON.parse(JSON.stringify(v)); }
  function isNum(v) { return typeof v === 'number' && isFinite(v); }
  function pair(v) { return Array.isArray(v) && v.length === 2 && isNum(v[0]) && isNum(v[1]); }

  // edits: an array, or an object with an `edits` array. Returns a new room; the one
  // passed in is left alone. Every edit gets a line in `log` saying what happened: `message`
  // has the ids, for a model; `say` (`sayFt` in feet) is the same for a person.
  function applyEdits(room, edits) {
    var list = Array.isArray(edits) ? edits : (edits && edits.edits) || [];
    var out = clone(room), log = [], touched = {}, says = [], gone = {};
    function fail(e, why, say) { log.push({ ok: false, edit: e, message: why }); says.push(say || function () { return 'one change could not be read: ' + why; }); }
    function done(e, what, id, say) { log.push({ ok: true, edit: e, message: what }); says.push(say); if (id) touched[id] = 1; }
    list.forEach(function (e) {
      if (!e || typeof e !== 'object') return fail(e, 'not an edit');
      var op = e.op, o = e.id ? find(out, e.id) : null;
      var isObject = o && out.objects.indexOf(o) >= 0;
      if (op === 'add') {
        if (!Array.isArray(e.size) || e.size.length !== 3 || !e.size.every(function (v) { return isNum(v) && v > 0; }))
          return fail(e, 'add needs size [width, height, depth] in metres');
        if (!pair(e.at)) return fail(e, 'add needs at [x, z]');
        var kind = slug(e.kind || e.label), n = 1;
        while (find(out, kind + '-' + n)) n++;
        var elevation = isNum(e.elevation) ? e.elevation : 0;
        var item = {
          id: kind + '-' + n, kind: kind, label: e.label || e.kind || kind,
          size: e.size.map(r3), center: [r3(e.at[0]), r3(elevation + e.size[1] / 2), r3(e.at[1])],
          yaw: r1(normDeg(isNum(e.yaw) ? e.yaw : 0)), added: true
        };
        ['color', 'material', 'notes'].forEach(function (k) { if (e[k] != null) item[k] = String(e[k]); });
        if (e.like != null && room.objects.some(function (o) { return o.id === e.like; })) item.like = e.like;          // a copy: it looks as that one does
        out.objects.push(item);
        return done(e, 'added ' + item.id, item.id, function (name) { return 'added ' + name(item.id); });
      }
      if (!e.id) return fail(e, 'missing id');
      if (!o) return fail(e, 'nothing in the room is called ' + e.id, function () { return 'nothing in the room is called “' + e.id + '”'; });
      if (op === 'set') {
        var changed = [];
        ['color', 'material', 'label', 'notes'].forEach(function (k) {
          if (e[k] === null) { delete o[k]; changed.push(k); }
          else if (e[k] !== undefined) { o[k] = String(e[k]); changed.push(k); }
        });
        if (!changed.length) return fail(e, 'set needs color, material, label or notes');
        return done(e, 'set ' + changed.join(', ') + ' on ' + e.id, isObject ? e.id : null, function (name) {
          return 'changed the ' + listed(changed.map(function (k) { return { color: 'colour', label: 'name' }[k] || k; })) + ' of ' + name(e.id);
        });
      }
      if (!isObject) return fail(e, e.id + ' is part of the building; this version only moves furniture and objects', function (name) { return name(e.id) + ' is part of the building, and only furniture can be moved'; });
      if (op === 'move') {
        var was = o.center.slice(), lifted = isNum(e.elevation) ? e.elevation : null;
        if (pair(e.to)) { o.center[0] = r3(e.to[0]); o.center[2] = r3(e.to[1]); }
        else if (pair(e.by)) { o.center[0] = r3(o.center[0] + e.by[0]); o.center[2] = r3(o.center[2] + e.by[1]); }
        else if (!isNum(e.elevation)) return fail(e, 'move needs to [x, z] or by [dx, dz]');
        if (isNum(e.elevation)) o.center[1] = r3(e.elevation + o.size[1] / 2);
        var far = Math.hypot(o.center[0] - was[0], o.center[2] - was[2]);
        return done(e, 'moved ' + e.id + ' to (' + fmt(o.center[0]) + ', ' + fmt(o.center[2]) + ')', e.id, function (name, len) {
          var up = lifted === null ? '' : lifted < 0.005 ? 'on the floor' : len(lifted) + ' off the floor';
          return far < 0.005 ? (up ? 'put ' + name(e.id) + ' ' + up : 'left ' + name(e.id) + ' where it was') : 'moved ' + name(e.id) + ' ' + len(far) + (up ? ', ' + up : '');
        });
      }
      if (op === 'rotate') {
        var faced = o.yaw;
        if (isNum(e.yaw)) o.yaw = r1(normDeg(e.yaw));
        else if (isNum(e.by)) o.yaw = r1(normDeg(o.yaw + e.by));
        else return fail(e, 'rotate needs yaw or by, in degrees');
        var turn = Math.abs(((o.yaw - faced) % 360 + 540) % 360 - 180);
        return done(e, 'turned ' + e.id + ' to ' + o.yaw + ' degrees', e.id, function (name) { return 'turned ' + name(e.id) + ' by ' + Math.round(turn) + '°'; });
      }
      if (op === 'resize') {
        if (!Array.isArray(e.size) || e.size.length !== 3 || !e.size.every(function (v) { return isNum(v) && v > 0; }))
          return fail(e, 'resize needs size [width, height, depth] in metres');
        var bottom = o.center[1] - o.size[1] / 2;
        o.size = e.size.map(r3); o.resized = true; o.center[1] = r3(bottom + o.size[1] / 2); delete o.measured;
        var made = o.size;
        return done(e, 'resized ' + e.id, e.id, function (name, len) { return 'made ' + name(e.id) + ' ' + len(made[0]) + ' wide, ' + len(made[2]) + ' deep and ' + len(made[1]) + ' high'; });
      }
      if (op === 'remove') {
        out.objects = out.objects.filter(function (x) { return x !== o; });
        out.objects.forEach(function (x) { if (x.on === e.id) delete x.on; });
        delete touched[e.id]; gone[e.id] = 'the ' + thingWord(o);
        return done(e, 'removed ' + e.id, null, function (name) { return 'removed ' + name(e.id); });
      }
      fail(e, 'unknown op "' + op + '" (use add, move, rotate, resize, remove or set)');
    });
    // The names are the ones the changed room shows; what was removed keeps the one it had.
    var now = speaker(out), then = speaker(room);
    function name(id) { return now(id) || then(id) || gone[id] || id; }
    log.forEach(function (l, i) { sayBoth(l, function (len) { return says[i](name, len); }); });
    var ids = Object.keys(touched).filter(function (id) { return find(out, id); });
    return { room: out, log: log, warnings: ids.length ? check(out, ids) : [] };
  }

  // Finds an edit list inside whatever a model replied with: bare JSON, JSON in a code
  // fence, or JSON in the middle of prose.
  function parseEdits(text) {
    if (text && typeof text === 'object') return Array.isArray(text) ? { edits: text } : text;
    var s = String(text || ''), tries = [];
    var fence = /```(?:json)?\s*([\s\S]*?)```/g, m;
    while ((m = fence.exec(s))) tries.push(m[1]);
    tries.push(s);
    var a = s.indexOf('{'), z = s.lastIndexOf('}');
    if (a >= 0 && z > a) tries.push(s.slice(a, z + 1));
    a = s.indexOf('['); z = s.lastIndexOf(']');
    if (a >= 0 && z > a) tries.push(s.slice(a, z + 1));
    for (var i = 0; i < tries.length; i++) {
      try {
        var v = JSON.parse(tries[i]);
        if (Array.isArray(v)) return { edits: v };
        if (v && Array.isArray(v.edits)) return v;
      } catch (err) { /* try the next candidate */ }
    }
    return null;
  }

  // ---------- the brief: a room in words, for any language model ----------

  function table(head, rows) {
    var lines = ['| ' + head.join(' | ') + ' |', '|' + head.map(function () { return ' --- '; }).join('|') + '|'];
    rows.forEach(function (r) { lines.push('| ' + r.join(' | ') + ' |'); });
    return lines.join('\n');
  }
  function xz(p) { return '(' + fmt(p[0]) + ', ' + fmt(p[1]) + ')'; }

  var EDIT_GUIDE = [
    'To change the room, answer with one JSON object like the one below. The Roomprint app',
    'and viewer read it, carry out each edit and warn about overlaps, blocked doors and',
    'anything pushed outside the floor.',
    '',
    '```json',
    '{',
    '  "roomprintEdits": "0.1",',
    '  "name": "A short name for this design",',
    '  "notes": "One or two sentences on why",',
    '  "edits": [',
    '    { "op": "move",   "id": "sofa-1", "to": [2.40, 3.10] },',
    '    { "op": "rotate", "id": "sofa-1", "yaw": 90 },',
    '    { "op": "remove", "id": "chair-2" },',
    '    { "op": "resize", "id": "table-1", "size": [1.60, 0.75, 0.80] },',
    '    { "op": "add",    "kind": "desk", "label": "standing desk", "size": [1.40, 0.75, 0.70], "at": [0.90, 0.45], "yaw": 0, "color": "#c8a06a" },',
    '    { "op": "set",    "id": "wall-2", "color": "#dfe7dc", "material": "matte paint" }',
    '  ]',
    '}',
    '```',
    '',
    '- `to` and `at` are the centre of the thing on the plan, [x, z] in metres. `by` moves it by [dx, dz] instead.',
    '- `size` is [width, height, depth] in metres. At yaw 0 the width runs along x and the depth along z.',
    '- `yaw` is in degrees, counter-clockwise seen from above. `rotate` also takes `by`.',
    '- `elevation` (on `add` and `move`) is the height of the underside above the floor; it is 0 unless given.',
    '- The viewer draws real shapes for these kinds: sofa, armchair, chair, bar stool, bench, bed, crib, table, round table, coffee table, desk, nightstand, dresser, cabinet, sideboard, shelves, bookcase, wardrobe, tv, floor lamp, table lamp, pendant lamp, plant, christmas tree, rug, round rug, picture, mirror, curtain, fridge, oven, stove, washer. Other kinds are drawn as a plain box.',
    '- A rug is 0.01 high. Pictures, mirrors, wall shelves and pendant lamps need an `elevation`. Something standing on a table needs the height of the table as its `elevation`.',
    '- `material` on the floor may be wood or tile, and is drawn that way.',
    '- `set` works on anything, including walls and `floor`, and takes `color`, `material`, `label` and `notes`.',
    '- Walls, doors and windows cannot be moved in this version. Say so in `notes` if a design needs it.',
    '- Use only ids from the tables above. New things get their id from `kind` (desk-1, lamp-1 ...).'
  ].join('\n');

  function brief(room, opts) {
    opts = opts || {};
    var s = summary(room), L = [];
    L.push('# ' + room.name);
    L.push('');
    var src = room.source || {};
    L.push('A measured description of a real room, made with ' + (src.method || 'a phone scan') +
      (src.device ? ' on ' + src.device : '') + (room.capturedAt ? ', ' + dayOf(room.capturedAt) : '') +
      '. File format: roomprint ' + room.version + '.' + (opts.design ? ' This is the design called "' + opts.design + '", not the room as scanned.' : ''));
    L.push('');
    L.push('## How to read the numbers');
    L.push('');
    L.push('- Every length is in metres.');
    L.push('- Positions are on a floor plan seen from above: **x** runs to the right, **z** runs down the page. (0, 0) is the top-left corner of the room\'s bounding box.');
    L.push('- Heights are measured up from the floor.');
    L.push('- **yaw** is the turn of a thing in degrees, counter-clockwise seen from above. At yaw 0 its width runs along x and its depth along z.');
    L.push('- Furniture is recorded as boxes. At yaw 0 the front of a thing (the side you sit down from, or open) faces +z, down the plan; at yaw 90 it faces +x, right; at 180 up the plan; at -90 left.');
    L.push('');
    L.push('## Summary');
    L.push('');
    L.push('- Floor area: ' + fmt(s.floorArea) + ' m² (outline from: ' + room.floor.outlineSource + ')');
    L.push('- Bounding box: ' + fmt(s.width) + ' m wide (x) by ' + fmt(s.depth) + ' m deep (z)');
    var cl = room.ceiling;
    if (cl) L.push('- Ceiling height: ' + fmt(cl.height) + ' m above the floor, measured from the depth points in ' + cl.places + ' places' + (cl.high - cl.low >= 0.02 ? ', between ' + fmt(cl.low) + ' and ' + fmt(cl.high) + ' m' : '') + '.' +
      (cl.apart || []).map(function (q) { return ' In the ' + q.name.toLowerCase() + ' it is ' + fmt(q.height) + ' m.'; }).join('') +
      (cl.unseen ? ' No photo saw enough of the ceiling of the ' + listed(cl.unseen).toLowerCase() + ': the heights of the walls there are an estimate.' : '') + ' (The scanner\'s own single figure was ' + fmt(cl.scan) + ' m.)');
    else if (s.ceilingHeight != null) L.push('- Ceiling height: ' + fmt(s.ceilingHeight) + ' m (the middle value of the wall heights)');
    function count(n, one, many) { return n + ' ' + (n === 1 ? one : many); }
    L.push('- ' + count(s.walls, 'wall', 'walls') + ', ' + count(s.doors, 'door', 'doors') + ', ' + count(s.windows, 'window', 'windows') + ', ' +
      count(s.openings, 'open doorway', 'open doorways') + ', ' + count(s.objects, 'object', 'objects'));
    L.push('- Floor outline, corner by corner: ' + room.floor.outline.map(xz).join(' → '));
    if (room.floor.color || room.floor.material) L.push('- Floor finish: ' + [room.floor.material, room.floor.color].filter(Boolean).join(', '));
    if (room.sections && room.sections.length)
      L.push('- The scanner labelled this space: ' + room.sections.map(function (c) { return c.label + ' around ' + xz(c.center); }).join('; '));
    if (room.otherStoreys) L.push('- The scan went over more than one storey. This is the one with the most walls; ' + (room.otherStoreys === 1 ? 'the other is' : 'the others are') + ' left out.');
    L.push('');

    L.push('## Walls');
    L.push('');
    L.push(table(['id', 'side of plan', 'from (x, z)', 'to (x, z)', 'length', 'height', 'has', 'finish'],
      room.walls.map(function (w) {
        var e = wallEnds(w);
        var has = room.openings.filter(function (o) { return o.wall === w.id; }).map(function (o) { return o.id; });
        return [w.id + (w.curved ? ' (curved; drawn straight)' : ''), wallSide(room, w), xz(e[0]), xz(e[1]), fmt(w.width), fmt(w.height), has.join(', ') || '–',
          [w.material, w.color].filter(Boolean).join(', ') || '–'];
      })));
    L.push('');

    if (room.openings.length) {
      L.push('## Doors, windows and open doorways');
      L.push('');
      L.push(table(['id', 'in wall', 'width × height', 'centre (x, z)', 'bottom edge above floor', 'from the wall\'s "from" end', 'note'],
        room.openings.map(function (o) {
          var w = o.wall ? find(room, o.wall) : null, along = '–';
          if (w) { var e = wallEnds(w); along = fmt(Math.hypot(o.center[0] - e[0][0], o.center[2] - e[0][1])) + ' to its centre'; }
          var note = [].concat(o.kind === 'door' ? (o.isOpen ? 'was open during the scan' : 'was closed during the scan') : [], measuredNotes(o)).join('; ');
          return [o.id, o.wall || '–', fmt(o.width) + ' × ' + fmt(o.height), xz([o.center[0], o.center[2]]),
            fmt(Math.max(0, o.center[1] - o.height / 2)), along, note || '–'];
        })));
      L.push('');
    }

    L.push('## Furniture and fixtures');
    L.push('');
    if (!room.objects.length) L.push('None recorded.');
    else L.push(table(['id', 'what', 'width × depth × height', 'centre (x, z)', 'yaw', 'underside above floor', 'nearest wall', 'notes'],
      room.objects.map(function (o) {
        var nw = nearestWall(room, o), near = '–';
        if (nw) near = nw.gap < 0.15 ? 'against ' + nw.id : fmt(nw.gap) + ' from ' + nw.id;
        var notes = [];
        if (o.added) notes.push('added in this design');
        if (o.on) notes.push('on ' + o.on);
        if (o.material) notes.push(o.material);
        if (o.color) notes.push(o.color);
        if (o.notes) notes.push(o.notes);
        if (o.confidence === 'low') notes.push('scanner was unsure');
        notes = notes.concat(measuredNotes(o));
        return [o.id, o.label || o.kind, fmt(o.size[0]) + ' × ' + fmt(o.size[2]) + ' × ' + fmt(o.size[1]),
          xz([o.center[0], o.center[2]]), String(o.yaw) + '°', fmt(Math.max(0, o.center[1] - o.size[1] / 2)), near, notes.join('; ') || '–'];
      })));
    L.push('');

    var photos = opts.photos || room.photos;
    if (photos.length) {
      L.push('## Photos');
      L.push('');
      L.push('Taken by the phone during the scan. Colours, materials, rugs, pictures, plants and small things appear only here, not in the tables.');
      L.push('');
      L.push(table(['file', 'taken from (x, z)', 'camera height', 'looking', 'shows'], photos.map(function (p) {
        return [String(p.file).split('/').pop(), xz([p.position[0], p.position[2]]), fmt(p.position[1]),
          p.looking + ' (' + p.lookingDeg + '°' + (Math.abs(p.pitchDeg) >= 15 ? ', tilted ' + (p.pitchDeg > 0 ? 'up ' : 'down ') + Math.abs(p.pitchDeg) + '°' : '') + ')',
          p.sees.join(', ') || '–'];
      })));
      L.push('');
      L.push('"Looking" angles: 0° is toward the right of the plan, 90° toward the top. "Shows" is worked out from the camera position and may miss things that are hidden behind furniture.');
      L.push('');
    }

    L.push('## How sure the numbers are');
    L.push('');
    var ms = measures(room, opts.tape), ac = ms.accuracy, byHand = [];
    ms.groups.forEach(function (g) { g.rows.forEach(function (r) { r.dims.forEach(function (d) {
      if (d.sure === 'tape') byHand.push(r.id + ' ' + d.key + ' ' + fmt(d.m) + ' m');
    }); }); });
    if (byHand.length) L.push('- Measured by hand with a tape, and to be used in place of the tables: ' + byHand.join('; ') + '.');
    if (ac.lidar > ac.photos) L.push('- The ceiling height and every size marked "measured ±" were taken again from the phone\'s depth points: heights against the floor seen in the same photos, widths and depths from where the top of the thing ends. The ± is how far those readings scattered.');
    if (ac.photos) L.push('- Sizes marked "measured ± in the photos" were taken from the photos, which are finer than the depth points: doors, windows and open doorways from jamb to jamb at the face of the wall and from the floor (or the sill) to the head, appliances across their front. The ± is meant to hold the true size 95 times in 100.');
    if (ac.scannerTypical != null && ac.lidar + ac.agrees >= 3) L.push('- Everything else is the scanner\'s own estimate. Where the depth points' + (ac.photos ? ' or the photos' : '') + ' could check it in this scan, it was ' + cm(ac.scannerTypical) + ' off typically and ' + cm(ac.scannerWorst) + ' at worst.');
    else L.push('- Sizes and positions are the scanner\'s own estimates from the phone\'s depth sensor: usually right to a few centimetres, not to the millimetre.');
    L.push('- Measure by hand before buying anything that has to fit exactly.');
    L.push('');
    L.push('## What this scan does not know');
    L.push('');
    L.push('- Only walls, doors, windows and the furniture types the scanner recognises are listed. Rugs, lamps, plants, pictures, curtains and clutter are not in the tables.');
    L.push('- Each object is a box around the real thing, so an L-shaped sofa or a round table takes up less floor than its box.');
    L.push('- Wall thickness, sockets, radiators, pipes and anything inside cupboards are unknown.');
    L.push('');
    if (opts.edits !== false) {
      L.push('## Proposing changes');
      L.push('');
      L.push(EDIT_GUIDE);
      L.push('');
    }
    if (opts.embed) {
      L.push('## The same room as data');
      L.push('');
      L.push('```json');
      L.push(JSON.stringify(slim(room)));
      L.push('```');
      L.push('');
    }
    return L.join('\n');
  }
  // What was measured again of an opening or a thing, for the tables.
  function measuredNotes(o) {
    return ['width', 'depth', 'height'].filter(function (k) { return ((o.measured || {})[k] || {}).pm; }).map(function (k) {
      return k + ' measured ±' + cm(o.measured[k].pm) + (o.measured[k].by === 'photos' ? ' in the photos' : '');
    });
  }
  // The room without the bulky camera matrices, for pasting into a chat.
  function slim(room) {
    var c = clone(room);
    delete c.scanToRoom; delete c.sensors; delete c.lidar;
    c.photos = c.photos.map(function (p) {
      return { id: p.id, file: p.file, position: p.position, lookingDeg: p.lookingDeg, pitchDeg: p.pitchDeg, sees: p.sees };
    });
    c.walls.concat(c.openings, c.objects).forEach(function (e) { delete e.scanId; delete e.edgesSeen; delete e.scanHeight; delete e.heightPm; });
    return c;
  }

  // ---------- the floor plan ----------

  var FILL = {
    sofa: '#9db8d6', armchair: '#9db8d6', bed: '#bdb0dc', table: '#dcbf96', chair: '#e6d6b0', storage: '#abc9a4',
    tv: '#6b7280', fridge: '#cfd4da', stove: '#cfd4da', oven: '#cfd4da', dishwasher: '#cfd4da',
    washer: '#cfd4da', sink: '#a6d5d8', toilet: '#a6d5d8', bathtub: '#a6d5d8',
    fireplace: '#d8a48f', stairs: '#d0cbc2'
  };
  function fillFor(o) { return o.color || FILL[o.kind] || '#d9d2e9'; }
  // The lines a door, a window or an open doorway is drawn with. `n` points into the plan.
  // What is measured of a wall is its face, the side the room is on. How thick it is nobody
  // measured, so it is drawn with a usual thickness, and behind its face: the room keeps its
  // size on the plan, and what stands against a wall touches it.
  var WALL = 0.11;

  // Which way a wall's thickness goes, as a direction on the floor: away from the floor it
  // stands at. With floor on both sides it goes behind the wall's front, for that is the side
  // the scanner saw it from.
  function wallOut(room, w) {
    var a = w.yaw * RAD, nx = Math.sin(a), nz = Math.cos(a), e = wallEnds(w), front = 0, behind = 0, sign = -1;
    for (var i = 1; i < 10; i++) {
      var x = e[0][0] + (e[1][0] - e[0][0]) * i / 10, z = e[0][1] + (e[1][1] - e[0][1]) * i / 10;
      if (inPoly([x + nx * 0.15, z + nz * 0.15], room.floor.outline)) front++;
      if (inPoly([x - nx * 0.15, z - nz * 0.15], room.floor.outline)) behind++;
    }
    if (Math.abs(front - behind) > 3) sign = front > behind ? -1 : 1;
    else if (!front && !behind) {
      var b = bounds(room);
      sign = (w.center[0] - (b.minX + b.maxX) / 2) * nx + (w.center[2] - (b.minZ + b.maxZ) / 2) * nz >= 0 ? 1 : -1;
    }
    return [nx * sign, nz * sign];
  }
  // A wall as it is drawn: the two ends of its face, then its back, the other way round. Where
  // it meets another wall its back runs on, or stops short, until it meets the other's back.
  function wallBand(room, w) {
    var e = wallEnds(w), n = wallOut(room, w), l = Math.hypot(e[1][0] - e[0][0], e[1][1] - e[0][1]) || 1, u = [(e[1][0] - e[0][0]) / l, (e[1][1] - e[0][1]) / l];
    var back = e.map(function (p) {
      var at = [p[0] + n[0] * WALL, p[1] + n[1] * WALL], best = null, straight = false;
      room.walls.forEach(function (q) {
        if (q.id === w.id) return;
        var f = wallEnds(q), d = Math.min(Math.hypot(f[0][0] - p[0], f[0][1] - p[1]), Math.hypot(f[1][0] - p[0], f[1][1] - p[1]));
        if (d > 0.15) return;
        var k = Math.hypot(f[1][0] - f[0][0], f[1][1] - f[0][1]) || 1, v = [(f[1][0] - f[0][0]) / k, (f[1][1] - f[0][1]) / k], m = wallOut(room, q), across = u[0] * v[1] - u[1] * v[0];
        if (Math.abs(across) < 0.3) { if (m[0] * n[0] + m[1] * n[1] > 0) straight = true; return; }          // it goes on in the same line
        var t = ((f[0][0] + m[0] * WALL - at[0]) * v[1] - (f[0][1] + m[1] * WALL - at[1]) * v[0]) / across;
        var x = [at[0] + u[0] * t, at[1] + u[1] * t];
        // Not out over the floor of the room behind, where a corner of another room meets this one.
        if (inPoly([(p[0] + at[0] + x[0]) / 3, (p[1] + at[1] + x[1]) / 3], room.floor.outline)) return;
        if (Math.abs(t) < 3 * WALL && (!best || d < best.d)) best = { d: d, at: x };
      });
      return best && !straight ? best.at : at;
    });
    return [e[0], e[1], back[1], back[0]];
  }

  // A door, window or open doorway as it is drawn: `line` is its width on the wall's face, `mid`
  // the same in the middle of the wall, `gap` what is cut out of the wall, `n` the way into the room.
  function openingShape(o, room) {
    var a = o.yaw * RAD, ux = Math.cos(a), uz = -Math.sin(a), nx = Math.sin(a), nz = Math.cos(a), wall = room.walls.filter(function (w) { return w.id === o.wall; })[0];
    var bb = bounds(room), away = wall ? wallOut(room, wall) : [o.center[0] - (bb.minX + bb.maxX) / 2, o.center[2] - (bb.minZ + bb.maxZ) / 2];
    if (away[0] * nx + away[1] * nz > 0) { nx = -nx; nz = -nz; }
    var c = [o.center[0], o.center[2]], h = o.width / 2, k = WALL / 2, line = [[c[0] - ux * h, c[1] - uz * h], [c[0] + ux * h, c[1] + uz * h]];
    var sh = { c: c, n: [nx, nz], gap: rectCorners(c[0] - nx * k, c[1] - nz * k, o.width, WALL * 1.25, o.yaw), line: line, mid: line.map(function (p) { return [p[0] - nx * k, p[1] - nz * k]; }) };
    if (o.kind === 'door') {
      var hinge = sh.line[0], arc = [];
      for (var k = 0; k <= 12; k++) {
        var t = k / 12 * Math.PI / 2;
        arc.push([hinge[0] + (ux * Math.cos(t) + nx * Math.sin(t)) * o.width, hinge[1] + (uz * Math.cos(t) + nz * Math.sin(t)) * o.width]);
      }
      sh.arc = arc; sh.leaf = [hinge, [hinge[0] + nx * o.width, hinge[1] + nz * o.width]];
    }
    return sh;
  }

  // ---------- what a thing is drawn as ----------

  // Which shape for which words, in 3D (roomprint-shapes.js) and on the plan (`symbol`). The
  // first match wins, so the narrow ones come first.
  var SHAPES = [
    [/christmas|xmas/, 'xmas'], [/round (area )?rug|round carpet/, 'roundrug'], [/\brug\b|carpet|runner|doormat|\bmat\b/, 'rug'],
    [/curtain|drape|blind/, 'curtain'], [/mirror/, 'mirror'], [/picture|painting|poster|artwork|wall art|\bart\b|photo|frame/, 'picture'],
    [/pendant|chandelier|ceiling l/, 'pendant'], [/table lamp|desk lamp|bedside lamp/, 'tablelamp'], [/lamp|floor light/, 'floorlamp'],
    [/plant|\btree\b|fern|monstera|ficus|palm/, 'plant'], [/nightstand|bedside|dresser|drawer/, 'drawers'],
    [/(bar|counter) ?(stool|chair)/, 'stool'], [/swivel|office chair|desk chair/, 'swivel'], [/armchair|sofa|couch|loveseat|recliner|sectional/, 'sofa'], [/bench|ottoman|pouf/, 'bench'],
    [/stool/, 'roundstool'], [/chair/, 'chair'], [/crib|\bcot\b/, 'crib'], [/bathtub/, 'bathtub'], [/\bbed\b|daybed/, 'bed'],
    [/round[a-z ]*table|pedestal/, 'roundtable'], [/desk/, 'desk'], [/table/, 'table'],
    [/shelf|shelv|bookcase|cubb|(shoe|storage) rack/, 'shelves'], [/fridge|refrigerator/, 'fridge'], [/dishwasher/, 'dishwasher'], [/washer|dryer|washing/, 'washer'],
    [/stove|hob|cooktop/, 'stove'], [/oven|range/, 'oven'], [/sink|basin/, 'sink'], [/toilet/, 'toilet'], [/fireplace/, 'fireplace'], [/stairs|staircase/, 'stairs'],
    [/\btv\b|television|monitor|screen/, 'tv'], [/storage|cabinet|sideboard|wardrobe|closet|cupboard|console|credenza|buffet|island|stand/, 'cabinet']
  ];
  function wordsOf(o) { return (String(o.label || '') + ' ' + String(o.kind || '')).toLowerCase(); }
  function shapeName(o) {
    // The label is the closer description, so it gets the first say.
    var says = [String(o.label || '').toLowerCase(), wordsOf(o)];
    for (var i = 0; i < 2; i++) {
      var text = says[i].replace(/[-_]/g, ' ');
      for (var k = 0; text && k < SHAPES.length; k++) if (SHAPES[k][0].test(text)) return SHAPES[k][1];
    }
    return 'plain';
  }

  // A thing as it is drawn on a plan: the way a draughtsman would, seen from above, at its
  // measured size. Everything is in metres from the thing's own middle: x across its width,
  // z toward its front. A list of strokes, the lowest first:
  //   { s: 'box', p: [x0, z0, x1, z1], r }      with round corners
  //   { s: 'oval', p: [x0, z0, x1, z1] }
  //   { s: 'line', p: [x, z, x, z ...] }
  //   { s: 'area', p: [x, z, x, z ...] }        closed
  // `f` is what it is filled with: 'base' the thing's colour, 'light' and 'deep' a shade lighter
  // or darker, 'dark' for screens and hobs; without it nothing. `thin` is a fine line, `bare`
  // none at all, and `dash` marks what hangs overhead.
  function symbol(o) {
    var w = o.size[0], h = o.size[1], d = o.size[2], base = o.center ? o.center[1] - h / 2 : 0, out = [], name = shapeName(o), i, k;
    var X = w / 2, Z = d / 2, small = Math.min(w, d);
    if (small < 0.15 && !/^(tv|picture|mirror|curtain|rug|shelves)$/.test(name)) name = 'plain';      // too thin to hold a drawing
    function put(s, p, f, more) { var q = { s: s, p: p.map(r3) }; if (f) q.f = f; Object.keys(more || {}).forEach(function (key) { q[key] = key === 'r' ? r3(more[key]) : more[key]; }); out.push(q); }
    function box(x0, z0, x1, z1, r, f, more) { put('box', [x0, z0, x1, z1], f, Object.assign({ r: Math.max(0, Math.min(r, (x1 - x0) / 2, (z1 - z0) / 2)) }, more)); }
    function oval(x, z, rx, rz, f, more) { put('oval', [x - rx, z - rz, x + rx, z + rz], f, more); }
    function line(p, more) { put('line', p, null, Object.assign({ thin: true }, more)); }
    // The doors or drawers of a carcass, seen from above: a fine line behind the front, and one between every two of them.
    function front(n) { var t = Math.min(0.03, d * 0.12); line([-X, Z - t, X, Z - t]); for (var j = 1; j < n; j++) line([-X + w * j / n, Z - t, -X + w * j / n, Z]); }

    // What hangs over people's heads is dashed and see-through: something else stands beneath it.
    if (base > 1.2 && !/pendant|lamp|picture|mirror|curtain|tv/.test(name)) { box(-X, -Z, X, Z, 0.01, null, { dash: true, thin: true }); line([-X, -Z, X, Z], { dash: true }); return out; }

    if (name === 'sofa') {
      var arm = Math.min(0.2, w * 0.14), back = Math.min(0.24, d * 0.28), inner = w - arm * 2, n = Math.max(1, Math.round(inner / 0.72)), cw = inner / n;
      box(-X, -Z, X, Z, 0.07, 'base');
      for (i = 0; i < n; i++) box(-inner / 2 + cw * i + 0.008, -Z + back, -inner / 2 + cw * (i + 1) - 0.008, Z - 0.015, 0.05, 'light', { thin: true });
      for (i = 0; i < n; i++) box(-inner / 2 + cw * i + 0.02, -Z + back * 0.42, -inner / 2 + cw * (i + 1) - 0.02, -Z + back + 0.07, 0.05, 'light', { thin: true });
    } else if (name === 'chair') {
      var sw = Math.min(w, 0.56) * 0.9 / 2;
      box(-sw, -Z + d * 0.1, sw, Z - d * 0.03, 0.05, 'base'); box(-sw * 0.96, -Z, sw * 0.96, -Z + Math.min(0.075, d * 0.16), 0.035, 'deep');
    } else if (name === 'swivel') {
      var sr = Math.min(w, d) * 0.4, a = [], b = [];
      for (k = 0; k <= 10; k++) { var t = Math.PI * (1.18 + 0.64 * k / 10); a.push(Math.cos(t) * sr * 1.16, Math.sin(t) * sr * 1.16); b.unshift(Math.cos(t) * sr * 0.94, Math.sin(t) * sr * 0.94); }
      [1, -1].forEach(function (s) { box(Math.min(s * X * 0.94, s * X * 0.8), -d * 0.2, Math.max(s * X * 0.94, s * X * 0.8), d * 0.2, 0.03, 'deep'); });
      box(-sr * 0.92, -sr * 0.86, sr * 0.92, sr * 0.92, sr * 0.45, 'base'); put('area', a.concat(b), 'deep');
    } else if (name === 'stool' || name === 'roundstool') {
      oval(0, 0, small / 2, small / 2, 'base'); oval(0, 0, small * 0.36, small * 0.36, 'light', { thin: true });
    } else if (name === 'bench') {
      box(-X, -Z, X, Z, 0.04, 'base'); box(-X + 0.035, -Z + 0.035, X - 0.035, Z - 0.035, 0.025, 'light', { thin: true });
    } else if (name === 'bed' || name === 'crib') {
      var two = w > 1.2 && name === 'bed', pw = two ? Math.min(0.68, w / 2 - 0.1) : Math.min(0.7, w * 0.72), fold = -Z + Math.min(0.62, d * 0.31);
      box(-X, -Z, X, Z, 0.05, 'light');
      box(-X, fold, X, Z, 0.05, 'base'); box(-X, fold, X, fold + Math.min(0.2, d * 0.1), 0.02, 'light', { thin: true });
      (two ? [-w / 4, w / 4] : [0]).forEach(function (x) { box(x - pw / 2, -Z + d * 0.045, x + pw / 2, -Z + d * 0.045 + Math.min(0.4, d * 0.2), 0.08, 'light', { thin: true }); });
    } else if (name === 'table') {
      box(-X, -Z, X, Z, 0.035, 'base'); if (small > 0.35) box(-X + 0.045, -Z + 0.045, X - 0.045, Z - 0.045, 0.02, null, { thin: true });
    } else if (name === 'roundtable') {
      oval(0, 0, X, Z, 'base'); oval(0, 0, X - 0.045, Z - 0.045, null, { thin: true });
    } else if (name === 'desk') {
      box(-X, -Z, X, Z, 0.02, 'base'); if (w > 0.9) line([X - 0.45, -Z, X - 0.45, Z]); if (w > 0.9) line([X - 0.3, Z - 0.03, X - 0.15, Z - 0.03]);
    } else if (name === 'cabinet' || name === 'drawers') {
      box(-X, -Z, X, Z, 0.008, 'base'); front(Math.max(1, Math.round(w / (name === 'drawers' ? 0.7 : 0.45))));
      // Tall ones, with nothing to see on top, are crossed the way a cupboard is on a plan.
      if (h > 1.5 && small > 0.2) line([-X, -Z, X, Z - Math.min(0.03, d * 0.12)]);
    } else if (name === 'shelves') {
      box(-X, -Z, X, Z, 0.008, 'base'); line([-X, -Z + 0.025, X, -Z + 0.025]);
      for (n = Math.max(1, Math.round(w / 0.4)), i = 1; i < n; i++) line([-X + w * i / n, -Z + 0.025, -X + w * i / n, Z]);
    } else if (name === 'tv') {
      box(-X, -Z, X, Z, 0.012, 'dark');
    } else if (name === 'fridge') {
      box(-X, -Z, X, Z, 0.025, 'base'); front(w > 0.8 ? 2 : 1); (w > 0.8 ? [-0.06, 0.06] : w > 0.4 ? [X - 0.1] : []).forEach(function (x) { line([x - 0.02, Z - 0.03 - 0.012, x + 0.02, Z - 0.03 - 0.012]); });
      line([-X, -Z, X, Z - Math.min(0.03, d * 0.12)]);
    } else if (name === 'stove' || (name === 'oven' && base + h < 1.15 && h > 0.6)) {
      box(-X, -Z, X, Z, 0.015, 'base');
      [[-1, -1, 0.2], [1, -1, 0.16], [-1, 1, 0.16], [1, 1, 0.2]].forEach(function (q) { var r = small * q[2] * 0.95; oval(q[0] * w * 0.24, q[1] * d * 0.22 - d * 0.02, r, r, 'light'); oval(q[0] * w * 0.24, q[1] * d * 0.22 - d * 0.02, r * 0.45, r * 0.45, null, { thin: true }); });
    } else if (name === 'oven' || name === 'dishwasher') {
      box(-X, -Z, X, Z, 0.015, 'base'); front(1); if (small > 0.3) box(-X + 0.07, -Z + 0.07, X - 0.07, Z - 0.09, 0.04, null, { thin: true });
    } else if (name === 'washer') {
      box(-X, -Z, X, Z, 0.025, 'base'); oval(0, 0, small * 0.34, small * 0.34, 'light'); oval(0, 0, small * 0.24, small * 0.24, null, { thin: true });
    } else if (name === 'sink') {
      var rim = Math.min(0.05, small * 0.12), tap = -Z + Math.min(0.07, d * 0.15), dot = Math.min(0.022, small * 0.06);
      box(-X, -Z, X, Z, 0.04, 'base'); box(-X + rim, tap + 0.025, X - rim, Z - rim, Math.min(0.09, small * 0.25), 'light'); oval(0, tap + (Z - tap) * 0.45, dot, dot, null, { thin: true });
      oval(0, tap - dot / 2, dot, dot, 'deep', { thin: true }); line([0, tap - dot / 2, 0, tap + Math.min(0.12, d * 0.25)], { thin: false });
    } else if (name === 'toilet') {
      box(-X * 0.95, -Z, X * 0.95, -Z + d * 0.26, 0.035, 'base'); oval(0, d * 0.11, X * 0.9, d * 0.385, 'base'); oval(0, d * 0.13, X * 0.62, d * 0.27, 'light', { thin: true });
    } else if (name === 'bathtub') {
      var long = w >= d; box(-X, -Z, X, Z, 0.06, 'base'); box(-X + 0.07, -Z + 0.07, X - 0.07, Z - 0.07, small * 0.27, 'light');
      if (small > 0.4) oval(long ? -X + 0.24 : 0, long ? 0 : -Z + 0.24, 0.025, 0.025, null, { thin: true });
    } else if (name === 'fireplace') {
      var o0 = w * 0.28; box(-X, -Z, X, Z, 0.008, 'base'); put('area', [-o0, Z, -o0 * 0.72, -Z + d * 0.3, o0 * 0.72, -Z + d * 0.3, o0, Z], 'deep');
    } else if (name === 'stairs') {
      var along = d >= w, L = along ? d : w, steps = Math.max(2, Math.round(L / 0.27)); box(-X, -Z, X, Z, 0, 'light');
      for (i = 1; i < steps; i++) { var at = -L / 2 + L * i / steps; line(along ? [-X, at, X, at] : [at, -Z, at, Z]); }
    } else if (name === 'rug') {
      box(-X, -Z, X, Z, 0.015, 'light', { thin: true }); var edge = Math.min(0.08, small * 0.07); box(-X + edge, -Z + edge, X - edge, Z - edge, 0.01, null, { thin: true });
    } else if (name === 'roundrug') {
      oval(0, 0, X, Z, 'light', { thin: true }); oval(0, 0, X * 0.88, Z * 0.88, null, { thin: true });
    } else if (/lamp|pendant/.test(name)) {
      var lr = small / 2, up = name === 'pendant'; oval(0, 0, lr, lr, up ? null : 'light', up ? { dash: true } : null); oval(0, 0, lr * 0.3, lr * 0.3, 'base', { thin: true });
      for (i = 0; i < 4; i++) { var q = i * Math.PI / 2 + Math.PI / 4; line([Math.cos(q) * lr * 0.45, Math.sin(q) * lr * 0.45, Math.cos(q) * lr * 0.85, Math.sin(q) * lr * 0.85]); }
    } else if (name === 'plant' || name === 'xmas') {
      var pr = small / 2, many = name === 'xmas' ? 12 : 9;
      if (name === 'xmas') { var star = []; for (i = 0; i < many * 2; i++) { var sa = i * Math.PI / many, sq = i % 2 ? pr * 0.74 : pr; star.push(Math.cos(sa) * sq, Math.sin(sa) * sq); } put('area', star, 'base'); for (i = 0; i < many; i++) { var ra = i * 2 * Math.PI / many; line([Math.cos(ra) * pr * 0.2, Math.sin(ra) * pr * 0.2, Math.cos(ra) * pr * 0.8, Math.sin(ra) * pr * 0.8]); } }
      else for (i = 0; i < many; i++) {
        // Leaves of two lengths round the pot, each one pointed at both ends.
        var la = i * 2 * Math.PI / many + 0.3, len = i % 2 ? pr * 0.82 : pr, wide = pr * 0.24, leaf = [];
        for (k = 0; k <= 12; k++) { var u = k / 6, side = k <= 6 ? 1 : -1, f = k <= 6 ? u : 2 - u, across = side * wide * Math.sin(Math.PI * Math.pow(f, 0.8)), out0 = pr * 0.08 + (len - pr * 0.08) * f; leaf.push(Math.cos(la) * out0 - Math.sin(la) * across, Math.sin(la) * out0 + Math.cos(la) * across); }
        put('area', leaf, i % 2 ? 'deep' : 'base', { thin: true });
      }
    } else if (name === 'curtain') {
      var wave = [], turns = Math.max(6, Math.round(w / 0.12)), deep = Math.max(Z, 0.02); for (i = 0; i <= turns * 4; i++) wave.push(-X + w * i / (turns * 4), Math.sin(i * Math.PI / 2) * deep * 0.8); line(wave, { thin: false });
    } else if (name === 'picture' || name === 'mirror') {
      box(-X, -Z, X, Z, 0.004, 'deep', { thin: true });
    } else {
      box(-X, -Z, X, Z, 0.03, 'base');
    }
    return out;
  }

  // About how wide words come out, in dots, set in the system's lettering of this size.
  function lettersWide(s, size, bold) {
    var n = 0;
    for (var i = 0; i < s.length; i++) n += /[ilj.,:'|()\[\]\- ]/.test(s[i]) ? 0.32 : /[mwMW]/.test(s[i]) ? 0.88 : 0.6;
    return n * size * (bold ? 1.05 : 1);
  }
  // Finds places for the names on plan(): off every other name, off the walls and the marks of the
  // photos, and off other furniture where that can be helped. All in the picture's dots; a box is
  // [left, top, right, bottom], and what a place costs says how bad it is (0: nothing is in the way).
  function lettering(W, H, top) {
    var names = [], walls = [], things = [], marks = [], lines = [], grid = [], i, j;
    for (i = 0; i < 5; i++) for (j = 0; j < 3; j++) grid.push([i / 4, j / 2]);
    function shape(pts) {
      var b = [Infinity, Infinity, -Infinity, -Infinity];
      pts.forEach(function (p) { b[0] = Math.min(b[0], p[0]); b[1] = Math.min(b[1], p[1]); b[2] = Math.max(b[2], p[0]); b[3] = Math.max(b[3], p[1]); });
      return { pts: pts, box: b };
    }
    function box(x, y, w, h) { return [x - w / 2, y - h / 2, x + w / 2, y + h / 2]; }
    function apart(a, b, air) { return a[0] >= b[2] + air || b[0] >= a[2] + air || a[1] >= b[3] + air || b[1] >= a[3] + air; }
    function onShape(b, s) { return !apart(b, s.box, 0) && polysOverlap([[b[0], b[1]], [b[2], b[1]], [b[2], b[3]], [b[0], b[3]]], s.pts, 0.5); }
    // Whether the line from p to q runs through a box.
    function cuts(p, q, b) {
      var t0 = 0, t1 = 1, dx = q[0] - p[0], dy = q[1] - p[1], sides = [[-dx, p[0] - b[0]], [dx, b[2] - p[0]], [-dy, p[1] - b[1]], [dy, b[3] - p[1]]];
      for (var k = 0; k < 4; k++) {
        var d = sides[k][0], room = sides[k][1];
        if (Math.abs(d) < 1e-9) { if (room < 0) return false; continue; }
        if (d < 0) t0 = Math.max(t0, room / d); else t1 = Math.min(t1, room / d);
      }
      return t0 < t1;
    }
    // Which thing is uppermost at a place, or -1. The later ones lie over the earlier ones.
    function uppermost(p) {
      for (var k = things.length - 1; k >= 0; k--) { var b = things[k].box; if (p[0] > b[0] && p[0] < b[2] && p[1] > b[1] && p[1] < b[3] && inPoly(p, things[k].pts)) return k; }
      return -1;
    }
    // How much of a box lies on what can be seen of thing `k`, or on any thing (no `k`): 0 to 1.
    function share(b, k) {
      var n = 0;
      grid.forEach(function (g) { var on = uppermost([b[0] + (b[2] - b[0]) * g[0], b[1] + (b[3] - b[1]) * g[1]]); if (k === undefined ? on >= 0 : on === k) n++; });
      return n / grid.length;
    }
    function cost(b, enough) {
      var c = b[0] < 6 || b[1] < top || b[2] > W - 6 || b[3] > H - 6 ? 500 : 0, k;
      for (k = 0; k < names.length && c < enough; k++) if (!apart(b, names[k], 3)) c += 200;
      for (k = 0; k < marks.length && c < enough; k++) if (!apart(b, marks[k], 1)) c += 90;
      for (k = 0; k < walls.length && c < enough; k++) if (onShape(b, walls[k])) c += 120;
      for (k = 0; k < lines.length && c < enough; k++) if (cuts(lines[k][0], lines[k][1], b)) c += lines[k][2];
      return c;
    }
    return {
      names: names, walls: walls, things: things, marks: marks, lines: lines, shape: shape, box: box, cuts: cuts, uppermost: uppermost, share: share, cost: cost,
      // Of places [x, y, what it costs by itself, best ones first], the one that costs least. `more` adds to the cost.
      best: function (places, w, h, more) {
        var found = null;
        for (var k = 0; k < places.length; k++) {
          var p = places[k], most = found ? found.cost : Infinity;
          if (p[2] >= most) continue;
          var b = box(p[0], p[1], w, h), c = p[2] + cost(b, most - p[2]);
          if (c < most && more) c += more(b, p);
          if (c < most) found = { cost: c, box: b, at: p };
          if (c === 0) break;
        }
        return found;
      }
    };
  }

  // Returns { width, height, scale, origin, prims }. A prim is either
  //   { t: 'poly', pts: [[x, y] ...], closed, fill, stroke, sw, dash }   or
  //   { t: 'text', x, y, s, size, anchor, fill, bold, of?, box? }
  // in pixels, so the SVG writer and the phone's own drawing code share one layout. `of` is what a
  // name belongs to, and `box` the place it takes up.
  function plan(room, opts) {
    opts = opts || {};
    var bb = bounds(room), bw = bb.maxX - bb.minX, bd = bb.maxZ - bb.minZ;
    var margin = 1.15;
    var S = Math.max(70, Math.min(230, (opts.width || 1560) / (bw + margin * 2)));
    var head = 64;
    var W = Math.round((bw + margin * 2) * S), H = Math.round((bd + margin * 2) * S) + head;
    var ox = (margin - bb.minX) * S, oy = (margin - bb.minZ) * S + head;
    function P(x, z) { return [r1(ox + x * S), r1(oy + z * S)]; }
    function PP(pts) { return pts.map(function (p) { return P(p[0], p[1]); }); }
    var prims = [], fs = Math.max(12.5, Math.min(18, S * 0.1)), L = lettering(W, H, head);
    function draw(pts, o) { o.t = 'poly'; o.pts = pts; if (o.closed === undefined) o.closed = true; prims.push(o); }
    function poly(pts, o) { draw(PP(pts), o); }
    // Words in the middle of a box that has been found for them.
    function name(b, s, of, size, o) {
      L.names.push(b);
      o.t = 'text'; o.x = r1((b[0] + b[2]) / 2); o.y = r1((b[1] + b[3]) / 2 + size * 0.35); o.s = s; o.size = r1(size); o.anchor = 'middle'; o.fill = o.fill || '#1f2933'; o.of = of; o.box = b.map(r1);
      prims.push(o);
    }

    prims.push({ t: 'poly', pts: [[0, 0], [W, 0], [W, H], [0, H]], closed: true, fill: '#ffffff' });
    var sm = summary(room);
    prims.push({ t: 'text', x: 28, y: 34, s: sm.title + (opts.design ? ' — ' + opts.design : ''), size: 22, anchor: 'start', fill: '#111827', bold: true });
    prims.push({ t: 'text', x: 28, y: 56, s: fmt(sm.floorArea) + ' m²  ·  ' + fmt(sm.width) + ' × ' + fmt(sm.depth) + ' m' + (sm.ceilingHeight ? '  ·  ceiling ' + fmt(sm.ceilingHeight) + ' m' : '') + '  ·  grid squares are 1 m', size: 14, anchor: 'start', fill: '#52606d' });

    poly(room.floor.outline, { fill: room.floor.color || '#f4f1ea', stroke: 'none' });
    var x, z;
    for (x = Math.ceil(bb.minX); x <= Math.floor(bb.maxX); x++) poly([[x, bb.minZ], [x, bb.maxZ]], { closed: false, stroke: '#e1dccf', sw: 1 });
    for (z = Math.ceil(bb.minZ); z <= Math.floor(bb.maxZ); z++) poly([[bb.minX, z], [bb.maxX, z]], { closed: false, stroke: '#e1dccf', sw: 1 });

    var things = room.objects.slice().sort(function (a, b) { return (a.center[1] + a.size[1] / 2) - (b.center[1] + b.size[1] / 2); });
    things.forEach(function (o) {
      var pts = PP(footprint(o));
      L.things.push(L.shape(pts));
      draw(pts, { fill: fillFor(o), stroke: o.added ? '#1b7f4b' : '#4b5563', sw: o.added ? 2.5 : 1.2, dash: o.added ? [7, 4] : null });
    });

    room.walls.forEach(function (w) {
      var pts = PP(wallBand(room, w));
      L.walls.push(L.shape(pts));
      draw(pts, { fill: '#2f3640', stroke: '#2f3640', sw: 1 });
    });
    var gaps = room.openings.map(function (o) {
      var sh = openingShape(o, room);
      if (o.kind === 'window') {
        poly(sh.gap, { fill: '#ffffff', stroke: '#2f3640', sw: 1 });
        poly(sh.mid, { closed: false, stroke: '#3b82c4', sw: 3 });
      } else if (o.kind === 'door') {
        poly(sh.gap, { fill: '#ffffff', stroke: '#ffffff', sw: 1 });
        poly(sh.arc, { closed: false, stroke: '#9aa5b1', sw: 1.2, dash: [4, 3] });
        poly(sh.leaf, { closed: false, stroke: '#2f3640', sw: 2.5 });
        L.lines.push(PP(sh.leaf).concat(50));
        for (var k = 3; k < sh.arc.length; k += 3) L.lines.push([P(sh.arc[k - 3][0], sh.arc[k - 3][1]), P(sh.arc[k][0], sh.arc[k][1]), 4]);
      } else {
        poly(sh.gap, { fill: '#ffffff', stroke: '#9aa5b1', sw: 1, dash: [4, 3] });
      }
      return sh;
    });

    // Where photos were taken: the marks first, so that no name comes to lie on one.
    var spots = opts.photos ? (opts.photos === true ? room.photos : opts.photos) : [], ring = Math.max(5, S * 0.07);
    spots.forEach(function (p) {
      var a = p.lookingDeg * RAD, c = P(p.position[0], p.position[2]), pts = [];
      for (var k = 0; k < 16; k++) pts.push([r1(c[0] + Math.cos(k / 8 * Math.PI) * ring), r1(c[1] + Math.sin(k / 8 * Math.PI) * ring)]);
      var ahead = [r1(c[0] + Math.cos(a) * ring * 3.6), r1(c[1] - Math.sin(a) * ring * 3.6)];
      draw([c, ahead], { closed: false, stroke: '#c2410c', sw: 2 });
      L.lines.push([c, ahead, 30]);
      draw(pts, { fill: '#f97316', stroke: '#ffffff', sw: 1.2 });
      L.marks.push(L.box(c[0], c[1], ring * 2, ring * 2));
    });

    // Origin marker and axis arrows, so the numbers in the brief can be found on the picture.
    var o0 = P(bb.minX - 0.62, bb.minZ - 0.62), zero = P(bb.minX, bb.minZ), arm = Math.max(46, S * 0.6), red = '#b42318';
    draw([o0, [o0[0] + arm, o0[1]]], { closed: false, stroke: red, sw: 2 });
    draw([o0, [o0[0], o0[1] + arm]], { closed: false, stroke: red, sw: 2 });
    name(L.box(o0[0] + arm + 10, o0[1], 10, fs), 'x', null, fs, { fill: red, bold: true });
    name(L.box(o0[0], o0[1] + arm + 12, 10, fs), 'z', null, fs, { fill: red, bold: true });
    draw([[zero[0] - 4, zero[1]], [zero[0] + 4, zero[1]]], { closed: false, stroke: red, sw: 2 });
    draw([[zero[0], zero[1] - 4], [zero[0], zero[1] + 4]], { closed: false, stroke: red, sw: 2 });
    var small = fs * 0.88, wide = lettersWide('(0, 0)', small);
    name(L.box(zero[0] - WALL * S + wide / 2, zero[1] - WALL * S - small * 0.8, wide, small), '(0, 0)', null, small, { fill: red });

    // The names. First those that fit on their own thing, then openings and walls, which can only be
    // beside themselves, then the photos' numbers; what is left gets a label with a line to it.
    var beside = [];
    things.forEach(function (o, k) {
      var b = L.things[k].box, mx = (b[0] + b[2]) / 2, my = (b[1] + b[3]) / 2, found = null;
      [1, 0.88].some(function (f) {
        var size = fs * f, w = lettersWide(o.id, size, true) + 4, h = size * 1.15, rx = (b[2] - b[0] - w) / 2 - 2, ry = (b[3] - b[1] - h) / 2 - 1, places = [];
        if (rx < 0 || ry < 0) return false;
        [0, 0.33, -0.33, 0.66, -0.66, 1, -1].forEach(function (u) { [0, 0.33, -0.33, 0.66, -0.66, 1, -1].forEach(function (v) { places.push([mx + u * rx, my + v * ry, Math.hypot(u * rx, v * ry) / S]); }); });
        places.sort(function (p, q) { return p[2] - q[2]; });
        var got = L.best(places, w, h, function (q) { return 100 * (1 - L.share(q, k)); });
        if (got && got.cost < 4) found = { box: got.box, size: size };
        return !!found;
      });
      if (found) name(found.box, o.id, o.id, found.size, { bold: true, fill: o.kind === 'tv' ? '#ffffff' : null });
      else beside.push(k);
    });
    // Places along a line, on one side of it: the side it is looked for first, then the other.
    function along(a, b, n, w, h, thick, liking) {
      var places = [];
      [1, -1].forEach(function (side) {
        [0, 0.12, -0.12, 0.25, -0.25, 0.38, -0.38, 0.5, -0.5].forEach(function (t) {
          [0, 0.12, 0.28].forEach(function (off) {
            var d = Math.abs(n[0]) * w / 2 + Math.abs(n[1]) * h / 2 + 5 + (side > 0 ? thick[0] : thick[1]) + off * S;
            places.push([(a[0] + b[0]) / 2 + (b[0] - a[0]) * t + n[0] * side * d, (a[1] + b[1]) / 2 + (b[1] - a[1]) * t + n[1] * side * d, Math.abs(t) * 12 + off * 30 + (side > 0 ? 0 : liking)]);
          });
        });
      });
      return places.sort(function (p, q) { return p[2] - q[2]; });
    }
    function onThings(b) { return 40 * L.share(b); }
    room.openings.forEach(function (o, k) {
      var sh = gaps[k], line = PP(sh.line), size = fs * 0.88, w = lettersWide(o.id, size), h = size * 1.15;
      var got = L.best(along(line[0], line[1], sh.n, w, h, [0, WALL * 1.2 * S], 6), w, h, onThings);
      name(got.box, o.id, o.id, size, { fill: o.kind === 'window' ? '#22639c' : '#52606d' });
    });
    room.walls.forEach(function (o) {
      var line = PP(wallEnds(o)), n = wallOut(room, o), size = fs * 0.88, h = size * 1.15, got = null;
      // With its length; without it where there is no room for both, for the length is in the list too.
      [o.id + '  ' + fmt(o.width) + ' m', o.id].some(function (s) {
        var w = lettersWide(s, size), next = L.best(along(line[0], line[1], n, w, h, [WALL * S, 0], 14), w, h, onThings);
        if (!got || next.cost < got.cost - 30) got = { cost: next.cost, box: next.box, s: s };
        return got.cost < 60;
      });
      name(got.box, got.s, o.id, size, { fill: '#52606d' });
    });
    spots.forEach(function (p, k) {
      var c = L.marks[k], x = (c[0] + c[2]) / 2, y = (c[1] + c[3]) / 2, s = p.id.replace('photo-', ''), size = fs * 0.8, w = lettersWide(s, size), h = size, places = [];
      [0, 7].forEach(function (more) { [[0, -1], [1, 0], [-1, 0], [0, 1], [1, -1], [-1, -1], [1, 1], [-1, 1]].forEach(function (d) { places.push([x + d[0] * (ring + w / 2 + 2 + more), y + d[1] * (ring + h / 2 + 1 + more), more + (d[0] ? 1 : 0) + (d[1] > 0 ? 1 : 0)]); }); });
      name(L.best(places, w, h, function (b) { return 10 * L.share(b); }).box, s, p.id, size, { fill: '#7c2d12' });
    });
    // What a room is called, large and pale, where there is floor enough for it.
    var sp = spaces(room);
    sp.list.forEach(function (f) {
      var size = fs * 1.15, w = lettersWide(f.name, size) + 8, h = size * 1.3, places = [];
      for (var u = 0; u <= 12; u++) for (var v = 0; v <= 12; v++) {
        var c = [f.x0 + (f.x1 - f.x0) * u / 12, f.z0 + (f.z1 - f.z0) * v / 12], p = P(c[0], c[1]), here = true;
        [[0, 0], [-1, -1], [1, -1], [1, 1], [-1, 1]].forEach(function (d) { var on = sp.at([c[0] + d[0] * w / 2 / S, c[1] + d[1] * h / 2 / S], 0.01); if (!on || on.id !== f.id) here = false; });
        if (here) places.push([p[0], p[1], Math.hypot(u - 6, v - 6) * 0.5]);
      }
      var got = L.best(places.sort(function (m, n) { return m[2] - n[2]; }), w, h, onThings);
      if (got && got.cost < 10) name(got.box, f.name, f.id, size, { fill: '#8a94a0' });
    });
    beside.forEach(function (k) {
      var o = things[k], b = L.things[k].box, size = fs * 0.88, w = lettersWide(o.id, size, true) + 10, h = size * 1.15 + 5, at = null, u, v, places = [];
      // The line ends where the thing itself can be seen, as near its middle as that can be; one that lies
      // wholly under others gets it off their names.
      for (u = 0; u < 9; u++) for (v = 0; v < 9; v++) {
        var p = [b[0] + (b[2] - b[0]) * (u + 0.5) / 9, b[1] + (b[3] - b[1]) * (v + 0.5) / 9], on = L.uppermost(p), d = Math.hypot(u - 4, v - 4) + (on === k ? 0 : 100);
        if ((!at || d < at.d) && on >= 0 && L.names.every(function (q) { return p[0] < q[0] - 3 || p[0] > q[2] + 3 || p[1] < q[1] - 3 || p[1] > q[3] + 3; })) at = { p: p, d: d };
      }
      at = at ? at.p : [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2];
      [10, 18, 28, 40, 54, 70, 90, 115, 145, 180, 220].forEach(function (r) {
        for (var q = 0; q < 16; q++) { var c = Math.cos(q * Math.PI / 8), e = Math.sin(q * Math.PI / 8); places.push([at[0] + c * (r + w / 2), at[1] + e * (r + h / 2), r * 0.35]); }
      });
      function near(q) { return [Math.max(q[0], Math.min(q[2], at[0])), Math.max(q[1], Math.min(q[3], at[1]))]; }
      var got = L.best(places, w, h, function (q) {
        var to = near(q), c = 25 * L.share(q);
        L.names.forEach(function (m) { if (L.cuts(at, to, m)) c += 60; });
        L.lines.forEach(function (m) { if (m[3] && crossing(at, to, m[0], m[1])) c += 30; });
        return c;
      });
      var end = near(got.box);
      draw([at, end].map(function (p) { return [r1(p[0]), r1(p[1])]; }), { closed: false, stroke: '#374151', sw: 1.2 });
      draw([0, 1, 2, 3, 4, 5, 6, 7].map(function (q) { return [r1(at[0] + Math.cos(q * Math.PI / 4) * 2.6), r1(at[1] + Math.sin(q * Math.PI / 4) * 2.6)]; }), { fill: '#374151' });
      draw([[got.box[0], got.box[1]], [got.box[2], got.box[1]], [got.box[2], got.box[3]], [got.box[0], got.box[3]]].map(function (p) { return [r1(p[0]), r1(p[1])]; }), { fill: '#ffffff', stroke: '#94a3b8', sw: 1 });
      L.lines.push([at, end, 60, true]);
      name(got.box, o.id, o.id, size, { bold: true });
    });
    return { width: W, height: H, scale: S, origin: [ox, oy], prims: prims };
  }
  // Whether two lines cross.
  function crossing(a, b, c, d) {
    function side(p, q, r) { return (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]); }
    return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0;
  }

  // The same plan for a screen a person touches, where plan() is a picture a model reads.
  // Lengths stay in metres, so the screen can zoom and still keep its lines and lettering
  // one size. Each item has a role in place of a colour, so the screen can be light or
  // dark. Anything with an `id` can be tapped, and the id is the one in measures(). A
  // label that is a length comes twice: `s` in metres, `ft` in feet and inches.
  //   { t: 'poly', role, id?, pts: [[x, z] ...], closed, kind?, fill?, added?, unsure?, face? }
  //        `face`, on a wall and on the gap of a door or window: the two ends of it on the side of
  //        the wall that was measured. How thick a wall is drawn is only a usual figure
  //        a thing also has `at` (its middle), `yaw` and `look`, the strokes it is drawn with (see `symbol`);
  //        `own` when its fill is a colour a design gave it, not the usual one for its kind
  //   { t: 'text', role: 'room', id, x, z, s, lines, sub, subFt, area, areaFt, box: [x0, z0, x1, z1], closer? }
  //        `lines` is the name as it is lettered: a long one is broken in two. `closer` is
  //        [[zoom, x, z] ...]: better places for it once the plan is zoomed in that far. `turned`
  //        has the same three, x, z and closer, for a plan that is shown standing on its side
  //   { t: 'text', role: 'name', id, x, z, s, w, h, hide? }   x, z: the middle of the part of the thing
  //        that is free for lettering; w, h: its size in metres; `hide` when there is next to none
  //   { t: 'dim', of, key, a: [x, z], b: [x, z], out: [nx, nz], s, ft, sure }
  //        a dimension line beside a-b on its `out` side, lettered with the best figure
  //        there is (tape, then LiDAR, then the scanner); `of` is null for the whole plan
  //   { t: 'spot', id, x, z, deg }                        where a photo was taken, and which way it looked
  // Roles of a poly: floor, thing, wall, gap, door, swing, window, opening.
  function drawing(room, opts) {
    opts = opts || {};
    var bb = bounds(room), items = [];
    var M = opts.measures || measures(room, opts.tape), rows = {};
    M.groups.forEach(function (g) { g.rows.forEach(function (r) { rows[r.id] = r; }); });
    function P(p) { return [r3(p[0]), r3(p[1])]; }
    function poly(role, pts, more, open) {
      var o = { t: 'poly', role: role, pts: pts.map(P), closed: !open };
      Object.keys(more || {}).forEach(function (k) { if (more[k] != null && more[k] !== false) o[k] = more[k]; });
      items.push(o);
    }
    function dim(of, key, a, b, out) {
      var d = null;
      ((rows[of] || {}).dims || []).forEach(function (x) { if (x.key === key) d = x; });
      var m = d ? d.m : Math.hypot(b[0] - a[0], b[1] - a[1]), sure = d ? d.sure : 'scan', l = Math.hypot(out[0], out[1]) || 1;
      items.push({ t: 'dim', of: of, key: key, a: P(a), b: P(b), out: [r3(out[0] / l), r3(out[1] / l)], s: fmt(m) + ' m', ft: feet(m, sure !== 'scan' && sure !== 'differs'), sure: sure });
    }
    // Of two opposite sides of a box, the lower one on the plan, or the right-hand one when they stand side by side.
    function outer(p, q) {
      var mp = [(p[0][0] + p[1][0]) / 2, (p[0][1] + p[1][1]) / 2], mq = [(q[0][0] + q[1][0]) / 2, (q[0][1] + q[1][1]) / 2];
      var first = Math.abs(mp[1] - mq[1]) >= Math.abs(mp[0] - mq[0]) ? mp[1] > mq[1] : mp[0] > mq[0];
      return first ? { e: p, out: [mp[0] - mq[0], mp[1] - mq[1]] } : { e: q, out: [mq[0] - mp[0], mq[1] - mp[1]] };
    }

    poly('floor', room.floor.outline, { fill: room.floor.color, own: !!(room.floor.color || room.floor.material) });
    var things = room.objects.slice().sort(function (a, b) { return (a.center[1] + a.size[1] / 2) - (b.center[1] + b.size[1] / 2); });
    things.forEach(function (o) {
      poly('thing', footprint(o), { id: o.id, kind: o.kind, fill: fillFor(o), own: !!o.color, added: !!o.added, unsure: o.confidence === 'low', at: [r3(o.center[0]), r3(o.center[2])], yaw: o.yaw || null, look: symbol(o) });
    });
    room.walls.forEach(function (w) { poly('wall', wallBand(room, w), { id: w.id, face: wallEnds(w).map(P) }); });
    room.openings.forEach(function (o) {
      var sh = openingShape(o, room);
      poly('gap', sh.gap, { id: o.id, kind: o.kind, face: sh.line.map(P) });
      if (o.kind === 'window') poly('window', sh.mid, null, true);
      else if (o.kind === 'door') { poly('swing', sh.arc, null, true); poly('door', sh.leaf, null, true); }
      else poly('opening', sh.mid, null, true);
      dim(o.id, 'width', sh.line[0], sh.line[1], sh.n);
    });

    // Names go on last. A room's name goes where it hides the least: over free floor, as
    // near the middle of the room as that allows. How much plan the lettering covers is
    // reckoned for a phone held upright showing the whole plan. Zoomed in, the lettering
    // gets smaller against the room, so a name that had to lie across a thing may find
    // free floor: `closer` lists the better places, each with the zoom it is good from.
    // Where a door swings nothing stands, but its leaf and its arc are drawn there: a quarter as bad to letter over as a thing.
    var sp = spaces(room), prints = room.objects.map(function (o) { return { at: footprint(o), hides: 1 }; });
    room.openings.forEach(function (o) {
      if (o.kind !== 'door') return;
      var sh = openingShape(o, room);
      prints.push({ at: [sh.line[0]].concat(sh.arc), hides: 0.25 });
    });
    var wide = Math.max(bb.maxX - bb.minX, 0.5), deep = Math.max(bb.maxZ - bb.minZ, 0.5), G = 0.1;
    var perMetre = Math.min(322 / wide, 552 / deep), perMetreTurned = Math.min(322 / deep, 552 / wide);
    function lettered(name) {
      if (name.length <= 16) return [name];
      var words = name.split(' '), best = null;
      for (var i = 1; i < words.length; i++) {
        var a = words.slice(0, i).join(' '), b = words.slice(i).join(' '), longest = Math.max(a.length, b.length);
        if (!best || longest < best.longest) best = { longest: longest, lines: [a, b] };
      }
      return best ? best.lines : [name];
    }
    sp.list.forEach(function (f) {
      var r = rows[f.id] || {}, lines = lettered(f.name), chars = Math.max.apply(null, lines.map(function (l) { return l.length; }));
      var long = Math.max(chars * 7.2, (r.metres || '').length * 6.1) + 14, high = lines.length * 16 + 22;          // in points
      // The room's box as a grid of 10 cm cells: 1 where a thing stands or the floor is not this room's, a quarter where a door swings.
      var nx = Math.max(1, Math.round((f.x1 - f.x0) / G)), nz = Math.max(1, Math.round((f.z1 - f.z0) / G)), full = [], i, j, k;
      for (j = 0; j < nz; j++) for (i = 0; i < nx; i++) {
        var at = sp.at([f.x0 + (i + 0.5) * G, f.z0 + (j + 0.5) * G], 0.01);
        full.push(at && at.id === f.id ? 0 : 1);
      }
      prints.forEach(function (thing) {
        var fp = thing.at, xs = fp.map(function (p) { return p[0]; }), zs = fp.map(function (p) { return p[1]; });
        var i0 = Math.max(0, Math.floor((Math.min.apply(null, xs) - f.x0) / G)), i1 = Math.min(nx - 1, Math.floor((Math.max.apply(null, xs) - f.x0) / G));
        var j0 = Math.max(0, Math.floor((Math.min.apply(null, zs) - f.z0) / G)), j1 = Math.min(nz - 1, Math.floor((Math.max.apply(null, zs) - f.z0) / G));
        for (var jj = j0; jj <= j1; jj++) for (var ii = i0; ii <= i1; ii++) if (inPoly([f.x0 + (ii + 0.5) * G, f.z0 + (jj + 0.5) * G], fp)) full[jj * nx + ii] = Math.max(full[jj * nx + ii], thing.hides);
      });
      // sum[j][i] adds up the cells above and to the left, so any rectangle is four look-ups.
      var sum = [];
      for (j = 0; j <= nz; j++) { sum.push([]); for (i = 0; i <= nx; i++) sum[j].push(j && i ? full[(j - 1) * nx + i - 1] + sum[j - 1][i] + sum[j][i - 1] - sum[j - 1][i - 1] : 0); }
      // The best place for lettering `w` by `h` metres at a zoom, staying near `near`; `stay` is
      // how much the lettering would hide if it stayed at `near` itself.
      function spot(w, h, zoom, near) {
        var cw = Math.min(nx, Math.max(1, Math.ceil(w / zoom / G))), ch = Math.min(nz, Math.max(1, Math.ceil(h / zoom / G))), best = null;
        function covered(i, j) { return (sum[j + ch][i + cw] - sum[j][i + cw] - sum[j + ch][i] + sum[j][i]) / (cw * ch); }
        for (j = 0; j + ch <= nz; j++) for (i = 0; i + cw <= nx; i++) {
          var x = f.x0 + (i + cw / 2) * G, z = f.z0 + (j + ch / 2) * G, hides = covered(i, j);
          var cost = Math.round(hides * 50) + Math.hypot((x - near[0]) / (nx * G), (z - near[1]) / (nz * G));   // what it hides counts first, in steps of two per cent
          if (!best || cost < best.cost) best = { cost: cost, hides: hides, x: x, z: z };
        }
        if (!best) return null;
        best.stay = covered(Math.min(nx - cw, Math.max(0, Math.round((near[0] - f.x0) / G - cw / 2))), Math.min(nz - ch, Math.max(0, Math.round((near[1] - f.z0) / G - ch / 2))));
        return best;
      }
      function placed(w, h) {
        var mid = [(f.x0 + f.x1) / 2, (f.z0 + f.z1) / 2], best = spot(w, h, 1, mid) || { x: mid[0], z: mid[1], hides: 0 }, closer = [], last = best;
        [1.6, 2.5, 4].forEach(function (zoom) {
          var next = spot(w, h, zoom, [last.x, last.z]);
          if (next && next.stay > 0 && next.hides < next.stay - 1e-9) { closer.push([zoom, r3(next.x), r3(next.z)]); last = next; }
        });
        var found = { x: r3(best.x), z: r3(best.z) };
        if (closer.length) found.closer = closer;
        return found;
      }
      // The lettering stays upright whichever way the plan stands, so on its side it lies along the room's other way.
      var here = placed(long / perMetre, high / perMetre);
      var title = { t: 'text', role: 'room', id: f.id, x: here.x, z: here.z, s: f.name, lines: lines, sub: r.metres || '', subFt: r.feet || '',
        area: r1(f.area).toFixed(1) + ' m²', areaFt: Math.round(f.area * 10.7639) + ' sq ft', box: [f.x0, f.z0, f.x1, f.z1] };
      if (here.closer) title.closer = here.closer;
      title.turned = placed(high / perMetreTurned, long / perMetreTurned);
      items.push(title);
      dim(f.id, f.along === 'x' ? 'length' : 'width', [f.x0, f.z0], [f.x1, f.z0], [0, 1]);
      dim(f.id, f.along === 'x' ? 'width' : 'length', [f.x0, f.z0], [f.x0, f.z1], [1, 0]);
    });
    // Where on a thing its name goes: the part of its box that nothing stands on and no wall
    // runs through. Chairs reach over the edge of their table, and the scanner often draws a
    // fireplace or a built-in cupboard some way into its wall: lettered on the middle of the
    // box, the name would run into them. Of what is left beside each, the part that holds the
    // largest lettering is kept; a name is about 3.6 times as long as it is high, and may run
    // up a thing as well as across it.
    function boxOf(pts) {
      var xs = pts.map(function (p) { return p[0]; }), zs = pts.map(function (p) { return p[1]; });
      return [Math.min.apply(null, xs), Math.min.apply(null, zs), Math.max.apply(null, xs), Math.max.apply(null, zs)];
    }
    function holds(b) { var w = Math.max(0, b[2] - b[0]), h = Math.max(0, b[3] - b[1]); return Math.max(Math.min(w / 3.6, h), Math.min(h / 3.6, w)); }
    function shared(a, b) { return [Math.min(a[2], b[2]) - Math.max(a[0], b[0]), Math.min(a[3], b[3]) - Math.max(a[1], b[1])]; }
    var wallBoxes = room.walls.filter(function (w) { return Math.max(Math.abs(Math.cos(w.yaw * RAD)), Math.abs(Math.sin(w.yaw * RAD))) > 0.98; })
      .map(function (w) { return boxOf(wallBand(room, w)); });
    function freePart(fp, above) {
      var part = boxOf(fp);
      wallBoxes.concat(above.map(function (q) { return boxOf(footprint(q)); })).map(function (c) { var s = shared(part, c); return { box: c, area: Math.max(0, s[0]) * Math.max(0, s[1]) }; })
        .sort(function (p, q) { return q.area - p.area; }).forEach(function (c) {
          var s = shared(part, c.box), x = c.box;
          if (s[0] < 0.02 || s[1] < 0.02) return;
          part = [[part[0], part[1], x[0], part[3]], [x[2], part[1], part[2], part[3]], [part[0], part[1], part[2], x[1]], [part[0], x[3], part[2], part[3]]]
            .reduce(function (best, q) { return holds(q) > holds(best) + 1e-9 ? q : best; });
        });
      return { x: (part[0] + part[2]) / 2, z: (part[1] + part[3]) / 2, w: Math.max(0, part[2] - part[0]), h: Math.max(0, part[3] - part[1]), room: holds(part) };
    }
    things.forEach(function (o, n) {
      var a = o.yaw * RAD, c = Math.abs(Math.cos(a)), s = Math.abs(Math.sin(a)), w = o.size[0], d = o.size[2], fp = footprint(o);
      var above = things.slice(n + 1), square = Math.max(c, s) > 0.98, part = square ? freePart(fp, above) : { x: o.center[0], z: o.center[2], w: Infinity, h: Infinity };
      // A thing with no room for its name, or one that stands askew with something on its
      // middle, has it marked `hide`. It is still given, for whoever reads the plan aloud.
      var hidden = square ? part.room < 0.04 : above.some(function (other) {
        var q = footprint(other), at = [part.x, part.z];
        return inPoly(at, q) || Math.min(distPointSeg(at, q[0], q[1]), distPointSeg(at, q[1], q[2]), distPointSeg(at, q[2], q[3]), distPointSeg(at, q[3], q[0])) < 0.12;
      });
      var name = { t: 'text', role: 'name', id: o.id, x: r3(part.x), z: r3(part.z), s: capital(thingWord(o)),
        w: r2(Math.min(part.w, c > 1e-6 ? w / c : Infinity, s > 1e-6 ? d / s : Infinity)), h: r2(Math.min(part.h, s > 1e-6 ? w / s : Infinity, c > 1e-6 ? d / c : Infinity)) };
      if (hidden) name.hide = true;
      items.push(name);
      var wide = outer([fp[3], fp[2]], [fp[0], fp[1]]), deep = outer([fp[1], fp[2]], [fp[0], fp[3]]);
      dim(o.id, 'width', wide.e[0], wide.e[1], wide.out);
      dim(o.id, 'depth', deep.e[0], deep.e[1], deep.out);
    });
    room.walls.forEach(function (w) {
      var n = wallOut(room, w), e = wallEnds(w).map(function (p) { return [p[0] + n[0] * WALL, p[1] + n[1] * WALL]; });
      dim(w.id, 'length', e[0], e[1], n);
    });
    // The whole plan, along the top and down the left. Where one room runs the whole way,
    // the figure is that room's, so the plan never shows two figures for one length.
    function whole(axis) {
      var span = axis ? bb.maxZ - bb.minZ : bb.maxX - bb.minX, found = null;
      sp.list.forEach(function (f) {
        if (Math.abs((axis ? f.z1 - f.z0 : f.x1 - f.x0) - span) > 0.01) return;
        ((rows[f.id] || {}).dims || []).forEach(function (d) { if (d.key === ((f.along === 'x') === !axis ? 'length' : 'width')) found = d; });
      });
      var m = found ? found.m : span, sure = found ? found.sure : 'scan';
      items.push({ t: 'dim', of: null, key: axis ? 'depth' : 'width', a: P([bb.minX, bb.minZ]), b: P(axis ? [bb.minX, bb.maxZ] : [bb.maxX, bb.minZ]), out: axis ? [-1, 0] : [0, -1],
        s: fmt(m) + ' m', ft: feet(m, sure !== 'scan' && sure !== 'differs'), sure: sure });
    }
    whole(0); whole(1);
    room.photos.forEach(function (p) {
      if (p.position) items.push({ t: 'spot', id: p.id, x: r3(p.position[0]), z: r3(p.position[2]), deg: Math.round(p.lookingDeg || 0) });
    });
    return { name: room.name, design: opts.design || null, bounds: [r3(bb.minX), r3(bb.minZ), r3(bb.maxX), r3(bb.maxZ)], thick: WALL, whole: [r1(perMetre), r1(perMetreTurned)], items: items };
  }

  function esc(s) { return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'); }
  function svg(pl) {
    var o = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + pl.width + ' ' + pl.height + '" width="' + pl.width + '" height="' + pl.height + '" font-family="-apple-system, Helvetica, Arial, sans-serif">'];
    pl.prims.forEach(function (p) {
      if (p.t === 'text') {
        o.push('<text x="' + p.x + '" y="' + p.y + '" font-size="' + r1(p.size) + '" text-anchor="' + p.anchor + '" fill="' + p.fill + '"' + (p.bold ? ' font-weight="600"' : '') + '>' + esc(p.s) + '</text>');
      } else {
        var pts = p.pts.map(function (q) { return q[0] + ',' + q[1]; }).join(' ');
        o.push('<' + (p.closed ? 'polygon' : 'polyline') + ' points="' + pts + '" fill="' + (p.closed ? (p.fill || 'none') : 'none') + '" stroke="' + (p.stroke || 'none') + '"' +
          (p.sw ? ' stroke-width="' + p.sw + '"' : '') + (p.dash ? ' stroke-dasharray="' + p.dash.join(' ') + '"' : '') + ' stroke-linejoin="round" stroke-linecap="round"/>');
      }
    });
    o.push('</svg>');
    return o.join('\n');
  }

  // Everything the phone needs from one call: the room, its brief and its plan.
  function buildPackage(rawJson) {
    var raw = typeof rawJson === 'string' ? JSON.parse(rawJson) : rawJson;
    var room = fromRoomPlan(raw);
    var shown = pickPhotos(room, 8), tape = (raw.tape || {}).tape || raw.tape;
    var pl = plan(room, { photos: shown }), sizes = measures(room, tape);
    return JSON.stringify({
      room: room, summary: summary(room), accuracy: sizes.accuracy,
      brief: brief(room, { photos: shown, embed: true, tape: tape }),
      plan: pl, svg: svg(pl), drawing: drawing(room, { measures: sizes }),
      sharePhotos: shown.map(function (p) { return p.file; })
    });
  }

  // The files that are kept beside a scan, as the very text that is written, so that the
  // phone and the Mac write the same bytes. `parts` is what is kept beside raw.json:
  // { alignment, lidar, edges, tape }, each one an object, its JSON text, or nothing.
  // Besides the files, `plan` is the plan as shapes, for whoever draws a picture of it.
  function files(rawJson, parts) {
    var raw = typeof rawJson === 'string' ? JSON.parse(rawJson) : Object.assign({}, rawJson);
    ['alignment', 'lidar', 'edges', 'tape'].forEach(function (k) {
      var part = (parts || {})[k];
      if (typeof part === 'string') part = part.trim() ? JSON.parse(part) : null;
      if (part) raw[k] = part; else delete raw[k];
    });
    var built = JSON.parse(buildPackage(raw));
    return JSON.stringify({
      'room.json': JSON.stringify(built.room, null, 1),
      'ROOM.md': built.brief,
      'floorplan.svg': built.svg,
      'drawing.json': JSON.stringify(built.drawing),
      'summary.json': JSON.stringify(Object.assign({}, built.summary, { sizes: built.accuracy })),
      'share.json': JSON.stringify(built.sharePhotos),
      plan: built.plan
    });
  }

  // What the phone calls with a model's answer (or a saved design file): the room after
  // the changes, with its plan and brief, or a plain reason why not. `earlierJson`: the
  // changes of the design that the answer is about, when it is not about the room as
  // scanned. They stay, the new ones come on top of them, and what is told (`log` and
  // `warnings`) is only what the new ones did.
  function applyReply(roomJson, replyText, tapeJson, earlierJson) {
    var room = typeof roomJson === 'string' ? JSON.parse(roomJson) : roomJson;
    var earlier = (earlierJson && JSON.parse(earlierJson)) || [], tape = tapeJson ? JSON.parse(tapeJson) : null;
    var parsed = parseEdits(replyText);
    if (!parsed) return JSON.stringify({ ok: false, message: 'No list of changes was found. The answer needs the JSON block with "edits".' });
    var r = applyEdits(earlier.length ? applyEdits(room, earlier).room : room, parsed), name = String(parsed.name || 'Design').slice(0, 80);
    var shown = pickPhotos(r.room, 8), pl = plan(r.room, { design: name, photos: shown });
    return JSON.stringify({
      ok: true, name: name, notes: parsed.notes || null, edits: earlier.concat(parsed.edits),
      log: r.log, warnings: r.warnings, room: r.room, summary: summary(r.room),
      plan: pl, svg: svg(pl), drawing: drawing(r.room, { design: name, tape: tape }),
      brief: brief(r.room, { design: name, photos: shown, embed: true, tape: tape })
    });
  }

  return {
    FORMAT: FORMAT, VERSION: VERSION,
    fromRoomPlan: fromRoomPlan, buildPackage: buildPackage, files: files, edgesJob: edgesJob, applyReply: applyReply,
    brief: brief, slim: slim, plan: plan, svg: svg, drawing: drawing, summary: summary,
    applyEdits: applyEdits, parseEdits: parseEdits, check: check,
    measures: measures, measuresText: measuresText, measuresPackage: measuresPackage, spaces: spaces, feet: feet, shown: shown, shownPm: shownPm,
    tapeParse: tapeParse, tapeText: tapeText, tapeDoubt: tapeDoubt,
    dayOf: dayOf, find: find, namer: namer, footprint: footprint, wallEnds: wallEnds, wallOut: wallOut, wallBand: wallBand, WALL: WALL, rectCorners: rectCorners,
    nearestWall: nearestWall, bounds: bounds, pickPhotos: pickPhotos, describePhotos: describePhotos,
    project: project, unproject: unproject, fillFor: fillFor, shapeName: shapeName, wordsOf: wordsOf, symbol: symbol,
    math: { mul: mul, xf: xf, rotY: rotY, translation: translation, invRigid: invRigid, polyArea: polyArea, inPoly: inPoly, polysOverlap: polysOverlap, r1: r1 }
  };
});
