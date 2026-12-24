# cursoradmin

Personal macOS command-line tool that replaces the system arrow and I-beam with an iPadOS 26-style triangle pointer and text beam. The system draws the registered images as the real cursor. Other cursors are left alone.

Artwork is from the Magnes project (`cursoroutline.svg` and `IBeam.svg`), used here for personal non-commercial use.

## Build

```bash
swift build -c release
make icon
```

`make icon` renders the triangle cursor onto a rounded-square tile and writes `.build/AppIcon.icns` with `iconutil`.

## Install with the disk image

Build the app on this Mac, then install it from the disk image:

```bash
make dmg
open .build/cursoradmin.dmg
```

Drag `cursoradmin.app` to Applications, then open it once. The first launch opens the settings window straight away, with no install dialogs, and installs automatically; the steps show in the status list. It creates `~/.local/bin`, links `~/.local/bin/cursoradmin` to the app, loads the LaunchAgent, and applies the cursor. Opening it again shows a native settings window titled "cursoradmin", with the regular close and minimize buttons and no Close button (the red button or Cmd-W closes it; the app quits when the window closes, while the background service keeps running). At the top, one row holds the app icon, "cursoradmin" and a short description on the left, and Running or Stopped with a colored dot and a small Start or Stop button on the right. Under that row, a small status list shows the last few steps (install, start, stop, apply, errors, and the Login Items notice with its **Open Login Items** button). Below that:

- **Pointer**: the Shape popup (Triangle, Lapsus, Dot, Custom SVG…) with a small preview, and a **Pointer size** slider with tick marks, "Normal" and "Large" under its ends, and a numeric field and stepper on its right.
- A colors box: **Pointer outline color** and **Pointer fill color** as capsule color wells that open the standard macOS color panel with its Opacity slider, outline width and opacity sliders, each with a numeric field and stepper, a **Follow System Settings colors** switch, and **Reset Colors** at the bottom right.
- **Advanced**: the redraw toggle (`forceRefresh`), the customized-flag override toggle (`overrideCustomizedFlag`), and, when it applies, the Full Disk Access note with a button that opens that pane.
- At the bottom: **Uninstall cursoradmin…**.

The numeric fields are two-way: dragging a slider updates the field live, and typing a value and pressing Return or tabbing out updates the slider and saves. Up and Down arrow keys nudge the value (Shift for bigger steps). Opacity is shown as 0–100 %, outline width in pt with one decimal, and pointer size like `1.5×`. Invalid input goes back to the previous value. The window uses the same settings as `cursoradmin settings`, and changes apply live. Custom SVG… opens a file sheet attached to the window.

If macOS blocks the app, open System Settings > Privacy & Security and choose Open Anyway.

## Install

```bash
make install && ~/.local/bin/cursoradmin start
```

`make install` puts the faceless app at `~/Applications/cursoradmin.app` and links `~/.local/bin/cursoradmin` to the binary inside that bundle. `~/.local/bin` is not on the default zsh `PATH`. Add this line to `~/.zshrc`, then open a new terminal:

```zsh
export PATH="$HOME/.local/bin:$PATH"
```

Always run the installed app's CLI, `~/.local/bin/cursoradmin` (or `/Applications/cursoradmin.app/Contents/MacOS/cursoradmin`), never `./cursoradmin` from this folder or `.build/release/cursoradmin`. A command run from a binary outside the app hands itself over to the installed app's binary; if no installed app is found, `start` stops with a message instead of registering that binary. Check with `which cursoradmin`.

