# GPX to Reel

A native iPhone app that edits GPX files and turns them into animated map videos for Instagram and the like. iOS 18 or later.

It has two tabs, which work on the same open file.

**GPX Editor:** move, add and delete points on a map, change names, elevations and times, and export the result. The original
file is never changed.

**Video Editor:**

- **Map:** satellite, hybrid, standard or muted, with 3D terrain and a round Earth seen from space by day, sunset or night.
  Borders, country names and major cities can each be turned on or off.
- **The story of the trip:** countries light up as you enter them, with a flag at every border, counters for days and
  countries, and the big numbers at the start and the end. Overland mode never shows a plane.
- **Traveller:** 3D vehicles and people, flat icons, or your own PNG or JPG. Each stretch can have its own.
- **Speed:** a time for the whole trip, or for any stretch between two points.
- **Camera, line, points and text:** zoom, tilt, north up, colours, pins or dots or nothing, names, fonts.
- **Format:** 9:16, 4:5, 1:1 or 16:9, as one video or a clip per stretch, ready to cut photos in between.

A live preview shows every change, including edits made to the points.

## What leaves the phone

The GPX file stays on the phone. To draw the map, the app asks Apple for map pictures and
[AWS Open Data](https://registry.opendata.aws/terrain-tiles/) for terrain heights, so both see which areas are shown.
Wi‑Fi Only stops these downloads on mobile data and hotspots; without it, making a video there asks first.

## Limits

- Place labels that are part of Apple's hybrid, standard and muted maps can't be turned off. Satellite has none.
- 3D terrain is made from open height data with Apple's pictures on top; it isn't Apple's own 3D view.
- A country counts when the file has a named place or a recorded point well inside it; flying over doesn't count. Outlines are
  simplified, so check the list: any country can be turned off or added by hand.
- There's no music: add it in Instagram.
- Edited files: a point added between two others gets a time and elevation estimated from them, and summary data such as
  `<bounds>` isn't recalculated. Files must be UTF-8.

## Building

- **Foundry:** open the folder and build. `henge-project.json` is the project; the icon needs `carc`.
- **Xcode:** `brew install xcodegen && xcodegen generate`.

`Core/` reads and edits files and works out every frame of a video, with no UI. `App/` draws the frames and holds the screens.

## Testing

`swift test --package-path Core` tests the engine, on a Mac or on Linux. To also check real files, put them in a folder
and set `GPX_SAMPLES` to its path. The screens and the Metal drawing have no automated tests.

## Credits

Borders, country shapes and place names: [Natural Earth](https://www.naturalearthdata.com), public domain.
Terrain heights: [Mapzen terrain tiles](https://github.com/tilezen/joerd/blob/master/docs/attribution.md) and their sources.
