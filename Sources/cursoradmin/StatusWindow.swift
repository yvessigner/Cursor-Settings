import AppKit
import Foundation
import SwiftUI
import Combine

/// The app's status window: a regular titled window with close and minimize
/// buttons and a unified titlebar, titled "cursoradmin". Its content is a
/// SwiftUI grouped Form (a native settings pane). There is no Close button;
/// the red close button or Cmd-W closes it.
///
/// Opened from Finder with the service stopped, this process runs NSApp.run()
/// and quits when the window closes. Opened while the background service runs,
/// the window belongs to the daemon, which keeps running after it closes.
final class StatusWindowController: NSObject, NSWindowDelegate {
    let daemonIsThisProcess: Bool
    private let window: NSWindow
    let model: PaneModel
    let navigation = NavigationModel()
    private var splitController: NSSplitViewController?
    private var backForwardControl: NSSegmentedControl?
    private var observers: [AnyCancellable] = []
    private var closed = false
    /// Set on first launch: install automatically once the window is shown.
    var installOnShow: String?

    init(daemonIsThisProcess: Bool) {
        self.daemonIsThisProcess = daemonIsThisProcess
        model = PaneModel(daemonIsThisProcess: daemonIsThisProcess)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        model.controller = self
        // Like System Settings, the titlebar shows no title, only the
        // back/forward capsule. The title stays set for the Window menu.
        window.title = navigation.selection.title
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        // A settings window must be able to become key, and so must the color
        // panel it opens. Let both work even if a modal session is running.
        NSColorPanel.shared.worksWhenModal = true
        NSColorPanel.shared.becomesKeyOnlyIfNeeded = false

        // A native split view controller: the sidebar item gets the full-height
        // sidebar material, with the traffic lights over it, like Finder and
        // System Settings. Each column hosts its SwiftUI view.
        let split = NSSplitViewController()
        let sidebarHost = NSHostingController(rootView: SettingsPane(model: model, navigation: navigation))
        // Don't let SwiftUI's ideal or min/max sizes resize the window.
        sidebarHost.sizingOptions = []
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        sidebarItem.minimumThickness = 215
        sidebarItem.maximumThickness = 240
        sidebarItem.canCollapse = false
        sidebarItem.allowsFullHeightLayout = true
        let detailHost = NSHostingController(rootView: SettingsDetail(model: model, navigation: navigation))
        detailHost.sizingOptions = []
        let detailItem = NSSplitViewItem(viewController: detailHost)
        detailItem.minimumThickness = 480
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(detailItem)
        window.contentViewController = split
        splitController = split

        let toolbar = NSToolbar(identifier: "cursoradmin.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        window.setContentSize(NSSize(width: 820, height: 580))
        window.contentMinSize = NSSize(width: 760, height: 560)
        installMenu()

        navigation.$selection
            .receive(on: DispatchQueue.main)
            .sink { [weak self] item in
                self?.window.title = item.title
                self?.updateBackForward()
            }
            .store(in: &observers)
    }

    private func updateBackForward() {
        backForwardControl?.setEnabled(navigation.canGoBack, forSegment: 0)
        backForwardControl?.setEnabled(navigation.canGoForward, forSegment: 1)
    }

    @objc private func backForwardClicked(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            navigation.goBack()
        } else if sender.selectedSegment == 1 {
            navigation.goForward()
        }
        updateBackForward()
    }

