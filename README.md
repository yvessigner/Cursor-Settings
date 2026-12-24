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

Drag `cursoradmin.app` to Applications, then open it once. The first launch creates `~/.local/bin`, links `~/.local/bin/cursoradmin` to the app, loads the LaunchAgent, and applies the cursor. Opening it again shows the status, with Stop and Uninstall.

If macOS blocks the app, open System Settings > Privacy & Security and choose Open Anyway.

## Install

```bash
git clone https://origin.cursor.com/yves-signer/cursoradmin.git && cd cursoradmin && make install && cursoradmin start
```

`make install` puts the faceless app at `~/Applications/cursoradmin.app` and links `~/.local/bin/cursoradmin` to the binary inside that bundle. `~/.local/bin` is not on the default zsh `PATH`. Add this line to `~/.zshrc`, then open a new terminal:

```zsh
export PATH="$HOME/.local/bin:$PATH"
```

`start` registers the LaunchAgent that ships inside the app bundle (`cursoradmin.app/Contents/Library/LaunchAgents/local.cursoradmin.plist`) with `SMAppService`, and applies the cursors. The agent runs `Contents/MacOS/cursoradmin` inside the bundle, so System Settings > General > Login Items shows cursoradmin with its own icon instead of a generic "exec" item. A plist left by an older install in `~/Library/LaunchAgents/` is removed. If macOS asks for approval, allow cursoradmin under Login Items.

## Commands

```bash
cursoradmin start
cursoradmin stop
cursoradmin status
cursoradmin fullstatus
cursoradmin settings
cursoradmin settings cursor:fillColor
cursoradmin settings cursor:fillColor = "#8e8e8e99"
cursoradmin help
```

`status` prints `cursoradmin:state = "RUNNING"` or `"STOPPED"`.

Settings keys:

- `followSystemColors` — `yes` or `no`
- `fillColor` — `#RRGGBB`, `#RRGGBBAA`, or `system`
- `outlineColor` — `#RRGGBB`, `#RRGGBBAA`, or `system`
- `outlineWidth` — outline thickness in points, or `artwork`
- `opacity` — `0` to `1`

Writing an empty value or `system` follows System Settings again. A translucent gray fill such as `#8e8e8e99` gives the iPad look.

## Experiment: keep System Settings colors (CygnetCursor)

This repository is an experiment based on cursoradmin. It adds one setting, `overrideCustomizedFlag` (default `yes`). While `followSystemColors` is `yes` and this is `yes`, the daemon remembers `cursorIsCustomized` from `com.apple.universalaccess`, writes `false`, calls the private HIServices function `_AXInterfaceSetCursorIsOverridden(false)`, posts `AXInterfaceCursorStatusDidChangeNotification`, and then registers the triangle. The triangle is still colored with the System Settings `cursorFill` and `cursorOutline`. The original flag is saved in cursoradmin's own preferences and restored by `cursoradmin stop`, on SIGTERM, and by Stop or Uninstall in the app window. This needs Full Disk Access for cursoradmin.app.

```bash
cursoradmin settings cursor:overrideCustomizedFlag = no
cursoradmin fullstatus
```

`fullstatus` shows the flag, the saved original, and the daemon's last report: Full Disk Access as seen by the daemon, the flag before and after the write, whether `CFPreferencesSynchronize` succeeded, and whether the read-back is 0. The daemon log is `~/Library/Logs/cursoradmin.log`.

Installing this app replaces a cursoradmin install, because both use the bundle id `local.cursoradmin` and the same LaunchAgent.

## System Settings

With no overrides, fill and outline come from System Settings > Accessibility > Display > Pointer. Those values live in `com.apple.universalaccess`:

- `cursorFill` and `cursorOutline`: dictionaries with `red`, `green`, `blue`, and `alpha` from 0 to 1
- `mouseDriverCursorSize`: pointer size from 1.0 to 4.0

Missing keys mean black fill, white outline, and size 1.0. Pointer size is applied by the system through cursor scale. The tool registers 24, 48, 120, and 240 px images and does not bake the size into the artwork.

If the preferences domain cannot be read, `fullstatus` says so. Set colors with `cursoradmin settings` instead.

## Uninstall

```bash
make uninstall
# or
cursoradmin stop
rm -f ~/.local/bin/cursoradmin ~/bin/cursoradmin /usr/local/bin/cursoradmin
rm -rf ~/Applications/cursoradmin.app /Applications/cursoradmin.app
rm -f ~/Library/LaunchAgents/local.cursoradmin.plist
rm -rf ~/Library/Application\ Support/cursoradmin
```

`stop` unloads the LaunchAgent and restores the system cursors.

## Notes

Registration uses the same private CoreGraphics calls as Mousecape. On macOS 26 and later the arrow is registered as both `com.apple.coregraphics.Arrow` and `com.apple.coregraphics.ArrowS`, and the beam as `com.apple.coregraphics.IBeam`, `com.apple.coregraphics.IBeamS`, and `com.apple.cursor.26`. A success code alone is not trusted; each cursor is read back.

This tool is for personal use on one Mac. The disk image is ad-hoc signed and is not notarized.
