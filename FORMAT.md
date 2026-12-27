# The Roomprint format, version 0.1

A scanned room is a folder. Everything in it is a common file type, so nothing depends on
one program or one AI.

```
room-2026-12-23-181502/
  raw.json            what the phone measured, untouched (the source of truth)
  photos/001.jpg ...  camera pictures, upright
  depth/001.f32       distance per pixel for that picture: 32-bit floats, metres, row by row
  depth/001.u8        confidence per pixel: 0 low, 1 medium, 2 high (when the phone gives it)
  room.usdz           Apple's 3D model of the room
  capturedroom.json   Apple's own result, kept for re-reading later
  mesh.ply            the phone's triangle mesh, if it built one (scan coordinates)

  alignment.json      how the photos are lined up with the plan      } worked out from the
  lidar.json          the sizes measured again from the depth maps   } depth maps and
  edges.json          the sizes measured again in the photos         } the photos
  tape.json           sizes a person measured by hand
  designs/NAME.json   a design: a named list of edits on top of the scan

  room.json           the room in plan coordinates                   } rebuilt from all of
  ROOM.md             the room in words and tables, with the edit    } the above; can be
                      guide at the end                               } thrown away and
  floorplan.svg       a labelled plan                                } made again
  floorplan.png       the same as a picture                          }
  drawing.json        the plan for a touch screen                    }
  summary.json        title, area, size, accuracy                    }
  share.json          the photos picked for an AI                    }

  surfaces/           what the floor, the walls and the fronts of the cabinets really look like,
                      as pictures put together from the photos (made by the phone, or by the Mac when a scan has none)
  surfaces.json       which picture belongs where, and the real colour of everything
  built.json          which version of the logic made the files above, from which raw.json and
                      tape.json (`of`: their dates), how long the LiDAR check took, what went wrong
                      (`lidarProblem`, `edgesProblem`) and with which build of the app (`app`)

  underway.json       a scan that is still being made, written down every few seconds   } the phone's own notes;
  unfinished.json     which step is at work on this scan right now                      } none of them is copied
  arranging.json      an arrangement that has not been kept or thrown away yet          } to the Mac
  tape-unreadable.json   a tape.json that could not be read, moved out of the way       }
```

`underway.json` is a raw.json as far as it goes. When a scan was broken off, by a flat battery for one, the next
start of the app makes a scan of it, provided there are two walls and five photos. A step in `unfinished.json`
that is still there when the app starts again did not come to its end. When the app crashed in it (then there is a
file `crashed-RUN` in Documents/debug), or it was cut off three times running with the app in front, it is left out
for that scan until there is a newer build of the app. Otherwise it is simply done again.

Three functions make the worked-out files, and the phone and the Mac both call them, so both
write the same bytes (compared on the first real scan and on the sample room, 2026-12-25). Only in
`edges.json` do an iPhone and a Mac differ a little: by up to 1.6 cm, always inside the ± (2026-12-26):

- `Roomprint.lidar.processFiles(raw, read)` in `roomprint-lidar.js` gives the text of
  `alignment.json` and `lidar.json`.
- `PhotoEdges.measure(folder, job)` in `PhotoEdges.swift` gives the text of `edges.json`. What
  to measure (`job`) comes from `Roomprint.edgesJob(raw, alignment)`. On the Mac
  `tools/roomprint` builds a small program from that same Swift file the first time it needs it
  (kept in `~/Library/Caches/Roomprint`). Without Xcode there is no `edges.json`, and those
  sizes stay the scanner's.
- `Roomprint.files(raw, { alignment, lidar, edges, tape })` in `roomprint-core.js` gives the text of
  `room.json`, `ROOM.md`, `floorplan.svg`, `drawing.json`, `summary.json` and `share.json`.

The phone runs them when a scan ends, and again by itself whenever the logic has changed
since (`built.json` says which version made the files). What went wrong is tried once more by every
newer build of the app. On the Mac, `roomprint check ID`
runs all three, and `roomprint pull` and `roomprint import` run them on what they bring in.

## Coordinates

All lengths are metres.

