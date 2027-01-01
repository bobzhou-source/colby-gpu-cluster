import SwiftUI

/// Palette is scoped to the box. A host may select an appearance or supply adaptive colours.
public struct GodTheme: Sendable {
    public let surface, raised, hover, ground, edge, light, line, ink, soft, dim: Color
    public let brass, brassHi, brassLo, onInk, good, warn, bad, bevel: Color
    public static let walnut = GodTheme { dark, _ in Color(rgb: dark) }
    public static let parchment = GodTheme { _, light in Color(rgb: light) }
    public init(_ colour: (UInt32, UInt32) -> Color) {
        surface = colour(0x2A211C, 0xEBDDBF); raised = colour(0x3B2E26, 0xDCC9A3)
        hover = colour(0x4A3A30, 0xD2BC91); ground = colour(0x1D1613, 0xF6EDD8)
        edge = colour(0x120D0B, 0x4A3526); light = colour(0x5E4838, 0xFFF7E3)
        line = colour(0x4A3A2F, 0xBFA77F); ink = colour(0xF4E8D0, 0x33241A)
        soft = colour(0xC0AD92, 0x6A5440); dim = colour(0x8A7864, 0x94805F)
        brass = colour(0xD9A441, 0xC98A22); brassHi = colour(0xF6D27A, 0xF0BE55)
        brassLo = colour(0x8F6427, 0x7D5217); onInk = Color(rgb: 0x2A1C0E)
        good = colour(0x7FB449, 0x3D7020); warn = colour(0xE0913A, 0x94500F)
        bad = colour(0xE0655A, 0xA5332A); bevel = colour(0x1D1613, 0xBFA77F)
    }
}
extension EnvironmentValues { @Entry var god = GodTheme.walnut }
extension Font {
    static let buttonName = Font.system(size: 11), small = Font.system(size: 12).monospacedDigit()
    static let plain = Font.system(size: 13).monospacedDigit(), head = Font.system(size: 15, weight: .semibold)
}

