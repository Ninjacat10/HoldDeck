import HoldDeckCore
import SwiftUI

/// Everything the on-screen deck shows.
struct DeckPicture {
    var filter = 0.0
    var volume: Double?
    var buttons: Set<DeckButton> = []
    var loop: Int?
    var touches: [Touch] = []
    var holding = false
    /// Turns of the record since the start.
    var turn = 0.0
    /// Loudness around the record, clockwise from the needle, over the last turn.
    var groove: [Float] = []
    var bpm: Double?
    var message: String?
    var locked = false
}

final class DeckModel: ObservableObject {
    @Published var picture = DeckPicture()
    @Published var minimized = false
}

extension DeckButton {
    var symbol: String {
        switch self {
        case .previous: return "backward.end.fill"
        case .playPause: return "playpause.fill"
        case .next: return "forward.end.fill"
        case .echo: return "dot.radiowaves.right"
        case .brake: return "stop.circle"
        case .reverse: return "arrow.counterclockwise"
        }
    }
    var title: String {
        switch self {
        case .previous: return "Back"
        case .playPause: return "Play"
        case .next: return "Next"
        case .echo: return "Echo"
        case .brake: return "Brake"
        case .reverse: return "Reverse"
        }
    }
}

enum Palette {
    static let base = Color(red: 0.045, green: 0.12, blue: 0.14)
    static let zone = Color(red: 0.10, green: 0.23, blue: 0.25)
    static let vinyl = Color(red: 0.02, green: 0.055, blue: 0.065)
    static let amber = Color(red: 1, green: 0.78, blue: 0.33)
    static let text = Color(red: 0.86, green: 0.94, blue: 0.93)
    static let dim = Color(red: 0.50, green: 0.66, blue: 0.67)
}

/// The trackpad, drawn as a turntable. Each zone sits where the finger goes.
struct DeckView: View {
    let picture: DeckPicture
    static let size = CGSize(width: 448, height: 280)

    var body: some View {
        Canvas { context, size in draw(context, size) }
            .frame(width: Self.size.width, height: Self.size.height)
            .background(Palette.base, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(picture.locked ? Palette.amber : .white.opacity(0.12), lineWidth: picture.locked ? 2 : 1))
            .environment(\.colorScheme, .dark)
    }

    private func draw(_ c: GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height, side = DeckGeometry.side * w
        let inner = w - 2 * side, row = DeckGeometry.bottom * h
        fader(c, CGRect(x: 0, y: 0, width: side, height: h).insetBy(dx: 8, dy: 10), "Filter", (picture.filter + 1) / 2, middle: true)
        fader(c, CGRect(x: w - side, y: 0, width: side, height: h).insetBy(dx: 8, dy: 10), "Volume", picture.volume, middle: false)
        for b in DeckButton.allCases {
            let rect = CGRect(x: side + inner / 6 * Double(b.rawValue), y: 0, width: inner / 6, height: row).insetBy(dx: 2.5, dy: 0)
            pad(c, CGRect(x: rect.minX, y: 10, width: rect.width, height: row - 14), picture.buttons.contains(b)) { color in
                let mark = c.resolve(Text(Image(systemName: b.symbol)).font(.system(size: 13, weight: .semibold)).foregroundColor(color))
                c.draw(mark, at: CGPoint(x: rect.midX, y: 24))
                Self.label(c, b.title, CGPoint(x: rect.midX, y: 41), color)
            }
        }
        for (i, name) in ["1 beat", "½", "¼", "⅛"].enumerated() {
            let rect = CGRect(x: side + inner / 4 * Double(i), y: h - row, width: inner / 4, height: row)
            pad(c, CGRect(x: rect.minX + 2.5, y: rect.minY + 4, width: rect.width - 5, height: row - 14), picture.loop == i) { color in
                Self.label(c, name, CGPoint(x: rect.midX, y: rect.midY - 3), color, 13)
            }
        }
        Self.record(c, picture, CGPoint(x: w / 2, y: h / 2), h * 0.285)
        message(c, CGPoint(x: w / 2, y: h / 2))
        for t in picture.touches {
            let at = CGPoint(x: t.x * w, y: (1 - t.y) * h)
            c.fill(Path(ellipseIn: CGRect(x: at.x - 11, y: at.y - 11, width: 22, height: 22)), with: .color(.white.opacity(0.28)))
            c.stroke(Path(ellipseIn: CGRect(x: at.x - 11, y: at.y - 11, width: 22, height: 22)), with: .color(.white.opacity(0.8)), lineWidth: 1.5)
        }
    }

