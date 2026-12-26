import AppKit
import AudioToolbox
import CoreAudio
import HoldDeckCore

/// Volume and mute of the current output device.
enum Volume {
    private static var device: AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    /// nil when the device has no volume of its own, as with many HDMI displays.
    static var level: Double? {
        get {
            guard let device else { return nil }
            var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            var value = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
            return AudioObjectGetPropertyData(device, &a, 0, nil, &size, &value) == noErr ? Double(value) : nil
        }
        set {
            guard let device, let newValue else { return }
            var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            var value = Float32(min(max(newValue, 0), 1))
            AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
            if value > 0 { setMuted(false) }
        }
    }

    private static let queue = DispatchQueue(label: "HoldDeck.volume", qos: .userInteractive)
    private static var wanted: Double?, sending = false

    /// Sets the level without waiting. Bluetooth takes longer over each change than the trackpad
    /// takes to ask for the next, so levels it has no time for are skipped. Main thread only.
    static func glide(to new: Double) {
        wanted = new
        guard !sending else { return }
        sending = true
        sendNext()
    }

    private static func sendNext() {
        guard let next = wanted else { sending = false; return }
        wanted = nil
        queue.async {
            level = next
            DispatchQueue.main.async { sendNext() }
        }
    }

    static func toggleMute() {
        guard let device else { return }
        var a = address(kAudioDevicePropertyMute)
        var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, &value) == noErr else { return }
        setMuted(value == 0)
    }

    private static func setMuted(_ muted: Bool) {
        guard let device else { return }
        var a = address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(device, &a) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}

/// Controls whatever is playing, in any app, through the private MediaRemote framework. This
/// needs no permission. Used from the main thread only.
enum Playback {
    static let skipSeconds = 10.0

    private enum Command: UInt32 { case play = 0, pause = 1, toggle = 2, next = 4, previous = 5, skipForward = 17, skipBack = 18, jump = 24 }

    private struct Player {
        /// nil if the player does not say, as with live streams.
        var position: Double?
        var duration: Double?
        var rate: Double
        var commands: Set<UInt32>
        var readAt: Double
        func can(_ command: Command) -> Bool { commands.contains(command.rawValue) }
    }

