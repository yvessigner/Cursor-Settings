<img width="932" height="692" alt="Screenshot 2026-12-24 at 22 54 37" src="https://github.com/user-attachments/assets/e43e1219-b983-49d7-bede-ff3b3e94a9a5" />

# cursoradmin

Basic macOS tool that replaces the system pointer with a triangle pointer. The system draws the registered images as the real cursor. Other cursors stay at the system default unless you assign them something.

Artwork is from the Magnes project (`cursoroutline.svg` and `IBeam.svg`), used here for personal non-commercial use.


## Features

- **Triangle pointer** registered for the arrow (`com.apple.coregraphics.Arrow` and `ArrowS`).
- **Shapes** for the arrow: Triangle, Dot, Classic arrow, or a custom SVG file.
- **Per-cursor-type assignments** in a **Cursors** section: Arrow, Pointing hand, I-beam, Open hand, Closed hand, Crosshair, Not allowed, Drag copy, Drag link, Contextual menu, Disappearing item, Busy, Help, and Resize left, right, up, down, left/right and up/down. Each can be System default, Triangle, Classic arrow or a custom SVG; Arrow can also be Dot, and I-beam can be the I-beam artwork. Defaults: Arrow and Pointing hand are Triangle, I-beam keeps the I-beam artwork, the others are System default.
- **Colors**: pointer fill and outline colors, or **Follow System Settings colors**.
- **Opacity** and **outline width**.
- **Pointer size** (`scale`) from 1.0× to 4.0×.
- **Drop shadow** baked into the cursor images: on by default, black, opacity 42 %, blur 0.6 pt (Gaussian sigma), offset 0.2 pt right and 0.4 pt down, and a shadow color (black by default). It scales with the pointer size. All of it can be changed in the app and with the CLI.
- **System Settings–style app**: a sidebar with search and the panes **Pointer**, **Colors**, **Status** and **Advanced**, plus **About**. Status shows the service state, verification, recent activity, the log, and a **Re-register** button when needed.
- **Background LaunchAgent** that applies the cursors, checks them by reading them back, and re-registers itself automatically after a rebuild.
- **Mirror**: a left-handed variant (`mirror`, yes or no, default no) that flips every rendered cursor horizontally, including the triangle, the classic arrow and overridden cursor types, and mirrors the hotspot. The shadow still falls to the right and down, like the system.
- **Presets**: save the current settings under a name, then apply, list, rename or delete them, in the app and with the CLI. The app remembers the active preset and shows whether the current settings still match it.
- **Disk image install** and a **clean uninstall**.
- **`cursoradmin` CLI** with serveradmin-style commands.

## Requirements

- The deployment target in `Package.swift` and `LSMinimumSystemVersion` is macOS 13. Cursor registration uses the macOS 26 cursor names (`ArrowS`, `IBeamS`, `com.apple.cursor.26`).
- Tested on Apple silicon with macOS 27.3.
- Build with the Xcode Command Line Tools.

## Build and install with the disk image

```bash
make dmg && open .build/cursoradmin.dmg
```

Drag `cursoradmin.app` to Applications, then open it once. The first launch opens the settings window and installs automatically; the steps show in the status list. It creates `~/.local/bin`, links `~/.local/bin/cursoradmin` to the app, loads the LaunchAgent, and applies the cursor.

`make install` puts the app at `~/Applications/cursoradmin.app` and links the CLI instead. `~/.local/bin` is not on the default zsh `PATH`:

```zsh
export PATH="$HOME/.local/bin:$PATH"
```

Run the installed app's CLI (`~/.local/bin/cursoradmin` or `/Applications/cursoradmin.app/Contents/MacOS/cursoradmin`), not a binary from the build folder.

If macOS blocks the app, open System Settings > Privacy & Security and choose Open Anyway. The disk image is ad-hoc signed and is not notarized.

## The app

The window is titled "cursoradmin" and quits when closed, while the background service keeps running. The sidebar lists Pointer, Colors, Status, Advanced and About, with a search field at the top.

- **Pointer**: the Shape popup (Triangle, Dot, Classic arrow, Custom SVG…) with a preview, the **Pointer size** slider with a numeric field and stepper, a **Mirror** toggle (left-handed variant), a **Shadow** section (Shadow toggle, sliders for Blur, Offset X and Offset Y (down), each with a numeric field and stepper, a Shadow color picker whose opacity slider sets the shadow opacity, and **Reset shadow**; the sliders and the picker are disabled while Shadow is off), and the **Cursors** section with one popup per cursor type. Above Shape, an **Active preset** row shows the active preset (or None) with a grey dot when the settings match it, or an orange dot and **Modified** when they differ; **Save** overwrites the active preset (or opens Save As… when there is none) and **Revert** applies it again, and both are disabled while it is unmodified.
- **Colors**: **Pointer outline color** and **Pointer fill color** pickers with opacity, outline width, **Follow System Settings colors**, and **Reset Colors**. The fill picker's opacity sets `opacity`; the outline picker's opacity sets `outlineOpacity` (0 to 1, default 1). The pickers are disabled while following the System Settings colors.
- **Presets**: the list of saved presets, with **Save…**, **Apply**, **Rename…** and **Delete**.
- **Status**: service state, verification, recent activity and the log.
- **Advanced**: the redraw toggle (`forceRefresh`), the customized-flag override toggle (`overrideCustomizedFlag`), and, when it applies, the Full Disk Access note.
- **Uninstall cursoradmin…** at the bottom.

