import AppKit
import UniformTypeIdentifiers
import Foundation

/// "Colors" section shown as the accessory view of the app's status window.
/// It reads and writes the same settings as "cursoradmin settings" (through
/// SettingsStore, which posts the settings-changed notification the daemon
/// listens to), so changes apply live.
final class ColorsSection: NSObject {
    let view: NSView

    private let shapePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let shapePreview = NSImageView()
    private let shapeErrorLabel = NSTextField(wrappingLabelWithString: "")

    private let followCheckbox = NSButton(checkboxWithTitle: "Follow System Settings colors", target: nil, action: nil)
    private let fillWell = NSColorWell()
    private let outlineWell = NSColorWell()
    private let fillReset = NSButton(title: "Reset", target: nil, action: nil)
    private let outlineReset = NSButton(title: "Reset", target: nil, action: nil)
    private let widthSlider = NSSlider(value: 0, minValue: 0, maxValue: 8, target: nil, action: nil)
    private let widthLabel = NSTextField(labelWithString: "artwork")
    private let widthReset = NSButton(title: "Reset", target: nil, action: nil)
    private let opacitySlider = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let opacityLabel = NSTextField(labelWithString: "1.00")

    private let warningLabel = NSTextField(wrappingLabelWithString:
        "Custom pointer colors are set in System Settings, so macOS hides the triangle. Reset them in System Settings > Accessibility > Display > Pointer, or give CygnetArrow Full Disk Access.")
    private let fdaButton = NSButton(title: "Open Full Disk Access", target: nil, action: nil)

    /// Color well and slider drags are written at most every 0.1 s (about 10 per second).
    private let minimumWriteInterval: TimeInterval = 0.1
    private var lastWrite = Date.distantPast
    private var pendingWrite: DispatchWorkItem?
    private var pendingChanges: [String: () -> Void] = [:]
    private var warningTimer: Timer?

