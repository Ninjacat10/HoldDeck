import Foundation

/// Works out where the song should be while the deck has hold of it, in seconds.
public struct MediaHold {
    /// Where the song was when it was grabbed. nil until the player has answered.
    public private(set) var start: Double?
    public private(set) var duration: Double?
    /// How far the record has been moved since.
    public var moved = 0.0
    private let grabbedAt: Double

    public init(at time: Double) { grabbedAt = time }

    /// The player's answer arrives a little after the grab, and the song played on meanwhile.
    public mutating func answer(position: Double, rate: Double, duration: Double?, readAt: Double) {
        start = max(position - max(readAt - grabbedAt, 0) * rate, 0)
        self.duration = duration
    }

    public var target: Double? {
        start.map { min(max($0 + moved, 0), duration.map { max($0 - 1, 0) } ?? .infinity) }
    }

    /// How far a backspin turns before it runs out, and how long that takes.
    public static func spin(_ speed: Double) -> (distance: Double, time: Double) {
        let v = min(abs(speed), DeckDSP.fastestSpin)
        guard v > DeckDSP.spinEnds else { return (0, 0) }
        return (-(v - DeckDSP.spinEnds) * DeckDSP.spinFade, DeckDSP.spinFade * log(v / DeckDSP.spinEnds))
    }
}
