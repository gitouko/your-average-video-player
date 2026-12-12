import SwiftUI

/// Live spectrum of what you hear (log frequency) and an 88-key keyboard lit by the energy
/// around each note, with the strongest note named.
struct SpectrumPanel: View {
    @Environment(PlayerController.self) private var controller
    @State private var analyser = SpectrumAnalyser()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: controller.loadState != .ready)) { _ in
            let frame = analyser.update(controller.core)
            VStack(spacing: 4) {
                HStack {
                    ControlLabel("Spectrum")
                    Spacer()
                    Text(frame.strongest.map { "\(SpectrumAnalyser.noteName($0.key)) · \(Int($0.db)) dB" } ?? "–")
                        .font(Theme.smallReadout)
                        .foregroundStyle(Theme.secondaryInk)
                }
                Canvas { context, size in
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height))
                    for (i, db) in frame.bins.enumerated() {
                        let x = size.width * CGFloat(i) / CGFloat(max(1, frame.bins.count - 1))
                        let y = size.height * CGFloat(1 - SpectrumAnalyser.level(db))
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.closeSubpath()
                    context.fill(path, with: .color(Theme.signal.opacity(0.35)))
                    context.stroke(path, with: .color(Theme.signal), lineWidth: 1)
                }
                .frame(height: 56)
                Keyboard(levels: frame.keys.map(SpectrumAnalyser.level))
                    .frame(height: 30)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Spectrum")
        .accessibilityValue(analyser.lastStrongest.map { "Strongest note \(SpectrumAnalyser.noteName($0))" } ?? "Silent")
    }
}

final class SpectrumAnalyser {
    struct Frame {
        var bins: [Float]
        var keys: [Float]
        var strongest: (key: Int, db: Float)?
    }

    private var bins = [Float](repeating: -120, count: 160)
    private var keys = [Float](repeating: -120, count: 88)
    private(set) var lastStrongest: Int?

    func update(_ core: CorePlayer) -> Frame {
        core.spectrum(bins: &bins, minHz: 30, maxHz: 16000, keys: &keys)
        var strongest: (Int, Float)?
        if let i = keys.indices.max(by: { keys[$0] < keys[$1] }), keys[i] > -50 { strongest = (i, keys[i]) }
        lastStrongest = strongest?.0
        return Frame(bins: bins, keys: keys, strongest: strongest.map { (key: $0.0, db: $0.1) })
    }

    /// dB (-70...-6) to 0...1.
    static func level(_ db: Float) -> Double { Double(((db + 70) / 64).clamped(to: 0...1)) }

    static func noteName(_ key: Int) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        let midi = key + 21
        return names[midi % 12] + String(midi / 12 - 1)
    }
}

/// 88 keys, A0 to C8. Brightness follows the level of each key's frequency band.
struct Keyboard: View {
    let levels: [Double]

    var body: some View {
        Canvas { context, size in
            let whites = (0..<88).filter { !Keyboard.isBlack($0) }
            let w = size.width / CGFloat(whites.count)
            var x: CGFloat = 0
            var whiteX: [Int: CGFloat] = [:]
            for k in whites {
                whiteX[k] = x
                let r = CGRect(x: x, y: 0, width: w - 0.5, height: size.height)
                context.fill(Path(r), with: .color(Color.white.opacity(0.9)))
                context.fill(Path(r), with: .color(Theme.signal.opacity(level(k))))
                x += w
            }
            for k in 0..<88 where Keyboard.isBlack(k) {
                guard let left = whiteX[k - 1] else { continue }
                let r = CGRect(x: left + w * 0.65, y: 0, width: w * 0.7, height: size.height * 0.6)
                context.fill(Path(r), with: .color(Color.black))
                context.fill(Path(r), with: .color(Theme.signal.opacity(level(k))))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func level(_ k: Int) -> Double { k < levels.count ? levels[k] : 0 }

    static func isBlack(_ key: Int) -> Bool { [1, 4, 6, 9, 11].contains(key % 12) } // A0 = 0
}
