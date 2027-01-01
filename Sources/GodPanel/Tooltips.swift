import GodWorld
import SwiftUI

/// What, why, how. Keep the world's own voice separate from the instructions.
struct DeskTip: Equatable {
    let title: String
    var summary = "", fact = "", action = "", aside = ""
    var fraction: Float?, power: Power?
    var spoken: String { [summary, fact, action, aside].filter { !$0.isEmpty }.joined(separator: ". ") }

    static func scene(_ f: HoverFact) -> Self {
        let kind = f.kind == f.title ? "" : f.kind
        let summary = [kind, f.state == f.title ? "" : f.state].filter { !$0.isEmpty }.joined(separator: " · ")
        return Self(title: f.title, summary: summary, fact: f.reason, action: f.action, fraction: f.fraction)
    }

    @MainActor static func tool(_ p: Power, family: PowerFamily? = nil, in s: GodSession) -> Self {
        let multi = family?.single == false, name = multi ? family!.name : p.name
        let picker = multi && (family!.isCreature || family!.members.count > 5 || p.use == .instant || p.use == .toggle)
        let action = picker ? "Click to choose a picture. Type to find it." :
            p.use == .toggle ? (s.isOn(p) ? "Click to turn off." : "Click to turn on.") :
            p.needsHold ? "Hold on the land for 0.6 s. Release early to cancel." :
            p.use == .instant ? "Click to apply now." :
            p.use == .basket ? "Choose the contents, then drag to paint." : PowerDesk.how(p.use)
        var facts: [String] = []
        if multi { facts.append("\(family!.members.count) choices · \(Families.short(p))") }
        if !picker, let count = s.amount(for: p), count > 1 { facts.append("×\(count)") }
        if let slot = s.slots.first(where: { $0.value == p.id })?.key { facts.append("Key \(slot)") }
        else { facts.append("Drag up or right-click to pin.") }
        let description = multi ? family!.line : (crew[p.id].map { $0 + " " } ?? "") + p.hint
        let line = description.firstIndex(of: ".").map { String(description[...$0]) } ?? description
        let quiet = description.dropFirst(line.count).trimmingCharacters(in: .whitespaces)
        return Self(title: name, summary: line, fact: facts.joined(separator: " · "), action: action, aside: quiet, power: p)
    }

    private static let crew = [
        "hand.spawn.hazmat": "Cleans tainted ground and resists sickness.",
        "hand.spawn.medic": "Looks for people to heal.",
        "hand.spawn.firefighter": "Puts out fires and helps burning neighbours.",
        "hand.spawn.rifle": "Stands guard with a rifle.",
        "hand.spawn.heavy": "An armoured guard with a heavier shot.",
        "hand.spawn.worker": "A technician who helps run a town.",
        "hand.spawn.human": "Settles down and starts a village."
    ]

    static func entry(_ e: Entry, state: String = "", action: String = "") -> Self {
        var details = e.explanation.split(separator: "\n").map(String.init)
        if details.first == e.line { details.removeFirst() }
        if e.kind == .status {
            if let cures = changes[e.id]?.cures, !cures.isEmpty { details.insert("Can cure: " + cures.prefix(2).joined(separator: ", "), at: 0) }
            if let causes = changes[e.id]?.causes, !causes.isEmpty { details.insert("Can come from: " + causes.prefix(3).joined(separator: ", "), at: 0) }
        } else {
            let sources = e.affectedBy.compactMap { Lore.byKey[$0]?.name }.prefix(3)
            if !sources.isEmpty { details.insert("Affected by: " + sources.joined(separator: ", "), at: 0) }
        }
        if !state.isEmpty { details.insert(state, at: 0) }
        return Self(title: e.name, summary: e.line, fact: details.prefix(3).joined(separator: "\n"), action: action)
    }

    /// Rules tell us possible causes and cures, not which event actually happened.
    private struct Changes { var causes: [String] = [], cures: [String] = [] }
    private static let changes: [String: Changes] = {
        var all: [String: Changes] = [:]
        func add(_ effect: Rule.Then, from e: Entry) {
            switch effect {
            case let .afflict(k, _) where e.key != "status." + k:
                if all[k]?.causes.contains(e.name) != true { all[k, default: Changes()].causes.append(e.name) }
            case let .cure(k) where e.key != "status." + k:
                if all[k]?.cures.contains(e.name) != true { all[k, default: Changes()].cures.append(e.name) }
            case let .other(t), let .near(_, _, t): add(t, from: e)
            default: break
            }
        }
        // Put what can be changed immediately before rare inherited and equipment effects.
        let direct: [Entry.Kind] = [.ground, .weather, .power, .species]
        func index(_ e: Entry) {
            for rule in e.rules { for t in rule.thens { add(t, from: e) } }
            for t in e.ending { add(t, from: e) }
        }
        for kind in direct { for e in Lore.all(kind) { index(e) } }
        for e in Lore.entries where !direct.contains(e.kind) { index(e) }
        return all
    }()