- **x** runs to the right on the plan, **z** runs down the plan, **y** is height above the floor.
- (0, 0) is the top-left corner of the room's bounding box. The floor is y = 0.
- **yaw** is in degrees, counter-clockwise seen from above. At yaw 0 a thing's width runs
  along x and its depth along z. The front of a thing faces +z at yaw 0 (down the plan), +x at yaw 90.
- The scan is turned so the walls run square to the page and the room is wider than deep.
  `scanToRoom` in `room.json` is the 4×4 matrix (16 numbers, column by column) that takes a
  point from the phone's own frame to these coordinates.

## room.json

```
format, version        "roomprint", "0.1"
id, name, capturedAt, source{device, system, method, app}, units, axes
                       capturedAt is the time where the scan was made, 2026-12-25T21:26:31-05:00; older scans have …Z
floor   { id: "floor", outline: [[x, z] ...], outlineSource, color?, material? }
walls   [ { id: "wall-1", width, height, center: [x, y, z], yaw, confidence, scanHeight?, heightPm?, curved?, color?, material? } ]
openings[ { id: "door-1" | "window-1" | "opening-1", kind, width, height, center, yaw, wall, isOpen?, measured? } ]
objects [ { id: "sofa-1", kind, label, size: [width, height, depth], center: [x, y, z], yaw,
            confidence, attributes?, on?, added?, color?, material?, notes?, measured? } ]
photos  [ { id: "photo-01", file, position: [x, y, z], lookingDeg, pitchDeg, looking, sees: [ids],
            cameraToRoom: [16], intrinsics: [fx, fy, cx, cy], imageSize: [w, h], rotation, turning?, depth?, unplaced? } ]
sections[ { label, center: [x, z] } ]      the scanner's guess at the kind of space
sensors { photos, depthMaps, mesh? }
ceiling { height, low, high, places, by: "lidar", pm, scan, apart?, unseen? }      when the depth maps saw the ceiling
otherStoreys?          how many storeys of the scan were left out: a plan shows one, the one with the most wall
lidar   { photos, points, walls: { "wall-5": { front: { off, spread, photos, cover } } } }
```

- Walls are numbered clockwise on the plan, starting from the top. Other things are
  numbered per kind in reading order.
- `center` is the middle of the thing, so a thing's underside is at `center[1] - size[1] / 2`.
- `on` names the thing an object stands on (a television on a cabinet).
- `added: true` marks things a design put in.
- Where the depth points settled a size, the room carries that figure and says so:
  `measured: { height: { by: "lidar", pm: 0.01, scan: 0.79, photos: 8 } }` on a thing means
  its height in `size` is the LiDAR's, good to ±1 cm, and the scanner had said 0.79 m. A
  table seen from enough sides has `width` and `depth` there too, and its `center` is moved to
  the middle of what was measured.
- Apple's scanner gives all walls of a scan one height. A wall's `height` is that of the ceiling of the room it
  faces when that was measured, with the scanner's in `scanHeight`, and `heightPm` is its ±. In a room whose ceiling
  no photo saw, a wall has the usual height of the home and no `heightPm`: an estimate. `ceiling.apart` lists the rooms
  whose ceiling is not at the usual height, `{ name, height, pm, places }`, and `ceiling.unseen` names those not seen.
- A wall's `center` lies on its face, the side the room is on. How thick it is nobody measured; the plan and
  the model draw it 11 cm thick, behind that face.
- `curved: true`: the wall is round. It is drawn straight, and its length gets no ±.
- `by: "photos"` in `measured` says the same of a size that was measured in the photos: the
  `width` and `height` of a door, a window or an open doorway, the front of an appliance. Its
  `center` is moved to the middle of what was measured. Should the depth points and the photos
  both have settled one size and not agree, the room keeps the scanner's figure and `measured`
  has `{ by: "scan", doubt: true, lidar, photos }`: that one is to be checked by hand.
- `unplaced: true` marks a photo that could not be lined up with the plan. It is kept, but not
  used to colour, describe or measure the room.

### Photos and depth

- A photo's camera looks along its own −z axis, with +x to the right and +y up, in the
  sensor's native landscape frame. `cameraToRoom` places that frame in the room.
- `intrinsics` and `imageSize` describe the native sensor image. The saved file is that
  image turned `rotation` degrees clockwise so it is upright.
