PREFIX ?= $(HOME)/.local/bin
APPDIR ?= $(HOME)/Applications
APP := $(APPDIR)/cursoradmin.app
BUILD_DIR := .build/release
BINARY := $(BUILD_DIR)/cursoradmin
ICONSET := .build/AppIcon.iconset
ICNS := .build/AppIcon.icns
BUNDLE := cursoradmin.app
DMG_ROOT := .build/dmg
DMG := .build/cursoradmin.dmg

.PHONY: build icon app install uninstall dmg detach-dmg clean check-sdk

# Minimum macOS (same as Package.swift) and the SDK the binary is stamped with.
MINOS := 13.0
SDKVER := $(shell xcrun --show-sdk-version)

build:
	swift build -c release
	@# SwiftPM stamps the binary with sdk = minos (13.0). macOS then treats the app
	@# as linked against the macOS 13 SDK and uses the legacy appearance (small,
	@# old-style traffic lights). Stamp the SDK that was actually used instead.
	@# This runs before the binary is copied into the .app and signed.
	xcrun vtool -set-build-version macos $(MINOS) $(SDKVER) -replace -output "$(BINARY).tmp" "$(BINARY)"
	mv "$(BINARY).tmp" "$(BINARY)"
	@vtool -show-build "$(BINARY)" | grep -E 'minos|sdk' | tr '\n' ' ' | sed 's/^/Build version: /'
	@echo

check-sdk: app
	@echo "Binary in the app bundle:"
	@vtool -show-build ".build/$(BUNDLE)/Contents/MacOS/cursoradmin"
	@echo "Expected: minos $(MINOS), sdk $(SDKVER)"

icon: build
	rm -rf "$(ICONSET)"
	"$(BINARY)" icon "$(ICONSET)"
	iconutil -c icns "$(ICONSET)" -o "$(ICNS)"
	cp "$(ICONSET)/icon_512x512@2x.png" .build/AppIcon-1024.png

app: icon
	rm -rf ".build/$(BUNDLE)"
	mkdir -p ".build/$(BUNDLE)/Contents/MacOS" ".build/$(BUNDLE)/Contents/Resources" ".build/$(BUNDLE)/Contents/Library/LaunchAgents"
	cp Resources/Info.plist ".build/$(BUNDLE)/Contents/Info.plist"
	cp "$(BINARY)" ".build/$(BUNDLE)/Contents/MacOS/cursoradmin"
	cp -R "$(BUILD_DIR)/cursoradmin_cursoradmin.bundle" ".build/$(BUNDLE)/Contents/MacOS/cursoradmin_cursoradmin.bundle"
	cp -R "$(BUILD_DIR)/cursoradmin_cursoradmin.bundle" ".build/$(BUNDLE)/Contents/Resources/cursoradmin_cursoradmin.bundle"
	cp Sources/cursoradmin/Resources/cursoroutline.svg ".build/$(BUNDLE)/Contents/Resources/cursoroutline.svg"
	cp Sources/cursoradmin/Resources/IBeam.svg ".build/$(BUNDLE)/Contents/Resources/IBeam.svg"
	cp "$(ICNS)" ".build/$(BUNDLE)/Contents/Resources/AppIcon.icns"
	cp Resources/LaunchAgents/local.cursoradmin.bundle.plist ".build/$(BUNDLE)/Contents/Library/LaunchAgents/local.cursoradmin.plist"
	-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ".build/$(BUNDLE)"
	printf 'APPL????' > ".build/$(BUNDLE)/Contents/PkgInfo"
	codesign --force --deep -s - ".build/$(BUNDLE)"

install: app
	mkdir -p "$(APPDIR)" "$(PREFIX)"
	rm -rf "$(APP)"
	cp -R ".build/$(BUNDLE)" "$(APP)"
	ln -sfn "$(APP)/Contents/MacOS/cursoradmin" "$(PREFIX)/cursoradmin"
	-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$(APP)"
	@echo "Installed $(APP)"
	@echo "CLI symlink: $(PREFIX)/cursoradmin"
	@echo "Run: $(PREFIX)/cursoradmin start"
	@echo "Use the installed app's CLI ($(PREFIX)/cursoradmin), not ./cursoradmin or .build/release/cursoradmin."

uninstall:
	@# Same logic as "cursoradmin uninstall": restores the cursors, unregisters the
	@# service, removes the symlink, settings and log, and moves the app to the Trash.
	@set -e; \
	bin=""; \
	for c in "$(PREFIX)/cursoradmin" "/Applications/cursoradmin.app/Contents/MacOS/cursoradmin" "$(APP)/Contents/MacOS/cursoradmin" "$(HOME)/Applications/cursoradmin.app/Contents/MacOS/cursoradmin" ".build/$(BUNDLE)/Contents/MacOS/cursoradmin"; do \
		if [ -x "$$c" ]; then bin="$$c"; break; fi; \
	done; \
	if [ -n "$$bin" ]; then \
		"$$bin" uninstall; \
	else \
		echo "cursoradmin binary not found; nothing to uninstall. Build it with make app, or drag cursoradmin.app to the Trash."; \
	fi

# Ejects every mounted cursoradmin disk image, so an old copy is not left mounted.
detach-dmg:
	@hdiutil info | awk '/^image-path/ { img = $$0; sub(/^image-path[[:space:]]*:[[:space:]]*/, "", img) } /^\/dev\// && index($$0, "/Volumes/") { mnt = substr($$0, index($$0, "/Volumes/")); if (img ~ /cursoradmin\.dmg$$/ || mnt ~ /^\/Volumes\/cursoradmin/) print $$1 }' | sort -u | while read dev; do \
		echo "Detaching $$dev"; \
		hdiutil detach "$$dev" -quiet || hdiutil detach "$$dev" -force -quiet || true; \
	done
		echo "Detaching $$dev"; \
		hdiutil detach "$$dev" -quiet || hdiutil detach "$$dev" -force -quiet || true; \
	done

# Builds the disk image. Does not open it; run: open .build/cursoradmin.dmg
dmg: app detach-dmg
	rm -rf "$(DMG_ROOT)" "$(DMG)"
	mkdir -p "$(DMG_ROOT)"
	cp -R ".build/$(BUNDLE)" "$(DMG_ROOT)/$(BUNDLE)"
	ln -s /Applications "$(DMG_ROOT)/Applications"
	hdiutil create -volname "cursoradmin" -srcfolder "$(DMG_ROOT)" -ov -format UDZO "$(DMG)"
	@echo "Created $(DMG). Drag cursoradmin.app to /Applications and open it once."
	@echo "Then use ~/.local/bin/cursoradmin (check: which cursoradmin), not the binary in this folder."
	@echo "After a rebuild, cursoradmin re-registers its background service automatically (no manual launchctl bootout needed)."

clean:
	swift package clean
	rm -rf .build
