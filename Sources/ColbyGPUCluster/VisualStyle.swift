import SwiftUI

/// The app's visual identity is an atlas plate: warm paper or ink grounds,
/// hairline rules instead of boxes, a serif display face for names and
/// figures, and pigments shared with the diorama (tile indigo for GPU,
/// brick for CPU, lantern amber reserved for the viewer's own work).
enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case graphite
    case blueprint
    case terminal

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var palette: AppPalette {
        switch self {
        case .system:
            // Washi by day, sumi by night; follows the window appearance.
            AppPalette(
                background: .adaptive(light: 0xF4EFE4, dark: 0x1D1C1B),
                surface: .adaptive(light: 0xFAF7EF, dark: 0x262523),
                elevated: .adaptive(light: 0xEAE3D3, dark: 0x31302D),
                divider: .adaptive(light: 0x23222B, dark: 0xEFEADF, lightAlpha: 0.13, darkAlpha: 0.11),
                primary: .adaptive(light: 0x23222B, dark: 0xEFEADF),
                secondary: .adaptive(light: 0x6A665D, dark: 0xA8A398),
                tertiary: .adaptive(light: 0x9A958A, dark: 0x77736B),
                accent: .adaptive(light: 0xA9650B, dark: 0xE9B44C),
                gpu: .adaptive(light: 0x3F5878, dark: 0x8FA6C4),
                cpu: .adaptive(light: 0xA8614A, dark: 0xC98A72),
                own: .adaptive(light: 0xA9650B, dark: 0xE9B44C),
                track: .adaptive(light: 0x23222B, dark: 0xEFEADF, lightAlpha: 0.10, darkAlpha: 0.10),
                sceneChip: .adaptive(light: 0xFAF7EF, dark: 0x262523, lightAlpha: 0.94, darkAlpha: 0.94),
                sceneForeground: .adaptive(light: 0x23222B, dark: 0xEFEADF),
                statusTones: StatusTones(
                    idle: .adaptive(light: 0x3F7560, dark: 0x74AD94),
                    partial: .adaptive(light: 0xB07C17, dark: 0xD9A441),
                    busy: .adaptive(light: 0xBF4A32, dark: 0xD8705A),
                    drain: .adaptive(light: 0x776F96, dark: 0x9C95B8),
                    unknown: .adaptive(light: 0x8E897E, dark: 0x8A867E)
                )
            )
        case .graphite:
            // Warm charcoal: soot and paper, never blue-grey slate.
            AppPalette(
                background: Color(hex: 0x1D1C1B),
                surface: Color(hex: 0x262523),
                elevated: Color(hex: 0x31302D),
                divider: Color(hex: 0xEFEADF, alpha: 0.11),
                primary: Color(hex: 0xEFEADF),
                secondary: Color(hex: 0xA8A398),
                tertiary: Color(hex: 0x77736B),
                accent: Color(hex: 0xE9B44C),
                gpu: Color(hex: 0x8FA6C4),
                cpu: Color(hex: 0xC98A72),
                own: Color(hex: 0xE9B44C),
                track: Color(hex: 0xEFEADF, alpha: 0.10),
                sceneChip: Color(hex: 0x262523, alpha: 0.94),
                sceneForeground: Color(hex: 0xEFEADF),
                statusTones: .onDark
            )
        case .blueprint:
            // Cyanotype: Prussian ground, chalk-white line, one gold mark.
            AppPalette(
                background: Color(hex: 0x14263F),
                surface: Color(hex: 0x1A2F4C),
                elevated: Color(hex: 0x223A5A),
                divider: Color(hex: 0xDCE8F2, alpha: 0.16),
                primary: Color(hex: 0xE8EFF5),
                secondary: Color(hex: 0x9DB2C7),
                tertiary: Color(hex: 0x6F87A0),
                accent: Color(hex: 0xF2C879),
                gpu: Color(hex: 0xBFD4E8),
                cpu: Color(hex: 0xE0A990),
                own: Color(hex: 0xF2C879),
                track: Color(hex: 0xDCE8F2, alpha: 0.12),
                sceneChip: Color(hex: 0x1A2F4C, alpha: 0.94),
                sceneForeground: Color(hex: 0xE8EFF5),
                statusTones: StatusTones(
                    idle: Color(hex: 0x86C5B0),
                    partial: Color(hex: 0xE3BE6A),
                    busy: Color(hex: 0xE58F78),
                    drain: Color(hex: 0xA9A6CF),
                    unknown: Color(hex: 0x8296AB)
                )
            )
        case .terminal:
            // Phosphor: soft green type on warm black, set in monospace.
            AppPalette(
                background: Color(hex: 0x0F130F),
                surface: Color(hex: 0x151A14),
                elevated: Color(hex: 0x1D241B),
                divider: Color(hex: 0xC9E3B8, alpha: 0.14),
                primary: Color(hex: 0xD3E8C4),
                secondary: Color(hex: 0x8FA583),
                tertiary: Color(hex: 0x62755A),
                accent: Color(hex: 0xE8B04A),
                gpu: Color(hex: 0xA9D18E),
                cpu: Color(hex: 0x7FB5A6),
                own: Color(hex: 0xE8B04A),
                track: Color(hex: 0xC9E3B8, alpha: 0.12),
                sceneChip: Color(hex: 0x151A14, alpha: 0.94),
                sceneForeground: Color(hex: 0xD3E8C4),
                statusTones: StatusTones(
                    idle: Color(hex: 0x8CCB7A),
                    partial: Color(hex: 0xD9B352),
                    busy: Color(hex: 0xE0785C),
                    drain: Color(hex: 0x8E9A8A),
                    unknown: Color(hex: 0x6F7C69)
                ),
                displayDesign: .monospaced,
                textDesign: .monospaced
            )
        }
    }
}

