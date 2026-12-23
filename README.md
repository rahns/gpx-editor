# GPX Editor

A native iPhone app for fixing GPX files: move, add, edit and delete points on a map. iOS 18 or later.

- **Move:** tap a point, then drag the orange handle.
- **Add:** tap the line, or select a point and choose Add to place points before or after it.
- **Delete:** one point, a range, or everything in an area you draw.
- **Edit:** exact coordinates, name, elevation and time (UTC).
- Undo and redo everything since the file was opened. Work is saved in the app as you go.

## What happens to the file

The original is never changed; Export makes a new `-edited.gpx`. Everything you didn't edit is copied byte for byte,
including extensions the app doesn't understand. Two things to know:

- A point added between two others gets a time and elevation estimated from them. At either end of a line, both stay empty.
- Summary data elsewhere in the file (such as `<bounds>`) isn't recalculated.

Polarsteps exports hold every stop twice, as a named waypoint and as a track point. The app shows one point and
edits both together.

Files must be UTF-8. Maps come from Apple and need a connection; the GPX file itself never leaves the phone.

## Building

- **GitHub Actions:** every push to `main` runs the tests and makes an unsigned IPA (Actions → Build → Artifacts).
- **Foundry:** open the folder and build. `henge-project.json` is the project; the icon needs `carc`.
- **Xcode:** `brew install xcodegen && xcodegen generate`.

`Core/` is the parser, editing engine and geometry, with no UI. `App/` is the app.

## Testing

`swift test --package-path Core` tests the engine, on a Mac or on Linux. To also check real files, put them in a folder
and set `GPX_SAMPLES` to its path: each one is opened, edited, saved, read back and undone. The app's screens have no
automated tests.
