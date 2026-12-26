import Foundation

/// One finger on the trackpad. x and y run 0...1 from the bottom left.
public struct Touch: Equatable {
    public var id: Int, x: Double, y: Double
    public init(id: Int, x: Double, y: Double) { self.id = id; self.x = x; self.y = y }
}

public enum DeckButton: Int, CaseIterable {
    case previous, playPause, next, echo, brake, reverse
    /// Held buttons work for as long as the finger stays; the others act when it lifts.
    public var isHeld: Bool { self == .echo || self == .brake || self == .reverse }
}

public enum Zone: Equatable {
    case filter, volume, platter
    case button(DeckButton)
    case loop(Int)
}

/// Where everything is on the pad.
public enum DeckGeometry {
    public static let side = 0.13, top = 0.8, bottom = 0.2
    /// Trackpad width divided by height.
    public static let aspect = 1.6
    /// Loop lengths in beats, left to right.
    public static let loops: [Double] = [1, 0.5, 0.25, 0.125]
    /// How long one turn of the record is: 33⅓ turns a minute.
    public static let secondsPerTurn = 1.8

    public static func zone(_ x: Double, _ y: Double) -> Zone {
        if x < side { return .filter }
        if x > 1 - side { return .volume }
        let across = (x - side) / (1 - 2 * side)
        if y > top { return .button(DeckButton(rawValue: min(Int(across * 6), 5))!) }
        if y < bottom { return .loop(min(Int(across * 4), 3)) }
        return .platter
    }
}

public enum DeckEvent: Equatable {
    case began(id: Int, Zone)
    /// The finger slid from one loop length to another.
    case changed(id: Int, Zone)
    /// Finger travel on a fader, in pad heights.
    case fader(Zone, Double)
    /// Record travel in seconds of music; forward is clockwise.
    case turned(id: Int, Double)
    /// `inside` is false when the finger slid off a button before lifting. `speed` is the
    /// record's speed at that moment, where 1 is normal playback.
    case ended(id: Int, Zone, inside: Bool, speed: Double)
}

/// Turns raw touches into deck events. Several fingers can work different parts at once.
public struct DeckTracker {
    private struct Finger { var zone: Zone, x: Double, y: Double, time: Double, speed = 0.0 }
    private var fingers: [Int: Finger] = [:]
    /// Touches that were already down when the deck came on. They stay ordinary trackpad touches.
    private var foreign: Set<Int> = []
    private var order: [Int] = []

    public init() {}
    public var isTouched: Bool { !fingers.isEmpty }

    public mutating func update(_ touches: [Touch], active: Bool, time: Double) -> [DeckEvent] {
        var events: [DeckEvent] = []
        let present = Set(touches.map(\.id))
        for id in order where !active || !present.contains(id) {
            guard let f = fingers.removeValue(forKey: id) else { continue }
            let inside = active && DeckGeometry.zone(f.x, f.y) == f.zone
            // A finger that rested before lifting is not a flick.
            events.append(.ended(id: id, f.zone, inside: inside, speed: active && time - f.time < 0.05 ? f.speed : 0))
        }
        order.removeAll { fingers[$0] == nil }
        foreign.formIntersection(present)
        guard active else {
            foreign = present
            return events
        }
        for t in touches where !foreign.contains(t.id) {
            guard var f = fingers[t.id] else {
                let zone = DeckGeometry.zone(t.x, t.y)
                fingers[t.id] = Finger(zone: zone, x: t.x, y: t.y, time: time)
                order.append(t.id)
                events.append(.began(id: t.id, zone))
                continue
            }
            switch f.zone {
            case .filter, .volume:
                if t.y != f.y { events.append(.fader(f.zone, t.y - f.y)) }
            case .platter:
                let turn = Self.turn(from: f, to: t) / (2 * .pi) * DeckGeometry.secondsPerTurn
                let dt = max(time - f.time, 0.001)
                let mix = 1 - exp(-dt / 0.03)
                f.speed += (turn / dt - f.speed) * mix
                if turn != 0 { events.append(.turned(id: t.id, turn)) }
            case .loop:
                if case .loop(let i) = DeckGeometry.zone(t.x, t.y), f.zone != .loop(i) {
                    f.zone = .loop(i)
                    events.append(.changed(id: t.id, f.zone))
                }
            case .button: break
            }
            f.x = t.x; f.y = t.y; f.time = time
            fingers[t.id] = f
        }
        return events
    }

    /// Clockwise angle in radians about the middle of the pad.
    private static func turn(from f: Finger, to t: Touch) -> Double {
        let ax = (f.x - 0.5) * DeckGeometry.aspect, ay = f.y - 0.5
        let bx = (t.x - 0.5) * DeckGeometry.aspect, by = t.y - 0.5
        // Near the middle a tiny movement is a huge angle, so treat it as further out.
        let r2 = max((hypot(ax, ay) + hypot(bx, by)) / 2, 0.12)
        return -(ax * by - ay * bx) / (r2 * r2)
    }
}