/// Two-point dots. No smoothing or scaling; fall back as a whole for names in another alphabet.
struct PixelTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    private static let alphabet: [Character: [UInt8]] = [
        "A": [0x7E, 0x11, 0x11, 0x11, 0x7E], "B": [0x7F, 0x49, 0x49, 0x49, 0x36], "C": [0x3E, 0x41, 0x41, 0x41, 0x22],
        "D": [0x7F, 0x41, 0x41, 0x22, 0x1C], "E": [0x7F, 0x49, 0x49, 0x49, 0x41], "F": [0x7F, 0x09, 0x09, 0x01, 0x01],
        "G": [0x3E, 0x41, 0x41, 0x51, 0x32], "H": [0x7F, 0x08, 0x08, 0x08, 0x7F], "I": [0x41, 0x7F, 0x41],
        "J": [0x20, 0x40, 0x41, 0x3F, 0x01], "K": [0x7F, 0x08, 0x14, 0x22, 0x41], "L": [0x7F, 0x40, 0x40, 0x40, 0x40],
        "M": [0x7F, 0x02, 0x04, 0x02, 0x7F], "N": [0x7F, 0x04, 0x08, 0x10, 0x7F], "O": [0x3E, 0x41, 0x41, 0x41, 0x3E],
        "P": [0x7F, 0x09, 0x09, 0x09, 0x06], "Q": [0x3E, 0x41, 0x51, 0x21, 0x5E], "R": [0x7F, 0x09, 0x19, 0x29, 0x46],
        "S": [0x46, 0x49, 0x49, 0x49, 0x31], "T": [0x01, 0x01, 0x7F, 0x01, 0x01], "U": [0x3F, 0x40, 0x40, 0x40, 0x3F],
        "V": [0x1F, 0x20, 0x40, 0x20, 0x1F], "W": [0x7F, 0x20, 0x18, 0x20, 0x7F], "X": [0x63, 0x14, 0x08, 0x14, 0x63],
        "Y": [0x03, 0x04, 0x78, 0x04, 0x03], "Z": [0x61, 0x51, 0x49, 0x45, 0x43], "a": [0x20, 0x54, 0x54, 0x54, 0x78],
        "b": [0x7F, 0x48, 0x44, 0x44, 0x38], "c": [0x38, 0x44, 0x44, 0x44, 0x20], "d": [0x38, 0x44, 0x44, 0x48, 0x7F],
        "e": [0x38, 0x54, 0x54, 0x54, 0x18], "f": [0x08, 0x7E, 0x09, 0x01, 0x02], "g": [0x08, 0x14, 0x54, 0x54, 0x3C],
        "h": [0x7F, 0x08, 0x04, 0x04, 0x78], "i": [0x44, 0x7D, 0x40], "j": [0x20, 0x40, 0x44, 0x3D],
        "k": [0x7F, 0x10, 0x28, 0x44], "l": [0x41, 0x7F, 0x40], "m": [0x7C, 0x04, 0x18, 0x04, 0x78],
        "n": [0x7C, 0x08, 0x04, 0x04, 0x78], "o": [0x38, 0x44, 0x44, 0x44, 0x38], "p": [0x7C, 0x14, 0x14, 0x14, 0x08],
        "q": [0x08, 0x14, 0x14, 0x18, 0x7C], "r": [0x7C, 0x08, 0x04, 0x04, 0x08], "s": [0x48, 0x54, 0x54, 0x54, 0x20],
        "t": [0x04, 0x3F, 0x44, 0x40, 0x20], "u": [0x3C, 0x40, 0x40, 0x20, 0x7C], "v": [0x1C, 0x20, 0x40, 0x20, 0x1C],
        "w": [0x3C, 0x40, 0x30, 0x40, 0x3C], "x": [0x44, 0x28, 0x10, 0x28, 0x44], "y": [0x0C, 0x50, 0x50, 0x50, 0x3C],
        "z": [0x44, 0x64, 0x54, 0x4C, 0x44], "0": [0x3E, 0x51, 0x49, 0x45, 0x3E], "1": [0x42, 0x7F, 0x40],
        "2": [0x42, 0x61, 0x51, 0x49, 0x46], "3": [0x21, 0x41, 0x45, 0x4B, 0x31], "4": [0x18, 0x14, 0x12, 0x7F, 0x10],
        "5": [0x27, 0x45, 0x45, 0x45, 0x39], "6": [0x3C, 0x4A, 0x49, 0x49, 0x30], "7": [0x01, 0x71, 0x09, 0x05, 0x03],
        "8": [0x36, 0x49, 0x49, 0x49, 0x36], "9": [0x06, 0x49, 0x49, 0x29, 0x1E], " ": [0x00, 0x00, 0x00],
        ".": [0x60, 0x60], ",": [0x50, 0x30], "?": [0x02, 0x01, 0x51, 0x09, 0x06],
        "'": [0x05, 0x03], "!": [0x5F], "-": [0x08, 0x08, 0x08],
        ":": [0x36, 0x36], "’": [0x05, 0x03], "–": [0x08, 0x08, 0x08, 0x08, 0x08],
        "/": [0x20, 0x10, 0x08, 0x04, 0x02], "+": [0x08, 0x08, 0x3E, 0x08, 0x08], "&": [0x36, 0x49, 0x55, 0x22, 0x50],
        "(": [0x1C, 0x22, 0x41], ")": [0x41, 0x22, 0x1C], "·": [0x08],
        "…": [0x40, 0x00, 0x40, 0x00, 0x40], "#": [0x14, 0x7F, 0x14, 0x7F, 0x14], "%": [0x23, 0x13, 0x08, 0x64, 0x62],
        "×": [0x14, 0x08, 0x14], "_": [0x40, 0x40, 0x40, 0x40, 0x40]
    ]
    private static func lettering(_ text: String) -> (Path, CGFloat)? {
        var path = Path(), x: CGFloat = 0
        for character in text {
            guard let columns = alphabet[character] else { return nil }
            for mask in columns {
                for bit in 0..<7 where mask & (1 << bit) != 0 { path.addRect(.init(x: x, y: CGFloat(bit * 2), width: 2, height: 2)) }
                x += 2
            }
            x += 2
        }
        return (path, max(0, x - 2))
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            if let (path, width) = Self.lettering(text) {
                path.fill(.foreground, style: FillStyle(antialiased: false)).frame(width: width, height: 14)
            }
            Text(text).font(.head).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .ignore).accessibilityLabel(text).accessibilityAddTraits(.isHeader)
    }
}