- A depth value `d` at native pixel (u, v) is the point
  `cameraToRoom × ((u − cx) / fx · d, −(v − cy) / fy · d, −d)`.
  The depth map is smaller than the picture (256 × 192 in the first real scan); scale (u, v)
  by the size ratio first.
- `depth.offset`, when there, is how far the depth map lies off its photo, in depth pixels along
  the sensor's long and short sides: what the map has at (u, v), the photo has at
  (u, v) + offset. It is measured for each model of phone (`tools/depth-offset.js`); on the
  iPhone 17 Pro it is −0.8, −0.1, which is 9 mm at two metres.
- `turning` is how fast the phone was turning when the photo was taken, in degrees a second. Over
  about 20 the picture is blurred and its depth less exactly placed.
- `lookingDeg`: 0 is toward the right of the plan, 90 toward the top.

## The edit list

This is what an AI sends back, and what a design file holds.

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

| op | needs | also takes |
| --- | --- | --- |
| `move` | `id`, and `to: [x, z]` or `by: [dx, dz]` | `elevation` (underside above the floor) |
| `rotate` | `id`, and `yaw` or `by` (degrees) | |
| `resize` | `id`, `size: [width, height, depth]` | |
| `remove` | `id` | |
| `add` | `kind`, `size`, `at: [x, z]` | `label`, `yaw`, `elevation`, `color`, `material`, `notes`, `like` (the id of a scanned thing it is a copy of, so it is drawn as that one looks) |
| `set` | `id` (any thing, wall or `floor`) and one of `color`, `material`, `label`, `notes` | `null` clears a value |

- Edits are carried out in order. One that cannot be done is reported and skipped; the
  rest still happen.
- Walls, doors and windows cannot be moved, resized or removed in 0.1.
- The reader finds the JSON anywhere in a reply: bare, in a code fence or inside prose.
- After the edits, the things they touched are checked: `overlap`, `outside` (the floor
  outline), `blocks-door` (less than 0.7 m clear), `covers-window`, `below-floor`.
- What happened to each edit, and each warning, comes in two wordings: `message` with the ids,
  to give back to an AI ("moved sofa-1 to (2.60, 2.90)"), and `say` or, in feet, `sayFt` for a
  person ("Moved the sofa 0.50 m").

## raw.json

Written by the phone. Its measurements are never changed (renaming a room on the phone
rewrites its `name`, nothing else). It holds Apple RoomPlan's surfaces and objects as
they came (`category`, `dimensions`, `transform` as 16 numbers column by column,
`confidence`, `id`, `parent`, `attributes`, floor `corners`), plus the kept `photos` with
their camera `transform`, `intrinsics`, `imageSize`, `rotation`, `time`, `turning` and `depth` files,
in the phone's own frame. `rawFormat` is `"roomprint-raw"`. A surface or object may have its `story` (0, 1 ...)
and a round wall its `curve`. `stoppedEarly` says in a few words why the scanner stopped by itself, when it did.
`fingerprint`, in the sample room only, tells an old sample on somebody's phone from a new one.

## alignment.json

`{ "version": 1, "groups": [ { "first": 1, "last": 121, "matrix": [16 numbers] or null, ... } ] }`.

The scanner turns and shifts its finished model when a scan ends, so the camera positions it
recorded no longer fit the plan; and a scan that was interrupted carries on a little off.
Each run of photos is fitted to the plan's walls by itself. `first` and `last` count photos
from 1. `matrix` (column-major) is applied after `scanToRoom` to the photos of that group so
that their depth lands on the plan. `null` (with `why`) means the group could not be placed.
A fitted group also says what was done and how well: `turnedDeg`, `movedX`, `movedY`,
`movedZ`, `errorBefore` and `errorAfter` (the typical distance from a measured wall point to
the nearest wall, metres) and `onWall` (the share of those points within 10 cm of a wall).
A group is placed only when `errorAfter` is under 6 cm and `onWall` is over 0.6.

A few photos of one wall say how far away that wall is, but not where along it they were taken. Such a group is not
fitted by itself: it goes where the nearest well fitted group went (`as` names it), or stays where the phone thought
it was when that is good enough (`kept: true`), and otherwise is not placed.

