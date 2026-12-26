import Foundation

/// What the hands are doing to the record.
public enum Platter: Equatable {
    case live
    /// A finger rests on the record. The number tells one grab from the next.
    case held(Int)
    case loop(beats: Double)
    case brake, reverse
    /// Let go with a backward flick at this speed.
    case spin(Double)
}

public struct DeckControls {
    public var platter = Platter.live
    /// Seconds of music the finger has moved the record since it was grabbed.
    public var travel = 0.0
    /// -1 only bass, 0 untouched, 1 only treble.
    public var filter = 0.0
    public var echo = false
    public var beat = 0.5
    public init() {}
}

public struct DeckState {
    /// Frames heard and frames received since the start.
    public var head = 0.0, live = 0.0
    public var peakIn: Float = 0, peakOut: Float = 0
    public init() {}
}

/// Processes live audio as if it came off a record. It remembers the last 20 seconds, so the
/// music can be dragged, looped and reversed; the song itself keeps running underneath, and
/// letting go drops back into it at the right place.
///
/// `process` runs on the audio thread: it never allocates or waits.
public final class DeckDSP {
    public static let hop = 256
    static let fastestSpin = 12.0, spinEnds = 0.35, spinFade = 0.28
    private static let hops = 1 << 13
    private static let ringSize = 1 << 20
    private static let delaySize = 1 << 18

    public let sampleRate: Double
    public var hopsPerSecond: Double { sampleRate / Double(Self.hop) }

    // Shared with the main thread, under the lock.
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var shared = DeckControls()
    private var sharedState = DeckState()

    private let ring: UnsafeMutablePointer<Float>, delay: UnsafeMutablePointer<Float>
    /// Loudness and bass energy per hop. Read by the main thread, where a torn read is harmless.
    private let peaks: UnsafeMutablePointer<Float>, energy: UnsafeMutablePointer<Float>
    private var written = 0

    private struct Voice {
        enum Kind { case live, held, loop, brake, reverse, spin }
        var kind = Kind.live
        var pos = 0.0, speed = 1.0, origin = 0.0, age = 0
        var anchor = 0.0, length = 1.0, elapsed = 0.0
        var gate = 1.0
    }

