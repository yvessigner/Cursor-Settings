import AppKit
import Foundation
import SwiftUI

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
    private var closed = false
    /// Set on first launch: install automatically once the window is shown.
    var installOnShow: String?

    init(daemonIsThisProcess: Bool) {
        self.daemonIsThisProcess = daemonIsThisProcess
        model = PaneModel(daemonIsThisProcess: daemonIsThisProcess)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        model.controller = self
        window.title = "cursoradmin"
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        // A settings window must be able to become key, and so must the color
        // panel it opens. Let both work even if a modal session is running.
        NSColorPanel.shared.worksWhenModal = true
        NSColorPanel.shared.becomesKeyOnlyIfNeeded = false

        let hosting = NSHostingView(rootView: SettingsPane(model: model))
        window.contentView = hosting
        window.setContentSize(NSSize(width: 820, height: 580))
        window.contentMinSize = NSSize(width: 760, height: 560)
        installMenu()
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
