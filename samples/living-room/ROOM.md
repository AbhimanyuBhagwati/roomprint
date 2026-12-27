# Sample living room

A measured description of a real room, made with a made-up sample (no phone involved) in the same shape as an Apple RoomPlan scan, 2026-12-23. File format: roomprint 0.1.

## How to read the numbers

- Every length is in metres.
- Positions are on a floor plan seen from above: **x** runs to the right, **z** runs down the page. (0, 0) is the top-left corner of the room's bounding box.
- Heights are measured up from the floor.
- **yaw** is the turn of a thing in degrees, counter-clockwise seen from above. At yaw 0 its width runs along x and its depth along z.
- Furniture is recorded as boxes. At yaw 0 the front of a thing (the side you sit down from, or open) faces +z, down the plan; at yaw 90 it faces +x, right; at 180 up the plan; at -90 left.

## Summary

- Floor area: 19.76 m² (outline from: floor corners (floor frame))
- Bounding box: 5.20 m wide (x) by 3.80 m deep (z)
- Ceiling height: 2.60 m above the floor, measured from the depth points in 9 places. (The scanner's own single figure was 2.60 m.)
- 4 walls, 1 door, 3 windows, 1 open doorway, 11 objects
- Floor outline, corner by corner: (0.00, 0.00) → (5.20, 0.00) → (5.20, 3.80) → (0.00, 3.80)
- The scanner labelled this space: livingRoom around (2.30, 2.60); diningRoom around (4.20, 1.60)

## Walls

| id | side of plan | from (x, z) | to (x, z) | length | height | has | finish |
| --- | --- | --- | --- | --- | --- | --- | --- |
| wall-1 | top | (0.00, 0.00) | (5.20, 0.00) | 5.20 | 2.60 | window-1, window-2 | – |
| wall-2 | right | (5.20, 3.80) | (5.20, 0.00) | 3.80 | 2.60 | opening-1 | – |
| wall-3 | bottom | (0.00, 3.80) | (5.20, 3.80) | 5.20 | 2.60 | window-3 | – |
| wall-4 | left | (0.00, 3.80) | (0.00, 0.00) | 3.80 | 2.60 | door-1 | – |

## Doors, windows and open doorways

| id | in wall | width × height | centre (x, z) | bottom edge above floor | from the wall's "from" end | note |
| --- | --- | --- | --- | --- | --- | --- |
| window-1 | wall-1 | 1.20 × 1.20 | (1.00, 0.00) | 0.90 | 1.00 to its centre | – |
| window-2 | wall-1 | 0.90 × 1.20 | (4.50, 0.00) | 0.90 | 4.50 to its centre | – |
| door-1 | wall-4 | 0.85 × 2.04 | (0.00, 3.00) | 0.00 | 0.80 to its centre | was closed during the scan |
| opening-1 | wall-2 | 0.90 × 2.10 | (5.20, 3.00) | 0.00 | 0.80 to its centre | – |
| window-3 | wall-3 | 1.60 × 1.00 | (2.30, 3.80) | 1.10 | 2.30 to its centre | – |

## Furniture and fixtures

| id | what | width × depth × height | centre (x, z) | yaw | underside above floor | nearest wall | notes |
| --- | --- | --- | --- | --- | --- | --- | --- |
| armchair-1 | armchair | 0.80 × 0.80 × 0.80 | (0.95, 2.15) | 150° | 0.00 | 0.40 from wall-4 | – |
| chair-1 | dining chair | 0.45 × 0.48 × 0.90 | (3.55, 1.30) | 90° | 0.00 | 1.08 from wall-1 | – |
| chair-2 | dining chair | 0.45 × 0.48 × 0.90 | (4.85, 1.30) | -90° | 0.00 | against wall-2 | – |
| chair-3 | dining chair | 0.45 × 0.48 × 0.90 | (3.55, 1.90) | 90° | 0.00 | 1.41 from wall-2 | – |
| chair-4 | dining chair | 0.45 × 0.48 × 0.90 | (4.85, 1.90) | -90° | 0.00 | against wall-2 | – |
| sofa-1 | sofa | 2.10 × 0.95 × 0.85 | (2.30, 3.30) | 180° | 0.00 | against wall-3 | – |
| storage-1 | cabinet | 1.60 × 0.42 × 0.50 | (3.00, 0.25) | 0° | 0.00 | against wall-1 | height measured ±1 cm |
| storage-2 | shelves | 0.80 × 0.35 × 1.90 | (0.20, 1.20) | 90° | 0.00 | against wall-4 | – |
| table-1 | dining table | 1.41 × 0.80 × 0.75 | (4.20, 1.60) | 90° | 0.00 | 0.61 from wall-2 | width measured ±4 cm; depth measured ±5 cm; height measured ±1 cm |
| table-2 | coffee table | 1.10 × 0.60 × 0.42 | (2.30, 2.20) | 0° | 0.00 | 1.30 from wall-3 | width measured ±2 cm; depth measured ±2 cm; height measured ±1 cm |
| tv-1 | television | 1.25 × 0.08 × 0.72 | (3.00, 0.20) | 0° | 0.50 | 0.16 from wall-1 | on storage-1 |

## Photos

Taken by the phone during the scan. Colours, materials, rugs, pictures, plants and small things appear only here, not in the tables.

| file | taken from (x, z) | camera height | looking | shows |
| --- | --- | --- | --- | --- |
| 01.jpg | (2.00, 1.90) | 1.45 | toward the right of the plan (0°) | chair-1, chair-2, chair-3, chair-4, table-1, opening-1 |
| 07.jpg | (3.40, 1.90) | 1.45 | toward the left of the plan (180°) | armchair-1, storage-2, door-1 |
| 13.jpg | (0.75, 0.75) | 1.45 | toward the bottom-right of the plan (-40°, tilted down 28°) | chair-3, chair-4, sofa-1, table-1, table-2, opening-1 |
| 14.jpg | (2.20, 0.75) | 1.45 | toward the bottom of the plan (-87°, tilted down 31°) | sofa-1, table-2 |
| 15.jpg | (3.75, 0.65) | 1.45 | toward the bottom-left of the plan (-133°, tilted down 28°) | armchair-1, chair-1, sofa-1, table-2, door-1, window-3 |
| 16.jpg | (3.90, 3.20) | 1.45 | toward the top-left of the plan (151°, tilted down 28°) | armchair-1, storage-2, table-2, window-1 |
| 17.jpg | (0.60, 3.25) | 1.45 | toward the top-right of the plan (31°, tilted down 28°) | chair-1, chair-2, chair-3, chair-4, storage-1, table-1, table-2, tv-1, window-2 |
| 18.jpg | (3.10, 2.95) | 1.45 | toward the top-right of the plan (52°, tilted down 24°) | chair-1, chair-2, chair-3, chair-4, table-1, window-2 |

"Looking" angles: 0° is toward the right of the plan, 90° toward the top. "Shows" is worked out from the camera position and may miss things that are hidden behind furniture.

## How sure the numbers are

- The ceiling height and every size marked "measured ±" were taken again from the phone's depth points: heights against the floor seen in the same photos, widths and depths from where the top of the thing ends. The ± is how far those readings scattered.
- Everything else is the scanner's own estimate. Where the depth points could check it in this scan, it was 0 cm off typically and 0.6 cm at worst.
- Measure by hand before buying anything that has to fit exactly.

## What this scan does not know

- Only walls, doors, windows and the furniture types the scanner recognises are listed. Rugs, lamps, plants, pictures, curtains and clutter are not in the tables.
- Each object is a box around the real thing, so an L-shaped sofa or a round table takes up less floor than its box.
- Wall thickness, sockets, radiators, pipes and anything inside cupboards are unknown.

## Proposing changes

To change the room, answer with one JSON object like the one below. The Roomprint app
and viewer read it, carry out each edit and warn about overlaps, blocked doors and
anything pushed outside the floor.

```json
{
  "roomprintEdits": "0.1",
  "name": "A short name for this design",
  "notes": "One or two sentences on why",
  "edits": [
    { "op": "move",   "id": "sofa-1", "to": [2.40, 3.10] },
    { "op": "rotate", "id": "sofa-1", "yaw": 90 },
    { "op": "remove", "id": "chair-2" },
    { "op": "resize", "id": "table-1", "size": [1.60, 0.75, 0.80] },
    { "op": "add",    "kind": "desk", "label": "standing desk", "size": [1.40, 0.75, 0.70], "at": [0.90, 0.45], "yaw": 0, "color": "#c8a06a" },
    { "op": "set",    "id": "wall-2", "color": "#dfe7dc", "material": "matte paint" }
  ]
}
```

- `to` and `at` are the centre of the thing on the plan, [x, z] in metres. `by` moves it by [dx, dz] instead.
- `size` is [width, height, depth] in metres. At yaw 0 the width runs along x and the depth along z.
- `yaw` is in degrees, counter-clockwise seen from above. `rotate` also takes `by`.
- `elevation` (on `add` and `move`) is the height of the underside above the floor; it is 0 unless given.
- The viewer draws real shapes for these kinds: sofa, armchair, chair, bar stool, bench, bed, crib, table, round table, coffee table, desk, nightstand, dresser, cabinet, sideboard, shelves, bookcase, wardrobe, tv, floor lamp, table lamp, pendant lamp, plant, christmas tree, rug, round rug, picture, mirror, curtain, fridge, oven, stove, washer. Other kinds are drawn as a plain box.
- A rug is 0.01 high. Pictures, mirrors, wall shelves and pendant lamps need an `elevation`. Something standing on a table needs the height of the table as its `elevation`.
- `material` on the floor may be wood or tile, and is drawn that way.
- `set` works on anything, including walls and `floor`, and takes `color`, `material`, `label` and `notes`.
- Walls, doors and windows cannot be moved in this version. Say so in `notes` if a design needs it.
- Use only ids from the tables above. New things get their id from `kind` (desk-1, lamp-1 ...).

## The same room as data

```json
{"format":"roomprint","version":"0.1","id":"sample-living-room","name":"Sample living room","capturedAt":"2026-12-23T12:00:00Z","source":{"device":null,"system":null,"method":"a made-up sample (no phone involved) in the same shape as an Apple RoomPlan scan","app":"tools/make-sample.js"},"units":"metres","axes":"x right on the plan, z down the plan, y up from the floor; origin at the top-left corner of the bounding box, floor level; yaw in degrees, counter-clockwise seen from above","floor":{"id":"floor","outline":[[0,0],[5.2,0],[5.2,3.8],[0,3.8]],"outlineSource":"floor corners (floor frame)"},"walls":[{"id":"wall-1","kind":"wall","width":5.2,"height":2.601,"center":[2.6,1.301,0],"yaw":0,"confidence":"high"},{"id":"wall-2","kind":"wall","width":3.8,"height":2.601,"center":[5.2,1.301,1.9],"yaw":90,"confidence":"high"},{"id":"wall-3","kind":"wall","width":5.2,"height":2.601,"center":[2.6,1.301,3.8],"yaw":0,"confidence":"high"},{"id":"wall-4","kind":"wall","width":3.8,"height":2.601,"center":[0,1.301,1.9],"yaw":90,"confidence":"high"}],"openings":[{"id":"window-1","kind":"window","width":1.2,"height":1.2,"center":[1,1.5,0],"yaw":0,"confidence":"high","wall":"wall-1"},{"id":"window-2","kind":"window","width":0.9,"height":1.2,"center":[4.5,1.5,0],"yaw":0,"confidence":"high","wall":"wall-1"},{"id":"door-1","kind":"door","width":0.85,"height":2.04,"center":[0,1.02,3],"yaw":90,"confidence":"high","isOpen":false,"wall":"wall-4"},{"id":"opening-1","kind":"opening","width":0.9,"height":2.1,"center":[5.2,1.05,3],"yaw":90,"confidence":"high","wall":"wall-2"},{"id":"window-3","kind":"window","width":1.6,"height":1,"center":[2.3,1.6,3.8],"yaw":0,"confidence":"high","wall":"wall-3"}],"objects":[{"id":"armchair-1","kind":"armchair","label":"armchair","size":[0.8,0.8,0.8],"center":[0.95,0.4,2.15],"yaw":150,"confidence":"medium","attributes":{"SofaType":"singleSeat"}},{"id":"chair-1","kind":"chair","label":"dining chair","size":[0.45,0.9,0.48],"center":[3.55,0.45,1.3],"yaw":90,"confidence":"high","attributes":{"ChairType":"dining","ChairLegType":"four","ChairArmType":"missing","ChairBackType":"existing"}},{"id":"chair-2","kind":"chair","label":"dining chair","size":[0.45,0.9,0.48],"center":[4.85,0.45,1.3],"yaw":-90,"confidence":"high","attributes":{"ChairType":"dining","ChairLegType":"four","ChairArmType":"missing","ChairBackType":"existing"}},{"id":"chair-3","kind":"chair","label":"dining chair","size":[0.45,0.9,0.48],"center":[3.55,0.45,1.9],"yaw":90,"confidence":"high","attributes":{"ChairType":"dining","ChairLegType":"four","ChairArmType":"missing","ChairBackType":"existing"}},{"id":"chair-4","kind":"chair","label":"dining chair","size":[0.45,0.9,0.48],"center":[4.85,0.45,1.9],"yaw":-90,"confidence":"high","attributes":{"ChairType":"dining","ChairLegType":"four","ChairArmType":"missing","ChairBackType":"existing"}},{"id":"sofa-1","kind":"sofa","label":"sofa","size":[2.1,0.85,0.95],"center":[2.3,0.425,3.3],"yaw":180,"confidence":"high","attributes":{"SofaType":"rectangular"}},{"id":"storage-1","kind":"storage","label":"cabinet","size":[1.6,0.5,0.42],"center":[3,0.25,0.25],"yaw":0,"confidence":"high","attributes":{"StorageType":"cabinet"},"measured":{"height":{"by":"lidar","pm":0.01,"scan":0.5,"photos":5}}},{"id":"storage-2","kind":"storage","label":"shelves","size":[0.8,1.9,0.35],"center":[0.2,0.95,1.2],"yaw":90,"confidence":"high","attributes":{"StorageType":"shelf"}},{"id":"table-1","kind":"table","label":"dining table","size":[1.406,0.75,0.799],"center":[4.195,0.375,1.603],"yaw":90,"confidence":"high","attributes":{"TableType":"dining","TableShapeType":"rectangular"},"measured":{"height":{"by":"lidar","pm":0.01,"scan":0.75,"photos":7},"width":{"by":"lidar","pm":0.04,"scan":1.4,"photos":5},"depth":{"by":"lidar","pm":0.05,"scan":0.8,"photos":5}}},{"id":"table-2","kind":"table","label":"coffee table","size":[1.102,0.42,0.602],"center":[2.301,0.21,2.2],"yaw":0,"confidence":"high","attributes":{"TableType":"coffee","TableShapeType":"rectangular"},"measured":{"height":{"by":"lidar","pm":0.01,"scan":0.42,"photos":13},"width":{"by":"lidar","pm":0.02,"scan":1.1,"photos":10},"depth":{"by":"lidar","pm":0.02,"scan":0.6,"photos":12}}},{"id":"tv-1","kind":"tv","label":"television","size":[1.25,0.72,0.08],"center":[3,0.86,0.2],"yaw":0,"confidence":"high","on":"storage-1"}],"sections":[{"label":"livingRoom","center":[2.3,2.6]},{"label":"diningRoom","center":[4.2,1.6]}],"photos":[{"id":"photo-01","file":"photos/01.jpg","position":[2,1.45,1.9],"lookingDeg":0,"pitchDeg":-14,"sees":["chair-1","chair-2","chair-3","chair-4","table-1","opening-1"]},{"id":"photo-02","file":"photos/02.jpg","position":[2.09,1.45,2.15],"lookingDeg":30,"pitchDeg":-14,"sees":["chair-1","chair-2","chair-3","chair-4","table-1","window-2"]},{"id":"photo-03","file":"photos/03.jpg","position":[2.35,1.45,2.33],"lookingDeg":60,"pitchDeg":-14,"sees":["chair-1","storage-1","tv-1","window-2"]},{"id":"photo-04","file":"photos/04.jpg","position":[2.7,1.45,2.4],"lookingDeg":90,"pitchDeg":-14,"sees":["storage-1","tv-1"]},{"id":"photo-05","file":"photos/05.jpg","position":[3.05,1.45,2.33],"lookingDeg":120,"pitchDeg":-14,"sees":["window-1"]},{"id":"photo-06","file":"photos/06.jpg","position":[3.31,1.45,2.15],"lookingDeg":150,"pitchDeg":-14,"sees":["storage-2","window-1"]},{"id":"photo-07","file":"photos/07.jpg","position":[3.4,1.45,1.9],"lookingDeg":180,"pitchDeg":-14,"sees":["armchair-1","storage-2","door-1"]},{"id":"photo-08","file":"photos/08.jpg","position":[3.31,1.45,1.65],"lookingDeg":-150,"pitchDeg":-14,"sees":["armchair-1","door-1"]},{"id":"photo-09","file":"photos/09.jpg","position":[3.05,1.45,1.47],"lookingDeg":-120,"pitchDeg":-14,"sees":["sofa-1","window-3"]},{"id":"photo-10","file":"photos/10.jpg","position":[2.7,1.45,1.4],"lookingDeg":-90,"pitchDeg":-14,"sees":["sofa-1","window-3"]},{"id":"photo-11","file":"photos/11.jpg","position":[2.35,1.45,1.47],"lookingDeg":-60,"pitchDeg":-14,"sees":[]},{"id":"photo-12","file":"photos/12.jpg","position":[2.09,1.45,1.65],"lookingDeg":-30,"pitchDeg":-14,"sees":["chair-3","chair-4","opening-1"]},{"id":"photo-13","file":"photos/13.jpg","position":[0.75,1.45,0.75],"lookingDeg":-40,"pitchDeg":-28,"sees":["chair-3","chair-4","sofa-1","table-1","table-2","opening-1"]},{"id":"photo-14","file":"photos/14.jpg","position":[2.2,1.45,0.75],"lookingDeg":-87,"pitchDeg":-31,"sees":["sofa-1","table-2"]},{"id":"photo-15","file":"photos/15.jpg","position":[3.75,1.45,0.65],"lookingDeg":-133,"pitchDeg":-28,"sees":["armchair-1","chair-1","sofa-1","table-2","door-1","window-3"]},{"id":"photo-16","file":"photos/16.jpg","position":[3.9,1.45,3.2],"lookingDeg":151,"pitchDeg":-28,"sees":["armchair-1","storage-2","table-2","window-1"]},{"id":"photo-17","file":"photos/17.jpg","position":[0.6,1.45,3.25],"lookingDeg":31,"pitchDeg":-28,"sees":["chair-1","chair-2","chair-3","chair-4","storage-1","table-1","table-2","tv-1","window-2"]},{"id":"photo-18","file":"photos/18.jpg","position":[3.1,1.45,2.95],"lookingDeg":52,"pitchDeg":-24,"sees":["chair-1","chair-2","chair-3","chair-4","table-1","window-2"]},{"id":"photo-19","file":"photos/19.jpg","position":[3.95,1.45,2.66],"lookingDeg":180,"pitchDeg":-33,"sees":["armchair-1","sofa-1","storage-2","table-2","door-1"]}],"ceiling":{"height":2.601,"low":2.601,"high":2.601,"places":9,"by":"lidar","pm":0.01,"scan":2.6}}
```