    private var controls = DeckControls()
    private var active = Platter.live
    private var voice = Voice(), old = Voice()
    private var fade = 1.0
    private var filter = 0.0
    private var low = (0.0, 0.0), band = (0.0, 0.0), g = 0.0
    private var echoSend = 0.0, echoFrames = 24000, echoAt = 0, echoTone = (Float(0), Float(0)), echoQuiet = 0
    private var hopPeak: Float = 0, hopEnergy: Float = 0, bass: Float = 0
    private let bassMix: Float

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        func zeros(_ n: Int) -> UnsafeMutablePointer<Float> {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: n)
            p.initialize(repeating: 0, count: n)
            return p
        }
        ring = zeros(Self.ringSize * 2); delay = zeros(Self.delaySize * 2)
        peaks = zeros(Self.hops); energy = zeros(Self.hops)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        bassMix = Float(1 - exp(-2 * .pi * 160 / sampleRate))
    }

    deinit { ring.deallocate(); delay.deallocate(); peaks.deallocate(); energy.deallocate(); lock.deallocate() }

    // MARK: Main thread

    public func set(_ new: DeckControls) {
        os_unfair_lock_lock(lock); shared = new; os_unfair_lock_unlock(lock)
    }

    public var state: DeckState {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        return sharedState
    }

    /// Loudness at a moment, for drawing. Zero outside what is remembered.
    public func peak(atFrame frame: Double) -> Float {
        let h = Int(frame) / Self.hop, latest = written / Self.hop
        return frame >= 0 && h < latest && h > latest - Self.hops + 2 ? peaks[h & (Self.hops - 1)] : 0
    }

    public func recentEnergy(seconds: Double) -> [Float] {
        let latest = written / Self.hop
        let count = min(Int(seconds * hopsPerSecond), latest, Self.hops - 2)
        return (0..<max(count, 0)).map { energy[(latest - count + $0) & (Self.hops - 1)] }
    }

    // MARK: Audio thread

    /// Channels are given as pointers plus a stride, so any buffer layout works. No input is silence.
    public func process(frames: Int, inL: UnsafePointer<Float>?, inR: UnsafePointer<Float>?, inStride: Int,
                        outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>, outStride: Int) {
        if os_unfair_lock_trylock(lock) { controls = shared; os_unfair_lock_unlock(lock) }
        if controls.platter != active { switchTo(controls.platter) }
        updateEcho()
        let smooth = 1 - exp(-1 / (0.02 * sampleRate))
        let fadeStep = 1 / (0.008 * sampleRate)
        var peakIn: Float = 0, peakOut: Float = 0

        for i in 0..<frames {
            let l = inL?[i * inStride] ?? 0, r = inR?[i * inStride] ?? 0
            let at = (written & (Self.ringSize - 1)) * 2
            ring[at] = l; ring[at + 1] = r
            written += 1
            measure(l, r)
            peakIn = max(peakIn, abs(l), abs(r))

            var out = play(&voice)
            if fade < 1 {
                let before = play(&old)
                let a = Float(fade)
                out = (before.0 + (out.0 - before.0) * a, before.1 + (out.1 - before.1) * a)
                fade += fadeStep
            }
            filter += (controls.filter - filter) * smooth
            if i & 15 == 0 { tuneFilter() }
            out = filtered(out)
            out = echoed(out, smooth)
            let a = limit(out.0), b = limit(out.1)
            outL[i * outStride] = a; outR[i * outStride] = b
            peakOut = max(peakOut, abs(a), abs(b))
        }
        if os_unfair_lock_trylock(lock) {
            sharedState.head = voice.pos; sharedState.live = Double(written)
            sharedState.peakIn = peakIn; sharedState.peakOut = peakOut
            os_unfair_lock_unlock(lock)
        }
    }

    private func measure(_ l: Float, _ r: Float) {
        let mono = (l + r) * 0.5
        bass += (mono - bass) * bassMix
        hopPeak = max(hopPeak, abs(mono))
        hopEnergy += bass * bass + 0.1 * mono * mono
        if written % Self.hop == 0 {
            let h = (written / Self.hop - 1) & (Self.hops - 1)
            peaks[h] = hopPeak; energy[h] = hopEnergy / Float(Self.hop)
            hopPeak = 0; hopEnergy = 0
        }
    }

    // MARK: The record

    private func switchTo(_ new: Platter) {
        var next = Voice()
        let now = Double(written)
        // Whatever comes next starts from where the needle is.
        next.pos = voice.kind == .live ? now - 4 : voice.pos
        next.origin = next.pos
        next.speed = voice.kind == .live || voice.kind == .loop ? 1 : voice.speed
        switch new {
        case .live: next.kind = .live
        case .held: next.kind = .held
        case .brake: next.kind = .brake; next.speed = 1
        case .reverse: next.kind = .reverse
        case .spin(let speed): next.kind = .spin; next.speed = max(min(speed, 0), -Self.fastestSpin)
        case .loop(let beats):
            next.kind = .loop
            next.length = min(max(beats * controls.beat * sampleRate, sampleRate * 0.02), sampleRate * 4)
            // From one length to another: keep the same end and stay in time.
            next.anchor = voice.kind == .loop ? voice.anchor : now - 4
            next.elapsed = voice.kind == .loop ? voice.elapsed : 0
        }
        active = new
        old = voice
        voice = next
        fade = 0
    }

    /// The next sample of one voice, which also moves it on.
    private func play(_ v: inout Voice) -> (Float, Float) {
        let newest = Double(written) - 4, oldest = max(Double(written - Self.ringSize + 4096), 1)
        v.age += 1
        switch v.kind {
        case .live:
            v.pos = Double(written) - 1
            let at = ((written - 1) & (Self.ringSize - 1)) * 2
            return (ring[at], ring[at + 1])
        case .loop:
            let phase = v.elapsed.truncatingRemainder(dividingBy: v.length)
            v.elapsed += 1
            v.pos = v.anchor - v.length + phase
            // Blend the end of the loop into what came before its start, so the join is silent.
            let blend = min(0.004 * sampleRate, v.length / 4), left = v.length - phase
            let a = read(v.pos)
            guard left < blend else { return a }
            let b = read(v.pos - v.length), w = Float(1 - left / blend)
            return (a.0 + (b.0 - a.0) * w, a.1 + (b.1 - a.1) * w)
        case .held:
            var target = v.origin + controls.travel * sampleRate
            // Nobody can hear the future: hold at the newest sound and let the finger slip.
            if target > newest { v.origin -= target - newest; target = newest }
            if target < oldest { v.origin += oldest - target; target = oldest }
            let tau = 0.012 * sampleRate
            v.speed += ((target - v.pos) / tau - v.speed) * (4 / tau)
        case .brake:
            v.speed = max(0, 1 - Double(v.age) / (0.9 * sampleRate))
        case .reverse:
            v.speed += (-1 - v.speed) / (0.03 * sampleRate)
        case .spin:
            v.speed *= 1 - 1 / (Self.spinFade * sampleRate)
            if v.speed > -Self.spinEnds {
                // Out of momentum: back to the song.
                old = v
                old.kind = .held; old.origin = v.pos - controls.travel * sampleRate
                fade = 0
                v = Voice()
                v.pos = Double(written) - 1
                return play(&v)
            }
        }
        v.pos += v.speed
        if v.pos > newest { v.pos = newest; v.speed = min(v.speed, 1) }
        if v.pos < oldest { v.pos = oldest; v.speed = max(v.speed, 0) }
        // A record that is not moving is silent.
        v.gate += (min(abs(v.speed) / 0.06, 1) - v.gate) * 0.01
        let s = read(v.pos), gate = Float(v.gate)
        return (s.0 * gate, s.1 * gate)
    }

    /// Reads between samples with a cubic curve.
    private func read(_ pos: Double) -> (Float, Float) {
        let i = Int(pos.rounded(.down)), t = Float(pos - Double(i)), mask = Self.ringSize - 1
        guard i > 0 else { return (0, 0) }
        func curve(_ c: Int) -> Float {
            let a = ring[((i - 1) & mask) * 2 + c], b = ring[(i & mask) * 2 + c]
            let d = ring[((i + 1) & mask) * 2 + c], e = ring[((i + 2) & mask) * 2 + c]
            let c1 = 0.5 * (d - a), c2 = a - 2.5 * b + 2 * d - 0.5 * e, c3 = 0.5 * (e - a) + 1.5 * (b - d)
            return ((c3 * t + c2) * t + c1) * t + b
        }
        return (curve(0), curve(1))
    }

    // MARK: Filter

    public static func cutoff(_ filter: Double) -> Double {
        let amount = min(abs(filter), 1)
        return filter < 0 ? 18000 * pow(90 / 18000, amount) : 20 * pow(7000 / 20, amount)
    }

    private func tuneFilter() { g = tan(.pi * min(Self.cutoff(filter), sampleRate * 0.45) / sampleRate) }

    private func filtered(_ s: (Float, Float)) -> (Float, Float) {
        let damping = 0.8
        func step(_ x: Double, _ low: inout Double, _ band: inout Double) -> Double {
            let high = (x - (damping + g) * band - low) / (1 + g * (g + damping))
            let b = g * high + band
            band = g * high + b
            let l = g * b + low
            low = g * b + l
            return filter < 0 ? l : high
        }
        let wetL = step(Double(s.0), &low.0, &band.0), wetR = step(Double(s.1), &low.1, &band.1)
        // Fully out of the way around the middle.
        let mix = Float(min(max((abs(filter) - 0.01) / 0.06, 0), 1))
        return (s.0 + (Float(wetL) - s.0) * mix, s.1 + (Float(wetR) - s.1) * mix)
    }

    // MARK: Echo

    private func updateEcho() {
        // Changing the time while repeats are ringing would click.
        if echoSend < 0.001, echoQuiet > echoFrames || controls.echo {
            echoFrames = min(max(Int(controls.beat * 0.75 * sampleRate), 2000), Self.delaySize - 1)
        }
    }

    private func echoed(_ s: (Float, Float), _ smooth: Double) -> (Float, Float) {
        echoSend += ((controls.echo ? 1 : 0) - echoSend) * smooth
        let mask = Self.delaySize - 1
        let from = ((echoAt - echoFrames) & mask) * 2, to = (echoAt & mask) * 2
        let wet = (delay[from], delay[from + 1])
        echoTone.0 += (wet.0 - echoTone.0) * 0.35
        echoTone.1 += (wet.1 - echoTone.1) * 0.35
        let send = Float(echoSend)
        // Repeats swap sides and get darker as they fade.
        delay[to] = s.0 * send + echoTone.1 * 0.62
        delay[to + 1] = s.1 * send + echoTone.0 * 0.62
        echoQuiet = max(abs(wet.0), abs(wet.1)) < 0.0005 ? echoQuiet + 1 : 0
        echoAt += 1
        return (s.0 + wet.0 * 0.7, s.1 + wet.1 * 0.7)
    }

    /// Leaves ordinary levels alone and rounds off anything that would clip.
    private func limit(_ x: Float) -> Float {
        let a = abs(x)
        guard a > 0.9 else { return x }
        guard a.isFinite else { return 0 }
        let y = 0.9 + 0.1 * tanh((a - 0.9) / 0.1)
        return x < 0 ? -y : y
    }
}
