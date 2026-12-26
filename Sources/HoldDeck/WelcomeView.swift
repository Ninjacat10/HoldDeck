import AppKit
import HoldDeckCore
import SwiftUI

final class WelcomeModel: ObservableObject {
    @Published var permission = AudioPermission.status
    @Published var key = Prefs.holdKey

    func refresh() {
        let status = AudioPermission.status
        if status != permission { permission = status }
        if key != Prefs.holdKey { key = Prefs.holdKey }
    }

    func allow() {
        if permission == .denied {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        } else {
            AudioPermission.ask { [weak self] _ in self?.refresh() }
        }
    }
}

struct WelcomeView: View {
    @ObservedObject var model: WelcomeModel

    static let sample: DeckPicture = {
        var p = DeckPicture()
        p.volume = 0.65; p.filter = -0.35; p.bpm = 124; p.turn = 0.12
        p.groove = (0..<150).map { i in
            let beat = Double(i % 40) / 40
            return Float(0.75 * exp(-beat * 7) + 0.22 * exp(-abs(beat - 0.5) * 16) + 0.04)
        }
        return p
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Hold \(model.key.title) and your trackpad is a DJ deck").font(.title2.bold())
                Text("Let go and it is a trackpad again. Tap \(model.key.title) twice to keep the deck on, once more to leave.")
                    .foregroundStyle(.secondary)
            }
            DeckView(picture: Self.sample).frame(maxWidth: .infinity)
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 9) {
                row("Record", "Rest a finger to pause, circle to scratch through the song, flick back for a backspin. It plays on from where you let go.")
                row("Loops", "Hold along the bottom to repeat the last beat, or a part of it. Slide to change length.")
                row("Filter", "Left edge. Down leaves the bass, up leaves the treble. Tap twice to reset.")
                row("Volume", "Right edge.")
                row("Echo, Brake, Reverse", "Work while you hold them. The top left buttons skip and pause.")
            }
            Divider()
            HStack(spacing: 12) {
                switch model.permission {
                case .allowed:
                    Label("Effects are on. Play something and try it.", systemImage: "checkmark.circle.fill")
                case .notAsked, .denied:
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Effects need System Audio Recording").fontWeight(.medium)
                        Text(model.permission == .denied
                            ? "It is turned off. Turn on HoldDeck under System Audio Recording, then open HoldDeck again."
                            : "HoldDeck bends the sound as it plays. Nothing is saved or sent.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.permission == .denied ? "Open System Settings" : "Allow Effects") { model.allow() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(28)
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ name: String, _ text: String) -> some View {
        GridRow {
            Text(name).fontWeight(.medium)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
