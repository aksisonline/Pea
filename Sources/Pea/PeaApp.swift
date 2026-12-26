import AppKit
import Combine
import PeaCore
import SwiftUI

@main
enum PeaMain {
    static func main() {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) {
                app.run()
            }
        }
    }
}

/// Menu-bar icon: plain template glyph normally, lit in the accent colour when a downloadable link is copied.
enum MenuIcon {
    static func image(armed: Bool, working: Bool) -> NSImage {
        if armed {
            let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
                NSColor.controlAccentColor.setFill()
                NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
                let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
                    .applying(.init(paletteColors: [.white]))
                if let sym = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)?
                    .withSymbolConfiguration(cfg) {
                    let sz = sym.size
                    sym.draw(in: NSRect(x: (r.width - sz.width) / 2, y: (r.height - sz.height) / 2,
                                        width: sz.width, height: sz.height))
                }
                return true
            }
            img.isTemplate = false
            return img
        }
        let img = NSImage(systemSymbolName: working ? "arrow.down.circle.fill" : "arrow.down.circle",
                          accessibilityDescription: "Pea") ?? NSImage()
        img.isTemplate = true
        return img
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?

    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var keyMonitor: Any?
    private var modelSub: AnyCancellable?
    private var lastStatusState: (armed: Bool, working: Bool)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        UserDefaults.standard.removeObject(forKey: "NSStatusItem VisibleCC Item-0")   // stale "hidden" flag
        installMainMenu()
        Model.shared.start()
        modelSub = Model.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateStatusIcon() }
        }

        if Settings.menuBarMode {
            NSApp.setActivationPolicy(.accessory)
            installStatusItem()
        } else {
            NSApp.setActivationPolicy(.regular)
            showMainWindow()
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if e.keyCode == 9, mods == .command || mods == .control {   // V
                Task { @MainActor in Model.shared.paste() }
                return nil
            }
            if e.keyCode == 53 {                                         // Esc
                Task { @MainActor in Model.shared.reset() }
                return nil
            }
            return e
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !Settings.menuBarMode
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !Settings.menuBarMode && !flag {
            showMainWindow()
        }
        return true
    }

    // MARK: Mode switching & windows

    func toggleMode() {
        if Settings.menuBarMode {
            popover?.performClose(nil)
            // Defer popover/status-item teardown out of the triggering button or menu callback.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.removeStatusItem()
                Settings.menuBarMode = false
                NSApp.setActivationPolicy(.regular)
                self.showMainWindow()
            }
        } else {
            Settings.menuBarMode = true
            mainWindow?.close()
            mainWindow = nil
            NSApp.setActivationPolicy(.accessory)
            installStatusItem()
        }
    }

    private func makeRootController() -> NSViewController {
        let root = ContentView()
            .environmentObject(Model.shared)
            .frame(width: 232, height: 266)
        return NSHostingController(rootView: root)
    }

    private func showMainWindow() {
        let window: NSWindow
        if let existing = mainWindow {
            window = existing
        } else {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 232, height: 266),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            w.title = "Pea"
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.appearance = NSAppearance(named: .darkAqua)
            w.standardWindowButton(.zoomButton)?.isEnabled = false
            w.contentViewController = makeRootController()
            w.setContentSize(NSSize(width: 232, height: 266))
            w.center()
            mainWindow = w
            window = w
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Status item & popover

    private func installStatusItem() {
        guard statusItem == nil else { updateStatusIcon(); return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseDown])
        }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentSize = NSSize(width: 232, height: 266)
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.contentViewController = makeRootController()
        statusItem = item
        popover = pop
        lastStatusState = nil
        updateStatusIcon()
    }

    private func removeStatusItem() {
        popover?.performClose(nil)
        popover = nil
        lastStatusState = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let armed: Bool = {
            if case .idle = Model.shared.phase { return Model.shared.suggestion != nil }
            return false
        }()
        let working: Bool = { if case .working = Model.shared.phase { return true } else { return false } }()
        if let prev = lastStatusState, prev.armed == armed, prev.working == working { return }
        lastStatusState = (armed, working)
        button.image = MenuIcon.image(armed: armed, working: working)
        button.toolTip = armed ? "Link ready — click to download" : "Pea"
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseDown || event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) ?? false)
        if isRightClick {
            popover?.performClose(nil)
            let menu = makeContextMenu()
            menu.delegate = self
            statusItem?.menu = menu
            sender.performClick(nil)
            return
        }
        guard let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            Model.shared.popoverOpened()
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem?.menu = nil
    }

    // MARK: Menus

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Pea", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Pea", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Pea", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        let pasteItem = NSMenuItem(title: "Paste Link", action: #selector(pasteLink), keyEquivalent: "v")
        pasteItem.target = self
        editMenu.addItem(pasteItem)
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        let paste = NSMenuItem(title: "Paste Link", action: #selector(pasteLink), keyEquivalent: "v")
        paste.target = self
        menu.addItem(paste)

        let toggleTitle = Settings.menuBarMode ? "Switch to Window" : "Move to Menu Bar"
        let toggle = NSMenuItem(title: toggleTitle, action: #selector(toggleModeAction), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)

        menu.addItem(.separator())
        if let ver = AppVersion.current {
            let versionItem = NSMenuItem(title: "Pea \(ver)", action: nil, keyEquivalent: "")
            versionItem.isEnabled = false
            menu.addItem(versionItem)
        }
        let quit = NSMenuItem(title: "Quit Pea", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    @objc private func pasteLink() {
        Model.shared.paste()
    }

    @objc private func toggleModeAction() {
        toggleMode()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