    static func board(_ cell: Page.Cell, power: String?) -> Self {
        let action = power == nil ? "Click for details." : cell.glow > 0 ? "Click to remove." : "Click to select."
        let kinds: [String: Entry.Kind] = ["trait": .trait, "traits": .trait, "status": .status, "statuses": .status,
                                            "spell": .spell, "spells": .spell, "item": .item, "items": .item, "genes": .gene, "gene": .gene]
        if let last = power?.split(separator: ".").last, let kind = kinds[String(last)], let e = Lore.find(kind, cell.id) {
            return entry(e, action: action)
        }
        return Self(title: cell.name, summary: cell.line, action: action)
    }
    static func line(_ line: Page.Line) -> Self {
        if let why = line.why { return Self(title: line.label, summary: "Unavailable", fact: why) }
        var action = line.link == nil ? "" : "Click to open the page."
        switch line.control {
        case let .number(_, limits):
            action = "Drag to set \(limits.lowerBound.formatted())–\(limits.upperBound.formatted())."
            let prefix = "hand.be.statusleft."
            if let p = line.power, p.hasPrefix(prefix), let e = Lore.find(.status, String(p.dropFirst(prefix.count))) {
                return entry(e, state: line.value, action: "Drag to set months left. Zero lasts until cured.")
            }
        case let .toggle(on): action = on ? "Click to turn off." : "Click to turn on."
        case .text: action = "Type a new value. Press Return to keep it."
        case .colour: action = "Click a colour to use it."
        case let .choice(_, _, many): action = many ? "Click to add or remove a choice." : "Choose one."
        case .button: action = "Click to apply now."
        case nil: break
        }
        if let e = PageWords.lookup(line.value) ?? PageWords.lookup(line.label), line.link == nil, line.control == nil {
            return entry(e, action: "Click the underlined name for details.")
        }
        if let split = line.value.firstIndex(of: ":"), line.bar != nil || line.power == nil {
            return Self(title: line.label, summary: String(line.value[..<split]),
                        fact: line.value[line.value.index(after: split)...].trimmingCharacters(in: .whitespaces),
                        action: action, fraction: line.bar)
        }
        return Self(title: line.label, summary: line.value, action: action, fraction: line.bar)
    }
}

/// Only names that resolve unambiguously become links. An existing page destination wins.
enum PageWords {
    private static let entries = Dictionary(grouping: Lore.entries, by: { $0.name.lowercased() })
    static func lookup(_ text: String) -> Entry? {
        guard !text.isEmpty, let matches = entries[text.lowercased()], matches.count == 1 else { return nil }
        return matches[0]
    }
    static func linked(_ text: String, enabled: Bool) -> Text {
        guard enabled else { return Text(text) }
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "'" })
        var index = 0, last = text.startIndex, rich = AttributedString()
        while index < words.count {
            let start = words[index].startIndex
            var end = min(words.count, index + 5)
            while end > index {
                let stop = words[end - 1].endIndex
                if let e = lookup(String(text[start..<stop])), let url = URL(string: "god-entry:" + e.key) {
                    rich.append(AttributedString(String(text[last..<start])))
                    var link = AttributedString(String(text[start..<stop])); link.link = url; link.underlineStyle = .single
                    rich.append(link); last = stop; break
                }
                end -= 1
            }
            index = max(index + 1, end)
        }
        if last == text.startIndex { return Text(text) }
        rich.append(AttributedString(String(text[last...])))
        return Text(rich)
    }
}

/// Use an anchor, not a cached screen coordinate: a scrolled or resized target carries its tip with it.
private struct TipSource {
    let tip: DeskTip, bounds: Anchor<CGRect>, pointer: Bool
}
private struct TipKey: PreferenceKey {
    static var defaultValue: TipSource? { nil }
    static func reduce(value: inout TipSource?, nextValue: () -> TipSource?) {
        if let next = nextValue(), value == nil || (next.pointer && value?.pointer == false) { value = next }
    }
}
private struct TipModifier: ViewModifier {
    let tip: DeskTip, pointed: Bool
    @State private var over = false
    @State private var acted = false
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.focused($focused)
            .onHover { over = $0; acted = false }
            .onChange(of: focused) { _, _ in acted = false }
            .onChange(of: pointed) { _, _ in acted = false }
            .simultaneousGesture(TapGesture().onEnded { acted = true })
            .onKeyPress(keys: [.return, .space, .escape]) { _ in acted = true; return .ignored }
            .accessibilityHint(tip.spoken)
            .transformAnchorPreference(key: TipKey.self, value: .bounds) { child, anchor in
                guard (over || focused || pointed) && !acted else { return }
                TipKey.reduce(value: &child) { TipSource(tip: tip, bounds: anchor, pointer: over) }
            }
    }
}
extension View {
    func deskTip(_ tip: DeskTip, pointed: Bool = false) -> some View { modifier(TipModifier(tip: tip, pointed: pointed)) }
    func deskTip(_ title: String, _ summary: String = "", action: String = "") -> some View {
        deskTip(DeskTip(title: title, summary: summary, action: action))
    }
    func tipLayer(_ session: GodSession) -> some View {
        overlayPreferenceValue(TipKey.self) { source in
            GeometryReader { proxy in
                TipLayer(source: source.map { TipTarget(tip: $0.tip, rect: proxy[$0.bounds]) } ?? session.sceneTip)
            }.allowsHitTesting(false)
        }
    }
}

