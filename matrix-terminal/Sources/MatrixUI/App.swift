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
    private var shellEnded = false
    private let started = Date.now

    func applicationDidFinishLaunching(_: Notification) {
        // A held key has to repeat in a terminal, not open the accent menu.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = menu()

        do {
            view = try TerminalView(event: { [unowned self] in handle($0) }, exited: { [unowned self] in shellExited($0) })
        } catch {
            NSAlert(error: error).runModal()
            return NSApp.terminate(nil)
        }
        window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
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
    }

    func windowWillClose(_: Notification) { NSApp.terminate(nil) }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let view, !shellEnded else { return .terminateNow }
        view.session.close()
        return .terminateLater  // answered by shellExited, a second away at most
    }

    private func shellExited(_ status: Int32) {
        shellEnded = true
        NSApp.reply(toApplicationShouldTerminate: true)
        if status == 127, Date.now.timeIntervalSince(started) < 2 {
            let alert = NSAlert()
            alert.messageText = "Your login shell could not be started"
            alert.informativeText = "Check the shell set for your account in System Settings, under Users & Groups."
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    private func handle(_ event: TerminalEvent) {
        switch event {
        case .title(let title): window.title = title.isEmpty ? name : title
        case .copy(let text): NSPasteboard.general.setText(text)
        case .commandEnded: break
        case .bell:
            NSSound.beep()
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        }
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
                item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(),
                item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
                item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            ("Edit", [
                item("Copy", #selector(TerminalView.copy(_:)), "c"), item("Paste", #selector(TerminalView.paste(_:)), "v"),
                item("Select All", #selector(NSResponder.selectAll(_:)), "a"),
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
            ]),
            ("Window", [
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))),
                item("Close", #selector(NSWindow.performClose(_:)), "w"),
            ]),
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
