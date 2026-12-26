import AppKit
import HoldDeckCore
import SwiftUI

@main
enum Main {
    static func main() {
        let arguments = CommandLine.arguments
        if let i = arguments.firstIndex(of: "--render"), arguments.count > i + 1 {
            Renderer.run(folder: URL(fileURLWithPath: arguments[i + 1]))
        }
        if let i = arguments.firstIndex(of: "--selftest"), arguments.count > i + 2 {
            SelfTest.run(sound: arguments[i + 1], report: arguments[i + 2])
        }
        if let i = arguments.firstIndex(of: "--rehearse"), arguments.count > i + 1 {
            Rehearsal.run(folder: URL(fileURLWithPath: arguments[i + 1]))
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var controller: DeckController?
    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private let welcome = WelcomeModel()
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = DeckController()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "opticaldisc", accessibilityDescription: "HoldDeck")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        controller?.prefsChanged()
        if !Prefs.welcomed || AudioPermission.status != .allowed {
            Prefs.welcomed = true
            showWelcome()
        }
    }

    func applicationWillTerminate(_ notification: Notification) { controller?.shutDown() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWelcome()
        return false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "").state = Prefs.enabled ? .on : .off
        if AudioPermission.status != .allowed {
            menu.addItem(withTitle: "Allow Effects…", action: #selector(showWelcome), keyEquivalent: "")
        }
        menu.addItem(.separator())
        let keys = NSMenu()
        for key in HoldKey.allCases {
            let item = keys.addItem(withTitle: key.title, action: #selector(chooseKey), keyEquivalent: "")
            item.representedObject = key.rawValue
            item.state = key == Prefs.holdKey ? .on : .off
        }
        menu.addItem(withTitle: "Hold Key", action: nil, keyEquivalent: "").submenu = keys
        let mini = menu.addItem(withTitle: "Minimize Deck", action: #selector(toggleMinimized), keyEquivalent: "")
        mini.state = Prefs.minimized ? .on : .off
        mini.toolTip = "Shows a small strip in place of the full deck. The trackpad works the same."
        let ready = menu.addItem(withTitle: "Keep Audio Connected", action: #selector(toggleReady), keyEquivalent: "")
        ready.state = Prefs.alwaysReady ? .on : .off
        ready.toolTip = "Removes the short gap the first time you use the deck. macOS shows its recording dot the whole time."
        menu.addItem(.separator())
        menu.addItem(withTitle: "How to Play…", action: #selector(showWelcome), keyEquivalent: "")
        menu.addItem(withTitle: "Quit HoldDeck", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    }

    @objc private func toggleEnabled() { Prefs.enabled.toggle(); controller?.prefsChanged() }
    @objc private func toggleMinimized() { Prefs.minimized.toggle() }
    @objc private func toggleReady() { Prefs.alwaysReady.toggle(); controller?.prefsChanged() }
    @objc private func chooseKey(_ item: NSMenuItem) {
        if let key = (item.representedObject as? String).flatMap(HoldKey.init) { Prefs.holdKey = key }
    }

    @objc private func showWelcome() {
        if window == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "HoldDeck"
            w.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: WelcomeView(model: welcome))
            w.contentView = host
            w.setContentSize(host.fittingSize)
            w.center()
            window = w
        }
        welcome.refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self, self.window?.isVisible == true else { t.invalidate(); return }
            self.welcome.refresh()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
