import AppKit
import HoldDeckCore

enum HoldKey: String, CaseIterable {
    case rightOption, leftOption, rightCommand, leftCommand, rightControl, fn

    /// The side-specific modifier bits (IOKit's NX_DEVICE… masks).
    private var bit: UInt64 {
        switch self {
        case .leftCommand: return 0x8
        case .rightCommand: return 0x10
        case .leftOption: return 0x20
        case .rightOption: return 0x40
        case .rightControl: return 0x2000
        case .fn: return 0x800000
        }
    }
    var title: String {
        switch self {
        case .leftCommand: return "Left ⌘"
        case .rightCommand: return "Right ⌘"
        case .leftOption: return "Left ⌥"
        case .rightOption: return "Right ⌥"
        case .rightControl: return "Right ⌃"
        case .fn: return "fn"
        }
    }
    /// Held on its own: with another modifier it is somebody's shortcut.
    var isHeld: Bool {
        let flags = CGEventSource.flagsState(.combinedSessionState).rawValue
        let sides: UInt64 = 0x207F | 0x800000
        return flags & sides == bit
    }
}

/// The user's choices, kept in the standard preferences.
enum Prefs {
    private static let d = UserDefaults.standard
    static var enabled: Bool { get { d.object(forKey: "enabled") as? Bool ?? true } set { d.set(newValue, forKey: "enabled") } }
    static var alwaysReady: Bool { get { d.bool(forKey: "alwaysReady") } set { d.set(newValue, forKey: "alwaysReady") } }
    static var minimized: Bool { get { d.bool(forKey: "minimized") } set { d.set(newValue, forKey: "minimized") } }
    static var welcomed: Bool { get { d.bool(forKey: "welcomed") } set { d.set(newValue, forKey: "welcomed") } }
    static var holdKey: HoldKey {
        get { d.string(forKey: "holdKey").flatMap(HoldKey.init) ?? .rightOption }
        set { d.set(newValue.rawValue, forKey: "holdKey") }
    }
}

/// Connects the trackpad and the key to the sound.
final class DeckController {
    /// Audio stays connected this long after the deck was last used, so coming back is instant.
    private static let idleSeconds = 45.0

    let engine = AudioEngine()
    private let overlay = Overlay()
    private var reader: TrackpadReader?
    private var trackers: [Int: DeckTracker] = [:]
    private var touches: [Int: [Touch]] = [:]
    private var controls = DeckControls()

    /// Fingers that move the record, oldest first. The newest one wins.
    private var hands: [(id: Int, device: Int, platter: Platter)] = []
    private var grabs = 0
    /// Seconds the record has moved since the song was grabbed, up to the last change of hands.
    private var moved = 0.0, movedFrom = 0.0
    private var letGo: DispatchWorkItem?
    private var pressed: [DeckButton: Int] = [:]
    private var volume: Double?
    private var lastFilterTouch = 0.0, filterMoved = 0.0

    private var keyDown = false, locked = false
    private var keyPressedAt = 0.0, lastTapAt = 0.0
    private var usedWhileHeld = false
    private var active: Bool { keyDown || locked }
    private var wasActive = false
    private var pinned: CGPoint?
    private var lastUsed = 0.0
    private var bpm: Double?, bpmAt = 0.0
    private var message: (text: String, until: Double)?
    private var keyTimer: Timer?, drawTimer: Timer?