    private typealias Send = @convention(c) (UInt32, CFDictionary?) -> Bool
    private typealias Jump = @convention(c) (Double) -> Void
    private static let library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW)
    private static let sender = library.flatMap { dlsym($0, "MRMediaRemoteSendCommand") }.map { unsafeBitCast($0, to: Send.self) }
    private static let jumper = library.flatMap { dlsym($0, "MRMediaRemoteSetElapsedTime") }.map { unsafeBitCast($0, to: Jump.self) }

    static func toggle() {
        lastJump = nil
        released = nil
        send(.toggle)
    }

    /// Goes to another track or, in a player that has none, skips 10 seconds.
    static func change(forward: Bool, failed: @escaping () -> Void) {
        lastJump = nil
        released = nil
        let command = forward ? Command.next : .previous
        read { player in
            // Players also accept commands they ignore, so go by what they say they support.
            if player.map({ $0.can(command) }) ?? true { send(command) } else { skip(forward ? skipSeconds : -skipSeconds, failed: failed) }
        }
    }

    // MARK: Moving through

    private static var pending = 0.0, reading = false
    /// Players report a jump late, so quick steps build on our own last one.
    private static var lastJump: Player?

    static func skip(_ seconds: Double, failed: @escaping () -> Void) {
        if let last = lastJump, now - last.readAt < 1.5 { move(last, by: seconds, failed: failed); return }
        pending += seconds
        guard !reading else { return }
        reading = true
        read { player in
            let total = pending
            pending = 0
            reading = false
            move(player, by: total, failed: failed)
        }
    }

    private static func move(_ player: Player?, by seconds: Double, failed: () -> Void) {
        if var player, let position = player.position, player.can(.jump), let jumper {
            let end = player.duration.map { max($0 - 1, 0) } ?? .infinity
            let target = min(max(position + (now - player.readAt) * player.rate + seconds, 0), end)
            jumper(target)
            player.position = target
            player.readAt = now
            lastJump = player
        } else if let player, player.can(seconds > 0 ? .skipForward : .skipBack) {
            send(seconds > 0 ? .skipForward : .skipBack, ["kMRMediaRemoteOptionSkipInterval": abs(seconds)] as CFDictionary)
        } else {
            failed()
        }
    }

    // MARK: Holding

    private static var hold: MediaHold?, holdPaused = false, holdSeeks = false
    private static var holdToggles = false, seekAt = 0.0, sought: Double?, holdNumber = 0
    /// Where we last let go, because players report a jump late.
    private static var released: (position: Double, at: Double)?
    static var isHeld: Bool { hold != nil }

    /// Pauses whatever is playing and remembers where it was. Something already paused can be
    /// moved, and stays paused.
    static func grab() {
        // Grabbed again before the last grab was let go, as after a backspin: carry on with it.
        guard hold == nil else { return }
        lastJump = nil
        holdNumber += 1
        let number = holdNumber, at = now
        hold = MediaHold(at: at)
        (holdPaused, holdSeeks, sought) = (false, false, nil)
        read { player in
            guard number == holdNumber, hold != nil, let player else { return }
            // Players are slow to say that they are playing again, too.
            let recent = released.flatMap { at - $0.at < 1.5 ? $0 : nil }
            if let position = player.position {
                if let r = recent {
                    hold?.answer(position: r.position + at - r.at, rate: 0, duration: player.duration, readAt: at)
                } else {
                    hold?.answer(position: position, rate: player.rate, duration: player.duration, readAt: player.readAt)
                }
                holdSeeks = player.can(.jump) && jumper != nil
            }
            if player.rate > 0 || recent != nil {
                holdPaused = true
                holdToggles = !player.can(.pause) || !player.can(.play)
                send(holdToggles ? .toggle : .pause)
            }
        }
    }

    /// Tells the player where the record is now, a few times a second, so a video follows along.
    static func move(to moved: Double) {
        hold?.moved = moved
        guard holdSeeks, let target = hold?.target, now - seekAt > 0.15, abs(target - (sought ?? hold?.start ?? target)) > 0.1 else { return }
        seekAt = now
        sought = target
        jumper?(target)
    }

    /// Lets the song go on from where the record is.
    static func release(moved: Double) {
        guard var held = hold else { return }
        held.moved = moved
        hold = nil
        let target = held.target
        if holdSeeks, let target, abs(target - (sought ?? held.start ?? target)) > 0.02 || (sought == nil && holdPaused) { jumper?(target) }
        released = holdSeeks && holdPaused ? target.map { ($0, now) } : nil
        if holdPaused { send(holdToggles ? .toggle : .play) }
    }

    // MARK: Talking to macOS

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    private static func send(_ command: Command, _ options: CFDictionary? = nil) { _ = sender?(command.rawValue, options) }

    /// Since macOS 15.4 only Apple's own programs may read what is playing, so this asks osascript,
    /// which is one. It reads the position, length and speed, not what is playing.
    private static let script = """
        ObjC.import("Foundation");
        $.NSBundle.bundleWithPath("/System/Library/PrivateFrameworks/MediaRemote.framework/").load;
        const request = $.NSClassFromString("MRNowPlayingRequest"), info = request.localNowPlayingItem.nowPlayingInfo;
        const raw = key => info.valueForKey("kMRMediaRemoteNowPlayingInfo" + key), value = key => ObjC.deepUnwrap(raw(key));
        const list = request.localSupportedCommands, commands = [];
        for (let i = 0; i < list.count; i++) { const c = list.objectAtIndex(i); if (c.isEnabled) commands.push(Number(c.command)); }
        const elapsed = value("ElapsedTime"), rate = value("PlaybackRate") || 0;
        let age = 0;
        try { age = Math.max(0, -raw("Timestamp").timeIntervalSinceNow); } catch (e) {}
        JSON.stringify({ position: elapsed == null ? null : elapsed + age * rate, duration: value("Duration"), rate, commands });
        """

    /// Takes about 50 ms. Gives nil when nothing is playing.
    private static func read(_ done: @escaping (Player?) -> Void) {
        DispatchQueue.global(qos: .userInteractive).async {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-l", "JavaScript", "-e", script]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            var player: Player?
            if (try? process.run()) != nil {
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { process.terminate() } }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let commands = (reply["commands"] as? [NSNumber] ?? []).map(\.uint32Value)
                    let duration = reply["duration"] as? Double
                    player = Player(position: reply["position"] as? Double, duration: duration.flatMap { $0 > 0 ? $0 : nil },
                                    rate: reply["rate"] as? Double ?? 0, commands: Set(commands), readAt: now)
                }
            }
            DispatchQueue.main.async { done(player) }
        }
    }
}
