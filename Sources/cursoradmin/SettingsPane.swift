import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

/// Bridges the window to the same settings and service code the CLI uses.
final class PaneModel: ObservableObject {
    weak var controller: StatusWindowController?

    @Published var settings = SettingsStore.load()
    @Published var running = false
    @Published var verification = "not applied"
    @Published var note: String?
    @Published var preview: NSImage?
    @Published var shapeError: String?
    @Published var showFDAWarning = false
    @Published var needsLoginItems = false
    @Published var busy = false
    @Published var confirmUninstall = false
    @Published var importingSVG = false
    @Published var pathNote: String?

    let daemonIsThisProcess: Bool
    private var timer: Timer?
    private var settingsObserver: NSObjectProtocol?

    init(daemonIsThisProcess: Bool) {
        self.daemonIsThisProcess = daemonIsThisProcess
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
        settingsObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.cursoradmin.settingsDidChange"), object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let current = SettingsStore.load()
            if current != self.settings {
                self.settings = current
                self.updatePreview()
            }
        }
    }

    deinit {
        timer?.invalidate()
        if let settingsObserver {
            DistributedNotificationCenter.default().removeObserver(settingsObserver)
        }
    }

    func refresh() {
        settings = SettingsStore.load()
        refreshStatus()
        updatePreview()
        if !FinderInstall.loginPathContainsLocalBin() {
            pathNote = "~/.local/bin is not on your PATH. Add this line to ~/.zshrc: " + FinderInstall.pathLine
        } else {
            pathNote = nil
        }
    }

    func refreshStatus() {
        let isRunning = daemonIsThisProcess || LaunchAgent.isRunning()
        if isRunning != running { running = isRunning }
        let checks = isRunning ? CursorRegistrar.verifyExpected() : []
        let text: String
        if checks.isEmpty {
            text = "not applied"
        } else {
            text = checks.allSatisfy(\.verified) ? "PASS" : "FAIL"
        }
        if text != verification { verification = text }
        let warn = ColorsSectionWarning.shouldShow()
        if warn != showFDAWarning { showFDAWarning = warn }
        if isRunning && needsLoginItems { needsLoginItems = false }
    }

    func updatePreview() {
        let shape = ShapeResolver.resolve(settings: settings)
        shapeError = shape.error
        let appearance = AppearanceResolver.resolve(settings: settings)
        let rendered = CursorRenderer.render(
            shape.artwork,
            fill: appearance.fill,
            outline: appearance.outline,
            opacity: appearance.opacity,
            outlineWidth: appearance.outlineWidth,
            pointerScale: appearance.scale
        )
        if rendered.images.count > 1 {
            preview = NSImage(cgImage: rendered.images[1], size: NSSize(width: 48, height: 48))
        }
    }

    /// Saves a change through SettingsStore (which notifies the daemon).
    func update(_ change: (inout AppSettings) -> Void) {
        var next = SettingsStore.load()
        change(&next)
        SettingsStore.save(next)
        settings = next
        updatePreview()
    }

    // MARK: Service actions

    func toggleService() {
        if running {
            controller?.stopService()
        } else {
            startService()
        }
    }

    func startService() {
        do {
            let result = try LaunchAgent.start()
            if result.running {
                let applied = (try? CursorRegistrar.applyCurrentAppearance()) ?? []
                let ok = !applied.isEmpty && applied.allSatisfy(\.verified)
                note = "Started. Verification: \(ok ? "PASS" : "FAIL")"
                needsLoginItems = false
            } else if result.requiresApproval {
                note = "Not started: background permission for cursoradmin is off."
                needsLoginItems = true
            } else {
                note = result.message ?? "The background service did not start."
            }
        } catch {
            note = String(describing: error)
        }
        refreshStatus()
    }
}

/// Full Disk Access warning condition, shared with the earlier Colors section.
enum ColorsSectionWarning {
    static func shouldShow() -> Bool {
        guard CustomizedFlag.readFlag() == true else { return false }
        guard let report = NSDictionary(contentsOf: CustomizedFlag.diagnosticsURL) as? [String: Any] else {
            return false
        }
        let noAccess = (report["fullDiskAccess"] as? String) == "no"
        let writeFailed = (report["writeSucceeded"] as? String) == "no"
        return noAccess || writeFailed
    }
}

