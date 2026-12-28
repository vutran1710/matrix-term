// Application shell: one window, the menu, and an orderly exit.
import AppKit
import MatrixCore

@MainActor public func runApp() {
    let app = NSApplication.shared, delegate = AppDelegate()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var view: TerminalView!
    private var allEnded = false
    /// Nothing is running, or the person agreed to end it.
    private var mayEnd = false
    private let started = Date.now
    private let updater = Updater()

    func applicationDidFinishLaunching(_: Notification) {
        // A held key has to repeat in a terminal, not open the accent menu.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = menu()

        do {
            view = try TerminalView(size: NSSize(width: 960, height: 620))
        } catch {
            NSAlert(error: error).runModal()
            return NSApp.terminate(nil)
        }
        window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view.titleChanged = { [unowned self] in window.title = $0.isEmpty ? name : $0 }
        view.allClosed = { [unowned self] in shellsEnded($0) }
        // The tabs live in the title bar and stand in for the title. The empty toolbar only makes the bar tall enough.
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unifiedCompact
        if let zoom = window.standardWindowButton(.zoomButton), let titleBar = zoom.superview {
            let tabs = view.tabBar
            tabs.translatesAutoresizingMaskIntoConstraints = false
            titleBar.addSubview(tabs)
            NSLayoutConstraint.activate([
                tabs.leadingAnchor.constraint(equalTo: zoom.trailingAnchor, constant: 10), tabs.trailingAnchor.constraint(equalTo: titleBar.trailingAnchor),
                tabs.topAnchor.constraint(equalTo: titleBar.topAnchor), tabs.bottomAnchor.constraint(equalTo: titleBar.bottomAnchor),
            ])
        }
        window.title = name
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(srgbRed: 2 / 255, green: 7 / 255, blue: 5 / 255, alpha: 1)
        window.contentMinSize = NSSize(width: 240, height: 120)
        window.contentView = view
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("terminal")
        window.makeFirstResponder(view)
        window.makeKeyAndOrderFront(nil)

        view.tabBar.update = { [unowned self] in updater.install() }
        updater.show = { [unowned self] in view.tabBar.showUpdate($0) }
        updater.tell = { [unowned self] in view.ask($0, $1, agree: nil) }
        updater.restart = { [unowned self] swap in
            view.whenAllFree("Restart to update?") { [unowned self] in
                do { try swap() } catch {
                    return view.ask("The update could not be installed.", error.localizedDescription, agree: nil)
                }
                end()
            }
        }
        updater.start()
    }

    func windowShouldClose(_: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let view, !allEnded else { return .terminateNow }
        guard mayEnd else {
            view.whenAllFree("Quit?") { [unowned self] in end() }
            return .terminateCancel
        }
        view.closeAll()
        return .terminateLater  // answered by shellsEnded, a second away at most
    }

    private func end() {
        mayEnd = true
        // From the run loop, because terminating waits there for the shells to end.
        RunLoop.main.perform { NSApp.terminate(nil) }
    }

    @objc private func checkForUpdates(_: Any?) { updater.check() }

    private func shellsEnded(_ status: Int32) {
        allEnded = true
        NSApp.reply(toApplicationShouldTerminate: true)
        if status == 127, Date.now.timeIntervalSince(started) < 2 {
            let alert = NSAlert()
            alert.messageText = "Your login shell could not be started"
            alert.informativeText = "Check the shell set for your account in System Settings, under Users & Groups."
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    private var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Terminal" }

    private func menu() -> NSMenu {
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        let sections: [(String, [NSMenuItem])] = [
            (name, [
                item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
                item("Check for Updates…", #selector(checkForUpdates(_:))), .separator(),
                item("Settings…", #selector(TerminalView.showSettings(_:)), ","), .separator(),
                item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
                item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            ("Shell", [
                item("New Tab", #selector(TerminalView.newTab(_:)), "t"),
                item("Split", #selector(TerminalView.splitPane(_:)), "d"),
                item("Split Down", #selector(TerminalView.splitPaneDown(_:)), "D"), .separator(),
                item("Close", #selector(TerminalView.closePane(_:)), "w"),
            ]),
            ("Edit", [
                item("Copy", #selector(TerminalView.copy(_:)), "c"), item("Paste", #selector(TerminalView.paste(_:)), "v"),
                item("Select All", #selector(NSResponder.selectAll(_:)), "a"), .separator(),
                item("Find…", #selector(TerminalView.find(_:)), "f"), item("Find Next", #selector(TerminalView.findNext(_:)), "g"),
                item("Find Previous", #selector(TerminalView.findPrevious(_:)), "G"),
            ]),
            ("View", [
                item("Clear", #selector(TerminalView.clearScreen(_:)), "k"), .separator(),
                item("Bigger Text", #selector(TerminalView.biggerText(_:)), "="),
                item("Smaller Text", #selector(TerminalView.smallerText(_:)), "-"),
                item("Actual Size", #selector(TerminalView.actualSizeText(_:)), "0"), .separator(),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            ]),
            ("Effects", Motion.Preset.allCases.map { item($0.rawValue, #selector(TerminalView.choosePreset(_:))) } + [
                .separator(), item("Original Colours", #selector(TerminalView.toggleOriginalColors(_:))),
                .separator(), item("Opening Sound", #selector(TerminalView.toggleOpeningSound(_:))),
                item("Background Sound", #selector(TerminalView.toggleBackgroundSound(_:))),
                item("Glitch Sound", #selector(TerminalView.toggleGlitchSound(_:))),
            ]),
            ("Window", [
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
                item("Next Tab", #selector(TerminalView.nextTab(_:)), "]", [.command, .shift]),
                item("Previous Tab", #selector(TerminalView.previousTab(_:)), "[", [.command, .shift]),
                item("Next Pane", #selector(TerminalView.nextPane(_:)), "\u{F703}", [.command, .option]),
                item("Previous Pane", #selector(TerminalView.previousPane(_:)), "\u{F702}", [.command, .option]), .separator(),
            ] + (0..<9).map {
                let i = item("Tab \($0 + 1)", #selector(TerminalView.chooseTab(_:)), "\($0 + 1)")
                i.tag = $0
                return i
            }),
        ]
        let bar = NSMenu()
        for (title, items) in sections {
            let sub = NSMenu(title: title), holder = NSMenuItem()
            items.forEach(sub.addItem)
            holder.submenu = sub
            bar.addItem(holder)
        }
        return bar
    }
}
