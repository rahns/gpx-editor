# GPX to Reel

A native iPhone app that edits GPX files and turns them into animated map videos for Instagram and the like. iOS 18 or later.

It has two tabs, which work on the same project: a GPX file and the video made from it. Without a file, a blank project lets
you tap the route onto the map. Points can also be found by searching for a place, and joined along roads or trails. A project can be saved as one `.gpxreel`
file, with the route and every setting, and opened again later. Before anything unsaved is replaced, the app asks.

**GPX Editor:** move, add and delete points on a map, change names, elevations and times, and save the result as a new GPX file. The original
file is never changed.

**Video Editor:**

- **Map:** satellite, hybrid, standard or muted, with 3D terrain and a round Earth seen from space by day, sunset or night.
  Borders, country names and major cities can each be turned on or off.
- **The story of the trip:** countries light up as you enter them, with a flag at every border, counters for days and
  countries, and the big numbers at the start and the end.
- **Traveller:** 3D vehicles and people, flat icons, or your own PNG or JPG. Each stretch can have its own, and planes can be
  ruled out for an overland trip.
- **Speed:** a time for the whole trip, or for any stretch between two points.
- **Camera, line, points and text:** zoom, tilt, north up, colours, pins or dots or nothing, names, fonts, and an
  elevation profile that fills in along the way. Points take the names of the waypoints that belong to them, as in Polarsteps
  exports, or any name typed in.
- **Format:** 9:16, 4:5, 1:1 or 16:9, as one video or a clip per stretch, ready to cut photos in between.

A live preview shows every change, including edits made to the points, and can fill the screen. Every change can be undone.

**Without a connection** a video can still be made, from the best maps already on the phone: those from earlier videos or from
the preview. It's less sharp where they're missing.

**Making the video in the background:** the map loads first, with the app open, because iOS only gives out map pictures while
an app is on the screen. After that other apps can be used. On iOS 26 the video carries on until it's done, with its progress in
the Dynamic Island. Before iOS 26, or if iOS refuses the task, it goes on for about half a minute and then waits until the app is
opened again. Drawing is slower in the background, as iOS keeps the graphics chip to the app on the screen.

**Map cache:** maps that were loaded once are kept on the phone (5 GB at most, unless changed under Map) for up to 30 days, as
Apple allows only temporary storage. They can be cleared there too.

## What leaves the phone

The GPX file stays on the phone. To draw the map, the app asks Apple for map pictures and
[AWS Open Data](https://registry.opendata.aws/terrain-tiles/) for terrain heights (also for the elevation profile of a file without
elevations), so both see which areas are shown.
Wi‑Fi Only stops these downloads on mobile data and hotspots; without it, making a video there asks first.
The [privacy policy](PRIVACY.md) is also in the app, under About.

## Limits

- Place labels that are part of Apple's hybrid, standard and muted maps can't be turned off. Satellite has none.
- 3D terrain is made from open height data with Apple's pictures on top; it isn't Apple's own 3D view.
- A country counts when the file has a named place or a recorded point well inside it; flying over doesn't count. Outlines are
  simplified, so check the list: any country can be turned off or added by hand.
- There's no music: add it in Instagram.
- Edited files: a point added between two others gets a time and elevation estimated from them, and summary data such as
  `<bounds>` isn't recalculated. Files must be UTF-8.

## Building

- **Foundry:** open the folder and build. `henge-project.json` is the project; the icon needs `carc`, and `foundry/widgets.sh`
  builds the Live Activity's extension. iOS 26 only allows the background task if the installed app's bundle ID still
  starts with `com.rahns.gpxeditor`; an installer that replaces it gets the half-minute version.
- **Xcode:** `brew install xcodegen && xcodegen generate`.

`Core/` reads and edits files and works out every frame of a video, with no UI. `App/` draws the frames and holds the screens. `Widgets/` is the
Live Activity, and `Shared/` is what it has in common with the app.

## Testing

`swift test --package-path Core` tests the engine, on a Mac or on Linux. To also check real files, put them in a folder
and set `GPX_SAMPLES` to its path. The renderer for the background is tested there too. The screens,
the Metal drawing and the background work have no automated tests.

## Credits

Borders, country shapes and place names: [Natural Earth](https://www.naturalearthdata.com), public domain.
Terrain heights: [Mapzen terrain tiles](https://github.com/tilezen/joerd/blob/master/docs/attribution.md) and their sources.