struct TipTarget: Equatable { let tip: DeskTip, rect: CGRect }

extension GodSession {
    var sceneTip: TipTarget? {
        guard !isHidden, room == nil, choosing == nil, tool == .hand, power == nil, view.driven.isEmpty, !acting, !hasWheel,
              let point = pointerAt, pointer != nil, let fact = view.hoverFact else { return nil }
        var tip = DeskTip.scene(fact)
        if readings >= 5 { tip.action = "" }
        return TipTarget(tip: tip, rect: CGRect(origin: point, size: .zero))
    }
}

private struct TipLayer: View {
    let source: TipTarget?
    @State private var showing = false
    @State private var warmUntil = Date.distantPast
    var body: some View {
        ZStack {
            if showing, let source {
                TipPlacement(target: source.rect) { TipCard(tip: source.tip) }
                    .accessibilityElement(children: .ignore).accessibilityLabel(source.tip.title).accessibilityValue(source.tip.spoken)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .transaction { $0.animation = nil }
        .task(id: source?.tip.title) {
            guard source != nil else {
                if showing { warmUntil = .now + 0.18 }; showing = false; return
            }
            if !showing && warmUntil < .now { try? await Task.sleep(for: .milliseconds(120)) }
            if !Task.isCancelled { showing = true }
        }
    }
}

/// Prefer above, then below; a tall board cell can instead leave room on the side.
struct TipPlacement: Layout {
    let target: CGRect
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    static func box(_ tip: CGSize, beside target: CGRect, in bounds: CGRect) -> CGRect {
        let area = bounds.insetBy(dx: 6, dy: 6), gap: CGFloat = 8
        let w = min(tip.width, area.width), h = min(tip.height, area.height)
        let x = min(max(area.minX, target.midX - w / 2), area.maxX - w)
        let y = min(max(area.minY, target.midY - h / 2), area.maxY - h)
        let above = max(0, target.minY - gap - area.minY), below = max(0, area.maxY - target.maxY - gap)
        let left = max(0, target.minX - gap - area.minX), right = max(0, area.maxX - target.maxX - gap)
        if target.size == .zero {
            let dx = target.midX + 16 + w <= area.maxX ? target.midX + 16 : target.midX - 16 - w
            let dy = target.midY + 16 + h <= area.maxY ? target.midY + 16 : target.midY - 16 - h
            return CGRect(x: max(area.minX, dx), y: max(area.minY, dy), width: w, height: h)
        }
        if above >= h { return CGRect(x: x, y: target.minY - gap - h, width: w, height: h) }
        if below >= h { return CGRect(x: x, y: target.maxY + gap, width: w, height: h) }
        if left >= w { return CGRect(x: target.minX - gap - w, y: y, width: w, height: h) }
        if right >= w { return CGRect(x: target.maxX + gap, y: y, width: w, height: h) }
        if max(left, right) * h > max(above, below) * w {
            return CGRect(x: left > right ? area.minX : target.maxX + gap, y: y, width: max(left, right), height: h)
        }
        return CGRect(x: x, y: above > below ? area.minY : target.maxY + gap, width: w, height: max(above, below))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let size = card.sizeThatFits(.init(width: min(260, bounds.width - 12), height: nil))
        let anchor = target.offsetBy(dx: bounds.minX, dy: bounds.minY)
        let visible = anchor.size == .zero ? anchor : anchor.intersection(bounds)
        guard !visible.isNull else { return }
        let box = Self.box(size, beside: visible, in: bounds)
        card.place(at: box.origin, anchor: .topLeading, proposal: ProposedViewSize(box.size))
    }
}

struct TipCard: View {
    let tip: DeskTip
    @Environment(\.god) private var god
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if let p = tip.power { PowerPicture(p, size: 48) }
                PixelTitle(tip.title).lineLimit(2)
                Spacer(minLength: 0)
                if let n = tip.fraction { Text(n.formatted(.percent.precision(.fractionLength(0)))).foregroundStyle(god.brass) }
            }.layoutPriority(2)
            if let n = tip.fraction { Meter(n, colour: n < 0.3 ? god.bad : god.good) }
            if !tip.summary.isEmpty { Text(tip.summary).lineLimit(3).layoutPriority(1) }
            if !tip.fact.isEmpty { Text(tip.fact).lineLimit(4).foregroundStyle(god.soft) }
            if !tip.action.isEmpty { Text(tip.action).font(.small.weight(.semibold)).lineLimit(2).layoutPriority(1) }
            if !tip.aside.isEmpty { Text(tip.aside).font(.small).foregroundStyle(god.soft).lineLimit(2) }
        }.font(.small).foregroundStyle(god.ink).monospacedDigit().padding(10)
            .frame(minWidth: 180, maxWidth: 260, alignment: .topLeading).plate(god, corners: false).allowsHitTesting(false)
    }
}