// MARK: - Pane

struct SettingsPane: View {
    @ObservedObject var model: PaneModel

    var body: some View {
        Form {
            header

            Section("Service") {
                LabeledContent {
                    Button(model.running ? "Stop" : "Start") {
                        model.toggleService()
                    }
                    .disabled(model.busy)
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(model.running ? Color.green : Color.secondary)
                            .frame(width: 9, height: 9)
                        Text(model.running ? "Running" : "Stopped")
                    }
                }
                if let note = model.note, !note.isEmpty {
                    Text(note)
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                LabeledContent("Verification", value: model.verification)
                if let pathNote = model.pathNote {
                    Text(pathNote)
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
            }

            Section("Pointer") {
                LabeledContent("Shape") {
                    HStack(spacing: 10) {
                        ShapePopup(model: model)
                            .frame(width: 150)
                        if let preview = model.preview {
                            let side = 36 * CGFloat(0.5 + 0.5 * AppSettings.clampScale(model.settings.scale))
                            Image(nsImage: preview)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: side, height: side)
                                .frame(width: 72, height: 72)
                        }
                    }
                }
                if let error = model.shapeError {
                    Text(error)
                        .font(.callout)
                        .foregroundColor(.orange)
                }
                LabeledContent("Pointer size") {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(spacing: 2) {
                            TickSlider(
                                value: model.settings.scale,
                                range: 1...4,
                                ticks: 8
                            ) { value in
                                let scale = (AppSettings.clampScale(value) * 10).rounded() / 10
                                model.update { $0.scale = scale }
                            }
                            .frame(width: 220)
                            HStack {
                                Text("Normal")
                                Spacer()
                                Text("Large")
                            }
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(width: 220)
                        }
                        NumericEntry(
                            value: AppSettings.clampScale(model.settings.scale),
                            suffix: "×",
                            decimals: 1,
                            placeholder: nil,
                            onCommit: { typed in
                                guard let typed else { return }
                                let scale = (AppSettings.clampScale(typed) * 10).rounded() / 10
                                model.update { $0.scale = scale }
                            },
                            onNudge: { direction, big in
                                let step = big ? 0.5 : 0.1
                                let scale = (AppSettings.clampScale(model.settings.scale + Double(direction) * step) * 10).rounded() / 10
                                model.update { $0.scale = scale }
                            }
                        )
                        .frame(width: 62, height: 22)
                        Stepper("", value: Binding(
                            get: { AppSettings.clampScale(model.settings.scale) },
                            set: { value in model.update { $0.scale = (value * 10).rounded() / 10 } }
                        ), in: 1...4, step: 0.1)
                        .labelsHidden()
                    }
                }
            }

            Section {
                LabeledContent("Pointer outline color") {
                    ColorWell(color: outlineBinding, enabled: !model.settings.followSystemColors)
                        .frame(width: 44, height: 24)
                }
                LabeledContent("Pointer fill color") {
                    ColorWell(color: fillBinding, enabled: !model.settings.followSystemColors)
                        .frame(width: 44, height: 24)
                }
                LabeledContent("Outline width") {
                    HStack(spacing: 8) {
                        Slider(value: Binding(
                            get: { model.settings.outlineWidth ?? 0 },
                            set: { value in
                                let width = (value * 10).rounded() / 10
                                model.update { $0.outlineWidth = width }
                            }
                        ), in: 0...8)
                        .frame(width: 200)
                        NumericEntry(
                            value: model.settings.outlineWidth,
                            suffix: " pt",
                            decimals: 1,
                            placeholder: "artwork",
                            onCommit: { typed in
                                if let typed {
                                    let width = min(8, max(0, (typed * 10).rounded() / 10))
                                    model.update { $0.outlineWidth = width }
                                } else {
                                    model.update { $0.outlineWidth = nil }
                                }
                            },
                            onNudge: { direction, big in
                                let step = big ? 1.0 : 0.1
                                let width = min(8, max(0, ((model.settings.outlineWidth ?? 0) + Double(direction) * step) * 10).rounded() / 10)
                                model.update { $0.outlineWidth = width }
                            }
                        )
                        .frame(width: 66, height: 22)
                        Stepper("", value: Binding(
                            get: { model.settings.outlineWidth ?? 0 },
                            set: { value in model.update { $0.outlineWidth = (value * 10).rounded() / 10 } }
                        ), in: 0...8, step: 0.1)
                        .labelsHidden()
                    }
                }
                LabeledContent("Opacity") {
                    HStack(spacing: 8) {
                        Slider(value: Binding(
                            get: { model.settings.opacity },
                            set: { value in
                                let opacity = (value * 100).rounded() / 100
                                model.update { $0.opacity = opacity }
                            }
                        ), in: 0...1)
                        .frame(width: 200)
                        NumericEntry(
                            value: (model.settings.opacity * 100).rounded(),
                            suffix: " %",
                            decimals: 0,
                            placeholder: nil,
                            onCommit: { typed in
                                guard let typed else { return }
                                let percent = min(100, max(0, typed.rounded()))
                                model.update { $0.opacity = percent / 100 }
                            },
                            onNudge: { direction, big in
                                let step: Double = big ? 10 : 1
                                let percent = min(100, max(0, (model.settings.opacity * 100).rounded() + Double(direction) * step))
                                model.update { $0.opacity = percent / 100 }
                            }
                        )
                        .frame(width: 66, height: 22)
                        Stepper("", value: Binding(
                            get: { (model.settings.opacity * 100).rounded() },
                            set: { value in model.update { $0.opacity = min(100, max(0, value)) / 100 } }
                        ), in: 0...100, step: 1)
                        .labelsHidden()
                    }
                }
                Toggle(isOn: Binding(
                    get: { model.settings.followSystemColors },
                    set: { value in model.update { $0.followSystemColors = value } }
                )) {
                    Text("Follow System Settings colors")
                    Text("Use the pointer fill and outline colors from System Settings > Accessibility > Display > Pointer. Colors set here do not need Full Disk Access.")
                }
                .toggleStyle(.switch)
                HStack {
                    Spacer()
                    Button("Reset Colors") {
                        model.update {
                            $0.fillColor = nil
                            $0.outlineColor = nil
                            $0.outlineWidth = nil
                        }
                    }
                }
            }

            Section("Advanced") {
                Toggle(isOn: Binding(
                    get: { model.settings.forceRefresh },
                    set: { value in model.update { $0.forceRefresh = value } }
                )) {
                    Text("Redraw the pointer after changes")
                    Text("Makes new colors and shapes show right away, without moving the pointer to another window.")
                }
                .toggleStyle(.switch)
                Toggle(isOn: Binding(
                    get: { model.settings.overrideCustomizedFlag },
                    set: { value in model.update { $0.overrideCustomizedFlag = value } }
                )) {
                    Text("Use System Settings colors even when macOS marks the pointer as customized")
                    Text("Clears cursorIsCustomized while cursoradmin runs, and puts the original value back on Stop. Needs Full Disk Access.")
                }
                .toggleStyle(.switch)
                if model.showFDAWarning {
                    LabeledContent {
                        Button("Open Full Disk Access") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } label: {
                        Text("Custom pointer colors are set in System Settings, so macOS hides the triangle. Reset them in System Settings, or give cursoradmin Full Disk Access.")
                            .foregroundColor(.orange)
                    }
                }
            }

            Section {
                if model.needsLoginItems {
                    LabeledContent {
                        Button("Open Login Items") {
                            LoginItemsHelp.openLoginItems()
                        }
                    } label: {
                        Text(LoginItemsHelp.title)
                        Text("Open System Settings › General › Login Items & Extensions, allow cursoradmin under \"Allow in the Background\", then click Start.")
                    }
                }
                HStack {
                    Spacer()
                    Button("Uninstall cursoradmin…", role: .destructive) {
                        model.confirmUninstall = true
                    }
                    .disabled(model.busy)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, idealWidth: 560)
        .confirmationDialog(
            "Uninstall cursoradmin?",
            isPresented: $model.confirmUninstall,
            titleVisibility: .visible
        ) {
            Button("Uninstall", role: .destructive) {
                model.controller?.performUninstall()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Uninstaller.confirmationText(options: Uninstaller.Options()))
        }
        .fileImporter(
            isPresented: $model.importingSVG,
            allowedContentTypes: [UTType(filenameExtension: "svg") ?? .xml],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.update { $0.shape = url.path }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
            Text("cursoradmin")
                .font(.title2.bold())
            Text("Custom pointer shape, colors and size.")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .listRowBackground(Color.clear)
    }

    private var fillBinding: Binding<NSColor> {
        Binding(
            get: { PaneColors.nsColor(AppearanceResolver.resolve(settings: model.settings).fill) },
            set: { color in
                guard !model.settings.followSystemColors,
                      let hex = PaneColors.hexString(for: color), let rgba = RGBAColor.parse(hex) else { return }
                model.update { $0.fillColor = rgba }
            }
        )
    }

    private var outlineBinding: Binding<NSColor> {
        Binding(
            get: { PaneColors.nsColor(AppearanceResolver.resolve(settings: model.settings).outline) },
            set: { color in
                guard !model.settings.followSystemColors,
                      let hex = PaneColors.hexString(for: color), let rgba = RGBAColor.parse(hex) else { return }
                model.update { $0.outlineColor = rgba }
            }
        )
    }
}

enum PaneColors {
    static func nsColor(_ color: RGBAColor) -> NSColor {
        NSColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: CGFloat(color.alpha))
    }

    /// "#RRGGBBAA" in sRGB.
    static func hexString(for color: NSColor) -> String? {
        let rgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB)
        guard let rgb else { return nil }
        func byte(_ value: CGFloat) -> String {
            String(format: "%02x", Int((min(1, max(0, value)) * 255).rounded()))
        }
        return "#\(byte(rgb.redComponent))\(byte(rgb.greenComponent))\(byte(rgb.blueComponent))\(byte(rgb.alphaComponent))"
    }
}

