# Roomprint

Scan a room with an iPhone that has LiDAR, and get the room as something any AI can read,
any person can rearrange and measure, and both can pass back and forth.

Last changed 2026-12-27. Every figure below comes from the code, a test run or one of two
real scans. What has not been tried is listed under "Not tested".

![The made-up sample room in 3D in the Mac viewer; its floor, walls and window views are put together from its photos](docs/screens/mac/3d.jpg)

![Six screens of the iPhone app: the list of rooms, a sofa and its sizes on the plan, the room in 3D, inside the room, arranging, and the sizes in the dark](docs/screens/iphone.png)

**[All the screens of both apps](docs/screens/README.md)**. Every picture here shows the made-up sample room that comes with the apps.

## Opening it

**On the Mac:** in Finder choose **Go → Home**, open **Applications** (the one in your own
folder) and double-click **Roomprint**. It opens in the browser, at http://127.0.0.1:4780,
and only this Mac can reach it. Drag the icon to the Dock to keep it at hand.

**On the iPhone:** tap **Roomprint**. It needs iOS 26 or newer. With a free Apple ID, Apple lets the
app open for seven days only. After that, open the room menu at the top left of the Mac viewer and click
**Put the app on the iPhone**; the scans on the phone stay. The same menu shows the date.

## Scanning

1. Tap **Scan a room** and walk slowly round. One line under the picture says what to do next: slow down,
   look up at the ceiling once, or stand in front of a door or window for a moment so it can be measured.
2. Tap **Done**. The phone lines its photos up with the plan, measures again from the depth points and in the
   photos, and puts the pictures of the floor and the walls together. All of it happens on the phone; nothing
   is sent anywhere.
3. On the Mac, open the room menu and click **Copy scans from the iPhone**. It works by cable
   or over the same Wi-Fi, and copies only what the Mac does not have yet.

For the most exact sizes: turn slowly, look at each table and counter from two opposite sides
with its edges in view, stand about two metres in front of every door and window once, and point
the phone at the ceiling once in every room.

**A scan is not lost easily.** What there is of it is written down every few seconds, so after a flat battery
or a crash the next start keeps it. When Apple's scanner stops by itself, the room as far as it got is kept.
When the phone has no space left, the finished scan waits until there is some. The X asks before it throws anything away.
Should measuring a room ever bring the app down, that step is left out at the next start; **Sizes** says so, and
**Measure again** tries it once more. So does every newer version of the app, by itself. A file that is broken off or
gone is made again, and a photo that cannot be read is left out.

**After an update of the app** the rooms are measured again by themselves, one after the other: first the one that is
open, then the newest. They can be used meanwhile.

## How exact the sizes are

Apple's scanner draws a box round each thing. The box is a good first guess and often a few
centimetres off. Roomprint measures again from the raw depth points where they allow it, and
says for every size where it comes from:

| Mark | What it means |
| --- | --- |
| **by tape** | You measured it and typed it in. It wins over everything else |
| **±2 cm**, green | Measured from the LiDAR points, or the points agree with the scanner. The true size should be within the ± |
| **check**, amber | The points and the scanner disagree. Measure it by hand |
| **≈** | The scanner's own estimate, not checked by anything |

What is measured again:

- **From the depth points:** the height of the ceiling, room by room; the height of tables and counters; the width
  and depth of flat tops where their edges are in the open; the distance between walls whose surface was seen well.
- **In the photos,** which are about five times as fine: the width and height of doors, windows and open doorways,
  the width of ovens and dishwashers, the height of refrigerators. At least two photos have to show both ends.

Everything else, such as cabinets, chairs and most wall lengths, keeps the scanner's estimate and its ≈.

| | Whole home, 10:03 AM | Dining room and kitchen, 9:26 PM |
| --- | --- | --- |
| Floor | ≈ 89.3 m² | ≈ 62.4 m² |
| Photos, each with a depth map | 160 | 47 |
| Sizes that carry a ± | 13 of 191 | 12 of 98 |
| Ceiling | 2.41 m ±4 cm (scanner 2.47) | 2.40 m ±3 cm (scanner 2.44) |
| Dining table, width | 1.73 m ±6 cm (scanner 1.82) | ≈ 1.97 m |
| Dining table, depth | 0.95 m ±7 cm (scanner 1.12) | 0.87 m ±4 cm (scanner 1.08) |
| Dining table, height | 0.74 m ±1 cm (scanner 0.79) | 0.74 m ±2 cm (scanner 0.78) |
| A door, height | 2.05 m ±4 cm (scanner 2.14) | 1.95 m ±4 cm (scanner 2.04) |
| Scanner off, where it could be checked | 6.3 cm typically, 16.7 cm at worst | 6 cm typically, 21 cm at worst |