    init() {
        reader = TrackpadReader { [weak self] device, touches in
            guard let self, !self.rehearsing else { return }
            self.frame(device, touches)
        }
        engine.onStop = { [weak self] in self?.restartAudioIfWanted() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.locked = false
            self?.activityChanged()
            self?.engine.stop()
            self?.reader?.restartSoon()
        }
        // Asking for the key's state, unlike being told about key presses, needs no permission.
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in self?.checkKey() }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        keyTimer = timer
    }

    var trackpadCount: Int { reader?.trackpadCount ?? 0 }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func shutDown() {
        locked = false; keyDown = false
        activityChanged()
        engine.stop()
    }

    /// Call after the preferences change.
    func prefsChanged() {
        if !Prefs.enabled { locked = false; keyDown = false; activityChanged(); engine.stop() }
        restartAudioIfWanted()
    }

    // MARK: The key

    private func checkKey() {
        let down = !rehearsing && Prefs.enabled && Prefs.holdKey.isHeld
        if down != keyDown {
            keyDown = down
            if down {
                keyPressedAt = now
                usedWhileHeld = false
            } else if now - keyPressedAt < 0.3, !usedWhileHeld {
                // Two quick taps keep the deck on without holding; one tap ends that.
                if locked { locked = false; lastTapAt = 0 }
                else if now - lastTapAt < 0.45 { locked = true; lastTapAt = 0 }
                else { lastTapAt = now }
            }
            activityChanged()
        }
        // Waits a moment, so typing with the key does not flash the deck or touch the sound.
        if active, locked || now - keyPressedAt > 0.2 { wake() }
        housekeeping()
    }

    private func activityChanged() {
        guard active != wasActive else { return }
        wasActive = active
        guard !active else { return }
        for (device, seen) in touches { feed(device, seen) }
        // Letting go puts everything back: only an echo rings on.
        bank()
        hands = []; pressed = [:]
        releaseSong()
        controls.platter = .live; controls.travel = 0; controls.filter = 0; controls.echo = false
        push()
        overlay.shield(false)
        overlay.hide(after: message == nil ? 0.1 : 1.5)
        unpin()
        lastUsed = now
    }

    /// Shows the deck and connects the sound.
    private func wake() {
        lastUsed = now
        guard !overlay.isVisible else { return }
        volume = Volume.level
        overlay.show()
        overlay.shield(true)
        startAudio()
        if drawTimer == nil {
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.draw() }
            RunLoop.main.add(timer, forMode: .common)
            drawTimer = timer
        }
        draw()
    }

    // MARK: Sound

    private func startAudio() {
        guard !engine.isRunning, AudioPermission.status == .allowed else { return }
        engine.start { [weak self] error in
            guard let self else { return }
            if let error { self.say("\(error)"); return }
            self.bpm = nil
            self.push()
        }
    }

    private func restartAudioIfWanted() {
        if Prefs.enabled, Prefs.alwaysReady || active { startAudio() }
    }

    private func housekeeping() {
        guard let dsp = engine.dsp else { return }
        let t = now
        if !active, !Prefs.alwaysReady, t - lastUsed > Self.idleSeconds { engine.stop(); return }
        if t - bpmAt > 1 {
            bpmAt = t
            // Keeps the last tempo through a quiet passage. Loops hold theirs while they play.
            if let found = Tempo.estimate(dsp.recentEnergy(seconds: 8), hopsPerSecond: dsp.hopsPerSecond) { bpm = found }
            if hands.isEmpty, pressed.isEmpty, let bpm { controls.beat = 60 / bpm; push() }
        }
    }

    private func push() { engine.dsp?.set(controls) }

    // MARK: Touches

    private func frame(_ device: Int, _ seen: [Touch]) {
        touches[device] = seen
        checkKey()
        feed(device, seen)
    }

    private func feed(_ device: Int, _ seen: [Touch]) {
        var tracker = trackers[device] ?? DeckTracker()
        let events = tracker.update(seen, active: active, time: now)
        trackers[device] = tracker
        if !events.isEmpty {
            usedWhileHeld = true
            if active { wake() }
            events.forEach { handle($0, device) }
            push()
        }
        if trackers.values.contains(where: \.isTouched) { pin() } else { unpin() }
    }

    private func handle(_ event: DeckEvent, _ device: Int) {
        switch event {
        case .began(let id, let zone):
            switch zone {
            case .platter:
                grabs += 1
                take(id, device, .held(grabs))
            case .loop(let i): take(id, device, .loop(beats: DeckGeometry.loops[i]))
            case .button(let b):
                pressed[b, default: 0] += 1
                if b == .brake { take(id, device, .brake) }
                if b == .reverse { take(id, device, .reverse) }
                if b == .echo { controls.echo = needsAudio() }
            case .filter:
                if now - lastFilterTouch < 0.35, filterMoved < 0.03 { controls.filter = 0 }
                lastFilterTouch = now
                filterMoved = 0
                _ = needsAudio()
            case .volume: volume = Volume.level
            }
            tick()
        case .changed(let id, .loop(let i)):
            if let at = hands.firstIndex(where: { $0.id == id && $0.device == device }) {
                hands[at].platter = .loop(beats: DeckGeometry.loops[i])
                applyHands()
                tick()
            }
        case .changed: break
        case .fader(.volume, let by):
            guard let level = volume else { say("This output has no volume control"); return }
            let new = min(max(level + by / 0.8, 0), 1)
            if new != level, new == 0 || new == 1 { tick() }
            volume = new
            Volume.glide(to: new)
        case .fader(_, let by):
            let before = controls.filter
            filterMoved += abs(by)
            controls.filter = min(max(before + by / 0.4, -1), 1)
            // A click under the finger as the filter passes the middle or reaches an end.
            if before * controls.filter < 0 || (before != controls.filter && abs(controls.filter) == 1) { tick() }
        case .turned(let id, let by):
            guard let top = hands.last, top.id == id, top.device == device, case .held = top.platter else { return }
            controls.travel += by
            Playback.move(to: moved + controls.travel)
        case .ended(let id, let zone, let inside, let speed):
            switch zone {
            case .button(let b):
                pressed[b, default: 1] -= 1
                if pressed[b] == 0 { pressed[b] = nil }
                if b == .echo { controls.echo = pressed[.echo] != nil }
                if inside, !b.isHeld { transport(b) }
                fallthrough
            case .platter, .loop:
                guard hands.contains(where: { $0.id == id && $0.device == device }) else { return }
                // The hand underneath was not moving the record.
                if let top = hands.last, top.id == id, top.device == device { bank() }
                hands.removeAll { $0.id == id && $0.device == device }
                applyHands()
                guard hands.isEmpty else { return }
                if zone == .platter, speed < -3.5 {
                    controls.platter = .spin(speed)
                    let spin = MediaHold.spin(speed)
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.moved += spin.distance
                        self.controls.platter = .live
                        self.push()
                        self.releaseSong()
                    }
                    letGo = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + spin.time, execute: work)
                } else {
                    releaseSong()
                }
            case .filter, .volume: break
            }
        }
    }

    private func take(_ id: Int, _ device: Int, _ platter: Platter) {
        // Without the permission the song itself can still be stopped and moved.
        _ = needsAudio()
        letGo?.cancel()
        letGo = nil
        if !Playback.isHeld { moved = 0 }
        Playback.grab()
        bank()
        hands.append((id, device, platter))
        applyHands()
    }

    /// Adds what the hand on the record has done so far. Loops leave the song where it was.
    private func bank() {
        switch controls.platter {
        case .held: moved += controls.travel; controls.travel = 0
        case .brake, .reverse, .spin:
            if let dsp = engine.dsp { moved += (dsp.state.head - movedFrom) / dsp.sampleRate }
        default: break
        }
        if let dsp = engine.dsp { movedFrom = dsp.state.head }
    }

    /// The song goes on from where the record was left.
    private func releaseSong() {
        letGo?.cancel()
        letGo = nil
        Playback.release(moved: moved)
    }

    private func applyHands() {
        let new = hands.last?.platter ?? .live
        if case .held = new, new != controls.platter { controls.travel = 0 }
        controls.platter = new
    }

    /// Explains itself when an effect cannot work.
    private func needsAudio() -> Bool {
        if AudioPermission.status != .allowed { say("Choose Allow Effects in the HoldDeck menu"); return false }
        return true
    }

    private func transport(_ button: DeckButton) {
        let failed = { [weak self] in self?.say("Nothing is playing") ?? () }
        switch button {
        case .previous: Playback.change(forward: false, failed: failed)
        case .playPause: Playback.toggle()
        case .next: Playback.change(forward: true, failed: failed)
        default: break
        }
    }

    private func say(_ text: String) { message = (text, now + 2) }

    private func tick() { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }

    // MARK: Pointer

    /// Keeps the pointer still while a finger plays the deck.
    private func pin() {
        guard let pinned else {
            pinned = CGEvent(source: nil)?.location
            CGAssociateMouseAndMouseCursorPosition(0)
            return
        }
        if let at = CGEvent(source: nil)?.location, hypot(at.x - pinned.x, at.y - pinned.y) > 1 { CGWarpMouseCursorPosition(pinned) }
    }

    private func unpin() {
        guard pinned != nil else { return }
        pinned = nil
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: Rehearsal

    /// Set to ignore the real key and trackpad.
    private var rehearsing = false

    /// Plays the deck with pretend fingers, for `--rehearse`.
    func rehearse(_ seen: [Touch], on: Bool) {
        rehearsing = true
        locked = on
        activityChanged()
        frame(-1, seen)
    }
    var rehearsalView: NSView? { overlay.view }
    var rehearsalStatus: String {
        let s = engine.dsp?.state
        return String(format: "in %.3f out %.3f lag %.2f s, %@, filter %.2f, pointer %@", s?.peakIn ?? 0, s?.peakOut ?? 0,
                      ((s?.live ?? 0) - (s?.head ?? 0)) / (engine.dsp?.sampleRate ?? 1), "\(controls.platter)", controls.filter, pinned == nil ? "free" : "held")
    }

    // MARK: Picture

    private func draw() {
        if !overlay.isVisible, !active {
            drawTimer?.invalidate()
            drawTimer = nil
            return
        }
        if let m = message, now > m.until { message = nil }
        var p = DeckPicture()
        p.filter = controls.filter
        p.volume = volume
        p.buttons = Set(pressed.keys)
        if case .loop(let beats) = controls.platter { p.loop = DeckGeometry.loops.firstIndex(of: beats) }
        if case .held = controls.platter { p.holding = true }
        p.touches = active ? touches.values.flatMap { $0 } : []
        p.bpm = bpm
        p.locked = locked
        p.message = message?.text
        if let dsp = engine.dsp {
            let s = dsp.state, turn = DeckGeometry.secondsPerTurn * dsp.sampleRate
            p.turn = (s.head / turn).truncatingRemainder(dividingBy: 1)
            // What has just played has moved on clockwise from the needle.
            p.groove = (0..<150).map { dsp.peak(atFrame: s.head - (Double($0) / 150) * turn) }
        }
        overlay.model.picture = p
    }
}
