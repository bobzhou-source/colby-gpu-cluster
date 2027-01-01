import GodWorld
import SwiftUI

extension EnvironmentValues { @Entry var wideDesk = false }

/// Resolve the actual hit rectangles in a hosting window, including scrolled content.
struct DeskBounds: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, last in last })
    }
}
extension View {
    func deskID(_ key: String) -> some View {
        accessibilityIdentifier(key).transformAnchorPreference(key: DeskBounds.self, value: .bounds) { $0[key] = $1 }
    }
}

/// Null means All. The arrow buttons also make long rows usable with a one-axis mouse.
struct FilterRow: View {
    let names: [String]
    @Binding var selection: String?
    var counts: [String: Int] = [:]
    @Environment(\.wideDesk) private var wide
    @Environment(\.god) private var god
    @State private var position = ScrollPosition(idType: String.self)
    @State private var edges = Edges()
    private struct Edges: Equatable { var x: CGFloat = 0, right = false }
    private var selected: String { selection.flatMap { names.contains($0) ? $0 : nil } ?? "All" }

    var body: some View {
        if wide { Flow(gap: 4) { chips } }
        else {
            GeometryReader { g in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) { chips }.scrollTargetLayout()
                }
                .scrollIndicators(.hidden).scrollPosition($position)
                .onScrollGeometryChange(for: Edges.self) { s in
                    Edges(x: s.visibleRect.minX.rounded(), right: s.visibleRect.maxX < s.contentSize.width - 1)
                } action: { _, e in edges = e }
                .onChange(of: selected, initial: true) { _, name in position.scrollTo(id: name, anchor: .center) }
                .overlay(alignment: .leading) { if edges.x > 1 { arrow(false, g.size.width) } }
                .overlay(alignment: .trailing) { if edges.right { arrow(true, g.size.width) } }
            }.frame(height: 28)
        }
    }
    private func arrow(_ forward: Bool, _ width: CGFloat) -> some View {
        SignButton(forward ? "chevron.right" : "chevron.left", forward ? "More filters" : "Previous filters") {
            position.scrollTo(x: max(0, edges.x + (forward ? 1 : -1) * (width - 100)))
        }
        .frame(width: 46, alignment: forward ? .trailing : .leading)
        .background(LinearGradient(stops: [.init(color: god.surface, location: 0.6), .init(color: .clear, location: 1)],
                                   startPoint: forward ? .trailing : .leading, endPoint: forward ? .leading : .trailing))
    }
    private var chips: some View {
        ForEach(["All"] + names, id: \.self) { name in
            let active = name == selected
            Button {
                selection = active || name == "All" ? nil : name
            } label: {
                HStack(spacing: 5) {
                    Text(name)
                    if let n = counts[name] { Text("\(n)").font(.small).monospacedDigit() }
                }
            }
            .buttonStyle(.desk(isOn: active)).fixedSize()
            .deskID("filter.\(name)").accessibilityAddTraits(active ? .isSelected : [])
            .id(name)
        }
    }
}

struct NoMatches: View {
    let kind: String, filter: String?, query: String, reset: () -> Void
    @Environment(\.god) private var god
    var body: some View {
        VStack(spacing: 8) {
            Text("No \(kind) in \(filter ?? "All")" + (query.isEmpty ? "" : " for “\(query)”"))
                .lineLimit(2).multilineTextAlignment(.center).foregroundStyle(god.soft)
            Button("Show all", action: reset).buttonStyle(.desk(isOn: true))
        }.padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension GodSession {
    static let markPowers: [Mark.Kind: String] = [.name: "names", .mood: "moods", .task: "tasks", .species: "kinds", .status: "statuses", .favourite: "lights", .arrow: "threads", .family: "threads", .love: "threads"]
    func displays(_ m: Mark) -> Bool {
        if m.kind == .arrow, m.text.isEmpty, power != nil { return true }
        if m.kind == .status, m.text == "?", view.switches.contains("unknown") { return true }
        return marksShown.contains(m.kind)
    }
}