In the home no photo took in the ceilings of the bedroom, the bathroom and the small space, so the ten walls there
have an estimated height without a ±. These are the iPhone's own results of 2026-12-26. A Mac gets the same from the
depth points, to the last digit. In the photos it can differ by a centimetre or two, inside the ±, and find a size
or two more or fewer, because each reads a JPEG a little differently.

None of these has been compared with a tape measure yet. On made-up rooms, where the truth is known:

- **Depth points:** 42 sizes from 30 random part-scans all lay within their ±, the worst 3 cm off, while the
  pretend scanner was up to 22 cm off.
- **Photos:** in 80 rooms nothing had been learned from, 863 of 874 sizes lay within their ±. Half of them were
  within 0.6 cm. The worst was an oven, 6.3 cm off.

Measure by hand before buying or cutting anything.

Three findings from the real scans are built in:

- The depth map of the iPhone 17 Pro sits 0.8 pixels to one side of the photo (measured on 740
  edges in one scan and 379 in the other). It is corrected. `node tools/depth-offset.js
  SCAN-FOLDER` measures this for another phone.
- A photo taken while turning smears the edges. The recorder now waits for a calm moment, and
  widens the ± where the phone was turning.
- Apple's finished plan can lie at an angle to the photo positions (9 degrees in the first scan).
  Each part of a scan is fitted to the walls again: typical wall error 41 cm before, 2 cm after.

## The Mac viewer

It has the look of the iPhone app, light or dark, and shows the same room in the same way.

| | |
| --- | --- |
| ![The plan with a sofa picked: its sizes, its place and its gaps to the walls](docs/screens/mac/plan.jpg) | ![A coffee table in the hand, with its distances to the walls and the line it caught on](docs/screens/mac/moving.jpg) |
| ![Standing inside the room, with a small plan in the corner](docs/screens/mac/walk.jpg) | ![Every size with how sure it is, in the dark](docs/screens/mac/measurements-dark.jpg) |

- **Plan, 3D and Walk** show the same room, with its real floor, rug, walls, curtains, views from the windows and
  cabinet fronts. The phone's pictures of them come over with a scan. Where a scan has none, or its plan has changed, the Mac
  makes them with the phone's own code: 3 seconds for the whole home, and about 20 more the very first time.
- **Walk inside:** drag to look round, click the floor or the small plan to go there, or use W A S D. Walls and furniture
  are in the way, as they are at home.
- **Move things:** drag. A thing catches on walls and lines up with others; hold Option to
  move freely. R turns it, the arrow keys nudge it, Delete removes it, Command-Z undoes.
- **Type exact sizes and places** for the selected thing, and see its gaps to the walls.
- **Measurements** (S) lists every size with its mark. The tape button beside a row takes what
  your tape says, in centimetres or in feet, inches and fractions.
- **Ruler** (M): click two points. It catches corners.
- **Layers** (L): the real floor and walls, furniture, names, sizes, the measured points, and the spots where photos were
  taken. Click a spot to see its photo; **Stand here** then shows the room from that very place.
- **Add furniture** (A) from a list with pictures, or anything by its size.
- **Ask an AI** in plain words; the changes appear in the room. Claude gets the description, the
  plan and, if ticked, up to 12 photos of your home. A local Ollama model keeps everything on this
  Mac. **Use another AI** is copy and paste for any other chat.
- Changes are kept as named designs on top of the scan. The scan itself is never altered.
- Metres or feet, light or dark. Press **?** for all shortcuts.

## The iPhone app