`start` registers the LaunchAgent that ships inside the app bundle (`cursoradmin.app/Contents/Library/LaunchAgents/local.cursoradmin.plist`) with `SMAppService`, and applies the cursors. The agent runs `Contents/MacOS/cursoradmin` inside the bundle, so System Settings > General > Login Items shows cursoradmin with its own icon instead of a generic "exec" item. A plist left by an older install in `~/Library/LaunchAgents/` is booted out and removed, so the agent inside the app is the only one. `start` and `stop` never wait on `launchctl kickstart`; if the daemon does not come up, `start` returns with a message and a non-zero exit code. If macOS asks for approval, or registering fails with "Operation not permitted", background permission for cursoradmin is off: the CLI prints how to allow it in System Settings › General › Login Items & Extensions and exits with code 2, and the app window shows a notice with an **Open Login Items** button.

## Commands

```bash
cursoradmin start
cursoradmin stop
cursoradmin status
cursoradmin fullstatus
cursoradmin settings
cursoradmin settings cursor:fillColor
cursoradmin settings cursor:fillColor = "#8e8e8e99"
cursoradmin uninstall [--yes] [--keep-app]
cursoradmin help
```

`status` prints `cursoradmin:state = "RUNNING"` or `"STOPPED"`. `RUNNING` means the background service process is actually alive. `fullstatus` also shows the service registration, the executable, and what launchd reports about the job.

Settings keys:

- `followSystemColors` — `yes` or `no`
- `fillColor` — `#RRGGBB`, `#RRGGBBAA`, or `system`
- `outlineColor` — `#RRGGBB`, `#RRGGBBAA`, or `system`
- `outlineWidth` — outline thickness in points, or `artwork`
- `opacity` — `0` to `1`
- `forceRefresh` — `yes` or `no` (default `yes`): after each successful reapply, make the window server redraw the cursor on screen, so new colors show without moving the pointer to another window

- `shape` — pointer shape: `triangle` (default, the current Magnes artwork), `lapsus`, `dot`, or an absolute path to an SVG file. `artwork` or `default` resets to `triangle`.
- `scale` — pointer size from `1.0` to `4.0` (default `1.0`), for example `cursoradmin settings cursor:scale = 1.5`. `default` resets to `1.0`. The cursor is registered at 24 pt × scale, with the hotspot scaled by the same factor, using the same 24, 48, 120 and 240 px images. It is separate from the System Settings pointer size, which still applies on top, and the global cursor scale is not changed. `fullstatus` shows it as `cursoradmin:pointerScale` (`cursoradmin:scale` stays the system cursor scale). It applies live, and the shape preview in the window grows with it.

Writing an empty value or `system` follows System Settings again. A translucent gray fill such as `#8e8e8e99` gives the iPad look.

## Pointer shape

```bash
cursoradmin settings cursor:shape = dot
cursoradmin settings cursor:shape = lapsus
cursoradmin settings cursor:shape = /Users/Shared/my-cursor.svg
cursoradmin settings cursor:shape = artwork
cursoradmin settings cursor:shape
```

The shape applies to the arrow (`com.apple.coregraphics.Arrow` and `ArrowS`). The I-beam names keep the I-beam artwork, as before. The app window has a Shape popup in its Pointer section, with a small preview drawn in the current colors. "Custom SVG…" opens a file picker limited to `svg`.

