import AppKit
import GodWorld
import SwiftUI

/// Some powers use the brush only for distance, or only to spread several creatures.
struct ToolSettings: Equatable {
    enum Footprint { case free, round, square }
    let count: Bool, footprint: Footprint?
    init(_ p: Power, count n: Int) {
        count = p.takesAmount
        if count { footprint = n > 1 ? .free : nil }
        else if p.id == "hand.copy" { footprint = .free }
        else if p.id == "land.copy" || p.id.hasPrefix("land.plot.") { footprint = .square }
        else if p.id == "horror.reveal" { footprint = .round }
        else if ["land.stamp", "hand.stamp", "ruin.wick"].contains(p.id) { footprint = nil }
        else { footprint = p.use == .brush || p.use == .basket ? .free : nil }
    }
}

struct BrushControl: View {
    @Bindable var session: GodSession
    let footprint: ToolSettings.Footprint
    @State private var expanded = false
    @Environment(\.god) private var god
    private var width: Int { session.brush.radius * 2 + 1 }
    private var shape: Brush.Shape { footprint == .free ? session.brush.shape : footprint == .square ? .square : .round }
    var body: some View {
        HStack(spacing: 3) {
            BrushPrint(shape: shape, radius: session.brush.radius).frame(width: 24, height: 24)
            Text("\(width)").font(.small).foregroundStyle(god.soft)
        }.padding(.horizontal, 5).frame(height: 28).fixedSize()
            .background(god.raised, in: .rect(cornerRadius: 6))
            .overlay { BrushInput(widen: session.widen) { expanded.toggle() } }
            .accessibilityElement(children: .ignore).accessibilityLabel("Brush")
            .accessibilityValue("\(shape.rawValue), \(width) tiles wide")
            .accessibilityAddTraits(.isButton).accessibilityAction { expanded.toggle() }
            .accessibilityAdjustableAction { session.widen($0 == .increment ? 1 : -1) }
            .deskID("Brush").deskTip("Brush · \(shape.rawValue)", "Drag sideways, scroll here or press [ ] to resize.", action: "Click for settings.")
            .popover(isPresented: $expanded, arrowEdge: .top) { BrushOptions(session: session, shapes: footprint == .free) }
    }
}

struct BrushOptions: View {
    @Bindable var session: GodSession
    let shapes: Bool
    @Environment(\.god) private var god
    var body: some View {
        VStack(spacing: 8) {
            if shapes {
                HStack(spacing: 4) {
                    ForEach(Brush.Shape.allCases, id: \.self) { s in
                        Button { session.brush.shape = s } label: {
                            VStack(spacing: 4) { BrushPrint(shape: s, radius: 4).frame(width: 24, height: 24); Text(s.rawValue.capitalized).font(.small) }
                                .frame(width: 58, height: 52).background(session.brush.shape == s ? god.brass.opacity(0.18) : god.raised, in: .rect(cornerRadius: 6)).contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityAddTraits(session.brush.shape == s ? .isSelected : []).deskID("shape.\(s.rawValue)")
                    }
                }
            }
            HStack { Text("Width"); Slider(value: Binding { Double(session.brush.radius) } set: { session.brush.radius = Int($0) }, in: 0...Double(GodSession.widest), step: 1).accessibilityLabel("Brush radius"); Text("\(session.brush.radius * 2 + 1)").frame(width: 24) }
        }.font(.plain).foregroundStyle(god.ink).tint(god.brass).frame(width: 244).padding(12).background(god.surface)
    }
}

/// Draw tile centres using the same radius and diagonals as Land.under.
private struct BrushPrint: View {
    let shape: Brush.Shape, radius: Int
    @Environment(\.god) private var god
    var body: some View {
        Canvas { ctx, size in
            let r = min(radius, 7), tile = min(3, size.width / CGFloat(2 * r + 1))
            var path = Path()
            for y in -r...r { for x in -r...r {
                if shape == .diamond && abs(x) + abs(y) > r { continue }
                if shape == .round || shape == .spray {
                    if x * x + y * y > r * r + r / 2 { continue }
                    if shape == .spray && (x * 3 + y) % 4 != 0 { continue }
                }
                path.addRect(CGRect(x: size.width / 2 + (CGFloat(x) - 0.5) * tile, y: size.height / 2 + (CGFloat(y) - 0.5) * tile, width: tile, height: tile))
            } }
            ctx.fill(path, with: .color(god.brass), style: FillStyle(antialiased: false))
        }.accessibilityHidden(true)
    }
}

/// Keep the wheel local to the brush rather than monitoring the whole application.
private struct BrushInput: NSViewRepresentable {
    let widen: (Int) -> Void, open: () -> Void
    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }
    func updateNSView(_ v: Surface, context: Context) { v.input = self }
    final class Surface: NSView {
        var input: BrushInput?
        private var start: CGFloat = 0, wheel: CGFloat = 0
        private var delta = 0, dragged = false
        override func mouseDown(with event: NSEvent) { start = event.locationInWindow.x; delta = 0; dragged = false }
        override func mouseDragged(with event: NSEvent) {
            let n = Int((event.locationInWindow.x - start) / 6)
            if n != delta { dragged = true; input?.widen(n - delta); delta = n }
        }
        override func mouseUp(with event: NSEvent) { if !dragged, bounds.contains(convert(event.locationInWindow, from: nil)) { input?.open() } }
        override func scrollWheel(with event: NSEvent) {
            if event.phase == .began { wheel = 0 }
            wheel += event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 10 : 1)
            let n = Int(wheel)
            if n != 0 { input?.widen(n); wheel -= CGFloat(n) }
        }
    }
}
