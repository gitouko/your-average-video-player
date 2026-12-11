import SwiftUI
import UIKit

/// Visual language: a pocket tape machine. Graphite (or warm paper) surfaces, one amber signal
/// colour for anything that is actively changing the sound, and distinct state colours for
/// freeze, reverse and recording so the transport state reads at a glance.
enum Theme {
    static let background = dynamic(light: 0xF3F1EC, dark: 0x0F1012)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x1A1C1F)
    static let raised = dynamic(light: 0xE8E5DE, dark: 0x25282C)
    static let ink = dynamic(light: 0x1B1B1D, dark: 0xECE8E1)
    static let secondaryInk = dynamic(light: 0x6B6E74, dark: 0x8D9198)
    static let hairline = dynamic(light: 0xD4D0C8, dark: 0x2E3136)

    static let signal = Color(uiColor: signalUI)           // active manipulation, accent
    static let freeze = Color(uiColor: freezeUI)
    static let reverse = Color(uiColor: reverseUI)
    static let record = Color(uiColor: recordUI)
    static let marker = Color(uiColor: markerUI)

    static let signalUI = UIColor(hex: 0xFF9F1C)
    static let freezeUI = UIColor(hex: 0x7DD3FC)
    static let reverseUI = UIColor(hex: 0xF472B6)
    static let recordUI = UIColor(hex: 0xFF453A)
    static let markerUI = UIColor(hex: 0xFACC15)
    static let waveformUI = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x9AA3AD) : UIColor(hex: 0x5E6670) }
    static let playedWaveformUI = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0xE6E1D8) : UIColor(hex: 0x24262A) }
    static let surfaceUI = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x1A1C1F) : UIColor(hex: 0xFFFFFF) }
    static let hairlineUI = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x2E3136) : UIColor(hex: 0xD4D0C8) }
    static let inkUI = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0xECE8E1) : UIColor(hex: 0x1B1B1D) }

    static let readout = Font.system(.title3, design: .monospaced).weight(.semibold)
    static let smallReadout = Font.system(.footnote, design: .monospaced)
    static let label = Font.system(.caption2).weight(.semibold)

    static let corner: CGFloat = 8
    static let minimumTouch: CGFloat = 44

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Small uppercase label used above readouts and in control groups.
struct ControlLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(Theme.label)
            .tracking(0.8)
            .foregroundStyle(Theme.secondaryInk)
    }
}