    private static func label(_ c: GraphicsContext, _ text: String, _ at: CGPoint, _ color: Color, _ size: CGFloat = 10) {
        c.draw(Text(text).font(.system(size: size, weight: .medium)).foregroundColor(color), at: at)
    }

    private func pad(_ c: GraphicsContext, _ rect: CGRect, _ on: Bool, _ content: (Color) -> Void) {
        c.fill(Path(roundedRect: rect, cornerRadius: 9), with: .color(on ? Palette.amber : Palette.zone))
        content(on ? Palette.base : Palette.text)
    }

    private func fader(_ c: GraphicsContext, _ rect: CGRect, _ title: String, _ level: Double?, middle: Bool) {
        let track = CGRect(x: rect.midX - 2, y: rect.minY + 14, width: 4, height: rect.height - 46)
        c.fill(Path(roundedRect: track, cornerRadius: 2), with: .color(Palette.zone))
        Self.label(c, title, CGPoint(x: rect.midX, y: rect.maxY - 8), Palette.dim)
        guard let level else { return Self.label(c, "–", CGPoint(x: rect.midX, y: track.midY), Palette.dim, 13) }
        let y = track.maxY - track.height * min(max(level, 0), 1), from = middle ? track.midY : track.maxY
        c.fill(Path(roundedRect: CGRect(x: track.minX, y: min(y, from), width: 4, height: abs(y - from)), cornerRadius: 2), with: .color(Palette.amber))
        if middle { c.fill(Path(CGRect(x: rect.midX - 9, y: track.midY - 0.5, width: 18, height: 1)), with: .color(Palette.dim)) }
        let knob = CGRect(x: rect.midX - 14, y: y - 7, width: 28, height: 14)
        c.fill(Path(roundedRect: knob, cornerRadius: 4), with: .color(Palette.text))
        c.fill(Path(CGRect(x: knob.minX + 5, y: y - 0.75, width: 18, height: 1.5)), with: .color(Palette.base))
    }

