import GodWorld
import SwiftUI
import WorldSim

/// Cards and the wheel share verbs, eligibility and execution. A missing place is not a smaller angle.
struct Deed: Identifiable {
    let id, name, symbol, hint, picture: String
    let slot: Int, whyNot: String?, children: [Deed]
    let perform: @MainActor () -> Void
}

@MainActor enum Deeds {
    static func of(_ subject: Subject, in s: GodSession) -> [Deed] {
        let aim = s.desk.aim
        let many: [BodyID]
        switch subject {
        case let .being(id) where s.view.chosen.count > 1 && s.view.chosen.contains(id): many = s.view.chosen
        case .tile where s.view.chosen.count > 1: many = s.view.chosen
        default: many = []
        }
        let chosen: [BodyID]
        if !many.isEmpty { chosen = many }
        else if case let .being(id) = subject { chosen = [id] }
        else { chosen = [] }
        let p = s.place(of: subject) ?? s.pointer ?? .zero
        var rows: [Deed] = []
        func row(_ slot: Int, _ id: String, _ name: String, _ art: String, _ symbol: String, _ hint: String,
                 why: String? = nil, children: [Deed] = [], value: Value? = nil, do action: (@MainActor () -> Void)? = nil) {
            let nested = !children.isEmpty
            rows.append(Deed(id: id, name: name, symbol: symbol, hint: hint, picture: art, slot: slot, whyNot: why, children: children) {
                if let why { s.say(why); return }
                if let action { action() }
                else if nested { s.openChoices(id, on: subject) }
                else { s.apply(id, to: subject, at: p, chosen: chosen, value: value) }
            })
        }
        func pickUp(_ why: String? = nil) {
            row(0, "hand.lift", "Pick up", "hand.magnet", "hand.raised", "Click to drop", why: why) { s.lift(subject, at: p, chosen: chosen) }
        }
        func go() { row(0, "go", "Go there", "hand.send", "scope", "Centre view") { s.go(to: p) } }
        func story() { row(2, "story", "Story", "hand.kept", "book", "Read history") { s.open(subject, tab: "Story") } }
        func change() { row(6, "change", "Change", "hand.traits", "slider.horizontal.3", "Open editor") { s.open(subject, tab: "Change") } }
        func heal() { row(1, "hand.heal", "Heal", "hand.heal", "cross.case", "Mend wounds") }
        func remove() { row(4, "hand.erase", "Remove", "hand.erase", "eraser", "Leave no trace") }
        func gifts(_ good: Bool) {
            let ids = good ? ["bless", "shield", "coffee", "enlarge", "enchant", "sparks", "hide"] : ["curse", "ignite", "freeze", "poison", "slow", "stun", "fear", "mad"]
            let lines = good ? ["Better luck", "Stop hits", "Move faster", "Grow bigger", "Add magic", "Refill magic", "Vanish"] : ["Weaken", "Set alight", "Turn to ice", "Sicken", "Slow down", "Stop moving", "Make afraid", "Turn hostile"]
            let children = ids.enumerated().compactMap { i, key -> Deed? in
                guard let power = s.power(named: "gifts." + key) else { return nil }
                return Deed(id: power.id, name: Families.short(power), symbol: "sparkles", hint: lines[i], picture: power.id, slot: i, whyNot: nil, children: []) {
                    s.apply(power.id, to: subject, at: p, chosen: chosen)
                }
            }
            if !children.isEmpty { row(good ? 7 : 5, good ? "bless" : "harm", good ? "Bless…" : "Harm…", good ? "gifts.bless" : "gifts.curse", good ? "sparkles" : "bolt", "Choose effect", children: children) }
        }
        if !many.isEmpty {
            pickUp(); heal()
            row(2, "hand.send", "Send here", "hand.send", "arrow.right", "Walk here")
            row(3, "changeAll", "Change all", "hand.traits", "slider.horizontal.3", "Edit together") { s.open(subject, tab: "Change all") }
            remove(); gifts(false); gifts(true); return rows
        }
        switch subject {
        case let .being(id):
            let face = aim.face(id)
            let blocked = face?.indoors == true ? "Indoors" : nil
            if face?.dead == true {
                pickUp(blocked)
                row(1, "hand.revive", "Bring back", "hand.revive", "heart", "Restore life")
                story()
                row(3, "gore.raise", "Raise undead", "gore.raise", "moon", "Raise the dead")
                remove(); row(5, "gore.bury", "Bury", "gore.bury", "leaf", "Lay to rest")
                break
            }
            let giant = face?.giant == true
            if giant {
                go()
                row(1, "hand.statuses", "Calm", "gifts.dispel", "wind", "End anger", value: .fields(["take": .list(["angry", "mad"])]))
            } else { pickUp(blocked); heal() }
            let following = s.following && s.chosenBeing == id
            row(2, "follow", following ? "Unfollow" : "Follow", "hand.follow", "location", following ? "Free camera" : "Stay nearby") {
                if !following { if s.following { s.follow() }; s.open(subject) }
                s.follow()
            }
            row(3, "hand.possess", "Control", "hand.possess", "gamecontroller", "Take control", why: face?.resists == true ? "Strong will" : blocked) {
                s.open(subject); s.possess(only: id)
            }
            remove()
            if giant { row(5, "gifts.anger", "Enrage", "gifts.anger", "flame", "Stir up anger") } else { gifts(false) }
            change()
            if giant { row(7, "life.leave", "Send away", "hand.home", "arrow.up.right", "Leave world", why: s.view.driven.contains(id) ? "In control" : nil) } else { gifts(true) }
        case let .structure(id):
            let site = aim.site(id), town = site?.town != false
            row(0, "inside", "Inside", "hand.family", "person.2", "See occupants", why: site?.occupied == false ? "Empty" : nil) { s.open(subject, tab: "Inside") }
            row(1, town ? "towns.repair" : "hand.thing.health", "Repair", "towns.repair", "hammer", "Mend damage", why: site?.needsRepair == false ? "Undamaged" : nil, value: town ? nil : .number(100))
            story()
            row(3, "towns.improve", "Improve", "towns.improve", "arrow.up", "Next size", why: site?.canImprove == false ? "No upgrade" : nil)
            row(4, "hand.thing.raze", "Take down", "towns.raze", "hammer", "Clear site")
            row(5, town ? "towns.burn" : "hand.thing.fire", "Set alight", "towns.burn", "flame", "Start fire", why: site?.fireBlock, value: town ? nil : .number(100))
            change()
        case let .group(id):
            guard let kind = aim.groupKind(id) else { return [] }
            go()
            func pair(_ id: String) {
                guard let power = s.power(named: id) else { return }
                s.beginPair(power, at: p, from: subject); s.say("Choose the second kingdom.")
            }
            guard let v = aim.village(id) else {
                if kind == .kingdom {
                    row(1, "states.ally", "Ally", "states.ally", "person.2", "Pick an ally") { pair("states.ally") }
                    row(3, "states.war", "War", "states.war", "flag", "Pick a rival") { pair("states.war") }
                    row(4, "states.peace", "Peace", "states.peace", "leaf", "End all wars")
                }
                story()
                if let layer = TalesDomain.layer(for: kind), GodSession.colours.contains(layer) {
                    row(5, "show", "Show on map", "states.paint", "map", "Show \(layer.rawValue.lowercased())") {
                        s.show(layer); s.go(to: p)
                    }
                }
                change(); return rows
            }
            row(1, "towns.stock", "Send gift", "gifts.feed", "gift", "Give 10 grain", value: .cell(v.grain + 10, "grain"))
            story()
            let war = Deed(id: "states.war", name: "One rival", symbol: "flag", hint: "Pick a rival", picture: "states.war", slot: 0, whyNot: nil, children: []) {
                pair("states.war")
            }
            let all = Deed(id: "states.spite", name: "Everyone", symbol: "flame", hint: "Fight all", picture: "states.spite", slot: 2, whyNot: nil, children: []) { s.apply("states.spite", to: subject, at: p) }
            row(3, "war", "Start war…", "states.war", "flag", "Choose sides", why: v.kingdom == 0 ? "No kingdom" : nil, children: [war, all])
            let abandon = Deed(id: "hand.group.end", name: "Abandon", symbol: "house", hint: "Keep houses", picture: "towns.cut", slot: 0, whyNot: nil, children: []) { s.apply("hand.group.end", to: subject, at: p) }
            let raze = Deed(id: "hand.group.raze", name: "Demolish", symbol: "hammer", hint: "Clear houses", picture: "towns.raze", slot: 4, whyNot: nil, children: []) { s.apply("hand.group.raze", to: subject, at: p) }
            row(4, "abandon", "Abandon…", "towns.cut", "house", "End village", children: [abandon, raze])
            row(5, "borders", "Borders", "states.paint", "map", "Show villages") { s.show(.villages); s.go(to: p) }
            change()
            row(7, "towns.found", "Found near", "towns.found", "house", "Choose site") { s.go(to: p); if let tool = s.power(named: "towns.found") { s.choose(tool) } }
        case let .item(id):
            let item = aim.item(id)
            let loose: Bool = if case .ground? = item?.holder { true } else { false }
            let held = !loose && item?.clingy == true ? "Cannot drop" : nil
            pickUp(loose ? nil : "Not loose")
            row(1, "gifts.edit.mend", "Repair", "gifts.mend", "hammer", "Restore wear", why: item?.wear == 1 ? "Undamaged" : nil)
            story()
            let give = Deed(id: "giveNext", name: "Pick on map", symbol: "person", hint: "Click a person", picture: "hand.send", slot: 0, whyNot: nil, children: []) {
                s.drop(); s.shut(); s.giving = subject; s.say("Choose somebody to wear it.")
            }
            var recipients = [give]
            for who in s.view.chosen {
                let offer = aim.offer(id, to: who)
                guard offer != .refused, let face = aim.face(who) else { continue }
                let reason = offer == .clinging ? "Their gear clings" : nil
                recipients.append(Deed(id: "give.\(who.index)", name: face.name, symbol: "person", hint: "Give item", picture: "hand.spawn." + face.species, slot: recipients.count, whyNot: reason, children: []) {
                    if let reason { s.say(reason); return }
                    s.give(subject, to: .being(who), at: p)
                })
                if recipients.count == 8 { break }
            }
            row(3, "gifts.edit.give", "Give to…", "gifts.arm", "gift", "Choose wearer", why: held, children: recipients)
            row(4, "gifts.edit.remove", "Remove", "hand.erase", "eraser", "Erase item", why: held)
        case .tile:
            let ids = GodSession.pinOrder.compactMap { s.slots[$0] } + s.recent
            var seen: Set<String> = []
            for id in ids where rows.count < 8 && seen.insert(id).inserted {
                guard let power = s.power(named: id), power.needsHold || power.use != .instant && power.use != .toggle else { continue }
                row(rows.count, id, Families.short(power), id, "hand.raised", "Take tool") { s.choose(power) }
            }
        default: break
        }
        return rows
    }
}