    /// A minimal menu so Cmd-W closes the window, Cmd-M minimizes it, Cmd-Q
    /// quits, and Cut/Copy/Paste work in the numeric fields.
    private func installMenu() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit cursoradmin", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let goItem = NSMenuItem()
        let goMenu = NSMenu(title: "Go")
        let back = goMenu.addItem(withTitle: "Back", action: #selector(StatusWindowController.goBack(_:)), keyEquivalent: "[")
        back.target = self
        let forward = goMenu.addItem(withTitle: "Forward", action: #selector(StatusWindowController.goForward(_:)), keyEquivalent: "]")
        forward.target = self
        goItem.submenu = goMenu
        main.addItem(goItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }

    // MARK: - Showing

    func show() {
        model.refresh()
        if !window.isVisible {
            window.center()
        }
        // The daemon runs as a prohibited (background-only) app and a Finder
        // launch as an accessory app. Neither reliably becomes the active app,
        // so its windows and the color panel stay gray. Become a regular app
        // while the window is open.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // Activation can settle one turn of the run loop later.
        DispatchQueue.main.async { [weak self, window] in
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if let binary = self?.installOnShow {
                self?.installOnShow = nil
                self?.model.performInstall(binary: binary)
            } else {
                self?.model.checkForUpdate()
            }
        }
    }

    // MARK: - Actions

    func stopService() {
        model.log(.progress, "Stopping the background service…")
        if !daemonIsThisProcess {
            // Restore and unregister off the main thread so the window stays responsive.
            model.inBackground({ () -> Bool in
                CustomizedFlag.restoreOriginal(reason: "Stop")
                CursorRegistrar.restore()
                LaunchAgent.stop()
                return LaunchAgent.waitUntilStopped(timeout: 5)
            }) { [weak self] stopped in
                self?.model.log(stopped ? .ok : .warning, stopped ? "Stopped. The system cursors are restored." : "The background service is still running.")
            }
            return
        }
        // This process is the daemon; stopping it ends the process. Restore on a
        // background queue, log the result on the main thread, then stop.
        model.busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            CustomizedFlag.restoreOriginal(reason: "Stop")
            CursorRegistrar.restore()
            DispatchQueue.main.async {
                guard let self else { return }
                self.model.log(.ok, "Stopped. The system cursors are restored.")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    LaunchAgent.stop()
                }
            }
        }
    }

    func performUninstall() {
        model.busy = true
        model.log(.progress, "Uninstalling cursoradmin…")
        // The uninstall runs launchctl and SMAppService calls; do the work off
        // the main thread and show the summary on the main thread.
        Uninstaller.performInBackground(options: Uninstaller.Options(), window: window) { [weak self] in
            self?.quitAfterUninstall()
        }
    }

    private func quitAfterUninstall() {
        closed = true
        window.close()
        exit(0)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard !closed else { return }
        closed = true
        if daemonIsThisProcess {
            FinderInstall.statusWindowClosed()
        } else {
            // Last window closed: quit, as when the old alert was dismissed.
            NSApp.stop(nil)
            if let event = NSEvent.otherEvent(
                with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0
            ) {
                NSApp.postEvent(event, atStart: true)
            }
        }
    }
}

// MARK: - Toolbar

extension StatusWindowController: NSToolbarDelegate {
    static let backForwardIdentifier = NSToolbarItem.Identifier("cursoradmin.backForward")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The tracking separator puts the following items in the detail area,
        // right after the sidebar.
        [.sidebarTrackingSeparator, Self.backForwardIdentifier, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard itemIdentifier == Self.backForwardIdentifier else { return nil }
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .momentary
        control.segmentStyle = .automatic
        control.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back"), forSegment: 0)
        control.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward"), forSegment: 1)
        control.setWidth(36, forSegment: 0)
        control.setWidth(36, forSegment: 1)
        control.target = self
        control.action = #selector(StatusWindowController.backForwardClicked(_:))
        backForwardControl = control
        updateBackForward()
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.view = control
        item.label = "Back/Forward"
        item.paletteLabel = "Back/Forward"
        return item
    }

    @objc func goBack(_ sender: Any?) {
        navigation.goBack()
        updateBackForward()
    }

    @objc func goForward(_ sender: Any?) {
        navigation.goForward()
        updateBackForward()
    }
}

/// The detail column, hosted next to the sidebar.
struct SettingsDetail: View {
    @ObservedObject var model: PaneModel
    @ObservedObject var navigation: NavigationModel

    var body: some View {
        let content = SettingsPane(model: model, navigation: navigation).detail
        if #available(macOS 15.0, *) {
            // Hide the toolbar background so the content scrolls under it.
            content.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            content
        }
    }
}