struct PixelPanel: View {
    var corners = true
    @Environment(\.god) private var god
    var body: some View {
        Canvas { c, size in
            let w = size.width, h = size.height
            func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
                c.fill(Path(CGRect(x: x, y: y, width: width, height: height)), with: .color(color))
            }
            guard w >= 8, h >= 8 else { return }
            box(4, 0, w - 8, h, god.edge); box(2, 2, w - 4, h - 4, god.edge); box(0, 4, w, h - 8, god.edge)
            box(4, 2, w - 8, h - 4, god.light); box(2, 4, w - 4, h - 8, god.light)
            box(4, 4, w - 8, h - 8, god.surface); box(4, h - 6, w - 8, 2, god.bevel)
            guard corners else { return }
            for right in [false, true] { for bottom in [false, true] {
                func dot(_ x: CGFloat, _ y: CGFloat, _ color: Color) {
                    box(right ? w - x - 2 : x, bottom ? h - y - 2 : y, 2, 2, color)
                }
                for i in 2...6 {
                    let colour = i == 6 ? god.brassLo : god.brass
                    dot(CGFloat(i * 2), 2, colour); dot(2, CGFloat(i * 2), colour)
                }
                dot(4, 4, god.brassHi); dot(2, 2, god.brassLo)
            } }
        }.shadow(color: .black.opacity(0.35), radius: 0, y: 2).allowsHitTesting(false)
    }
}
extension View {
    func plate(_ theme: GodTheme, corners: Bool = true) -> some View {
        background(PixelPanel(corners: corners).environment(\.god, theme)).contentShape(.rect)
    }
    func pixelField() -> some View { modifier(PixelField()) }
}
private struct PixelField: ViewModifier {
    @Environment(\.god) private var god
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 28).background(god.ground)
            .overlay(Rectangle().strokeBorder(god.edge, lineWidth: 2).allowsHitTesting(false))
    }
}
struct PixelButton: ButtonStyle {
    var isOn = false, height: CGFloat = 28, inset: CGFloat = 8, isWide = false, isBad = false
    func makeBody(configuration: Configuration) -> some View { Skin(c: configuration, style: self) }
    private struct Skin: View {
        let c: Configuration, style: PixelButton
        @Environment(\.god) private var god
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var over = false
        var body: some View {
            let on = enabled && style.isOn && !c.isPressed
            let fill = !enabled ? god.surface : c.isPressed ? god.ground : on ? god.brass : over ? god.hover : god.raised
            let ink = !enabled ? god.dim : on ? god.onInk : style.isBad ? god.bad : god.ink
            c.label.font(.plain).foregroundStyle(ink).lineLimit(1).offset(y: c.isPressed ? 2 : 0)
                .padding(.horizontal, style.inset).frame(maxWidth: style.isWide ? .infinity : nil).frame(height: style.height)
                .background {
                    ZStack {
                        god.edge.padding(.horizontal, 2); god.edge.padding(.vertical, 2)
                        fill.overlay(alignment: .top) { if enabled && !c.isPressed { (on ? god.brassHi : god.light).frame(height: 2) } }
                            .overlay(alignment: .bottom) { if enabled && !c.isPressed { (on ? god.brassLo : god.bevel).frame(height: 2) } }.padding(2)
                    }
                }.overlay { if focused { Rectangle().strokeBorder(god.brassHi, lineWidth: 2).padding(-4).allowsHitTesting(false) } }
                .contentShape(.rect).onHover { over = $0 }.accessibilityAddTraits(style.isOn ? .isSelected : [])
        }
    }
}
extension ButtonStyle where Self == PixelButton {
    static var desk: PixelButton { .init() }
    static func desk(isOn: Bool = false, isWide: Bool = false, isBad: Bool = false) -> PixelButton {
        .init(isOn: isOn, isWide: isWide, isBad: isBad)
    }
}
struct ToolCell<Picture: View>: View {
    let name: String, isOn: Bool, action: () -> Void, picture: Picture
    @Environment(\.isEnabled) private var enabled
    init(_ name: String, isOn: Bool = false, action: @escaping () -> Void, @ViewBuilder picture: () -> Picture) {
        self.name = name; self.isOn = isOn; self.action = action; self.picture = picture()
    }
    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                picture.frame(width: 48, height: 48).opacity(enabled ? 1 : 0.35)
                Text(name).font(.buttonName).fontWidth(.condensed).lineLimit(1).minimumScaleFactor(0.9).frame(height: 14)
            }.frame(maxWidth: .infinity)
        }.buttonStyle(PixelButton(isOn: isOn, height: 64, inset: 0)).accessibilityLabel(name)
    }
}
struct Chip: View {
    let name: String, isOn: Bool, action: () -> Void
    init(_ name: String, isOn: Bool = false, action: @escaping () -> Void) { self.name = name; self.isOn = isOn; self.action = action }
    var body: some View {
        Button(action: action) { Text(name).font(.small) }.buttonStyle(PixelButton(isOn: isOn, height: 24)).frame(minHeight: 28)
    }
}
struct Meter: View {
    let value: Float, colour: Color
    @Environment(\.god) private var god
    init(_ value: Float, colour: Color) { self.value = value; self.colour = colour }
    var body: some View {
        Canvas { c, size in
            let count = max(0, Int((size.width - 4) / 6)), filled = Int((value * Float(count)).rounded())
            for i in 0..<count {
                c.fill(Path(CGRect(x: CGFloat(i * 6 + 2), y: 2, width: 4, height: 4)), with: .color(i < filled ? colour : god.line))
            }
        }.frame(height: 8).background(god.edge).accessibilityElement().accessibilityValue(Text(value, format: .percent))
    }
}
struct Switch: View {
    let isOn: Bool, action: () -> Void
    @Environment(\.god) private var god
    var body: some View {
        Button(action: action) {
            Rectangle().fill(god.light).frame(width: 16, height: 16).padding(2)
                .frame(width: 40, alignment: isOn ? .trailing : .leading).background(isOn ? god.brass : god.ground)
                .overlay(Rectangle().strokeBorder(god.edge, lineWidth: 2)).frame(height: 28).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityValue(isOn ? "On" : "Off")
    }
}
