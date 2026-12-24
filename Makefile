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

.PHONY: build icon app install uninstall dmg clean

build:
	swift build -c release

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
	cp Sources/cursoradmin/Resources/lapsus.svg ".build/$(BUNDLE)/Contents/Resources/lapsus.svg"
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

dmg: app
	rm -rf "$(DMG_ROOT)" "$(DMG)"
	mkdir -p "$(DMG_ROOT)"
	cp -R ".build/$(BUNDLE)" "$(DMG_ROOT)/$(BUNDLE)"
	ln -s /Applications "$(DMG_ROOT)/Applications"
	hdiutil create -volname "cursoradmin" -srcfolder "$(DMG_ROOT)" -ov -format UDZO "$(DMG)"
	@echo "Created $(DMG). Drag cursoradmin.app to /Applications and open it once."
	@echo "Then use ~/.local/bin/cursoradmin (check: which cursoradmin), not the binary in this folder."

clean:
	swift package clean
	rm -rf .build
