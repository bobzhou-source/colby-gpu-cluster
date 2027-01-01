import GodWorld
import SwiftUI

/// Try progressively narrower faces, never smaller type or a clipped name.
struct NamedPicture: View {
    let power: Power, name: String, height: CGFloat, walking: Bool
    var body: some View {
        let size = min(40, height - 18)
        VStack(spacing: 0) {
            PowerPicture(power, size: size, isWalking: walking).frame(width: size, height: size)
            ViewThatFits(in: .horizontal) {
                Text(name).fixedSize()
                Text(name).fontWidth(.condensed).fixedSize()
                Text(name).fontWidth(.compressed).fixedSize()
                Text(Self.shorter[name] ?? name).fontWidth(.compressed).fixedSize()
            }.font(.system(size: 11, weight: .medium)).lineLimit(1).frame(height: 14)
        }.frame(maxWidth: .infinity).frame(height: height)
    }

    private static let shorter = [
        "Custom spawn": "Custom", "Mushroom man": "Mycel", "Memory stone": "Memory",
        "Draw shapes": "Shapes", "Between two": "Pair", "Temperature": "Heat & cold",
        "Mad thoughts": "Madness", "Random ruin": "Random", "Spawn group": "Groups",
        "Night curses": "Curses", "Change kind": "Turn into", "Living house": "House",
        "Small things": "Small", "Membership": "Groups", "Stamp square": "Stamp tile",
        "City weather": "Weather", "Huge button": "Huge", "Raise undead": "Raise dead"
    ]
}

/// No page turns or scroll gestures: every member stays put, even during type-ahead.
struct FamilyPicker: View {
    let session: GodSession, family: PowerFamily, available: CGSize
    @Environment(\.god) private var god
    @FocusState private var focused: Bool
    private var columns: Int { min(GodSession.gridColumns, family.members.count) }
    var body: some View {
        let order = GodSession.gridOrder(family)
        let crew = order.prefix { GodSession.cityCrew[$0] != nil }
        let others = order.dropFirst(crew.count)
        let rows = max(1, (others.count + columns - 1) / columns + (crew.isEmpty ? 0 : 1))
        let reserve: CGFloat = crew.isEmpty ? 52 : 64
        let height = min(available.width >= 760 ? 58 : 46, floor((available.height - reserve) / CGFloat(rows)) - 3)
        let width = min(available.width - 32, max(318, CGFloat(max(crew.count, columns)) * 78 - 3))
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(family.name).font(.plain.weight(.semibold))
                Text(session.gridName).foregroundStyle(god.brass).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 0)
                Text(session.typed.isEmpty ? "Type a name" : session.typed).font(.small).foregroundStyle(god.soft).lineLimit(1)
                SignButton("xmark", "Close choices") { _ = session.back() }
            }
            if !crew.isEmpty {
                HStack(spacing: 3) {
                    ForEach(crew.compactMap(session.power(named:))) { q in
                        cell(q, height: height, caption: GodSession.cityCrew[q.id])
                    }
                }
                Divider().overlay(god.line)
            }
            if !others.isEmpty {
                LazyVGrid(columns: .init(repeating: GridItem(.flexible(), spacing: 3), count: columns), spacing: 3) {
                    ForEach(others.compactMap(session.power(named:))) { q in cell(q, height: height) }
                }
            }
        }.frame(width: width).padding(8).plate(god).focusable().focused($focused).focusEffectDisabled()
            .onAppear { focused = true }
            .onKeyPress(phases: [.down, .repeat]) { k in
                guard !k.modifiers.contains(.command), !k.modifiers.contains(.control) else { return .ignored }
                let code: Key.Code
                switch k.key {
                case .escape: code = .escape
                case .return: code = .enter
                case .leftArrow: code = .left
                case .rightArrow: code = .right
                case .upArrow: code = .up
                case .downArrow: code = .down
                case .delete, .deleteForward: code = .delete
                case .space: code = .space
                default: guard let c = k.characters.first else { return .ignored }; code = .char(c)
                }
                return session.key(Key(code)) ? .handled : .ignored
            }
    }
    private func cell(_ q: Power, height: CGFloat, caption: String? = nil) -> some View {
        let active = session.isOn(q), selected = session.gridChoice?.id == q.id
        return Button { session.choose(q) } label: {
            NamedPicture(power: q, name: caption ?? Families.short(q), height: height, walking: selected)
                .background(active ? god.brass.opacity(0.2) : god.raised, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? god.brass : .clear, lineWidth: 2))
                .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(q.name).accessibilityAddTraits(active ? .isSelected : [])
            .deskID("variant.\(q.id)").deskTip(.tool(q, in: session)).pinActions(q, session).onHover { if $0 { session.pointTo(q) } }
    }
}

extension View {
    func pinActions(_ power: Power, _ session: GodSession) -> some View {
        godDrag(power, in: session)
            .contextMenu {
                if let slot = session.slots.first(where: { $0.value == power.id })?.key {
                    Button("Unpin from \(slot)") { session.unpin(slot) }
                } else if let free = GodSession.pinOrder.first(where: { session.slots[$0] == nil }) {
                    Button("Pin to \(free)") { session.keep(free, power) }
                }
                Menu("Pin to key") { ForEach(GodSession.pinOrder, id: \.self) { n in
                    Button("\(n)  \(session.slots[n].flatMap(session.power(named:))?.name ?? "Empty")") { session.keep(n, power) }
                } }
            }
    }
}

struct QuickTools: View {
    let session: GodSession
    @Environment(\.god) private var god
    @Binding var over: Power?
    @State private var targeted = false
    var body: some View {
        HStack(spacing: 3) {
            ForEach(GodSession.pinOrder, id: \.self) { n in
                if let p = session.slots[n].flatMap(session.power(named:)) {
                    shortcut(p, slot: n).dropDestination(for: String.self) { ids, _ in pin(ids, to: n) }
                }
            }
            if session.draggedPower != nil, let free = GodSession.pinOrder.first(where: { session.slots[$0] == nil }) {
                Label("Pin to \(free)", systemImage: "pin").font(.system(size: 11))
                    .padding(.horizontal, 6).frame(height: 30).background(targeted ? god.brass.opacity(0.18) : god.raised, in: .rect(cornerRadius: 5))
                    .dropDestination(for: String.self) { ids, _ in pin(ids, to: free) } isTargeted: { targeted = $0 }
            }
        }.padding(.vertical, 2).frame(maxWidth: .infinity)
    }
    private func pin(_ ids: [String], to slot: Int) -> Bool {
        guard let p = ids.first.flatMap(session.power(named:)) else { return false }
        session.keep(slot, p); return true
    }
    private func shortcut(_ p: Power, slot: Int) -> some View {
        Button { session.take(p) } label: {
            HStack(spacing: 1) {
                Text("\(slot)").font(.system(size: 11, weight: .medium))
                PowerPicture(p, size: 24)
            }.frame(width: 39, height: 30)
                .background(session.isOn(p) ? god.brass.opacity(0.18) : god.raised, in: .rect(cornerRadius: 5)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(p.name).deskID("quick.\(p.id)").deskTip(.tool(p, in: session))
            .pinActions(p, session).onHover { over = $0 ? p : over?.id == p.id ? nil : over }
    }
}
