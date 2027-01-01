import GodWorld
import SwiftUI

/// Use the full name whenever it fits. Tight grids get a shorter word in the same face.
struct NamedPicture: View {
    let power: Power, name: String, height: CGFloat, walking: Bool
    var body: some View {
        let size: CGFloat = height >= 62 ? 48 : min(40, height - 16)
        let shortName = Self.compact(name)
        VStack(spacing: 0) {
            PowerPicture(power, size: size, isWalking: walking).frame(width: size, height: size)
            ViewThatFits(in: .horizontal) {
                Text(name).fixedSize()
                Text(shortName).fixedSize()
                Text(shortName).lineLimit(1).minimumScaleFactor(0.9)
            }.font(.buttonName).padding(.horizontal, 4).frame(height: 14)
        }.frame(maxWidth: .infinity).frame(height: height)
    }

    static func compact(_ name: String) -> String {
        if let word = Self.shorter[name] { return word }
        if name.hasSuffix("folk") { return String(name.dropLast(4)) }
        return name
    }
    private static let shorter = [
        "Custom spawn": "Custom", "Mushroom man": "Mycel", "Memory stone": "Memory",
        "Draw shapes": "Shapes", "Between two": "Pair", "Temperature": "Heat & cold",
        "Mad thoughts": "Madness", "Random ruin": "Random", "Spawn group": "Groups",
        "Change kind": "Turn into", "Living house": "House",
        "Small things": "Small", "Membership": "Groups", "Stamp square": "Stamp tile",
        "City weather": "Climate", "Huge button": "Huge", "Raise undead": "Raise dead",
        "Two kingdoms": "Diplomacy", "Foreign ties": "Relations", "Add wildlife": "Wildlife",
        "Mushroom": "Fungus", "Townsperson": "Villager", "Firefighter": "Fire crew",
        "Capybarafolk": "Capybara", "Scorpionfolk": "Scorpion", "Townsfolk": "Villager",
        "Piranha folk": "Piranha", "Hippopotamus": "Hippo", "Blood moon": "Red moon",
        "Infestations": "Pests", "Fire spirit": "Flame", "Plague doctor": "Doctor",
        "Blacksmith": "Smith", "Earthquake": "Quake", "Night rider": "Rider",
        "Gift sleigh": "Sleigh", "Calamities": "Disasters", "Magnifier": "Lens", "Invasions": "Raiders",
        "Necromancer": "Necromage", "Hazmat crew": "Hazmat", "Sweetworks": "Sweets"
    ]
}

/// No page turns or scroll gestures: every member stays put, even during type-ahead.
struct FamilyPicker: View {
    let session: GodSession, family: PowerFamily, available: CGSize
    @Environment(\.god) private var god
    @FocusState private var focused: Bool
    private var columns: Int { GodSession.gridColumns(family) }
    var body: some View {
        let order = GodSession.gridOrder(family)
        let crew = order.prefix { GodSession.cityCrew[$0] != nil }
        let others = order.dropFirst(crew.count)
        let rows = max(1, (others.count + columns - 1) / columns + (crew.isEmpty ? 0 : 1))
        let reserve: CGFloat = crew.isEmpty ? 52 : 64
        let height = min(64, floor((available.height - reserve) / CGFloat(rows)) - 2)
        let width = min(available.width - 32, max(300, CGFloat(max(crew.count, columns)) * 72 - 4))
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                PixelTitle(family.name).fixedSize()
                Text(session.gridName).foregroundStyle(god.ink).lineLimit(1)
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
                LazyVGrid(columns: .init(repeating: GridItem(.flexible(), spacing: 3), count: columns), spacing: 2) {
                    ForEach(others.compactMap(session.power(named:))) { q in cell(q, height: height) }
                }
            }
        }.frame(width: width).padding(8).plate(god)
            .background {
                // Only the key receiver is focused. Making the entire panel
                // focusable gives that same focus ring to every child button.
                Color.clear.frame(width: 1, height: 1).focusable().focused($focused).focusEffectDisabled()
            }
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
                .contentShape(.rect)
        }.buttonStyle(PixelButton(isOn: selected || active && session.gridChoice == nil, height: height, inset: 0)).accessibilityLabel(q.name).accessibilityAddTraits(active ? .isSelected : [])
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
            if session.slots.count < 8 && !session.slots.isEmpty { Text("Pinned").font(.small).foregroundStyle(god.soft).padding(.trailing, 4) }
            ForEach(GodSession.pinOrder, id: \.self) { n in
                if let p = session.slots[n].flatMap(session.power(named:)) {
                    shortcut(p, slot: n).dropDestination(for: String.self) { ids, _ in pin(ids, to: n) }
                }
            }
            if session.draggedPower != nil, let free = GodSession.pinOrder.first(where: { session.slots[$0] == nil }) {
                Label("Pin to \(free)", systemImage: "pin").font(.system(size: 11))
                    .padding(.horizontal, 6).frame(height: 28).background(targeted ? god.brass.opacity(0.18) : god.raised)
                    .dropDestination(for: String.self) { ids, _ in pin(ids, to: free) } isTargeted: { targeted = $0 }
            }
        }.padding(.vertical, 3).frame(maxWidth: .infinity)
            .background(god.ground).padding(.horizontal, 8)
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
            }.frame(width: 39, height: 28).contentShape(.rect)
        }.buttonStyle(PixelButton(isOn: session.isOn(p), inset: 0)).accessibilityLabel(p.name).deskID("quick.\(p.id)").deskTip(.tool(p, in: session))
            .pinActions(p, session).onHover { over = $0 ? p : over?.id == p.id ? nil : over }
    }
}
