import Foundation
import HoldDeckCore

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print((ok ? "ok    " : "FAIL  ") + name + (detail.isEmpty ? "" : "  [\(detail)]"))
    if !ok { failures += 1 }
}

let rate = 48000.0
final class Bench {
    let dsp = DeckDSP(sampleRate: rate)
    var controls = DeckControls()
    var time = 0
    var song: (Int) -> Float
    init(_ song: @escaping (Int) -> Float) { self.song = song }

    func run(_ seconds: Double, each: ((Double) -> Void)? = nil) -> [Float] {
        var all: [Float] = []
        let n = 480
        for block in 0..<Int(seconds * rate) / n {
            each?(Double(block * n) / rate)
            dsp.set(controls)
            let input = (0..<n).map { song(time + $0) }
            var l = [Float](repeating: 0, count: n), r = l
            dsp.process(frames: n, inL: input, inR: input, inStride: 1, outL: &l, outR: &r, outStride: 1)
            time += n
            all += l
        }
        return all
    }
}
func sine(_ hz: Double, _ level: Double = 0.5) -> (Int) -> Float { { Float(level * sin(2 * .pi * hz * Double($0) / rate)) } }
func rms(_ x: ArraySlice<Float>) -> Double { sqrt(x.reduce(0) { $0 + Double($1 * $1) } / Double(max(x.count, 1))) }
func rms(_ x: [Float]) -> Double { rms(x[...]) }
/// Frequency by counting upward zero crossings.
func pitch(_ x: [Float]) -> Double {
    var n = 0
    for i in 1..<x.count where x[i - 1] < 0 && x[i] >= 0 { n += 1 }
    return Double(n) / (Double(x.count) / rate)
}
func jump(_ x: [Float]) -> Float { zip(x, x.dropFirst()).map { abs($0 - $1) }.max() ?? 0 }
/// A kick drum on every beat, hats between, and a quiet chord.
func drums(_ bpm: Double) -> (Int) -> Float {
    { i in
        let t = Double(i) / rate, beat = 60 / bpm
        let k = t.truncatingRemainder(dividingBy: beat), h = (t + beat / 2).truncatingRemainder(dividingBy: beat)
        let noise = Double((i &* 1103515245 &+ 12345) >> 8 & 0xffff) / 32768 - 1
        return Float(0.6 * exp(-k * 18) * sin(2 * .pi * 55 * k) + 0.12 * exp(-h * 60) * noise + 0.08 * sin(2 * .pi * 220 * t))
    }
}

