import Foundation

/// Estimates the tempo from how the loudness rises over the last few seconds.
public enum Tempo {
    /// `energy` is one loudness value per hop, oldest first. nil when there is no clear beat.
    public static func estimate(_ energy: [Float], hopsPerSecond rate: Double) -> Double? {
        guard Double(energy.count) > rate * 4 else { return nil }
        // Rises in log loudness mark drum hits whatever the volume.
        var rises = [Double](repeating: 0, count: energy.count)
        for i in 2..<energy.count {
            rises[i] = max(0, log(1e-4 + Double(energy[i])) - log(1e-4 + Double(energy[i - 2])))
        }
        let mean = rises.reduce(0, +) / Double(rises.count)
        // A steady sound only ripples.
        guard mean > 0.02 else { return nil }
        for i in rises.indices { rises[i] -= mean }
        // Blur by a few hops, so hits that are a little early or late still line up.
        rises = rises.indices.map { i in
            var sum = rises[i] * 3
            for (d, w) in [(1, 2.0), (2, 1.0)] {
                if i >= d { sum += rises[i - d] * w }
                if i + d < rises.count { sum += rises[i + d] * w }
            }
            return sum
        }
        let longest = min(Int(rate * 60 / 70 * 4) + 2, energy.count * 3 / 4)
        let match = (0...longest).map { lag in
            var sum = 0.0
            for i in lag..<rises.count { sum += rises[i] * rises[i - lag] }
            return sum / Double(rises.count - lag)
        }
        guard match[0] > 0 else { return nil }
        /// How well the music matches itself 1 to 4 beats later, at this tempo.
        func fit(_ bpm: Double) -> Double {
            let lag = rate * 60 / bpm
            var sum = 0.0, count = 0.0
            for k in 1...4 {
                let at = lag * Double(k), i = Int(at)
                guard i + 1 < match.count else { break }
                sum += match[i] + (match[i + 1] - match[i]) * (at - Double(i))
                count += 1
            }
            return count > 0 ? sum / count / match[0] : 0
        }
        var best = (score: 0.0, bpm: 0.0, raw: 0.0)
        for bpm in stride(from: 70.0, through: 180.0, by: 0.1) {
            let raw = fit(bpm)
            // Music sits around 120, which settles most half-or-double questions.
            let score = raw * exp(-0.5 * pow(log2(bpm / 120) / 0.9, 2))
            if score > best.score { best = (score, bpm, raw) }
        }
        // If twice the tempo fits just as well, there really is a hit on every one of its beats.
        if best.bpm * 2 <= 180, fit(best.bpm * 2) > best.raw * 0.9 { best.bpm *= 2 }
        return best.raw > 0.12 ? best.bpm : nil
    }
}