struct ActionWheel {
    enum Press { case secondary, pick, reading }
    var subject: Subject, origin: CGPoint, anchor: CGPoint, press: Press
    var branch: String?, slot: Int?, leftCentre = false, dead = false
    static let feet: CGFloat = 18
    let opened = ProcessInfo.processInfo.systemUptime

    static let radius: CGFloat = 96
    static let margin = CGSize(width: 206, height: 130)
    static func effectOffset(_ c: CGPoint, in size: CGSize) -> CGFloat {
        c.y + 186 <= size.height ? 156 : -156
    }
    func obscures(_ rect: CGRect, in size: CGSize) -> Bool {
        let c = Self.centre(anchor, in: size)
        let x = max(0, max(rect.minX - c.x, c.x - rect.maxX))
        let y = max(0, max(rect.minY - c.y, c.y - rect.maxY))
        if hypot(x, y) <= Self.radius + 4 { return true }
        let caption = CGRect(x: c.x - 172, y: c.y + Self.effectOffset(c, in: size) - 28, width: 344, height: 56)
        return caption.intersects(rect) || (0..<8).contains { Self.labelArea($0, centre: c).intersects(rect) }
    }
    static func centre(_ p: CGPoint, in size: CGSize) -> CGPoint {
        let x = min(margin.width, size.width / 2), y = min(margin.height, size.height / 2)
        return CGPoint(x: min(size.width - x, max(x, p.x)).rounded(),
                       y: min(size.height - y, max(y, p.y)).rounded())
    }
    static func direction(_ p: CGPoint, from centre: CGPoint, deadZone: CGFloat = 40) -> Int? {
        let x = p.x - centre.x, y = p.y - centre.y
        guard hypot(x, y) >= deadZone else { return nil }
        // Halfway rays belong to the clockwise slice, even across north.
        let sector = atan2(x, -y) * 4 / .pi + 0.5
        return Int(floor(sector + 32 * CGFloat.ulpOfOne)) & 7
    }
    static func location(_ i: Int, label: Bool = false) -> CGPoint {
        let theta = CGFloat(i) * .pi / 4
        if label {
            let x: CGFloat = i.isMultiple(of: 2) ? 106 : 76
            let y: CGFloat = i.isMultiple(of: 2) ? 116 : 76
            return CGPoint(x: i == 0 || i == 4 ? 0 : i < 4 ? x : -x,
                           y: i == 2 || i == 6 ? 0 : i > 2 && i < 6 ? y : -y)
        }
        return CGPoint(x: (sin(theta) * 68).rounded(), y: (-cos(theta) * 68).rounded())
    }
    func hit(_ p: CGPoint, in size: CGSize) -> Int? {
        if press == .secondary { return Self.direction(p, from: origin) }
        let c = Self.centre(anchor, in: size)
        for i in 0..<8 {
            if Self.labelArea(i, centre: c).contains(p) { return i }
        }
        return Self.direction(p, from: c)
    }
    func contains(_ p: CGPoint, in size: CGSize) -> Bool {
        let c = Self.centre(anchor, in: size)
        if hypot(p.x - c.x, p.y - c.y) <= Self.radius + 4 { return true }
        guard let i = hit(p, in: size) else { return false }
        return Self.labelArea(i, centre: c).contains(p)
    }
    private static func labelArea(_ i: Int, centre: CGPoint) -> CGRect {
        let q = location(i, label: true)
        return CGRect(x: centre.x + q.x - (q.x < 0 ? 96 : q.x == 0 ? 48 : 0), y: centre.y + q.y - 14, width: 96, height: 28)
    }
}