- `triangle`: the Magnes `cursoroutline.svg`, unchanged. Hotspot at the top-left.
- `lapsus`: `assets/cursoroutline_center.svg` from [Lapsus](https://github.com/margooey/Lapsus) by margooey, bundled as `lapsus.svg`. It is the same arrow as the triangle, moved by (+24, +7.485) inside the 160-unit viewBox. Its hotspot moves by the same amount, so it points and clicks like the triangle; it only sits differently inside its box.
- `dot`: an iPadOS-style filled circle with a ring outline, about 19 pt across in the 24 pt box, hotspot at the center.
- Custom SVG: the path data is parsed (M/L/H/V/C/S/Q/T/A/Z, plus `rect`, `circle`, `ellipse`, `polygon` and `polyline`). Colors in the file are ignored; fill and outline use the cursoradmin colors. If the file has two or more shapes, the first is the fill and the rest are the outline, like the built-in artwork. If it has one shape (or the first shape is unfilled and stroked), the shapes are drawn as the fill with a stroke in the outline color. A square `viewBox` is used as is; a non-square one is fitted into a square, keeping its aspect ratio. The hotspot is the top-left of the viewBox unless the root `svg` has `data-hotspot="x,y"` (in viewBox units). Transforms, gradients and text are not supported. If the file is missing or cannot be parsed, the triangle is used, the error is written to `cursoradmin.log`, and `fullstatus` shows it.

`fullstatus` shows `cursoradmin:shape` and `cursoradmin:shapeSource` (`builtin`, `custom` or `fallback`), plus `cursoradmin:shapeEffective` and `cursoradmin:shapeError` when the triangle was used as a fallback. Choosing shapes in the app or CLI does not need Full Disk Access.

Lapsus artwork is Copyright (c) 2024 margooey, under Lapsus's Non-Commercial Share-Alike license, used here for personal non-commercial use with attribution.

## Experiment: keep System Settings colors (CygnetCursor)

This repository is an experiment based on cursoradmin. It adds one setting, `overrideCustomizedFlag` (default `yes`). While `followSystemColors` is `yes` and this is `yes`, the daemon remembers `cursorIsCustomized` from `com.apple.universalaccess`, writes `false`, calls the private HIServices function `_AXInterfaceSetCursorIsOverridden(false)`, posts `AXInterfaceCursorStatusDidChangeNotification`, and then registers the triangle. The triangle is still colored with the System Settings `cursorFill` and `cursorOutline`. The original flag is saved in cursoradmin's own preferences and restored by `cursoradmin stop`, on SIGTERM, and by Stop or Uninstall in the app window. This needs Full Disk Access for cursoradmin.app.

```bash
cursoradmin settings cursor:overrideCustomizedFlag = no
cursoradmin fullstatus
```

`fullstatus` shows the flag, the saved original, and the daemon's last report: Full Disk Access as seen by the daemon, the flag before and after the write, whether `CFPreferencesSynchronize` succeeded, and whether the read-back is 0. The flag values in the report are read straight from `~/Library/Preferences/com.apple.universalaccess.plist`, not from the preferences cache, and `writeSucceeded` is `yes` only when the synchronize succeeded and the file shows the expected value. `cursoradmin:cursorIsCustomized:onDisk` shows the same file read. The daemon log is `~/Library/Logs/cursoradmin.log`.

## Redraw on screen

Registering new cursor images does not repaint the cursor already on screen; normally it changes only when an app sets the cursor again, for example when the pointer crosses into another window. After each successful reapply the daemon therefore redraws it: first it nudges the cursor scale up by 0.01 and straight back with the private `CGSSetCursorScale` (loaded with `dlsym`), which rebuilds the current cursor without moving the pointer. If that is unavailable or fails, or the cursor seed did not change, it posts a mouseMoved event with zero delta at the current pointer location. Posting events can need Accessibility permission; if it is missing, that step is skipped and reported, and no prompt is shown. System pointer notifications that arrive with no change in the System Settings pointer values are ignored, so a redraw cannot start a reapply loop. Turn it off with `cursoradmin settings cursor:forceRefresh = no`. `fullstatus` shows `cursoradmin:forceRefresh` and the daemon's last redraw report (`cursoradmin:refresh:method`, `:success`, `:detail`, `:eventPostingAccess`, cursor seed before and after).

Installing this app replaces a cursoradmin install, because both use the bundle id `local.cursoradmin` and the same LaunchAgent.

## System Settings

With no overrides, fill and outline come from System Settings > Accessibility > Display > Pointer. Those values live in `com.apple.universalaccess`:

- `cursorFill` and `cursorOutline`: dictionaries with `red`, `green`, `blue`, and `alpha` from 0 to 1
- `mouseDriverCursorSize`: pointer size from 1.0 to 4.0

Missing keys mean black fill, white outline, and size 1.0. Pointer size is applied by the system through cursor scale. The tool registers 24, 48, 120, and 240 px images and does not bake the size into the artwork.

If the preferences domain cannot be read, `fullstatus` says so. Set colors with `cursoradmin settings` instead.

## Uninstall

```bash
cursoradmin uninstall            # asks "Uninstall cursoradmin? [y/N]"
cursoradmin uninstall --yes      # no question
cursoradmin uninstall --keep-app # leave cursoradmin.app where it is
make uninstall                   # runs cursoradmin uninstall
```

The app window has **Uninstall cursoradmin…** at the bottom, with a confirmation dialog. Both ways do the same thing, in this order, and print or show one line per step (`ok`, `skipped` or `failed`). A failed step does not stop the others.

1. Restore the system cursors, as `stop` does, and put `cursorIsCustomized` back to its original value if cursoradmin changed it. If that fails because Full Disk Access is missing, the step says so.
2. Unregister the SMAppService agent, run `launchctl bootout gui/$UID/local.cursoradmin` ("not loaded" is fine), and remove a legacy `~/Library/LaunchAgents/local.cursoradmin.plist`.
3. Remove `~/.local/bin/cursoradmin`, only if it is a symlink into a cursoradmin app bundle.
4. Delete the settings (`local.cursoradmin.settings`), `~/Library/Application Support/cursoradmin` (saved flag original, cursor backup and reports), and `~/Library/Logs/cursoradmin.log`.
5. Run `lsregister -u` on the app bundle and move `cursoradmin.app` to the Trash. Nothing is deleted with `rm -rf`. If the command runs from a binary outside the app, it removes the bundle that binary belongs to, or `/Applications/cursoradmin.app` or `~/Applications/cursoradmin.app`.

The exit code is 0 when no step failed, and 1 otherwise. When Uninstall is chosen in the window while the background service is running, the window hands the work to a separate copy of cursoradmin, because stopping the service ends the window's process; that copy shows the summary.

`stop` only unloads the LaunchAgent and restores the system cursors.

## Notes

Registration uses the same private CoreGraphics calls as Mousecape. On macOS 26 and later the arrow is registered as both `com.apple.coregraphics.Arrow` and `com.apple.coregraphics.ArrowS`, and the beam as `com.apple.coregraphics.IBeam`, `com.apple.coregraphics.IBeamS`, and `com.apple.cursor.26`. A success code alone is not trusted; each cursor is read back.

SDK version stamp: SwiftPM builds with the deployment target from `Package.swift` (macOS 13) and stamps the binary with `sdk 13.0` as well. macOS then runs the app as if it were linked against the macOS 13 SDK and uses the legacy appearance, for example small, old-style traffic lights in the Colors panel. `make build` therefore restamps the binary after `swift build`, before it is copied into the app and signed: `vtool -set-build-version macos 13.0 <SDK version from xcrun --show-sdk-version> -replace`. The minimum stays macOS 13. The build prints the resulting `minos` and `sdk`, and `make check-sdk` shows them for the binary inside the built app. Check an installed copy with `vtool -show-build /Applications/cursoradmin.app/Contents/MacOS/cursoradmin`.

This tool is for personal use on one Mac. The disk image is ad-hoc signed and is not notarized.

## After a rebuild

Each build is signed ad hoc, so a new build has a different code signature (cdhash). macOS can keep the background service registered for the previous build and refuse to start the new one (launchd exit code 78, EX_CONFIG, "spawn scheduled"). cursoradmin detects this on launch and when it starts: it unregisters the old registration, runs `launchctl bootout`, registers the current build again, and reports "Updated app detected — re-registered background service" in the window's status list and on the command line. If the service still does not start with exit 78, the status list offers a **Re-register** button; `cursoradmin reregister` does the same.

Start, Stop, Re-register and Uninstall run off the main thread, so the window stays responsive, and waiting for the service is capped at about 5 seconds.