// MARK: Sound
do {
    let b = Bench(sine(440))
    let out = b.run(1)
    check("untouched audio passes through exactly", (0..<out.count).allSatisfy { out[$0] == b.song($0) })
}
do {
    let b = Bench(sine(440)); _ = b.run(1)
    b.controls.platter = .held(1)
    let start = b.run(0.3), still = Array(start.suffix(4800))
    check("holding the record stops the sound", rms(still) < 0.001, "\(rms(still))")
    b.controls.travel = 0
    let back = b.run(0.6) { b.controls.travel = -$0 }
    check("pulling back at normal speed plays at pitch", abs(pitch(Array(back.suffix(14400))) - 440) < 12, "\(pitch(Array(back.suffix(14400)))) Hz")
    let from = b.controls.travel
    let slow = b.run(0.6) { b.controls.travel = from + $0 / 2 }
    check("half speed is an octave down", abs(pitch(Array(slow.suffix(14400))) - 220) < 12, "\(pitch(Array(slow.suffix(14400)))) Hz")
    check("scratching does not click", jump(start + back + slow) < 0.08, "\(jump(start + back + slow))")
    b.controls.platter = .live; b.controls.travel = 0
    let t = b.time, after = b.run(0.2)
    check("letting go drops back into the song in place", (2000..<after.count).allSatisfy { abs(after[$0] - b.song(t + $0)) < 1e-6 })
}
do {
    let b = Bench(sine(440)); _ = b.run(1)
    b.controls.platter = .held(1)
    let out = b.run(1) { b.controls.travel = $0 * 6 }
    check("pushing past the present is safe", out.allSatisfy(\.isFinite) && b.dsp.state.head <= b.dsp.state.live)
    let edge = b.controls.travel
    let back = b.run(0.3) { b.controls.travel = edge - $0 }
    check("and pulling back then responds at once", rms(back[4800..<9600]) > 0.2, "\(rms(back[4800..<9600]))")
    _ = b.run(0.5) { b.controls.travel = -100 * $0 }
    check("pulling past the memory is safe", b.run(0.2).allSatisfy(\.isFinite))
}
for (i, beats) in DeckGeometry.loops.enumerated() {
    let b = Bench(drums(120)); _ = b.run(3)
    b.controls.platter = .loop(beats: beats)
    let out = b.run(2), n = Int(beats * 0.5 * rate)
    let same = (4800..<out.count - n).allSatisfy { abs(out[$0] - out[$0 + n]) < 1e-5 }
    check("loop \(i) repeats every \(beats) beat", same && rms(out) > 0.02)
}
do {
    let b = Bench(sine(333)); _ = b.run(2)
    b.controls.platter = .loop(beats: 0.25)
    var out = b.run(0.7)
    b.controls.platter = .loop(beats: 0.125); out += b.run(0.4)
    b.controls.platter = .live; out += b.run(0.2)
    check("loops join and change without clicks", jump(out) < 0.05, "\(jump(out))")
}
do {
    let b = Bench(sine(440)); _ = b.run(1)
    b.controls.platter = .brake
    let out = b.run(1.2)
    check("brake slows down, then stops", pitch(Array(out[19200..<24000])) < 300 && rms(out.suffix(4800)) < 0.001, "\(pitch(Array(out[19200..<24000]))) Hz")
    b.controls.platter = .live; _ = b.run(0.2)
    b.controls.platter = .reverse
    let head = b.dsp.state.head, r = b.run(0.5)
    check("reverse plays backward at pitch", abs(pitch(Array(r.suffix(9600))) - 440) < 12 && b.dsp.state.head < head)
    b.controls.platter = .live; _ = b.run(0.2)
    b.controls.platter = .spin(-8)
    let s = b.run(0.2); _ = b.run(1.8)
    check("backspin runs fast, then rejoins the song", pitch(s) > 1500 && b.dsp.state.live - b.dsp.state.head < 5, "\(pitch(s)) Hz")
}
do {
    func level(_ hz: Double, _ f: Double) -> Double {
        let b = Bench(sine(hz)); b.controls.filter = f
        return rms(b.run(1).suffix(24000)) / (0.5 / 2.0.squareRoot())
    }
    check("filter down keeps bass, cuts treble", level(60, -0.8) > 0.7 && level(5000, -0.8) < 0.02, "\(level(60, -0.8)) \(level(5000, -0.8))")
    check("filter up cuts bass, keeps treble", level(60, 0.8) < 0.02 && level(9000, 0.8) > 0.7, "\(level(60, 0.8)) \(level(9000, 0.8))")
    check("filter hardly moved is hardly heard", abs(level(1000, -0.1) - 1) < 0.1 && abs(level(1000, 0.1) - 1) < 0.1)
    let b = Bench(sine(200)); var out: [Float] = []
    for f in [-1.0, 1, 0, -0.5, 0.7, 0] { b.controls.filter = f; out += b.run(0.2) }
    check("throwing the filter about stays in range", out.allSatisfy { $0.isFinite && abs($0) <= 1 } && jump(out) < 0.3, "\(jump(out))")
}
do {
    let b = Bench { $0 < 48000 ? sine(440)($0) : 0 }
    b.controls.echo = true; _ = b.run(1)
    b.controls.echo = false
    let tail = b.run(8)
    check("echo rings on after the music stops, then fades", rms(tail[0..<24000]) > 0.05 && rms(tail.suffix(24000)) < 0.001, "\(rms(tail[0..<24000])) \(rms(tail.suffix(24000)))")
    let loud = Bench(sine(100, 1)); loud.controls.echo = true
    check("echo on loud music does not clip", loud.run(4).allSatisfy { abs($0) <= 1 })
}
do {
    let b = Bench(drums(128))
    for i in 0..<60 {
        b.controls.platter = [.live, .held(i), .loop(beats: 0.125), .brake, .reverse, .spin(-10)][i * 7 % 6]
        b.controls.travel = Double(i % 5) - 2; b.controls.filter = sin(Double(i)); b.controls.echo = i % 3 == 0
        if !b.run(0.05).allSatisfy({ $0.isFinite && abs($0) <= 1 }) { check("wild mixture stays in range", false); break }
    }
    check("wild mixture finished", true)
    let start = Date(); _ = b.run(5)
    print(String(format: "      5 s of audio took %.0f ms", Date().timeIntervalSince(start) * 1000))
}