## lidar.json

The sizes the depth points can settle, measured again from them. Only high-confidence
depth is used. Every second depth pixel each way is read (`stride: 2`).

```
version, photos, points, stride
floor   { photos, spread }                       the floor is level 0; how flat the points say it is
ceiling { m, low, high, places, photos, spread, scan, cells: [[x, z, height, photos] ...], others?: [[x, z, height, photos] ...] }
tops    { "table-3": { m, spread, photos, cover, scan,       the top of a flat-topped thing
                       width?, depth?: { m, error, photos, both, scan, wall? }, shift?: [x, z] } }
walls   { "wall-20": { front | back: { off, spread, photos, cover } } }
```

- `ceiling.m` is the typical height above the floor over `places` half-metre squares of
  ceiling; `low` and `high` are the range across them, `scan` is the scanner's one figure. `others` are the squares
  that lie 15 cm or more away from the typical height: a lower bathroom, a beam.
- A top's `m` is its height above the floor; `cover` is the share of its footprint the
  points covered; `scan` is the scanner's figure.
- A top's `width` and `depth` are from where the top ends in the depth maps, not from the
  scanner's box, which takes in the chairs at a table. `error` is how far out the figure may be
  (two standard errors), `both` counts the photos that saw both of its sides, `wall` names the
  wall it was measured up to, and `shift` is how far the middle of the top is from the middle of
  the scanner's box, in the box's own frame. They are given only for open edges (a table top
  with floor or a chair seen past it), only when `error` is 5 cm or less, or 8 cm when that is
  enough to show the scanner wrong. A cabinet's solid front gives no such edge: the depth map
  rounds it off by several centimetres, so a cabinet keeps the scanner's width and depth.
- A wall's `off` is how far out from the scanner's wall line its real surface was found
  (metres), on the side it was seen from; `cover` is the share of its length the points covered.
- `spread` is the scatter of the points about the figure, as a standard deviation.

## edges.json

The sizes the photos can settle: the width and height of doors, windows and open doorways, the
width of ovens (ranges) and dishwashers, and the height of refrigerators. At two metres a pixel
of a photo is 2 mm and one of a depth map 11 mm. In two real scans the scanner drew doors 2 to
11 cm higher than the photos show them: it takes some of the casing in.

```
version, photos
lens      { focal, x, y, bend1, bend2 }
openings  { "door-1": { width?: { m, error, photos }, along?, height?: { m, error, photos }, foot? } }
boxes     { "oven-1": { width?, along?, height?, foot? } }
```

- An opening is measured from jamb to jamb at the face of the wall, and from the floor to the
  lower edge of the head; a window from sill to head. That is the hole the door sits in: a door
  leaf is about 6 mm narrower. An appliance is measured across its front.
