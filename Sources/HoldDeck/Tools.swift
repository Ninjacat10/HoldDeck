import AppKit
import HoldDeckCore
import SwiftUI

/// `HoldDeck --render <folder>` writes pictures of the screens.
enum Renderer {
    static func run(folder: URL) -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var p = WelcomeView.sample
        p.filter = 0
        save(DeckView(picture: p), "deck", folder)
        p.holding = true; p.filter = 0.5; p.buttons = [.echo]; p.locked = true
        p.touches = [Touch(id: 1, x: 0.61, y: 0.6), Touch(id: 2, x: 0.06, y: 0.7), Touch(id: 3, x: 0.56, y: 0.9)]
        save(DeckView(picture: p), "deck-scratch", folder)
        save(MiniDeckView(picture: p), "deck-mini", folder)
        var q = p; q.holding = false; q.buttons = []; q.locked = false
        save(MiniDeckView(picture: q), "deck-mini-filter", folder)
        p = DeckPicture(); p.loop = 2; p.message = "Choose Allow Effects in the HoldDeck menu"
        save(DeckView(picture: p), "deck-message", folder)
        save(MiniDeckView(picture: p), "deck-mini-message", folder)
        for (name, status) in [("welcome", AudioPermission.Status.notAsked), ("welcome-allowed", .allowed), ("welcome-denied", .denied)] {
            let model = WelcomeModel()
            model.permission = status
            save(WelcomeView(model: model).background(Color(nsColor: .windowBackgroundColor)), name, folder)
        }
        exit(0)
    }

    private static func save(_ view: some View, _ name: String, _ folder: URL) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }
}

/// `HoldDeck --selftest <sound file> <report file>` plays the file in another process, runs that
/// process alone through the real audio path, and writes down what came out of each effect.
enum SelfTest {
    static func run(sound: String, report: String) -> Never {
        var lines: [String] = []
        func note(_ s: String) {
            lines.append(s)
            try? (lines.joined(separator: "\n") + "\n").write(toFile: report, atomically: true, encoding: .utf8)
        }
        func wait(_ s: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) }
        NSApplication.shared.setActivationPolicy(.accessory)
        note("permission: \(AudioPermission.status)")
        guard AudioPermission.status == .allowed else { note("stopped: permission is needed"); exit(1) }
        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [sound]
        try? player.run()
        wait(1)
        guard let object = HAL.process(player.processIdentifier) else { note("stopped: player not found"); exit(1) }
        let engine = AudioEngine()
        engine.only = [object]
        let begun = Date()
        var failure: Error?, ready = false
        engine.start { failure = $0; ready = true }
        while !ready { wait(0.005) }
        guard let dsp = engine.dsp else { note("stopped: \(failure.map { "\($0)" } ?? "?")"); player.terminate(); exit(1) }
        note(String(format: "started in %.0f ms at %.0f Hz", Date().timeIntervalSince(begun) * 1000, dsp.sampleRate))

        var c = DeckControls()
        func measure(_ name: String, _ seconds: Double, _ change: (Double) -> Void = { _ in }) {
            var top: Float = 0, topIn: Float = 0
            let start = Date(), from = dsp.state
            while case let t = Date().timeIntervalSince(start), t < seconds {
                change(t); dsp.set(c); wait(0.008)
                if t > 0.15 { top = max(top, dsp.state.peakOut); topIn = max(topIn, dsp.state.peakIn) }
            }
            let to = dsp.state
            note(String(format: "%@: in %.3f out %.3f, heard %.2f s of %.2f s", name.padding(toLength: 9, withPad: " ", startingAt: 0),
                        topIn, top, (to.head - from.head) / dsp.sampleRate, (to.live - from.live) / dsp.sampleRate))
        }
        measure("clean", 7)
        note("tempo: \(Tempo.estimate(dsp.recentEnergy(seconds: 6), hopsPerSecond: dsp.hopsPerSecond).map { String(format: "%.1f", $0) } ?? "none")")
        c.platter = .held(1); measure("held", 1)
        measure("pull back", 0.8) { c.travel = -$0 }
        c.platter = .live; c.travel = 0; measure("let go", 0.5)
        c.platter = .loop(beats: 0.25); measure("loop", 1)
        c.platter = .brake; measure("brake", 1.2)
        c.platter = .reverse; measure("reverse", 0.6)
        c.platter = .live; c.filter = 1; measure("treble", 1)
        c.filter = 0; c.echo = true; measure("echo", 1)
        engine.stop()
        player.terminate()
        note("finished")
        exit(0)
    }
}

/// `HoldDeck --rehearse <folder>` runs the whole app with pretend fingers: the tap on every app, the
/// overlay, the pointer, the gestures, and whatever media is playing. Takes over the deck for about 12 seconds.
enum Rehearsal {
    static func run(folder: URL) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        NSApplication.shared.setActivationPolicy(.accessory)
        print("permission: \(AudioPermission.status)")
        let controller = DeckController()
        print("trackpads: \(controller.trackpadCount)")
        func act(_ name: String, _ seconds: Double, on: Bool = true, picture: Bool = false, _ fingers: (Double) -> [Touch]) {
            let start = Date()
            while case let t = Date().timeIntervalSince(start), t < seconds {
                controller.rehearse(fingers(t), on: on)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
            }
            print(String(format: "%.2f  ", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)) + "\(name): \(controller.rehearsalStatus)")
            if picture, let view = controller.rehearsalView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("live-\(name).png"))
            }
        }
        func circle(_ a: Double) -> Touch { Touch(id: 1, x: 0.5 + 0.25 * sin(a) / 1.6, y: 0.5 + 0.25 * cos(a)) }
        act("idle", 6) { _ in [] }
        act("rest", 0.6) { _ in [circle(0)] }
        act("scratch", 0.8, picture: true) { t in [circle(2 * sin(t * 9))] }
        act("lift", 0.4) { _ in [] }
        act("loop", 0.8, picture: true) { _ in [Touch(id: 2, x: 0.6, y: 0.1)] }
        act("filter", 0.6) { t in [Touch(id: 3, x: 0.05, y: 0.5 + min(t, 0.4))] }
        act("after filter", 0.3) { _ in [] }
        act("flick", 0.25) { t in [circle(-t * 25)] }
        act("backspin", 0.15) { _ in [] }
        act("backspin over", 0.9) { _ in [] }
        act("brake", 0.9) { _ in [Touch(id: 4, x: 0.68, y: 0.9)] }
        act("after brake", 0.6) { _ in [] }
        act("reverse", 0.9) { _ in [Touch(id: 5, x: 0.82, y: 0.9)] }
        act("after reverse", 0.6) { _ in [] }
        act("off", 0.5, on: false) { _ in [] }
        controller.shutDown()
        exit(0)
    }
}