Changes apply live, and the window uses the same settings as `cursoradmin settings`.

## Commands

```bash
cursoradmin start
cursoradmin stop
cursoradmin status
cursoradmin fullstatus
cursoradmin settings
cursoradmin settings <key> [value]
cursoradmin preview
cursoradmin reregister
cursoradmin uninstall [--yes] [--keep-app]
cursoradmin preset list | save <name> | apply <name> | delete <name> | active
cursoradmin help
```

`status` prints `cursoradmin:state = "RUNNING"` or `"STOPPED"`. `fullstatus` also shows the service registration, the settings, the cursor assignments, the shadow settings and the last redraw report. `preview` writes `preview-pointer.png` and `preview-beam.png`. `stop` unloads the LaunchAgent and restores the system cursors.

Settings keys, written as `cursoradmin settings cursor:<key> = <value>` (or `cursoradmin settings <key> <value>`):

- `followSystemColors`: `yes` or `no`
- `fillColor`, `outlineColor`: `#RRGGBB`, `#RRGGBBAA`, or `system`
- `outlineWidth`: points, or `artwork`
- `opacity`: `0` to `1`
- `outlineOpacity`: `0` to `1` (default `1`)
- `mirror`: `yes` or `no` (default `no`)
- `shape`: `triangle` (default), `dot`, `classic`, or an absolute path to an SVG file
- `scale`: pointer size `1.0` to `4.0` (default `1.0`)
- `cursor.<type>`: per-type assignment for `arrow`, `hand`, `ibeam`, `openhand`, `closedhand`, `crosshair`: `system`, `triangle`, `classic`, `dot` (arrow), `beam` (I-beam), `default`, or an SVG path
- `shadow`: `yes` or `no` (default `yes`)
- `shadowOpacity`: `0` to `1`, or a percentage (default `0.42`)
- `shadowBlur`: Gaussian sigma in points, `0` to `3` (default `0.6`)
- `shadowOffsetX`: points, `-2` to `2`, positive is right (default `0.2`)
- `shadowOffsetY`: points, `-2` to `2`, positive is down (default `0.4`)
- `shadowColor`: `#RRGGBB`, or `default` (black)
- `sidebarIcons`: `colored` or `monochrome`
- `forceRefresh`: `yes` or `no` (default `yes`), redraw the cursor on screen after each reapply
- `overrideCustomizedFlag`: `yes` or `no` (default `yes`)

Examples:

```bash
cursoradmin settings cursor:shape = classic
cursoradmin settings cursor:scale = 1.5
cursoradmin settings cursor.hand triangle
cursoradmin settings cursor.crosshair system
cursoradmin settings shadowOpacity 50%
cursoradmin settings shadowOffsetY 0.4
cursoradmin settings shadow no
```

The shadow blur and offsets also accept `default`.

## Custom SVG shapes

The path data is parsed (M/L/H/V/C/S/Q/T/A/Z, plus `rect`, `circle`, `ellipse`, `polygon` and `polyline`). Colors in the file are ignored; fill and outline use the cursoradmin colors. The hotspot is the top-left of the viewBox unless the root `svg` has `data-hotspot="x,y"`. If the file is missing or cannot be parsed, the triangle is used and the error is written to the log.

## Background service

The LaunchAgent ships inside the app bundle and is registered with `SMAppService`, so Login Items shows cursoradmin with its own icon. Each build is signed ad hoc, so after a rebuild macOS can refuse to start the service registered for the previous build (exit code 78). cursoradmin detects this and re-registers the current build; `cursoradmin reregister` or the **Re-register** button does the same. While following system colors, the service also checks every 5 seconds that its cursors are still registered and reapplies them if not. The daemon log is `~/Library/Logs/cursoradmin.log`.

Registration uses private CoreGraphics calls, as Mousecape does. Each cursor is read back after it is registered.

Keeping System Settings colors: while `followSystemColors` and `overrideCustomizedFlag` are `yes`, the daemon sets `cursorIsCustomized` to false and registers the pointer with the System Settings fill and outline colors. The original flag is restored by `stop`, on exit, and by Uninstall. This needs Full Disk Access for cursoradmin.app.

Installing this app replaces a cursoradmin install, because both use the bundle id `local.cursoradmin` and the same LaunchAgent.

## Uninstall

```bash
cursoradmin uninstall            # asks "Uninstall cursoradmin? [y/N]"
cursoradmin uninstall --yes      # no question
cursoradmin uninstall --keep-app # leave cursoradmin.app where it is
```

The app window has **Uninstall cursoradmin…** with a confirmation dialog. Both restore the system cursors and the customized flag, unregister the LaunchAgent, remove the CLI link, delete the settings, application support files and log, and move `cursoradmin.app` to the Trash.