/// Node-state pigments. They are the diorama's own status inks, tuned per
/// ground so a plot on the map and its row in a list share one color.
struct StatusTones {
    let idle: Color
    let partial: Color
    let busy: Color
    let drain: Color
    let unknown: Color

    static let onDark = StatusTones(
        idle: Color(hex: 0x74AD94),
        partial: Color(hex: 0xD9A441),
        busy: Color(hex: 0xD8705A),
        drain: Color(hex: 0x9C95B8),
        unknown: Color(hex: 0x8A867E)
    )
}

struct AppPalette {
    let background: Color
    let surface: Color
    let elevated: Color
    let divider: Color
    let primary: Color
    let secondary: Color
    /// Faintest readable text: micro-labels, units, separators.
    let tertiary: Color
    /// The single interactive/selection accent. Equal to `own` by design.
    let accent: Color
    /// Data hue for GPU capacity (the towers' roof-tile indigo).
    let gpu: Color
    /// Data hue for CPU capacity (the Works Quarter's brick).
    let cpu: Color
    /// Lantern amber, reserved for the viewer's own jobs.
    let own: Color
    let track: Color
    let sceneChip: Color
    let sceneForeground: Color
    let statusTones: StatusTones
    var displayDesign: Font.Design = .serif
    var textDesign: Font.Design = .default

    /// Display face for the masthead, node names and headline figures.
    func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: displayDesign).monospacedDigit()
    }

    /// Text face; numerals are always tabular so columns hold still.
    func text(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: textDesign).monospacedDigit()
    }

    func statusFill(_ status: NodeStatus) -> Color { self.status(status).opacity(0.16) }

    func status(_ status: NodeStatus) -> Color {
        switch status {
        case .idle: statusTones.idle
        case .partial: statusTones.partial
        case .busy: statusTones.busy
        case .drain: statusTones.drain
        case .unknown: statusTones.unknown
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }

    /// Resolves against the hosting window's appearance, so the System
    /// theme follows light and dark without a second palette.
    static func adaptive(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: isDark ? darkAlpha : lightAlpha
            )
        })
    }
}

// MARK: - Shared marks

/// Quiet uppercase caption. Use only where a section genuinely needs a name.
struct MicroLabel: View {
    let text: String
    let palette: AppPalette
    var color: Color?

    init(_ text: String, palette: AppPalette, color: Color? = nil) {
        self.text = text
        self.palette = palette
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(palette.text(9.5, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(color ?? palette.tertiary)
            .lineLimit(1)
    }
}

/// One-pixel rule. Structure comes from rules and space, not boxes.
struct Hairline: View {
    let palette: AppPalette
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(palette.divider)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .accessibilityHidden(true)
    }
}

/// Slim square-ended utilization bar; an optional leading segment marks the
/// viewer's own share in the reserved accent.
struct MeterBar: View {
    let fraction: Double
    let tint: Color
    let track: Color
    var ownFraction: Double = 0
    var ownTint: Color = .clear
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(max(fraction, 0), 1)
            let own = min(max(ownFraction, 0), clamped)
            ZStack(alignment: .leading) {
                Rectangle().fill(track)
                Rectangle().fill(tint).frame(width: proxy.size.width * clamped)
                if own > 0 {
                    Rectangle().fill(ownTint).frame(width: proxy.size.width * own)
                }
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Small square status mark; echoes a plot on the map.
struct PlotMark: View {
    let color: Color
    var size: CGFloat = 6
    var hollow = false

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(hollow ? Color.clear : color)
            .overlay {
                if hollow {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous).strokeBorder(color, lineWidth: 1.2)
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