    override init() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 250))
        super.init()
        build()
        NSColorPanel.shared.showsAlpha = true
        reload()
        warningTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateWarning()
        }
    }

    deinit {
        warningTimer?.invalidate()
    }

    // MARK: - Layout

    private func build() {
        let title = NSTextField(labelWithString: "Colors")
        title.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)

        shapePopup.addItems(withTitles: ["Triangle", "Lapsus", "Dot"])
        shapePopup.menu?.addItem(.separator())
        shapePopup.addItem(withTitle: "Custom SVG…")
        shapePopup.target = self
        shapePopup.action = #selector(shapeChanged(_:))
        shapePreview.imageScaling = .scaleProportionallyUpOrDown
        shapePreview.translatesAutoresizingMaskIntoConstraints = false
        shapePreview.widthAnchor.constraint(equalToConstant: 48).isActive = true
        shapePreview.heightAnchor.constraint(equalToConstant: 48).isActive = true
        shapeErrorLabel.textColor = .systemOrange
        shapeErrorLabel.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        shapeErrorLabel.translatesAutoresizingMaskIntoConstraints = false
        shapeErrorLabel.widthAnchor.constraint(equalToConstant: 420).isActive = true
        shapeErrorLabel.isHidden = true

        followCheckbox.target = self
        followCheckbox.action = #selector(followChanged(_:))

        for well in [fillWell, outlineWell] {
            well.target = self
            well.action = #selector(colorChanged(_:))
            well.translatesAutoresizingMaskIntoConstraints = false
            well.widthAnchor.constraint(equalToConstant: 56).isActive = true
            well.heightAnchor.constraint(equalToConstant: 24).isActive = true
            if #available(macOS 14.0, *) {
                well.supportsAlpha = true
            }
        }
        for button in [fillReset, outlineReset, widthReset] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
        }
        fillReset.action = #selector(resetFill(_:))
        outlineReset.action = #selector(resetOutline(_:))
        widthReset.action = #selector(resetWidth(_:))
        fillReset.toolTip = "Use the System Settings fill color (fillColor = system)"
        outlineReset.toolTip = "Use the System Settings outline color (outlineColor = system)"
        widthReset.toolTip = "Use the outline width of the artwork (outlineWidth = artwork)"

        for slider in [widthSlider, opacitySlider] {
            slider.target = self
            slider.action = #selector(sliderChanged(_:))
            slider.isContinuous = true
            slider.translatesAutoresizingMaskIntoConstraints = false
            slider.widthAnchor.constraint(equalToConstant: 180).isActive = true
        }
        for label in [widthLabel, opacityLabel] {
            label.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalToConstant: 60).isActive = true
        }

        func row(_ label: String, _ controls: [NSView]) -> NSStackView {
            let text = NSTextField(labelWithString: label)
            text.alignment = .right
            text.translatesAutoresizingMaskIntoConstraints = false
            text.widthAnchor.constraint(equalToConstant: 90).isActive = true
            let stack = NSStackView(views: [text] + controls)
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 8
            return stack
        }

        let warningRow = NSStackView(views: [warningLabel, fdaButton])
        warningRow.orientation = .vertical
        warningRow.alignment = .leading
        warningRow.spacing = 6
        warningLabel.translatesAutoresizingMaskIntoConstraints = false
        warningLabel.widthAnchor.constraint(equalToConstant: 420).isActive = true
        warningLabel.textColor = .systemOrange
        fdaButton.bezelStyle = .rounded
        fdaButton.controlSize = .small
        fdaButton.target = self
        fdaButton.action = #selector(openFullDiskAccess(_:))

        let rows = NSStackView(views: [
            title,
            row("Shape:", [shapePopup, shapePreview]),
            shapeErrorLabel,
            followCheckbox,
            row("Fill:", [fillWell, fillReset]),
            row("Outline:", [outlineWell, outlineReset]),
            row("Outline width:", [widthSlider, widthLabel, widthReset]),
            row("Opacity:", [opacitySlider, opacityLabel]),
            warningRow
        ])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 8
        rows.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rows.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor),
            rows.topAnchor.constraint(equalTo: view.topAnchor),
            rows.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: 440).isActive = true
    }

    // MARK: - Reading

    private static func nsColor(_ color: RGBAColor) -> NSColor {
        NSColor(
            srgbRed: CGFloat(color.red),
            green: CGFloat(color.green),
            blue: CGFloat(color.blue),
            alpha: CGFloat(color.alpha)
        )
    }

    /// Shows the stored settings. The wells show the colors actually used
    /// (override, System Settings, or default).
    func reload() {
        let settings = SettingsStore.load()
        let appearance = AppearanceResolver.resolve(settings: settings)
        followCheckbox.state = settings.followSystemColors ? .on : .off
        fillWell.color = ColorsSection.nsColor(appearance.fill)
        outlineWell.color = ColorsSection.nsColor(appearance.outline)
        fillWell.isEnabled = !settings.followSystemColors
        outlineWell.isEnabled = !settings.followSystemColors
        if let width = settings.outlineWidth {
            widthSlider.doubleValue = min(max(width, widthSlider.minValue), widthSlider.maxValue)
            widthLabel.stringValue = String(format: "%.2f pt", width)
        } else {
            widthLabel.stringValue = "artwork"
        }
        opacitySlider.doubleValue = settings.opacity
        opacityLabel.stringValue = String(format: "%.2f", settings.opacity)
        updateWarning()
        updateShape(settings: settings)
    }

    // MARK: - Shape

    private static let customTitle = "Custom SVG…"

    private func updateShape(settings: AppSettings) {
        let shape = ShapeResolver.resolve(settings: settings)
        let stored = settings.shape.lowercased()
        switch stored {
        case "", "triangle", "default", "artwork":
            shapePopup.selectItem(withTitle: "Triangle")
        case "lapsus":
            shapePopup.selectItem(withTitle: "Lapsus")
        case "dot":
            shapePopup.selectItem(withTitle: "Dot")
        default:
            if let item = shapePopup.item(withTitle: ColorsSection.customTitle) {
                item.toolTip = settings.shape
            }
            shapePopup.selectItem(withTitle: ColorsSection.customTitle)
            shapePopup.toolTip = settings.shape
        }
        if shape.source != "custom" {
            shapePopup.toolTip = nil
        }
        if let error = shape.error {
            shapeErrorLabel.stringValue = error
            shapeErrorLabel.isHidden = false
        } else {
            shapeErrorLabel.isHidden = true
        }

        let appearance = AppearanceResolver.resolve(settings: settings)
        let rendered = CursorRenderer.render(
            shape.artwork,
            fill: appearance.fill,
            outline: appearance.outline,
            opacity: appearance.opacity,
            outlineWidth: appearance.outlineWidth
        )
        if rendered.images.count > 1 {
            let image = NSImage(cgImage: rendered.images[1], size: NSSize(width: 48, height: 48))
            shapePreview.image = image
        }
    }

    @objc private func shapeChanged(_ sender: NSPopUpButton) {
        flushPendingWrites()
        let title = sender.titleOfSelectedItem ?? "Triangle"
        if title == ColorsSection.customTitle {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.message = "Choose an SVG file for the pointer shape"
            if let svg = UTType(filenameExtension: "svg") {
                panel.allowedContentTypes = [svg]
            }
            NSApp.activate(ignoringOtherApps: true)
            panel.level = .modalPanel
            if panel.runModal() == .OK, let url = panel.url {
                let path = url.path
                write { $0.shape = path }
            }
            reload()
            return
        }
        let value = title.lowercased()
        write { $0.shape = value }
        reload()
    }

    /// "#RRGGBBAA" in sRGB. Colors from the Grayscale slider or other spaces
    /// are converted to sRGB first.
    static func hexString(for color: NSColor) -> String? {
        let rgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB)
        guard let rgb else { return nil }
        func byte(_ value: CGFloat) -> String {
            String(format: "%02x", Int((min(1, max(0, value)) * 255).rounded()))
        }
        return "#\(byte(rgb.redComponent))\(byte(rgb.greenComponent))\(byte(rgb.blueComponent))\(byte(rgb.alphaComponent))"
    }

    // MARK: - Writing

    /// Applies changes to the stored settings and saves them, which posts the
    /// settings-changed notification.
    private func write(_ change: (inout AppSettings) -> Void) {
        var settings = SettingsStore.load()
        change(&settings)
        SettingsStore.save(settings)
        updateShape(settings: settings)
    }

    /// Coalesces rapid updates per key; writes immediately if the last write
    /// was at least 0.1 s ago, otherwise schedules the latest value.
    private func throttled(_ key: String, _ change: @escaping () -> Void) {
        pendingChanges[key] = change
        let elapsed = Date().timeIntervalSince(lastWrite)
        if elapsed >= minimumWriteInterval && pendingWrite == nil {
            flushPendingWrites()
            return
        }
        guard pendingWrite == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingWrite = nil
            self.flushPendingWrites()
        }
        pendingWrite = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, minimumWriteInterval - elapsed), execute: work)
    }

    /// Writes any throttled changes now. Called before immediate changes and
    /// when the window closes.
    func flushPendingWrites() {
        pendingWrite?.cancel()
        pendingWrite = nil
        guard !pendingChanges.isEmpty else { return }
        let changes = pendingChanges
        pendingChanges = [:]
        lastWrite = Date()
        for change in changes.values {
            change()
        }
    }

    private func prepareColorPanel() {
        NSColorPanel.shared.showsAlpha = true
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        prepareColorPanel()
        guard !SettingsStore.load().followSystemColors else { return }
        guard let hex = ColorsSection.hexString(for: sender.color), let color = RGBAColor.parse(hex) else { return }
        let isFill = sender === fillWell
        throttled(isFill ? "fillColor" : "outlineColor") { [weak self] in
            self?.write { settings in
                if isFill {
                    settings.fillColor = color
                } else {
                    settings.outlineColor = color
                }
            }
        }
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        if sender === widthSlider {
            let width = (widthSlider.doubleValue * 100).rounded() / 100
            widthLabel.stringValue = String(format: "%.2f pt", width)
            throttled("outlineWidth") { [weak self] in
                self?.write { $0.outlineWidth = width }
            }
        } else {
            let opacity = (opacitySlider.doubleValue * 100).rounded() / 100
            opacityLabel.stringValue = String(format: "%.2f", opacity)
            throttled("opacity") { [weak self] in
                self?.write { $0.opacity = opacity }
            }
        }
    }

    @objc private func followChanged(_ sender: NSButton) {
        flushPendingWrites()
        let follow = sender.state == .on
        write { $0.followSystemColors = follow }
        reload()
    }

    @objc private func resetFill(_ sender: Any?) {
        flushPendingWrites()
        write { $0.fillColor = nil }
        reload()
    }

    @objc private func resetOutline(_ sender: Any?) {
        flushPendingWrites()
        write { $0.outlineColor = nil }
        reload()
    }

    @objc private func resetWidth(_ sender: Any?) {
        flushPendingWrites()
        write { $0.outlineWidth = nil }
        reload()
    }

    @objc private func openFullDiskAccess(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Full Disk Access warning

    /// Shown when the live cursorIsCustomized flag is 1 and the daemon reports
    /// no Full Disk Access, or its last flag write failed.
    static func shouldShowWarning() -> Bool {
        guard CustomizedFlag.readFlag() == true else { return false }
        guard let report = NSDictionary(contentsOf: CustomizedFlag.diagnosticsURL) as? [String: Any] else {
            return false
        }
        let noAccess = (report["fullDiskAccess"] as? String) == "no"
        let writeFailed = (report["writeSucceeded"] as? String) == "no"
        return noAccess || writeFailed
    }

    private func updateWarning() {
        let show = ColorsSection.shouldShowWarning()
        warningLabel.isHidden = !show
        fdaButton.isHidden = !show
        warningLabel.superview?.isHidden = !show
    }
}
