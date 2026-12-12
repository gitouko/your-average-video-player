import Foundation

enum Format {
    /// Spacing of time-ruler ticks so that about eight fit in `span` seconds.
    static func tickStep(for span: Double) -> Double {
        for step in [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1200] where span / step <= 8 { return step }
        return 1800
    }

    /// 1:02:03.4 / 2:03.4 / 0:03.4
    static func time(_ seconds: Double, tenths: Bool = true) -> String {
        guard seconds.isFinite else { return "--:--" }
        let negative = seconds < 0
        var t = abs(seconds)
        if !tenths { t = t.rounded(.down) }
        let totalTenths = Int((t * 10).rounded(.down))
        let h = totalTenths / 36000, m = (totalTenths / 600) % 60, s = (totalTenths / 10) % 60, d = totalTenths % 10
        var out = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        if tenths { out += ".\(d)" }
        return negative ? "-" + out : out
    }

    /// "1.00×", "-0.25×", "0×"
    static func speed(_ speed: Double) -> String {
        if speed == 0 { return "0×" }
        return String(format: "%.2f×", speed)
    }

    /// "+7 st", "-3.25 st", "0 st"; whole semitones without decimals, otherwise cents precision.
    static func semitones(_ st: Double) -> String {
        let cents = (st * 100).rounded()
        if cents == 0 { return "0 st" }
        let value = cents / 100
        let sign = value > 0 ? "+" : ""
        if value == value.rounded() { return "\(sign)\(Int(value)) st" }
        return sign + String(format: "%.2f st", value)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
