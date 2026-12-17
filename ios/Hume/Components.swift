import SwiftUI

enum Theme {
    static let bg = Color(hex: 0x070B14)
    static let card = Color(hex: 0x101A2A)
    static let card2 = Color(hex: 0x0C1420)
    static let line = Color(hex: 0x22314A)
    static let text = Color(hex: 0xEAF2FF)
    static let mute = Color(hex: 0x8FA3BF)
    static let cyan = Color(hex: 0x4DE1FF)
    static let amber = Color(hex: 0xFFB84D)
    static let pink = Color(hex: 0xFF6B9D)
    static let green = Color(hex: 0x5FE3A1)
    static let bad = Color(hex: 0xFF6B6B)

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced).monospacedDigit()
    }

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: opacity)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(colors: [Theme.card, Theme.card2], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.line.opacity(0.8))
            )
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(Theme.ui(11, .semibold)).foregroundStyle(color)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(color.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.35)))
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    let subtitle: String?
    let accent: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Theme.ui(11, .semibold)).foregroundStyle(Theme.mute)
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(Theme.text)
            if let subtitle {
                Text(subtitle).font(Theme.ui(10)).foregroundStyle(Theme.mute)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Theme.line.opacity(0.6)))
        .overlay(alignment: .topTrailing) { Circle().fill(accent).frame(width: 5, height: 5).padding(10) }
    }
}

struct PrimaryButton: View {
    let title: String
    var color: Color = Theme.cyan
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.ui(13, .semibold))
                .foregroundStyle(Theme.bg)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(colors: [color.opacity(0.95), color.opacity(0.75)], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }
}

struct SecondaryButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.ui(13, .medium))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
        }
        .buttonStyle(.plain)
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let subtitle: String?
    let accent: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.ui(10, .semibold)).foregroundStyle(Theme.mute)
            Text(value).font(.system(size: 19, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(Theme.text)
                .lineLimit(1)
            if let subtitle {
                Text(subtitle).font(Theme.ui(9)).foregroundStyle(Theme.mute)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(alignment: .topTrailing) { Circle().fill(accent).frame(width: 4, height: 4).padding(8) }
    }
}

struct SparkLine: View {
    let values: [Double]
    let color: Color
    var height: CGFloat = 70
    var body: some View {
        Canvas { context, size in
            let clean = values.filter { $0 > 0 }
            guard clean.count > 1, let minValue = clean.min(), let maxValue = clean.max(), maxValue > minValue else {
                // flat baseline
                let y = size.height / 2
                context.stroke(Path { p in p.move(to: CGPoint(x: 0, y: y)) },
                               with: .color(color.opacity(0.5)), lineWidth: 2)
                return
            }
            let stepX = size.width / CGFloat(Swift.max(clean.count - 1, 1))
            let path = Path { p in
                for (index, value) in clean.enumerated() {
                    let x = CGFloat(index) * stepX
                    let y = size.height - ((value - minValue) / (maxValue - minValue)) * (size.height - 8) - 4
                    if index == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        }
        .frame(height: height)
        .opacity(0.95)
    }
}

struct Hypnogram: View {
    let stages: [UInt8]
    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(stages.enumerated()), id: \.offset) { _, code in
                RoundedRectangle(cornerRadius: 1)
                    .fill(color(for: code))
                    .frame(width: max(2, 900 / CGFloat(max(stages.count, 1))), height: 28)
            }
        }
        .frame(height: 28, alignment: .center)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    func color(for code: UInt8) -> Color {
        switch code {
        case 1: return Theme.pink
        case 2: return Theme.cyan
        case 3: return Theme.amber
        case 5: return Color.white.opacity(0.18)
        default: return Color.white.opacity(0.08)
        }
    }
}

func intText(_ value: Int?) -> String { value.map(String.init) ?? "—" }
func doubleText(_ value: Double?, digits: Int = 0) -> String {
    guard let value else { return "—" }
    return String(format: "%.\(digits)f", value)
}

struct EmptyState: View {
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(Theme.ui(16, .semibold)).foregroundStyle(Theme.text)
            Text(message).font(Theme.ui(12)).foregroundStyle(Theme.mute).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }
}