extension GodSession {
    func wheelSubject(_ at: CGPoint, _ spot: Spot?) -> Subject? {
        let aim = desk.aim
        if let seat = spot?.seat {
            if let face = aim.face(row: seat.row, generation: seat.generation) { return .being(face.id) }
            if spot?.body?.kind != BodyKind.limb.rawValue { return nil }
        }
        if let loose = spot?.loose { return loose }
        if let spot, let site = aim.site(at: spot.ground) { return .structure(site.id) }
        if let label = labelHits.first(where: { $0.0.contains(at) }), aim.village(label.1) != nil { return .group(label.1) }
        guard let spot, let i = aim.land.index(spot.ground) else { return nil }
        let owner = aim.land.owner[i]
        if layer != .none, owner != 0, aim.village(owner) != nil { return .group(owner) }
        return .tile(i)
    }
    func isBody(_ subject: Subject) -> Bool {
        guard case let .being(id) = subject else { return false }
        return desk.aim.face(id)?.dead == true
    }
    func wheelRows(_ w: ActionWheel) -> [Deed] {
        let rows = Deeds.of(w.subject, in: self)
        if let id = w.branch { return rows.first { $0.id == id }?.children ?? [] }
        return rows
    }
    func wheelTitle(_ w: ActionWheel) -> String {
        let aim = desk.aim
        switch w.subject {
        case let .being(id):
            if view.chosen.count > 1 && view.chosen.contains(id) { return "\(view.chosen.count) chosen" }
            return aim.face(id)?.name ?? "Gone"
        case let .group(g): return aim.village(g)?.name ?? (page?.subject == w.subject ? page?.title : nil) ?? "Group"
        case let .structure(g): return aim.site(g)?.name ?? "Building"
        case let .item(g): return aim.item(g)?.name ?? "Item"
        case let .tile(i):
            if view.chosen.count > 1 { return "\(view.chosen.count) chosen" }
            let t = aim.land[i]
            return t.biome == .none || t.soil.isSea ? "\(t.soil)".capitalized : Lore.find(.biome, "\(t.biome)")?.name ?? "Land"
        default: return "Actions"
        }
    }
    func trackWheel() {
        guard let w = wheel else { return }
        let aim = desk.aim
        var point: CGPoint?
        switch w.subject {
        case let .being(id):
            guard let face = aim.face(id) else { wheel = nil; say("They are gone."); return }
            let (checked, body) = usher.tracked
            if checked, body == nil { wheel = nil; say("They are gone."); return }
            if face.dead != w.dead || body?.isDead == true && !w.dead {
                wheel = nil; open(w.subject); return
            }
            point = host.project(body?.place ?? face.place).map { CGPoint(x: $0.x, y: $0.y - ActionWheel.feet) }
        case .item, .structure, .group:
            guard let p = place(of: w.subject) else { wheel = nil; say("It is gone."); return }
            point = host.project(aim.point(p))
        default: break
        }
        if let point, w.anchor != point { wheel?.anchor = point }
    }
    func pointWheel(_ at: CGPoint) {
        guard let w = wheel else { return }
        let slot = w.hit(at, in: playSize)
        if w.branch != nil, slot == nil, w.leftCentre {
            wheel?.branch = nil; wheel?.leftCentre = false
        } else if slot != nil && !w.leftCentre { wheel?.leftCentre = true }
        if slot != w.slot { wheel?.slot = slot }
    }
    func pressWheel(_ at: CGPoint) {
        guard let w = wheel, w.contains(at, in: playSize) else { wheel = nil; return }
        wheel?.press = .pick
        wheel?.slot = w.hit(at, in: playSize)
    }
    func releaseWheel(_ at: CGPoint) {
        guard let w = wheel, w.press != .reading else { return }
        if w.press == .secondary, !w.leftCentre, w.hit(at, in: playSize) == nil,
           ProcessInfo.processInfo.systemUptime - w.opened < 0.24 {
            wheel?.press = .reading; return
        }
        if w.press == .pick, !w.contains(at, in: playSize) { wheel = nil; return }
        pickWheel(w.hit(at, in: playSize))
    }
    func pickWheel(_ slot: Int?) {
        trackWheel()
        guard let w = wheel else { return }
        if let slot {
            guard let deed = wheelRows(w).first(where: { $0.slot == slot }) else { wheel = nil; return }
            if deed.whyNot != nil { wheel?.slot = slot; wheel?.press = .reading; return }
            if deed.children.isEmpty { wheel = nil }
            deed.perform()
        } else if w.branch != nil {
            wheel?.branch = nil; wheel?.slot = nil; wheel?.leftCentre = false; wheel?.press = .reading
        } else {
            wheel = nil; open(w.subject)
        }
    }
    func wheelKey(_ key: Key) -> Bool {
        guard let w = wheel else { return false }
        let slots = wheelRows(w).map(\.slot).sorted()
        switch key.code {
        case .escape: wheel = nil
        case .enter, .space: pickWheel(w.slot)
        case .delete: if w.branch != nil { pickWheel(nil) } else { wheel = nil }
        case .char(let c):
            if let i = c.wholeNumberValue, slots.contains(i - 1) { wheel?.slot = i - 1 }
            else if c == "/" || (key.command && c == "k") { wheel = nil; search() }
            else if key.command { return false }
        case .left, .up, .right, .down, .tab:
            let back = key.code == .left || key.code == .up || key.code == .tab && key.shift
            if w.slot == nil && key.code == .tab { wheel?.slot = back ? slots.last : slots.first; return true }
            if let current = w.slot, let i = slots.firstIndex(of: current) {
                let n = i + (back ? -1 : 1)
                wheel?.slot = slots.indices.contains(n) ? slots[n] : nil
            } else {
                let start = key.code == .left ? 6 : key.code == .right ? 2 : key.code == .down ? 4 : 0
                wheel?.slot = slots.contains(start) ? start : back ? slots.last : slots.first
            }
        }
        return true
    }
    func openChoices(_ id: String, on subject: Subject) {
        if wheel?.subject != subject {
            let p = place(of: subject).flatMap { host.project(desk.aim.point($0)) } ?? pointerAt ?? .zero
            wheel = ActionWheel(subject: subject, origin: p, anchor: p, press: .reading, dead: isBody(subject))
        }
        wheel?.branch = id; wheel?.slot = nil; wheel?.leftCentre = false; wheel?.press = .reading
    }
    func place(of subject: Subject) -> SIMD2<Float>? {
        let aim = desk.aim
        switch subject {
        case let .being(id): if let p = aim.face(id)?.place { return SIMD2(p.x, p.y) }
        case let .structure(id): return aim.site(id)?.middle
        case let .group(id): return aim.groupPlace(id)
        case let .item(id):
            switch aim.item(id)?.holder {
            case let .being(b)?: return place(of: .being(b))
            case let .ground(t)?: return aim.land.middle(t)
            case let .group(g)?: return place(of: .group(g))
            case nil: break
            }
        case let .tile(i): return aim.land.middle(i)
        default: break
        }
        return page?.subject == subject ? page?.place : nil
    }
    func apply(_ id: String, to subject: Subject, at point: SIMD2<Float>, chosen: [BodyID] = [], value: Value? = nil, from: Subject? = nil) {
        var stroke = Stroke(id, at: point, from: from, hit: subject, value: value)
        stroke.chosen = chosen; stroke.isLast = true; desk.wield(stroke, inheriting: false); life.used += 1
    }
    func give(_ item: Subject, to subject: Subject, at p: SIMD2<Float>) { apply("gifts.edit.give", to: item, at: p, from: subject) }
}

