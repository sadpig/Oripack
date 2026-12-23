import SwiftUI

/// Liquid Glass optical palette tokens from `branding/oripack/brand-spec.md`.
enum OripackColors {
    static let sapphire = Color(red: 0x25 / 255.0, green: 0x63 / 255.0, blue: 0xEB / 255.0)
    static let cyan = Color(red: 0x06 / 255.0, green: 0xB6 / 255.0, blue: 0xD4 / 255.0)
    static let indigo = Color(red: 0x37 / 255.0, green: 0x30 / 255.0, blue: 0xA3 / 255.0)
    static let silver = Color(red: 0xCB / 255.0, green: 0xD5 / 255.0, blue: 0xE1 / 255.0)
    static let slate900 = Color(red: 0x0F / 255.0, green: 0x17 / 255.0, blue: 0x2A / 255.0)
    static let slate50 = Color(red: 0xF8 / 255.0, green: 0xFA / 255.0, blue: 0xFC / 255.0)
    static let positiveLight = Color(red: 0x0F / 255.0, green: 0x76 / 255.0, blue: 0x6E / 255.0)
    static let positiveDark = Color(red: 0x2D / 255.0, green: 0xD4 / 255.0, blue: 0xBF / 255.0)

    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? slate900 : slate50
    }

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x14 / 255.0, green: 0x1E / 255.0, blue: 0x33 / 255.0)
            : Color.white
    }

    static func secondarySurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x0B / 255.0, green: 0x12 / 255.0, blue: 0x21 / 255.0)
            : Color(red: 0xF1 / 255.0, green: 0xF5 / 255.0, blue: 0xF9 / 255.0)
    }

    static func seam(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? silver.opacity(0.18) : silver
    }

    static func subtleSeam(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? silver.opacity(0.10) : Color(red: 0xE2 / 255.0, green: 0xE8 / 255.0, blue: 0xF0 / 255.0)
    }

    static func positive(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? positiveDark : positiveLight
    }

    static var opticalProgressGradient: LinearGradient {
        LinearGradient(colors: [sapphire, cyan], startPoint: .leading, endPoint: .trailing)
    }

    static var actionGradient: LinearGradient {
        LinearGradient(colors: [sapphire, indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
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
                ([(128, 28), (46, 76), (128, 128)], OripackColors.sapphire.opacity(0.90)),
                ([(128, 28), (210, 76), (128, 128)], OripackColors.cyan.opacity(0.90)),
                ([(44, 82), (44, 174), (102, 130)], Color(red: 0x1D / 255, green: 0x4E / 255, blue: 0xD8 / 255).opacity(0.92)),
                ([(212, 82), (212, 174), (154, 130)], OripackColors.indigo.opacity(0.94)),
                ([(46, 180), (124, 228), (104, 134)], Color(red: 0x4F / 255, green: 0x46 / 255, blue: 0xE5 / 255).opacity(0.90)),
                ([(210, 180), (132, 228), (152, 134)], Color(red: 0x08 / 255, green: 0x91 / 255, blue: 0xB2 / 255).opacity(0.90))
            ]

            for (coords, fill) in facets {
                let p = poly(coords)
                context.fill(p, with: .color(fill))
                context.stroke(p, with: .color(OripackColors.silver.opacity(0.45)), lineWidth: max(0.6, 1.4 * s))
            }

            var seam = Path()
            seam.move(to: pt(107, 121))
            seam.addLine(to: pt(128, 135))
            seam.addLine(to: pt(149, 121))
            context.stroke(
                seam,
                with: .color(Color.white.opacity(0.9)),
                style: StrokeStyle(lineWidth: max(1.2, 5.5 * s), lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: size, height: size)
    }
}