// MARK: Holding the song
do {
    var h = MediaHold(at: 10)
    check("no target before the player answers", h.target == nil)
    h.answer(position: 60.2, rate: 1, duration: 100, readAt: 10.2)
    check("counts back to the moment of the grab", abs(h.target! - 60) < 1e-9)
    h.moved = -5; check("moves with the record", abs(h.target! - 55) < 1e-9)
    h.moved = -500; check("stops at the beginning", h.target == 0)
    h.moved = 500; check("stops just before the end", h.target == 99)
    let b = Bench(sine(440)); _ = b.run(3)
    b.controls.platter = .spin(-8)
    let spin = MediaHold.spin(-8), before = b.dsp.state.head
    _ = b.run((spin.time * 100).rounded(.down) / 100)
    check("backspin distance matches the sound", abs((b.dsp.state.head - before) / rate - spin.distance) < 0.05, "\((b.dsp.state.head - before) / rate) \(spin.distance)")
}

// MARK: Tempo
for bpm in [84.0, 100, 120, 128, 140, 172] {
    let b = Bench(drums(bpm)); _ = b.run(9)
    let found = Tempo.estimate(b.dsp.recentEnergy(seconds: 8), hopsPerSecond: b.dsp.hopsPerSecond)
    check("tempo \(Int(bpm))", found.map { abs($0 - bpm) < 1 } ?? false, found.map { String(format: "%.1f", $0) } ?? "none")
}
do {
    let tone = Bench(sine(440)); _ = tone.run(9)
    check("no tempo in a steady tone", Tempo.estimate(tone.dsp.recentEnergy(seconds: 8), hopsPerSecond: 187.5) == nil)
    check("no tempo in silence", Tempo.estimate([Float](repeating: 0, count: 1500), hopsPerSecond: 187.5) == nil)
}

// MARK: Touch
do {
    check("zones", DeckGeometry.zone(0.05, 0.9) == .filter && DeckGeometry.zone(0.95, 0.1) == .volume && DeckGeometry.zone(0.5, 0.5) == .platter
        && DeckGeometry.zone(0.14, 0.9) == .button(.previous) && DeckGeometry.zone(0.86, 0.9) == .button(.reverse)
        && DeckGeometry.zone(0.14, 0.1) == .loop(0) && DeckGeometry.zone(0.86, 0.1) == .loop(3))
    var t = DeckTracker()
    check("nothing happens while the deck is off", t.update([.init(id: 1, x: 0.5, y: 0.5)], active: false, time: 0).isEmpty)
    check("a finger already down stays ordinary", t.update([.init(id: 1, x: 0.5, y: 0.6)], active: true, time: 0.01).isEmpty && !t.isTouched)
    _ = t.update([], active: true, time: 0.02)
    // One clockwise turn, starting at the top, takes one turn of the record.
    var travel = 0.0, last: [DeckEvent] = []
    for i in 0...100 {
        let a = Double(i) / 100 * 2 * .pi
        last = t.update([.init(id: 2, x: 0.5 + 0.25 * sin(a) / 1.6, y: 0.5 + 0.25 * cos(a))], active: true, time: 1 + Double(i) * 0.01)
        for case .turned(_, let d) in last { travel += d }
    }
    check("one clockwise turn is 1.8 s forward", abs(travel - 1.8) < 0.02, "\(travel)")
    let end = t.update([], active: true, time: 2.01)
    if case .ended(2, .platter, _, let speed)? = end.first { check("speed at release", abs(speed - 1.8) < 0.1, "\(speed)") } else { check("release", false) }

    _ = t.update([.init(id: 3, x: 0.05, y: 0.5), .init(id: 4, x: 0.5, y: 0.7)], active: true, time: 3)
    let both = t.update([.init(id: 3, x: 0.05, y: 0.6), .init(id: 4, x: 0.55, y: 0.7)], active: true, time: 3.01)
    check("two hands at once", both.count == 2)
    let off = t.update([.init(id: 3, x: 0.05, y: 0.6), .init(id: 4, x: 0.55, y: 0.7)], active: false, time: 3.02)
    check("letting go of the key ends everything", off.count == 2 && !t.isTouched)
    _ = t.update([], active: true, time: 4)
    _ = t.update([.init(id: 5, x: 0.2, y: 0.9)], active: true, time: 4.1)
    _ = t.update([.init(id: 5, x: 0.2, y: 0.5)], active: true, time: 4.2)
    check("sliding off a button cancels it", t.update([], active: true, time: 4.3) == [.ended(id: 5, .button(.previous), inside: false, speed: 0)])
    _ = t.update([.init(id: 6, x: 0.2, y: 0.1)], active: true, time: 5)
    check("sliding along the loops changes length", t.update([.init(id: 6, x: 0.4, y: 0.1)], active: true, time: 5.1) == [.changed(id: 6, .loop(1))])
}

print(failures == 0 ? "All checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
