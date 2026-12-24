[... earlier output omitted: 311 lines, 11634 characters dropped from the start ...]
            }
        }
    }
    func startService() {
        log(.progress, "Starting the background service…")
        inBackground({ () -> (LaunchAgent.StartResult?, Bool, String?) in
            do {
                let result = try LaunchAgent.start()
                let ok = result.running ? PaneModel.appliedOK() : false
                return (result, ok, nil)
            } catch {
                return (nil, false, String(describing: error))
            }
        }) { [weak self] outcome in
            guard let self else { return }
            self.finishStart(outcome.0, applied: outcome.1, error: outcome.2)
        }
    }

    func reregisterService() {
        log(.progress, "Re-registering the background service…")
        inBackground({ () -> (LaunchAgent.StartResult?, Bool, String?) in
            do {
                let result = try LaunchAgent.reregister()
                let ok = result.running ? PaneModel.appliedOK() : false
                return (result, ok, nil)
            } catch {
                return (nil, false, String(describing: error))
            }
        }) { [weak self] outcome in
            guard let self else { return }
            if outcome.0 != nil {
                self.log(.ok, LaunchAgent.updatedMessage)
            }
            self.finishStart(outcome.0, applied: outcome.1, error: outcome.2, announceReregister: false)
        }
    }

    /// Applies the saved appearance and reports whether read-back passed.
    /// Call off the main thread.
    static func appliedOK() -> Bool {
        let applied = (try? CursorRegistrar.applyCurrentAppearance()) ?? []
        return !applied.isEmpty && applied.allSatisfy(\.verified)
    }

    private func finishStart(_ result: LaunchAgent.StartResult?, applied ok: Bool, error: String?, announceReregister: Bool = true) {
        canReregister = false
        guard let result else {
            log(.warning, error ?? "The background service did not start.")
            return
        }
        if result.reregistered && announceReregister {
            log(.ok, LaunchAgent.updatedMessage)
        }
        if result.running {
                log(ok ? .ok : .warning, "Started. Verification: \(ok ? "PASS" : "FAIL")")
                needsLoginItems = false
            } else if result.requiresApproval {
                log(.warning, "Not started: background permission for cursoradmin is off.")
                needsLoginItems = true
            } else {
                log(.warning, result.message ?? "The background service did not start.")
                canReregister = result.exit78
            }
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


// MARK: - Sidebar items

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case pointer, colors, status, advanced, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pointer: return "Pointer"
        case .colors: return "Colors"
        case .status: return "Status"
        case .advanced: return "Advanced"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .pointer: return "cursorarrow"
        case .colors: return "paintpalette"
        case .status: return "waveform.path.ecg"
        case .advanced: return "slider.horizontal.3"
        case .about: return "info.circle"
        }
    }

    var tileColor: Color {
        switch self {
        case .pointer: return .blue
        case .colors: return .orange
        case .status: return .green
        case .advanced: return .purple
        case .about: return .gray
        }
    }

    /// Words the sidebar search matches, besides the title.
    var keywords: [String] {
        switch self {
        case .pointer: return ["shape", "pointer size", "scale", "triangle", "lapsus", "dot", "svg"]
        case .colors: return ["outline", "fill", "outline width", "opacity", "follow system settings", "reset colors"]
        case .status: return ["service", "running", "stopped", "start", "stop", "re-register", "verification", "log", "login items"]
        case .advanced: return ["redraw", "forcerefresh", "customized", "full disk access"]
        case .about: return ["version", "build", "sdk", "repo", "uninstall"]
        }
    }
}

/// Selection and back/forward history, like System Settings.
final class NavigationModel: ObservableObject {
    @Published private(set) var selection: SidebarItem = .pointer
    @Published var search = ""
    private var history: [SidebarItem] = [.pointer]
    private var index = 0
    private var changingFromHistory = false

    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < history.count - 1 }

    func select(_ item: SidebarItem?) {
        guard let item, item != selection else { return }
        selection = item
        if changingFromHistory {
            changingFromHistory = false
            return
        }
        if index < history.count - 1 {
            history.removeSubrange((index + 1)...)
        }
        history.append(item)
        index = history.count - 1
    }

    func goBack() {
        guard canGoBack else { return }
        index -= 1
        changingFromHistory = true
        selection = history[index]
        changingFromHistory = false
    }

    func goForward() {
        guard canGoForward else { return }
        index += 1
        changingFromHistory = true
        selection = history[index]
        changingFromHistory = false
    }
}