// MARK: - AppKit controls bridged into SwiftUI

/// Shape popup: Triangle, Lapsus, Dot, Custom SVG… (opens the file importer).
struct ShapePopup: NSViewRepresentable {
    @ObservedObject var model: PaneModel

    func makeNSView(context: Context) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: ["Triangle", "Lapsus", "Dot"])
        popup.menu?.addItem(.separator())
        popup.addItem(withTitle: "Custom SVG…")
        popup.target = context.coordinator
        popup.action = #selector(Coordinator.changed(_:))
        return popup
    }

    func updateNSView(_ popup: NSPopUpButton, context: Context) {
        context.coordinator.model = model
        switch model.settings.shape.lowercased() {
        case "", "triangle", "default", "artwork":
            popup.selectItem(withTitle: "Triangle")
        case "lapsus":
            popup.selectItem(withTitle: "Lapsus")
        case "dot":
            popup.selectItem(withTitle: "Dot")
        default:
            popup.selectItem(withTitle: "Custom SVG…")
            popup.toolTip = model.settings.shape
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject {
        var model: PaneModel
        init(model: PaneModel) { self.model = model }

        @objc func changed(_ sender: NSPopUpButton) {
            let title = sender.titleOfSelectedItem ?? "Triangle"
            if title == "Custom SVG…" {
                model.importingSVG = true
                return
            }
            let value = title.lowercased()
            model.update { $0.shape = value }
        }
    }
}

/// NSSlider with tick marks (Normal … Large).
struct TickSlider: NSViewRepresentable {
    var value: Double
    var range: ClosedRange<Double>
    var ticks: Int
    var onChange: (Double) -> Void

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.numberOfTickMarks = ticks
        slider.allowsTickMarkValuesOnly = false
        slider.tickMarkPosition = .below
        slider.isContinuous = true
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.onChange = onChange
        if abs(slider.doubleValue - value) > 0.0005 {
            slider.doubleValue = value
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    final class Coordinator: NSObject {
        var onChange: (Double) -> Void
        init(onChange: @escaping (Double) -> Void) { self.onChange = onChange }
        @objc func changed(_ sender: NSSlider) { onChange(sender.doubleValue) }
    }
}

/// Capsule color well with alpha, opening the standard color panel.
struct ColorWell: NSViewRepresentable {
    @Binding var color: NSColor
    var enabled: Bool

    func makeNSView(context: Context) -> NSColorWell {
        let well = ActivatingColorWell(style: .minimal)
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        well.wantsLayer = true
        well.layer?.cornerRadius = 12
        well.layer?.masksToBounds = true
        if #available(macOS 14.0, *) {
            well.supportsAlpha = true
        }
        NSColorPanel.shared.showsAlpha = true
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        context.coordinator.owner = self
        well.isEnabled = enabled
        if !well.color.isEqual(color) {
            well.color = color
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    final class Coordinator: NSObject {
        var owner: ColorWell
        init(owner: ColorWell) { self.owner = owner }
        @objc func changed(_ sender: NSColorWell) {
            NSColorPanel.shared.showsAlpha = true
            owner.color = sender.color
        }
    }
}

/// Right-aligned numeric field with monospaced digits. Return or tabbing out
/// commits; invalid input goes back to the previous value; up/down arrows
/// nudge (Shift: bigger steps). A nil value shows the placeholder.
struct NumericEntry: NSViewRepresentable {
    var value: Double?
    var suffix: String
    var decimals: Int
    var placeholder: String?
    var onCommit: (Double?) -> Void
    /// direction (+1/-1), big step (Shift)
    var onNudge: (Int, Bool) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: "")
        field.alignment = .right
        field.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.isEditable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.owner = self
        if let editor = field.currentEditor(), field.window?.firstResponder === editor { return }
        context.coordinator.show(value, in: field)
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: NumericEntry
        init(owner: NumericEntry) { self.owner = owner }

        func show(_ value: Double?, in field: NSTextField) {
            if let value {
                field.stringValue = String(format: "%.\(owner.decimals)f", value) + owner.suffix
            } else {
                field.stringValue = ""
            }
        }

        private func parse(_ text: String) -> Double?? {
            var value = text.trimmingCharacters(in: .whitespaces).lowercased()
            if value.isEmpty { return .some(nil) }
            for suffix in ["×", "x", "pt", "%"] where value.hasSuffix(suffix) {
                value = String(value.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            value = value.replacingOccurrences(of: ",", with: ".")
            guard let number = Double(value), number.isFinite else { return nil }
            return .some(number)
        }

        private func commit(_ field: NSTextField) {
            if let parsed = parse(field.stringValue) {
                if parsed == nil && owner.placeholder == nil {
                    show(owner.value, in: field)
                    return
                }
                owner.onCommit(parsed)
            }
            // Show the stored value again (also reverts invalid input).
            DispatchQueue.main.async {
                self.show(self.owner.value, in: field)
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            commit(field)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let field = control as? NSTextField else { return false }
            let big = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            if commandSelector == #selector(NSResponder.moveUp(_:)) || commandSelector == #selector(NSResponder.moveDown(_:)) {
                let direction = commandSelector == #selector(NSResponder.moveUp(_:)) ? 1 : -1
                if let parsed = parse(field.stringValue), let typed = parsed {
                    owner.onCommit(typed)
                }
                owner.onNudge(direction, big)
                DispatchQueue.main.async {
                    self.show(self.owner.value, in: field)
                    field.window?.makeFirstResponder(field)
                }
                return true
            }
            return false
        }
    }
}

/// Color well that makes cursoradmin the active app and brings the color panel
/// to the front when it is clicked, so the panel's title and controls are live.
final class ActivatingColorWell: NSColorWell {
    override func mouseDown(with event: NSEvent) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        super.mouseDown(with: event)
        let panel = NSColorPanel.shared
        panel.worksWhenModal = true
        panel.becomesKeyOnlyIfNeeded = false
        if panel.isVisible {
            panel.orderFrontRegardless()
            panel.makeKey()
        }
    }

    override func activate(_ exclusive: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        super.activate(exclusive)
        let panel = NSColorPanel.shared
        panel.orderFrontRegardless()
        panel.makeKey()
    }
}
