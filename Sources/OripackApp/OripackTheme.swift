import SwiftUI

/// Architectural macOS utility palette tokens for Oripack v2.0.
/// Porcelain / aluminum Light mode, deep ink-slate Dark mode, single deliberate cobalt-indigo accent.
enum OripackColors {
    // Primary cobalt-indigo accent
    static let accentLight = Color(red: 0x2B / 255.0, green: 0x59 / 255.0, blue: 0xFF / 255.0)
    static let accentDark = Color(red: 0x52 / 255.0, green: 0x7B / 255.0, blue: 0xFF / 255.0)
    static let accentSoftLight = Color(red: 0x5B / 255.0, green: 0x82 / 255.0, blue: 0xFF / 255.0)
    static let accentSoftDark = Color(red: 0x7E / 255.0, green: 0xA0 / 255.0, blue: 0xFF / 255.0)

    // Backwards-compatible aliases
    static let sapphire = accentLight
    static let cyan = Color(red: 0x3B / 255.0, green: 0x82 / 255.0, blue: 0xF6 / 255.0)
    static let indigo = Color(red: 0x1E / 255.0, green: 0x47 / 255.0, blue: 0xE0 / 255.0)
    static let silver = Color(red: 0xD6 / 255.0, green: 0xDC / 255.0, blue: 0xE5 / 255.0)

    // Semantic status colors (used strictly for verify pass/fail & archive bomb risk)
    static let positiveLight = Color(red: 0x0E / 255.0, green: 0x74 / 255.0, blue: 0x52 / 255.0)
    static let positiveDark = Color(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0)
    static let warningLight = Color(red: 0xB4 / 255.0, green: 0x53 / 255.0, blue: 0x09 / 255.0)
    static let warningDark = Color(red: 0xFB / 255.0, green: 0xBF / 255.0, blue: 0x24 / 255.0)
    static let dangerLight = Color(red: 0xB9 / 255.0, green: 0x1C / 255.0, blue: 0x1C / 255.0)
    static let dangerDark = Color(red: 0xF8 / 255.0, green: 0x71 / 255.0, blue: 0x71 / 255.0)

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? accentDark : accentLight
    }

    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x0D / 255.0, green: 0x11 / 255.0, blue: 0x17 / 255.0)
            : Color(red: 0xF6 / 255.0, green: 0xF7 / 255.0, blue: 0xF9 / 255.0)
    }

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x13 / 255.0, green: 0x19 / 255.0, blue: 0x24 / 255.0)
            : Color.white
    }

    static func secondarySurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x0B / 255.0, green: 0x0F / 255.0, blue: 0x15 / 255.0)
            : Color(red: 0xEE / 255.0, green: 0xF1 / 255.0, blue: 0xF5 / 255.0)
    }

    static func seam(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xCB / 255.0, green: 0xD5 / 255.0, blue: 0xE1 / 255.0).opacity(0.16)
            : Color(red: 0xD6 / 255.0, green: 0xDC / 255.0, blue: 0xE5 / 255.0)
    }

    static func subtleSeam(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0xCB / 255.0, green: 0xD5 / 255.0, blue: 0xE1 / 255.0).opacity(0.09)
            : Color(red: 0xE5 / 255.0, green: 0xEA / 255.0, blue: 0xF0 / 255.0)
    }

    static func positive(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? positiveDark : positiveLight
    }

    static func warning(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? warningDark : warningLight
    }

    static func danger(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? dangerDark : dangerLight
    }

    static func progressGradient(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: scheme == .dark ? [accentDark, accentSoftDark] : [accentLight, accentSoftLight],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static var opticalProgressGradient: LinearGradient {
        LinearGradient(colors: [accentLight, accentSoftLight], startPoint: .leading, endPoint: .trailing)
    }

    static var actionGradient: LinearGradient {
        LinearGradient(colors: [accentLight, indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Consistent formatting helpers using tabular numbers.
enum OripackFormat {
    static func bytes(_ count: Int64) -> String {
        if count <= 0 { return "0 B" }
        let d = Double(count)
        if d < 1024 { return "\(count) B" }
        if d < 1024 * 1024 { return String(format: "%.1f KB", d / 1024.0) }
        if d < 1024 * 1024 * 1024 { return String(format: "%.1f MB", d / (1024.0 * 1024.0)) }
        return String(format: "%.2f GB", d / (1024.0 * 1024.0 * 1024.0))
    }

    static func bytes(_ count: UInt64) -> String {
        bytes(Int64(min(count, UInt64(Int64.max))))
    }

    static func bytes(_ count: Int) -> String {
        bytes(Int64(count))
    }

    static func speed(_ mbps: Double) -> String {
        if mbps <= 0 { return "0 MB/s" }
        if mbps >= 1000 {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            let num = formatter.string(from: NSNumber(value: Int(mbps.rounded()))) ?? "\(Int(mbps.rounded()))"
            return "\(num) MB/s"
        }
        return String(format: "%.1f MB/s", mbps)
    }

    static func duration(_ seconds: Double) -> String {
        if seconds < 0.001 {
            return String(format: "%.2f ms", seconds * 1000.0)
        }
        if seconds < 1.0 {
            return String(format: "%.1f ms", seconds * 1000.0)
        }
        return String(format: "%.2f s", seconds)
    }
}

/// Clean hexagonal origami mark drawn directly in SwiftUI matching `branding/oripack/oripack-mark.svg`.
struct OripackMarkView: View {
    var size: CGFloat = 28

    var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 256.0
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * s, y: y * s)
            }
            func poly(_ points: [(CGFloat, CGFloat)]) -> Path {
                var p = Path()
                guard let first = points.first else { return p }
                p.move(to: pt(first.0, first.1))
                for item in points.dropFirst() {
                    p.addLine(to: pt(item.0, item.1))
                }
                p.closeSubpath()
                return p
            }

            let facets: [([(CGFloat, CGFloat)], Color)] = [
                ([(128, 28), (46, 76), (128, 128)], Color(red: 0x2B / 255, green: 0x59 / 255, blue: 0xFF / 255).opacity(0.92)),
                ([(128, 28), (210, 76), (128, 128)], Color(red: 0x5B / 255, green: 0x82 / 255, blue: 0xFF / 255).opacity(0.90)),
                ([(44, 82), (44, 174), (102, 130)], Color(red: 0x1E / 255, green: 0x47 / 255, blue: 0xE0 / 255).opacity(0.94)),
                ([(212, 82), (212, 174), (154, 130)], Color(red: 0x27 / 255, green: 0x39 / 255, blue: 0x9E / 255).opacity(0.94)),
                ([(46, 180), (124, 228), (104, 134)], Color(red: 0x3B / 255, green: 0x66 / 255, blue: 0xF5 / 255).opacity(0.90)),
                ([(210, 180), (132, 228), (152, 134)], Color(red: 0x43 / 255, green: 0x5D / 255, blue: 0xC8 / 255).opacity(0.90))
            ]

            for (coords, fill) in facets {
                let p = poly(coords)
                context.fill(p, with: .color(fill))
                context.stroke(p, with: .color(Color.white.opacity(0.28)), lineWidth: max(0.6, 1.4 * s))
            }

            var seam = Path()
            seam.move(to: pt(107, 121))
            seam.addLine(to: pt(128, 135))
            seam.addLine(to: pt(149, 121))
            context.stroke(
                seam,
                with: .color(Color.white.opacity(0.92)),
                style: StrokeStyle(lineWidth: max(1.2, 5.5 * s), lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: size, height: size)
    }
}
