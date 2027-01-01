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

/// A short list takes its natural height; a long one takes only the available height.
/// Measure the scroll content, not the viewport, so a growing list can expand again.
struct RoomScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat?
    @State private var continues = false
    @Environment(\.god) private var god
    var body: some View {
        ScrollView { content() }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height.rounded(.up) } action: { _, h in
                height = h > 0 ? h : nil
            }
            .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY < $0.contentSize.height - 1 } action: { _, more in
                continues = more
            }
            .overlay(alignment: .bottom) {
                if continues {
                    LinearGradient(colors: [god.surface.opacity(0), god.surface], startPoint: .top, endPoint: .bottom)
                        .frame(height: 14).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(maxHeight: height)
    }
}

/// Common categories stay one click away; the rest are in the same named menu at every width.
struct FilterRow: View {
    let names: [String]
    @Binding var selection: String?
    var all = "All"
    @Environment(\.god) private var god

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { chips(names[...]) }.fixedSize()
            compact(6)
            compact(5)
            compact(4)
            compact(3)
            compact(2)
            compact(1)
            compact(0)
        }
    }
    private func compact(_ n: Int) -> some View {
        let extra = names.dropFirst(n), active = selection.flatMap { extra.contains($0) ? $0 : nil }
        return HStack(spacing: 4) {
            chips(names.prefix(n))
            Menu {
                ForEach(extra, id: \.self) { name in
                    Button { selection = name } label: {
                        if name == active { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(active ?? "More")
                    Image(systemName: "chevron.down").font(.small)
                }.font(.small).padding(.horizontal, 8).frame(minHeight: 24)
                    .foregroundStyle(active == nil ? god.ink : god.onInk)
                    .background(active == nil ? god.raised : god.brass)
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        }.fixedSize()
    }
    private func chips(_ first: ArraySlice<String>) -> some View {
        ForEach([all] + Array(first), id: \.self) { name in
            let active = name == (selection ?? all)
            let label = name == "You" ? "Yours" : name
            Chip(label, isOn: active) { selection = active || name == all ? nil : name }
            .fixedSize()
            .deskID("filter.\(name)").accessibilityAddTraits(active ? .isSelected : [])
        }
    }
}

struct NoMatches: View {
    let kind: String, filter: String?, query: String, reset: () -> Void
    @Environment(\.god) private var god
    var body: some View {
        Empty(title: "No \(kind)" + (filter.map { " in \($0)" } ?? ""),
              line: query.isEmpty ? "Choose another group to see more." : "Nothing matches “\(query)”.",
              button: "Show all", deed: reset)
    }
}

extension GodSession {
    static let markPowers: [Mark.Kind: String] = [.name: "names", .mood: "moods", .task: "tasks", .species: "kinds", .status: "statuses", .favourite: "lights", .arrow: "threads", .family: "threads", .love: "threads"]
    func thread(to subject: Subject) -> Mark.Kind? {
        guard let summary = page?.summary else { return nil }
        if summary.home?.link == subject { return .arrow }
        guard let line = summary.links.first(where: { $0.link == subject }) else { return nil }
        switch line.label {
        case "Loves": return .love
        case "Best friend": return .arrow
        default: return .family
        }
    }
    func displays(_ m: Mark) -> Bool {
        if m.kind == .name && m.village != 0 {
            if layer == .kingdoms { return m.kingdom != 0 }
            if layer == .villages { return true }
        }
        if m.kind == .arrow, m.text.isEmpty, power != nil { return true }
        if m.kind == .status, m.text == "?", view.switches.contains("unknown") { return true }
        return marksShown.contains(m.kind)
    }
}
