import SwiftUI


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
            AppPalette(
                background: Color(nsColor: .windowBackgroundColor),
                surface: Color(nsColor: .controlBackgroundColor),
                elevated: Color(nsColor: .underPageBackgroundColor),
                divider: Color(nsColor: .separatorColor),
                primary: .primary,
                secondary: .secondary,
                accent: .accentColor,
                gpu: .accentColor,
                cpu: Color(nsColor: .systemBrown),
                own: Color(nsColor: .systemOrange),
                track: Color(nsColor: .quaternaryLabelColor),
                sceneChip: Color(nsColor: .windowBackgroundColor).opacity(0.82),
                sceneForeground: AppPalette.systemSceneForeground
            )
        case .graphite:
            AppPalette(
                background: Color(red: 0.082, green: 0.076, blue: 0.098),
                surface: Color(red: 0.118, green: 0.110, blue: 0.140),
                elevated: Color(red: 0.160, green: 0.150, blue: 0.188),
                divider: Color.white.opacity(0.12),
                primary: Color.white.opacity(0.94),
                secondary: Color.white.opacity(0.62),
                accent: Color(red: 0.31, green: 0.72, blue: 0.88),
                gpu: Color(red: 0.31, green: 0.72, blue: 0.88),
                cpu: Color(red: 0.77, green: 0.47, blue: 0.40),
                own: Color(red: 1, green: 0.73, blue: 0.24),
                track: Color.white.opacity(0.08),
                sceneChip: Color(red: 0.22, green: 0.18, blue: 0.32).opacity(0.72),
                sceneForeground: CalmCityStyle.paper.color
            )
        case .blueprint:
            AppPalette(
                background: Color(red: 0.055, green: 0.075, blue: 0.10),
                surface: Color(red: 0.075, green: 0.115, blue: 0.155),
                elevated: Color(red: 0.09, green: 0.145, blue: 0.18),
                divider: Color(red: 0.25, green: 0.48, blue: 0.52),
                primary: Color(red: 0.91, green: 0.97, blue: 0.96),
                secondary: Color(red: 0.62, green: 0.76, blue: 0.77),
                accent: Color(red: 0.30, green: 0.78, blue: 0.82),
                gpu: Color(red: 0.30, green: 0.78, blue: 0.82),
                cpu: Color(red: 0.86, green: 0.58, blue: 0.48),
                own: Color(red: 0.98, green: 0.80, blue: 0.36),
                track: Color(red: 0.25, green: 0.48, blue: 0.52).opacity(0.35),
                sceneChip: Color(red: 0.055, green: 0.075, blue: 0.10).opacity(0.72),
                sceneForeground: CalmCityStyle.paper.color
            )
        case .terminal:
            AppPalette(
                background: Color(red: 0.035, green: 0.045, blue: 0.035),
                surface: Color(red: 0.055, green: 0.075, blue: 0.055),
                elevated: Color(red: 0.08, green: 0.105, blue: 0.075),
                divider: Color(red: 0.22, green: 0.35, blue: 0.20),
                primary: Color(red: 0.86, green: 0.98, blue: 0.82),
                secondary: Color(red: 0.55, green: 0.70, blue: 0.51),
                accent: Color(red: 0.52, green: 0.82, blue: 0.44),
                gpu: Color(red: 0.52, green: 0.82, blue: 0.44),
                cpu: Color(red: 0.86, green: 0.68, blue: 0.38),
                own: Color(red: 0.98, green: 0.78, blue: 0.30),
                track: Color(red: 0.22, green: 0.35, blue: 0.20).opacity(0.45),
                sceneChip: Color(red: 0.035, green: 0.045, blue: 0.035).opacity(0.78),
                sceneForeground: CalmCityStyle.paper.color
            )
        }
    }
}

struct AppPalette {
    let background: Color
    let surface: Color
    let elevated: Color
    let divider: Color
    let primary: Color
    let secondary: Color
    let accent: Color
    let gpu: Color
    let cpu: Color
    let own: Color
    let track: Color
    let sceneChip: Color
    let sceneForeground: Color

    fileprivate static let systemSceneForeground = Color(nsColor: NSColor(name: nil) { appearance in
        let tone = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? CalmCityStyle.paper : CalmCityStyle.ink
        return NSColor(srgbRed: CGFloat(tone.r) / 255, green: CGFloat(tone.g) / 255,
                       blue: CGFloat(tone.b) / 255, alpha: 1)
    })

    func statusFill(_ status: NodeStatus) -> Color { self.status(status).opacity(0.18) }

    func status(_ status: NodeStatus) -> Color {
        switch status {
        case .idle: Color(red: 0.25, green: 0.78, blue: 0.48)
        case .partial: Color(red: 0.96, green: 0.68, blue: 0.20)
        case .busy: Color(red: 0.94, green: 0.34, blue: 0.32)
        case .drain: Color(red: 0.48, green: 0.50, blue: 0.56)
        case .unknown: Color(red: 0.64, green: 0.64, blue: 0.66)
        }
    }
}