/// Rasterise once, not once per pointer move. Each run is an integral number of two-point dots.
private struct Rim {
    var edge = Path(), face = Path(), light = Path(), marker = Path()
    var gold = Array(repeating: Path(), count: 8), high = Array(repeating: Path(), count: 8), low = Array(repeating: Path(), count: 8)
    var art = Array(repeating: Path(), count: 8)
    init() {
        let radius = ActionWheel.radius, dots = Int(radius / 2)
        let centres = (0..<8).map { ActionWheel.location($0) }
        for j in -dots..<dots {
            for i in -dots..<dots {
                let x = CGFloat(i) + 0.5, y = CGFloat(j) + 0.5, d = hypot(x, y)
                let dot = CGRect(x: radius + CGFloat(i * 2), y: radius + CGFloat(j * 2), width: 2, height: 2)
                if d < 20 {
                    let distance = hypot(x, 2 * y)
                    if distance >= 6.8 && distance < 8.2 { marker.addRect(dot.offsetBy(dx: -radius, dy: -radius)) }
                    continue
                }
                guard d < radius / 2 else { continue }
                let a = atan2(x, -y) * 4 / .pi + 0.5, slot = Int(floor(a)) & 7
                if d < 21 || d >= radius / 2 - 1 || abs(a - a.rounded()) * .pi / 4 * d < 0.7 {
                    edge.addRect(dot); continue
                }
                let centre = centres[slot]
                let cell = dot.offsetBy(dx: 24 - radius - centre.x, dy: 24 - radius - centre.y)
                if cell.minX >= 0, cell.minY >= 0, cell.maxX <= 48, cell.maxY <= 48 { art[slot].addRect(cell) }
                if d >= radius / 2 - 2 { light.addRect(dot); high[slot].addRect(dot) }
                else {
                    face.addRect(dot)
                    if d < 22 { low[slot].addRect(dot) } else { gold[slot].addRect(dot) }
                }
            }
        }
    }
}

