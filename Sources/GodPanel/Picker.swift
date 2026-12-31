import GodWorld
import SwiftUI

/// No page turns or scroll gestures: every member stays put, even during type-ahead.
struct FamilyPicker: View {
    let session: GodSession, family: PowerFamily, available: CGSize
    @Environment(\.god) private var god
    @FocusState private var focused: Bool
    private var columns: Int { min(GodSession.gridColumns, family.members.count) }
    var body: some View {
        let rows = (family.members.count + columns - 1) / columns
        let side = min(available.width >= 760 ? 52 : 40, floor((available.height - 60) / CGFloat(rows)) - 3,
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
            LazyVGrid(columns: .init(repeating: GridItem(.fixed(side), spacing: 3), count: columns), spacing: 3) {
                ForEach(session.members(family)) { q in
                    let active = session.isOn(q), selected = session.gridChoice?.id == q.id
                    Button { session.choose(q) } label: {
                        PowerPicture(q, size: max(12, side - 4), isWalking: selected)
                            .frame(width: side, height: side)
                            .background(active ? god.brass.opacity(0.2) : god.raised, in: .rect(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? god.brass : .clear, lineWidth: 2))
                            .contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityLabel(q.name).accessibilityAddTraits(active ? .isSelected : [])
                        .deskID("variant.\(q.id)").pinActions(q, session).onHover { if $0 { session.pointTo(q) } }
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
                    else { Text("\(n)").font(.small).foregroundStyle(god.soft).frame(width: 26, height: 26).background(god.raised.opacity(0.5), in: .rect(cornerRadius: 5)) }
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
        }.buttonStyle(.plain).accessibilityLabel(p.name).deskID("quick.\(p.id)")
            .pinActions(p, session).onHover { over = $0 ? p : over?.id == p.id ? nil : over }
    }
}