- `error` is the ±. The app shows it rounded up to whole centimetres, and shown like that it is
  meant to hold the true size at least 95 times in 100. In 80 made-up rooms that nothing had been
  learned from it held 98 % of 447 widths and 99.5 % of 427 heights (2026-12-26). Those rooms
  (`tests/edges.test.sh` draws a few more) copy blur, noise, casings, clutter and a phone that is
  a little wrong about where it is. It has not been checked with a tape in a real room yet. A
  refrigerator's width did not reach that and is not given. The ± is never under 1 cm. Above 4 cm
  (3 cm for an appliance's width) nothing is claimed and the scanner's figure stays.
- `photos` counts the photos that show the worse of the two ends. Two are needed.
- `along` is how far the middle lies from the scanner's, in the direction the width runs. `foot`
  is the height of a window's lower edge above the floor, and 0 for what stands on the floor.
- Which of the many lines round a door is its side is decided by a table learned from made-up
  rooms (`tests/edges/learn.py`), starting from where the scanner saw it: a side is looked for
  within about 14 cm of the scanner's, and an appliance's width leans on the scanner's when the
  photos leave more than one place open. No standard size is put in.
- What is not there could not be measured: seen in one photo only, from too far aslant or too
  far away, hidden, or with two edges the photos do not choose between. A door is measured best
  when someone stood in front of it once, two metres away.
- `lens` is what the camera does to the picture beyond `intrinsics`, the same for every photo:
  the focal length is `1 + focal` times the one given, the middle is `x`, `y` saved pixels further
  right and down (in a saved photo 1440 pixels high), and a point at distance r from the middle
  (in focal lengths) lies at r·(1 + bend1·r² + bend2·r⁴).

## tape.json

Sizes measured by hand: `{ "version": 1, "tape": { "table-3": { "width": { "m": 1.8, "at": "ISO time" } } } }`.
Keys are `length`, `width`, `depth` or `height`, in metres; rooms are `space-1` onwards and the ceiling is
`ceiling`. `m` is null for a size that was taken back. When a scan is copied to the Mac again the later
entry of each wins. The scan's own numbers are never changed by it.

A size is typed the way a tape is read, and the phone and the Mac take in exactly the same
things because both ask the shared logic:

- `Roomprint.tapeParse(text, units)` gives metres, or null when the text is not a size.
  With `'m'` the text is centimetres (`208`, `207.5`, `207,5`), or metres or millimetres when
  it says so (`2.08 m`, `2075 mm`). With `'ft'` it is inches (`81.5`, `81⅞`, `81 7/8`) or feet
  and inches (`6' 9⅞`, `6 ft 9.5 in`, `12'`). A slip such as `6 9`, `6' 13` or `8/8` is refused,
  not guessed at.
- `Roomprint.tapeText(m, units)` writes a size the way it would be typed: `208` or `207.5`
  (to the millimetre), `6' 9⅞` or `5' 11 9/16` (to the sixteenth of an inch).
- `Roomprint.tapeDoubt(m, app)` is true when a typed size is under half or over twice what
  the app measured. Such a size is not refused; the person is asked once before it is kept,
  because a number typed in the wrong unit would otherwise be shown everywhere as the truth.

## How sure a size is

`Roomprint.measures(room, { tape })` lists every size, grouped for a person to read (rooms,
doors and windows, furniture by room, walls), and says how each is known. The measurements
screens, the dimension lines on the plan and the tables in `ROOM.md` all come from it.

```
{ key, m, by, sure, pm?, scan?, lidar?, photos?, tape?, off?, agrees?, range?, shared?, note, noteFt }
```

| `sure` | what it means | how it is shown |
| --- | --- | --- |
| `tape` | a person measured it; `off` is how far the app had been | the figure, marked "tape" |
| `lidar` | measured again, from the depth points (`by` is `lidar`) or in the photos (`by` is `photos`), good to ± `pm` (rounded up, never down) | the figure with "±1 cm" |
| `agrees` | the scanner's figure, and the depth points back it | the same |
| `differs` | the scanner's figure, and the depth points say otherwise (`lidar` has theirs) | the figure with a warning |
| `scan` | the scanner's own estimate, with nothing to check it against | "≈" before the figure |
| `design` | a size a design gave to something it added | the figure |

`m` is the best figure there is: tape first, then LiDAR, then the photos, then the scanner. `note` and
`noteFt` say the same in a few plain words, in metres and in feet and inches.

`accuracy` beside the groups counts them, and words it: `{ checked, lidar, agrees, differs,
rough, photos, typical?, worst?, scannerTypical?, scannerWorst?, message, messageFt }`. `lidar` counts
every size measured again and `photos` how many of those were measured in the photos. `typical` and
`worst` are how far the app was from the tape; `scannerTypical` and `scannerWorst` are how
far the scanner was from the depth points or the photos, where both measured the same thing.

## drawing.json

The plan for a screen a person touches, from `Roomprint.drawing(room, { tape })`. Lengths
stay in metres, so the screen can zoom and keep its lines and lettering one size. Each item
has a role in place of a colour, so the screen can be light or dark. Anything with an `id`
can be picked, and the id is the one in `measures`.

```
{ name, design?, bounds: [x0, z0, x1, z1], thick, whole: [a, b], items: [...] }
        `thick`: how thick walls are drawn, metres. `whole`: how many points a metre takes on a phone
        that shows the whole plan upright, and on its side; the rooms' names are placed for that
{ t: "poly", role, id?, pts: [[x, z] ...], closed, kind?, fill?, own?, added?, unsure?, face?, at?, yaw?, look? }
        roles: floor, thing, wall, gap, door, swing, window, opening
        `own`: `fill` is a colour a design gave it, not the usual one for its kind
        `face`, on a wall and on the gap of a door or window: its two ends on the side that was measured
        a thing has `at` (its middle), `yaw`, and `look`: the strokes it is drawn with, in its own frame
{ t: "text", role: "room", id, x, z, s, lines, sub, subFt, area, areaFt, box: [x0, z0, x1, z1], closer?, turned }
        a room's name where it hides the least; `lines` is the name as lettered (a long one in two).
        `closer` is a list of [zoom, x, z]: from that zoom on (1.6, 2.5, 4 times the whole plan)
        the name hides less at x, z, because zoomed in the lettering is smaller against the room.
        `turned` has the same three, x, z and closer, for a plan shown standing on its side
{ t: "text", role: "name", id, x, z, s, w, h, hide? }
        a thing's name, at the middle of the part of it that nothing stands on and no wall runs
        through; w, h are that part's size; `hide` when there is next to none
{ t: "dim", of, key, a: [x, z], b: [x, z], out: [nx, nz], s, ft, sure }
        a dimension line beside a-b on its `out` side, with the best figure there is in
        metres (`s`) and in feet and inches (`ft`); `of` is null for the whole plan
{ t: "spot", id, x, z, deg }
        where a photo was taken and which way it looked
```

## surfaces.json

What the floor, the walls and the fronts of the furniture really look like, put together from the photos
by `ios/Roomprint/Scan/Surfaces.swift`. The phone makes them for its own scans. The Mac viewer makes them, with the
same code, for a scan that has none or whose plan has changed since (`tools/surfaces.js`; it needs Xcode), and
`tools/surfaces.sh make SCAN-FOLDER` does so by hand. The pictures are in `surfaces/`. All of it can be thrown away
and made again. What the viewer makes of the sample room goes into `~/Roomprint/samples`, not into this project.

```
{
  "format": "roomprint-surfaces", "version": 2, "made": "2026-12-26T23:03:35Z",
  "of": "c7138e9a3ef5188c",                 stands for the plan and the camera places they were made from
  "photos": 12, "seconds": 0.6,             how many photos could be used (0: none was of any use), and the time it took
  "usual": { "floor": "#b58f65", "wall": "#e4e2dd", "door": "#805a3a" },
  "floor": { "file": "surfaces/floor.jpg", "at": [0, 0], "size": [5.2, 3.8], "pixels": [1040, 760],
             "seen": 0.372, "color": "#b58f65" },
  "walls": [ { "id": "wall-1", "file": "surfaces/wall-1.jpg", "size": [5.2, 2.601], "pixels": [1040, 520],
               "seen": 0.551, "color": "#e5e4df" },
             { "id": "wall-7", "side": "back", ... } ],
  "openings": [ { "id": "door-1", "seen": 0.798, "color": "#805a3a" },
                { "id": "window-2", "seen": 0.9, "covered": true, "color": "#b9ada0" } ],
  "things": [ { "id": "table-1", "color": "#bf9260", "top": "#d8a66d",
                "faces": { "top": { "at": [4, 4], "size": [311, 178], "seen": 0.778 } } } ],
  "fronts": { "file": "surfaces/fronts.jpg", "pixels": [558, 792] }
}
```

- **Floor**: from straight above. `at` is the (x, z) of its top left corner in the plan, `size` is in metres.
- **Walls**: as someone in the room sees them, doors and windows included. A wall with floor on both sides
  has a second picture, `"side": "back"`. `covered`: a curtain or a blind hangs before that window.
- **Things**: `color` is what most of it looks like, `top` its top where that differs. `faces` are its flat
  sides on the picture `fronts`, in dots from the top left; only sides that were mostly seen are there.
- **`seen`** is the share that some photo shows. The rest is filled in to look right: it is no proof of what is there.
- **Colours** have the light of the room taken out as far as that can be known. Good for a picture, not for ordering paint.
- They are made again when `version` goes up or `of` no longer fits the plan. While that goes on there is
  a folder `surfaces.part/`; the old pictures stay until the new ones are complete.