Six of its screens are at the top of this page, [all of them here](docs/screens/README.md#the-iphone-app).

**Plan, 3D and AR** at the bottom of the screen show the same room. One lies down into the other, and the way back is always there.

- **Plan:** zoom, drag, tap. Each thing shows its sizes, how sure they are and the photos that show it. The **ruler**
  catches on walls and corners. The **···** menu switches names, sizes, the real floor and the places
  where the photos were taken; a tap on such a place opens its photo.
- **3D:** one finger turns it, two move it, a pinch brings it closer. The floor, the walls, the curtains and the
  fronts of the cabinets look as they do in the photos. The figure in the corner **steps into the room**: walk with a
  finger, look round, with a small plan that shows where you stand.
- **AR** stands a small model of the room on your table, through the camera: drag, pinch or twist it.
- **Sizes** lists every measurement: filter, search, switch between metres and feet, type in what your tape says.
- **Photos** open on the whole screen: swipe, pinch, pull down to close. **Stand here in 3D** puts you where the photo was taken.
- **Arrange:** drag things about on the plan or in 3D, turn, resize, copy, remove or add them. They catch on walls, and
  what does not fit is said at once. Undo and redo as often as you like, then keep it as a named design. If the phone
  closes the app in the middle of it, it offers to carry on. The scan itself is never altered.
- **Ask AI:** write what you would like, copy the room's description into any AI, and paste its answer with one tap. You
  see the new layout with its warnings before you keep it. Asked about a design, the answer builds on that design.
- **Share:** a floor plan as a PDF drawn to scale with a table of sizes, the plan or the 3D room as a picture, the room as a
  3D model (USDZ), or the whole scan as a .zip for a Mac (`roomprint import` reads it).
- **If it ever seems stuck:** the app writes down every time its screen stood still for more than 0.3
  seconds, on which screen, and what it was doing then. In the Files app that is On My iPhone → Roomprint →
  debug → stalls.txt and stalls-where.txt; Apple's own reports of hangs and crashes land beside them.
  `tools/stalls.sh` fetches the notes to the Mac and puts names to them.

A picture of a wall can show a reflection, of whoever held the phone for one. Look at the 3D room before you share it.

## The idea in one picture

```
iPhone app                      a folder per room                 anything that reads text
-----------                     -----------------                 ------------------------
walk round the room   ──►   raw.json     what the phone measured
(Apple RoomPlan:            room.json    the room, straightened     ──►  Claude, ChatGPT,
 LiDAR + camera)            ROOM.md      the room in words               Gemini, a local model
                            floorplan    a labelled picture
photos + camera             photos/      colours, rugs, small things
position + depth  ──►       depth/       distance for every pixel   ◄──  a list of changes
                            tape.json    sizes measured by hand          (JSON, "edits")
                            designs/     lists of changes
                                 │
                                 ▼
                        Mac viewer: plan, 3D, walk, sizes
```

Nothing in the folder is tied to one AI company. The description is Markdown, the picture is a
PNG, the data is JSON, and the answer an AI gives back is a small JSON list that the phone and
the Mac both understand. `FORMAT.md` describes all of it.

**LiDAR** gives shape and true size. **The camera** gives everything fine: colours, materials, a rug
lying flat, plants. LiDAR cannot see a rug; the photos can. Roomprint keeps both, with the camera's
position for each photo, so the fine detail can be put back in the right place.

## The same things as commands

`roomprint` is a link in `~/.local/bin` to `tools/roomprint`. Scans are kept in `~/Roomprint/scans`.

```
roomprint            open the viewer
roomprint serve      run the viewer's server in this terminal
roomprint list       the scans on this Mac
roomprint pull       copy what is new off the iPhone, by cable or over the same Wi-Fi
roomprint phone [TEAM]   build the app and put it on the iPhone; the signing team is remembered
roomprint import X   take in a scan folder or a .zip shared from the phone
roomprint check ID   line the photos up and measure again (copying and import do this themselves)
roomprint sizes ID   every size in a scan, in metres and feet
roomprint brief ID   the room's description, as an AI gets it
roomprint apply ID answer.txt [--save]   try an AI's answer against a room
```

## Putting the app on a phone for the first time

1. Connect the iPhone to the Mac and tap **Trust** on the phone.
2. On the phone: Settings → Privacy & Security → **Developer Mode** → on (the phone restarts).
3. Open `ios/Roomprint.xcodeproj` in Xcode. In Xcode → Settings → Accounts, sign in with your
   Apple ID. Select the Roomprint target → Signing & Capabilities → choose your team.
4. Choose the iPhone at the top of the Xcode window and press Run. With a free Apple ID the phone
   asks once to trust the developer: Settings → General → VPN & Device Management.

## On another Mac

Get this folder, for example with `git clone`. Node.js is all the viewer needs (tested with version 24): type `tools/roomprint` in this
folder, or run `tools/make-mac-app.sh` once for an icon to click in Applications. The sample room is there from the start.

Xcode is needed to put the app on a phone. On the Mac the viewer uses it to measure in the photos and to lay them on
the floor and the walls, where the phone has not done so. Without Xcode such a room is shown in plain colours.

## Where things are

| Path | What it is |
| --- | --- |
| `ios/Roomprint/Resources/roomprint-core.js` | The room logic, one file for the phone, the viewer and the tools: straightening a scan, sizes, the description, the plan, changes, warnings |
| `ios/Roomprint/Resources/roomprint-lidar.js` | Lines the photos up with the plan and measures from the depth points |
| `ios/Roomprint/Resources/roomprint-shapes.js` | What the walls and every kind of furniture look like in 3D, the same on the phone and the Mac |
| `ios/Roomprint/Resources/roomprint-arrange.js` | What a thing catches on while it is dragged, and what is in its way |
| `ios/Roomprint/Scan/` | The scanner: Apple's RoomPlan, the photo and depth recorder, the tips while walking (`CeilingSight`, `DoorSight`), the export to `raw.json` |
| `ios/Roomprint/Scan/PhotoEdges.swift` | Measures doors, windows and appliances in the photos |
| `ios/Roomprint/Scan/Surfaces.swift` | Puts the pictures of the floor, the walls and the cabinet fronts together from the photos |
| `ios/Roomprint/Views/`, `Model/`, `App/` | The phone's screens, storage and look |
| `ios/Roomprint/AppIcon.icon` | The icon, in layers; `tools/make-mac-icon.swift` makes the Mac's from it |
| `viewer/` | The Mac viewer, a plain web page. `app.js`: what one can do in it. `plan.js` draws the plan and `room3d.js` the room, both as the phone does. `ground.js`: where one can stand and walk. `ui.js` and `style.css`: buttons, menus and the look. `vendor/` has a copy of three.js |
| `tools/roomprint` | The command, and the viewer's server |
| `tools/surfaces.js` | Lays the photos on the floor and the walls for the viewer, where a scan has no such pictures yet |
| `tools/make-mac-app.sh` | Makes the Mac app; run it again if this folder is moved |
| `tools/make-sample.js`, `tools/sample-photos.js` | Make the sample room, with ray-traced photos and depth |
| `tools/surfaces.sh` | Makes and shows the pictures of a scan's floor and walls on the Mac |
| `tools/run-sim.sh`, `tools/ui-test.sh` | The app in the simulator, and the taps through it |
| `tools/stalls.sh` | The moments in which the app on the iPhone stood still, and what it was doing |
| `docs/screens/` | Pictures of every screen |
| `tests/` | The checks below |

## Tests

| What | How | Last result, 2026-12-27 |
| --- | --- | --- |
| Room logic, measuring from depth, arranging, 3D shapes, copying from a phone that is away or breaks off, the scanner's tips, the pictures of floor and walls, measuring in photos, the line-up | `tests/run.sh`, a minute and a half | 50, 22, 18, 11, 10, 44, 46 and 16 checks passed, and the line-up |
| The viewer in a real browser, with real mouse and key events: the real floor and walls, the plan, 3D, the walk, both themes, narrow windows; copying from a stand-in phone | `node tests/viewer.test.js`, about 20 seconds; once before it, `npm install` in `tests` | 113 checks passed |
| The iPhone app, tapped through in the simulator, with Apple's own accessibility check of every screen | `tools/ui-test.sh` | All 33 ways through the app and both accessibility checks passed, on iOS 27.3 and on iOS 26.0.1 |

Apart from these, on 2026-12-26 and 27, in the simulator:

- The same 33 ways under Apple's Address Sanitizer (memory) and Thread Sanitizer (threads): nothing found. Both did report a
  mistake that was put into a copy of the app on purpose.
- The files of a room spoilt one by one: what can be made again was made again, and photos that cannot be read were
  left out.
- 400 broken scans: none brought the app down.
- 40 rooms at once: the list was there at once, all of them were done in 83 seconds, and the memory went back to 69 MB.
- The 3D files opened in RealityKit, Apple's viewer engine, at their real size.

On the iPhone itself (17 Pro, iOS 27.2.1) the newest app was installed on 2026-12-27, with both scans unharmed. The one
of the evening before measured the home again in 17 seconds and the dining room in 5; their real floors and walls took
9 and 4 more.

## Not tested

- The newest app on the iPhone itself, beyond putting it there: how smoothly 3D, AR, stepping into the room and the
  real floor run on it. In the simulator all of it was tried, AR with a stand-in for the camera.
- Any size against a tape measure.
- A live scan with the newest scanner: the tips about doors and the ceiling, keeping what there is when Apple's part
  stops by itself or never ends, and a scan kept after a flat battery. Their parts pass their tests, and the tips
  were replayed on the paths of the two real scans; no one has walked round a room with them.
- A home on two floors, and round walls, with a real scan. The plan keeps the storey with the most walls, draws round
  walls straight, and says both.
- AirDrop of the .zip.
- Putting the app back after its seven days have run out. Xcode has to fetch a new permission
  then, which can only be tried on 1 January 2027.
- Safari and Firefox (the viewer is tested in Chrome).
- A Mac without Xcode. The viewer's test only pretends that there is none.

## Not built yet

- Moving walls, doors and windows (the list of changes refuses these and says so).
- Exact copies of the real furniture: shapes are stand-ins of the right kind, size and colour.
- Naming rugs, plants, lamps and pictures by itself. A rug shows on the real floor and in 3D, and an AI can see it in the photos.
- A photoreal picture of the room (Gaussian splatting or a textured mesh). The saved photos,
  positions and depth are what such a step needs.
- Joining scans, or following one room over time.
