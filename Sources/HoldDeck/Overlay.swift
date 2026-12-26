import AppKit
import SwiftUI

/// The picture of the deck, plus an invisible sheet over every screen that catches clicks and
/// scrolling while the deck is on, so playing it never presses anything underneath.
final class Overlay {
    let model = DeckModel()
    private lazy var panel: NSPanel = {
        let p = Self.makePanel(catches: false)
        p.contentView = NSHostingView(rootView: DeckPanelView(model: model))
        return p
    }()
    private var shields: [NSPanel] = []
    private var hiding: DispatchWorkItem?

    func show() {
        hiding?.cancel()
        hiding = nil
        let pointer = NSEvent.mouseLocation
        guard let area = (NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main)?.visibleFrame else { return }
        model.minimized = Prefs.minimized
        let size = Prefs.minimized ? MiniDeckView.size : DeckView.size
        panel.setFrame(CGRect(x: area.midX - size.width / 2, y: area.minY + 40, width: size.width, height: size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    func hide(after delay: Double) {
        guard hiding == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; self.panel.animator().alphaValue = 0 },
                                                 completionHandler: { if self.hiding != nil { self.panel.orderOut(nil) } })
        }
        hiding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    var view: NSView? { panel.contentView }
    var isVisible: Bool { panel.isVisible && hiding == nil }

    func shield(_ on: Bool) {
        shields.forEach { $0.orderOut(nil) }
        shields = !on ? [] : NSScreen.screens.map { screen in
            let p = Self.makePanel(catches: true)
            // Fully clear windows let clicks through.
            p.backgroundColor = NSColor.black.withAlphaComponent(0.005)
            p.setFrame(screen.frame, display: true)
            p.orderFrontRegardless()
            return p
        }
        if on, panel.isVisible { panel.orderFrontRegardless() }
    }

    private static func makePanel(catches: Bool) -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = !catches
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return p
    }
}