/// Small colored rounded-square icon with a white SF Symbol, like System Settings.
struct SidebarTile: View {
    let item: SidebarItem

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(item.tileColor)
            .frame(width: 20, height: 20)
            .overlay(
                Image(systemName: item.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
            )
    }
}

// MARK: - Pane

struct SettingsPane: View {
    @ObservedObject var model: PaneModel
    @StateObject private var navigation = NavigationModel()

    private var visibleItems: [SidebarItem] {
        let query = navigation.search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return SidebarItem.allCases }
        return SidebarItem.allCases.filter { item in
            item.title.lowercased().contains(query) || item.keywords.contains { $0.contains(query) }
        }
    }

    private var selectionBinding: Binding<SidebarItem?> {
        Binding(
            get: { navigation.selection },
            set: { navigation.select($0) }
        )
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 215, ideal: 228, max: 240)
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 760, minHeight: 560)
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
        .confirmationDialog(
            "Clear the log?",
            isPresented: $model.confirmClearLog,
            titleVisibility: .visible
        ) {
            Button("Clear", role: .destructive) {
                model.clearLog()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This empties ~/Library/Logs/cursoradmin.log.")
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

    private var sidebar: some View {
        VStack(spacing: 0) {
            accountRow
            List(selection: selectionBinding) {
                ForEach(visibleItems) { item in
                    Label {
                        Text(item.title)
                    } icon: {
                        SidebarTile(item: item)
                    }
                    .tag(item)
                }
            }
            .listStyle(.sidebar)
        }
        .searchable(text: $navigation.search, placement: .sidebar, prompt: "Search")
        .modifier(HideSidebarToggle())
    }

    /// Like the Apple Account row at the top of the System Settings sidebar.
    private var accountRow: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("cursoradmin")
                    .font(.headline)
                HStack(spacing: 4) {
                    Circle()
                        .fill(model.running ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(sidebarCaption)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var sidebarCaption: String {
        if let last = model.statusLines.last {
            return last.text
        }
        return model.running ? "Running" : "Stopped"
    }

    private var detail: some View {
        Group {
            switch navigation.selection {
            case .pointer: pointerPane
            case .colors: colorsPane
            case .status: StatusPane(model: model)
            case .advanced: advancedPane
            case .about: aboutPane
            }
        }
        .navigationTitle(navigation.selection.title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ControlGroup {
                    Button {
                        navigation.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!navigation.canGoBack)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back")
                    Button {
                        navigation.goForward()
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!navigation.canGoForward)
                    .keyboardShortcut("]", modifiers: .command)
                    .help("Forward")
                }
            }
        }
    }

    private var pointerPane: some View {
        Form {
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
                                value: AppSettings.clampScale(model.settings.scale),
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
        }
        .formStyle(.grouped)
    }

    private var colorsPane: some View {
        Form {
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
        }
        .formStyle(.grouped)
    }

    private var advancedPane: some View {
        Form {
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
        }
        .formStyle(.grouped)
    }

    private var aboutPane: some View {
        Form {
            Section {
                LabeledContent("Version", value: AppInfo.version)
                LabeledContent("Build SDK", value: AppInfo.sdkStamp)
                LabeledContent("Repository") {
                    Link("florencevision/CygnetCursor", destination: URL(string: "https://github.com/florencevision/CygnetCursor")!)
                }
            }
            Section {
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

/// The Status pane: service controls, recent status lines and the live log.
struct StatusPane: View {
    @ObservedObject var model: PaneModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(model.running ? Color.green : Color.secondary)
                            .frame(width: 9, height: 9)
                        Text(model.running ? "Running" : "Stopped")
                        Spacer()
                        if model.busy {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Button(model.running ? "Stop" : "Start") {
                            model.toggleService()
                        }
                        .disabled(model.busy)
                        Button("Re-register") {
                            model.reregisterService()
                        }
                        .disabled(model.busy)
                    }
                    LabeledContent("Verification", value: model.verification)
                    LabeledContent("Applied", value: model.appliedDescription)
                }

                Section("Recent activity") {
        ForEach(model.statusLines) { line in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: line.kind.symbol)
                    .foregroundColor(line.kind == .warning ? .orange : .secondary)
                Text(line.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        if model.needsLoginItems {
            LabeledContent {
                Button("Open Login Items") {
                    LoginItemsHelp.openLoginItems()
                }
                .controlSize(.small)
            } label: {
                Text(LoginItemsHelp.title)
                Text("Open System Settings › General › Login Items & Extensions, allow cursoradmin under \"Allow in the Background\", then click Start.")
            }
        }
        if model.canReregister {
            HStack {
                Spacer()
                Button("Re-register") {
                    model.reregisterService()
                }
                .controlSize(.small)
                .disabled(model.busy)
            }
                }

                Section("Log") {
                    LogView(text: model.logText)
                        .frame(minHeight: 200, idealHeight: 240)
                    HStack {
                        Button("Copy") { model.copyLog() }
                        Button("Clear…") { model.confirmClearLog = true }
                        Button("Reveal in Finder") { model.revealLog() }
                        Spacer()
                    }
                    .controlSize(.small)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { model.startLogWatch() }
        .onDisappear { model.stopLogWatch() }
    }
}

/// Read-only, selectable, monospaced log text that follows the bottom unless
/// the user scrolled up.
struct LogView: NSViewRepresentable {
    var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
            textView.textColor = .secondaryLabelColor
            textView.textContainerInset = NSSize(width: 4, height: 4)
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.boundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
        context.coordinator.scrollView = scroll
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        if textView.string != text {
            let follow = context.coordinator.followsBottom
            textView.string = text
            if follow {
                textView.scrollToEndOfDocument(nil)
            }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        weak var scrollView: NSScrollView?
        var followsBottom = true

        @objc func boundsChanged(_ notification: Notification) {
            guard let scroll = scrollView, let document = scroll.documentView else { return }
            let visible = scroll.contentView.bounds
            // Within 8 pt of the bottom counts as following.
            followsBottom = visible.maxY >= document.frame.maxY - 8
        }
    }
}

/// Removes the sidebar toggle button, which is not needed here (macOS 14+).
struct HideSidebarToggle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.toolbar(removing: .sidebarToggle)
        } else {
            content
        }
    }
}

enum AppInfo {
    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// The SDK version the binary is stamped with (set by the Makefile with vtool).
    static var sdkStamp: String {
        guard let sdk = Bundle.main.infoDictionary?["DTSDKName"] as? String else {
            return "stamped by make (vtool -show-build shows it)"
        }
        return sdk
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

/// NSSlider with tick marks (Normal … Large).
struct TickSlider: NSViewRepresentable {
    var value: Double
    var range: ClosedRange<Double>
    var ticks: Int
    var onChange: (Double) -> Void

    /// Maps the value into 0...1 so the thumb position always matches the
    /// field: the lower bound is at the far left, the upper bound at the far right.
    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: fraction, minValue: 0, maxValue: 1,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.numberOfTickMarks = ticks
        slider.allowsTickMarkValuesOnly = false
        slider.tickMarkPosition = .below
        slider.isContinuous = true
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.range = range
        slider.minValue = 0
        slider.maxValue = 1
        if abs(slider.doubleValue - fraction) > 0.0005 {
            slider.doubleValue = fraction
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange, range: range) }

    final class Coordinator: NSObject {
        var onChange: (Double) -> Void
        var range: ClosedRange<Double>
        init(onChange: @escaping (Double) -> Void, range: ClosedRange<Double>) {
            self.onChange = onChange
            self.range = range
        }
        @objc func changed(_ sender: NSSlider) {
            let f = min(1, max(0, sender.doubleValue))
            onChange(range.lowerBound + f * (range.upperBound - range.lowerBound))
        }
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
