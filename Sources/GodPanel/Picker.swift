import GodWorld
import SwiftUI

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
        let rows = max(1, (others.count + columns - 1) / columns)
        let reserve: CGFloat = crew.isEmpty ? 60 : 116
        let side = min(available.width >= 760 ? 52 : 40, floor((available.height - reserve) / CGFloat(rows)) - 3,
                       floor((available.width - 32) / CGFloat(columns)) - 3)
        let width = max(min(available.width - 32, 318), CGFloat(columns) * (side + 3) - 3)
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
                        cell(q, size: 28, caption: GodSession.cityCrew[q.id])
                    }
                }
                Divider().overlay(god.line)
            }
            LazyVGrid(columns: .init(repeating: GridItem(.fixed(side), spacing: 3), count: columns), spacing: 3) {
                ForEach(others.compactMap(session.power(named:))) { q in cell(q, size: side) }
            }
        }.frame(width: crew.isEmpty ? width : min(available.width - 32, 550)).padding(8).plate(god).focusable().focused($focused).focusEffectDisabled()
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
    private func cell(_ q: Power, size: CGFloat, caption: String? = nil) -> some View {
        let active = session.isOn(q), selected = session.gridChoice?.id == q.id
        return Button { session.choose(q) } label: {
            VStack(spacing: 0) {
                PowerPicture(q, size: max(12, size - 4), isWalking: selected).frame(width: size, height: size)
                if let caption { Text(caption).font(.small).lineLimit(1).minimumScaleFactor(0.8).padding(.bottom, 3) }
            }.frame(maxWidth: .infinity)
                .background(active ? god.brass.opacity(0.2) : god.raised, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? god.brass : .clear, lineWidth: 2))
                .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(q.name).accessibilityAddTraits(active ? .isSelected : [])
            .deskID("variant.\(q.id)").deskTip(.tool(q, in: session)).pinActions(q, session).onHover { if $0 { session.pointTo(q) } }
    }
}

extension View {
    func pinActions(_ power: Power, _ session: GodSession) -> some View {
        draggable(power.id) { PowerPicture(power, size: 32) }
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
        let recent = session.recent.filter { !session.slots.values.contains($0) }.prefix(3).compactMap(session.power(named:))
        HStack(spacing: 2) {
            Image(systemName: "pin").font(.small).foregroundStyle(god.soft).accessibilityLabel("Pinned")
            ForEach(GodSession.pinOrder, id: \.self) { n in
                Group {
                    if let p = session.slots[n].flatMap(session.power(named:)) { shortcut(p).overlay(alignment: .topTrailing) { Text("\(n)").font(.system(size: 9, weight: .bold)).foregroundStyle(god.brass).allowsHitTesting(false) } }
                    else { Text("\(n)").font(.small).foregroundStyle(god.soft).frame(width: 26, height: 26).background(god.raised.opacity(0.5), in: .rect(cornerRadius: 5)).deskTip("Pin to \(n)", "Drop a power here or right-click its picture. Press \(n) to use it.") }
                }.contentShape(.rect).dropDestination(for: String.self) { ids, _ in
                    guard let p = ids.first.flatMap(session.power(named:)) else { return false }
                    session.keep(n, p); return true
                }
            }
            if !recent.isEmpty {
                Image(systemName: "clock").font(.small).foregroundStyle(god.soft).padding(.leading, 4).accessibilityLabel("Recent")
                ForEach(recent) { p in shortcut(p) }
            }
        }.fixedSize().padding(.vertical, 2).frame(maxWidth: .infinity)
            .background(god.brass.opacity(targeted ? 0.12 : 0))
            .dropDestination(for: String.self) { ids, _ in
                guard let p = ids.first.flatMap(session.power(named:)), let free = GodSession.pinOrder.first(where: { session.slots[$0] == nil }) else { return false }
                session.keep(free, p); return true
            } isTargeted: { targeted = $0 }
    }
    private func shortcut(_ p: Power) -> some View {
        Button { session.take(p) } label: {
            PowerPicture(p, size: 24).frame(width: 26, height: 26)
                .background(session.isOn(p) ? god.brass.opacity(0.18) : god.raised, in: .rect(cornerRadius: 5)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(p.name).deskID("quick.\(p.id)").deskTip(.tool(p, in: session))
            .pinActions(p, session).onHover { over = $0 ? p : over?.id == p.id ? nil : over }
    }
}