    /// The groove is the real loudness of the last turn, so drum hits show as spokes that pass the needle.
    static func record(_ c: GraphicsContext, _ picture: DeckPicture, _ middle: CGPoint, _ radius: Double, small: Bool = false) {
        func disc(_ r: Double) -> Path { Path(ellipseIn: CGRect(x: middle.x - r, y: middle.y - r, width: 2 * r, height: 2 * r)) }
        c.fill(disc(radius), with: .color(Palette.vinyl))
        for r in stride(from: radius * 0.5, to: radius, by: 5) { c.stroke(disc(r), with: .color(.white.opacity(0.05)), lineWidth: 1) }
        let n = picture.groove.count
        var spokes = Path()
        for (i, level) in picture.groove.enumerated() where level > 0.002 {
            let a = Double(i) / Double(n) * 2 * .pi, half = radius * 0.21 * min(Double(level).squareRoot(), 1)
            let mid = radius * 0.72, dx = sin(a), dy = -cos(a)
            spokes.move(to: CGPoint(x: middle.x + dx * (mid - half), y: middle.y + dy * (mid - half)))
            spokes.addLine(to: CGPoint(x: middle.x + dx * (mid + half), y: middle.y + dy * (mid + half)))
        }
        c.stroke(spokes, with: .color(picture.holding ? Palette.amber : Palette.amber.opacity(0.75)), style: .init(lineWidth: small ? 0.7 : 1.6, lineCap: .round))
        c.stroke(disc(radius), with: .color(picture.holding ? Palette.amber : .white.opacity(0.18)), lineWidth: picture.holding ? 2 : 1)

        c.fill(disc(radius * 0.42), with: .color(picture.holding ? Palette.amber : Palette.zone))
        let ink = picture.holding ? Palette.base : Palette.text
        let a = picture.turn * 2 * .pi, dot = CGPoint(x: middle.x + sin(a) * radius * 0.35, y: middle.y - cos(a) * radius * 0.35)
        c.fill(Path(ellipseIn: CGRect(x: dot.x - 2.5, y: dot.y - 2.5, width: 5, height: 5)), with: .color(ink))
        if small { return }
        label(c, picture.bpm.map { String(Int($0.rounded())) } ?? "–", CGPoint(x: middle.x, y: middle.y - 4), ink, 17)
        label(c, "BPM", CGPoint(x: middle.x, y: middle.y + 11), picture.holding ? ink : Palette.dim, 8)
        // The needle.
        var needle = Path()
        needle.move(to: CGPoint(x: middle.x, y: middle.y - radius * 0.93))
        needle.addLine(to: CGPoint(x: middle.x - 5, y: middle.y - radius - 6))
        needle.addLine(to: CGPoint(x: middle.x + 5, y: middle.y - radius - 6))
        needle.closeSubpath()
        c.fill(needle, with: .color(.white))
    }

    private func message(_ c: GraphicsContext, _ middle: CGPoint) {
        if let message = picture.message {
            let text = c.resolve(Text(message).font(.system(size: 13, weight: .semibold)).foregroundColor(Palette.base))
            let s = text.measure(in: CGSize(width: 300, height: 60))
            let box = CGRect(x: middle.x - s.width / 2 - 12, y: middle.y - s.height / 2 - 8, width: s.width + 24, height: s.height + 16)
            c.fill(Path(roundedRect: box, cornerRadius: 10), with: .color(Palette.amber))
            c.draw(text, at: middle)
        }
    }
}

/// The minimized deck: the record, and what the hands are doing in words.
struct MiniDeckView: View {
    let picture: DeckPicture
    static let size = CGSize(width: 208, height: 52)

    var status: String {
        if let message = picture.message { return message }
        if let loop = picture.loop { return "Loop " + ["1 beat", "½ beat", "¼ beat", "⅛ beat"][loop] }
        if picture.holding { return "Scratch" }
        for b in [DeckButton.brake, .reverse, .echo] where picture.buttons.contains(b) { return b.title }
        let zones = picture.touches.map { DeckGeometry.zone($0.x, $0.y) }
        if zones.contains(.volume), let v = picture.volume { return "Volume \(Int((v * 100).rounded()))%" }
        if abs(picture.filter) >= 0.01 { return (picture.filter < 0 ? "Bass " : "Treble ") + "\(Int((abs(picture.filter) * 100).rounded()))%" }
        return picture.bpm.map { "\(Int($0.rounded())) BPM" } ?? "Ready"
    }

    var body: some View {
        HStack(spacing: 10) {
            Canvas { c, size in DeckView.record(c, picture, CGPoint(x: size.width / 2, y: size.height / 2), 19, small: true) }
                .frame(width: 40, height: 40)
            Text(status).font(.system(size: picture.message == nil ? 14 : 11, weight: .semibold)).monospacedDigit()
                .foregroundColor(Palette.text).lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Palette.base, in: Capsule())
        .overlay(Capsule().strokeBorder(picture.locked ? Palette.amber : .white.opacity(0.12), lineWidth: picture.locked ? 2 : 1))
        .environment(\.colorScheme, .dark)
    }
}

struct DeckPanelView: View {
    @ObservedObject var model: DeckModel
    var body: some View {
        if model.minimized { MiniDeckView(picture: model.picture) } else { DeckView(picture: model.picture) }
    }
}