/// Mouse events stay with the pad which got the press. VoiceOver invokes the same slot by name.
public struct GodWheel: View {
    let session: GodSession, god: GodTheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var opened = false
    private static let rim = Rim()
    public init(_ session: GodSession, theme: GodTheme) { self.session = session; god = theme }
    public var body: some View {
        GeometryReader { g in
            let _ = session.deskPass?("wheel")
            if let w = session.wheel {
                let rows = session.wheelRows(w), title = session.wheelTitle(w)
                let c = ActionWheel.centre(w.anchor, in: g.size)
                let active = rows.first { $0.slot == w.slot }
                let dx = w.anchor.x - c.x, dy = w.anchor.y - c.y
                Canvas { context, _ in
                    let radius = ActionWheel.radius
                    if hypot(dx, dy) > radius {
                        var line = Path(); let length = hypot(dx, dy)
                        line.move(to: CGPoint(x: c.x + radius * dx / length, y: c.y + radius * dy / length))
                        line.addLine(to: w.anchor)
                        context.stroke(line, with: .color(god.brassHi), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                    }
                    if case .being = w.subject {
                        context.translateBy(x: w.anchor.x.rounded(), y: w.anchor.y.rounded() + ActionWheel.feet)
                        context.fill(Self.rim.marker, with: .color(god.brassHi))
                    }
                }
                ZStack {
                    Canvas { context, _ in
                        let r = Self.rim
                        context.fill(r.edge, with: .color(god.edge))
                        context.fill(r.face, with: .color(god.surface)); context.fill(r.light, with: .color(god.light))
                        if let a = active, a.whyNot == nil {
                            context.fill(r.gold[a.slot], with: .color(god.brass)); context.fill(r.high[a.slot], with: .color(god.brassHi)); context.fill(r.low[a.slot], with: .color(god.brassLo))
                        }
                    }.frame(width: ActionWheel.radius * 2, height: ActionWheel.radius * 2)
                    Color.clear.frame(width: 72, height: 72).accessibilityElement()
                        .accessibilityLabel(w.branch == nil ? "Open \(title)" : "Back to \(title)")
                        .accessibilityAddTraits(.isButton).accessibilityAction { session.pickWheel(nil) }
                    ForEach(rows) { row in
                        let q = ActionWheel.location(row.slot)
                        let label = ActionWheel.location(row.slot, label: true)
                        let on = w.slot == row.slot && row.whyNot == nil
                        if let power = session.power(named: row.picture) {
                            picture(power).frame(width: 48, height: 48)
                                .clipShape(Self.rim.art[row.slot], style: FillStyle(antialiased: false))
                                .opacity(row.whyNot == nil ? 1 : 0.35)
                                .offset(x: q.x, y: q.y).accessibilityHidden(true)
                        }
                        Text(row.name).font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.85)
                            .foregroundStyle(on ? god.onInk : row.whyNot == nil ? god.ink : god.dim)
                            .padding(.horizontal, 7).frame(height: 20)
                            .background {
                                ZStack {
                                    Rectangle().fill(god.edge).padding(.vertical, 2)
                                    Rectangle().fill(god.edge).padding(.horizontal, 2)
                                    Rectangle().fill(on ? god.brass : god.surface).padding(2)
                                }
                            }
                            .frame(width: 96, alignment: label.x < 0 ? .trailing : label.x > 0 ? .leading : .center)
                            .offset(x: label.x + (label.x == 0 ? 0 : label.x < 0 ? -48 : 48), y: label.y)
                            .accessibilityLabel("\(row.slot + 1). \(row.name)")
                            .accessibilityHint(row.whyNot ?? row.hint).accessibilityAddTraits(.isButton)
                            .accessibilityAction { session.pickWheel(row.slot) }
                    }
                    VStack(spacing: 3) {
                        PixelTitle(active?.name ?? title)
                        Text(effect(active, title: title, wheel: w, empty: rows.isEmpty))
                            .font(.system(size: 12)).foregroundStyle(active?.whyNot == nil ? god.soft : god.warn)
                    }
                    .lineLimit(1).padding(.horizontal, 14).frame(maxWidth: 336).fixedSize(horizontal: true, vertical: false)
                    .frame(height: 48).background(PixelPanel(corners: false))
                    .offset(y: ActionWheel.effectOffset(c, in: g.size)).accessibilityHidden(true)
                }
                .frame(width: ActionWheel.radius * 2, height: ActionWheel.radius * 2).position(c).foregroundStyle(god.ink)
                .opacity(reduced || opened ? 1 : 0).offset(y: reduced || opened ? 0 : 4)
                .onAppear { withAnimation(reduced ? nil : .easeOut(duration: 0.12)) { opened = true } }
                .animation(reduced ? nil : .easeOut(duration: 0.08), value: w.branch)
                .accessibilityElement(children: .contain).accessibilityLabel("Actions for \(title)")
                .accessibilityAction(.escape) { session.wheel = nil }
            }
        }.environment(\.god, god).allowsHitTesting(false)
    }
    @ViewBuilder private func picture(_ power: Power) -> some View {
        let art = PowerPicture(power, size: 48)
        if art.portrait == nil, art.kind == nil, let icon = Pictures.icon(art.rows) {
            // A transformed SwiftUI Image can soften a 24-dot sprite during compositing.
            Canvas { context, size in
                context.withCGContext { c in
                    c.interpolationQuality = .none
                    c.translateBy(x: 0, y: size.height); c.scaleBy(x: 1, y: -1)
                    c.draw(icon, in: CGRect(origin: .zero, size: size))
                }
            }
        } else { art }
    }
    private func effect(_ deed: Deed?, title: String, wheel: ActionWheel, empty: Bool) -> String {
        if let deed { return "\(title) · \(deed.whyNot ?? deed.hint)" }
        if wheel.branch != nil { return "Choose an effect or return to the middle" }
        return empty ? "Pin or use tools to keep them here" : "Click the middle for details"
    }
}
