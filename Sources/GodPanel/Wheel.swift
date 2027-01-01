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
            guard let v = aim.village(id) else { return [] }
            go()
            row(1, "towns.stock", "Send gift", "gifts.feed", "gift", "Give 10 grain", value: .cell(v.grain + 10, "grain"))
            story()
            let war = Deed(id: "states.war", name: "One rival", symbol: "flag", hint: "Pick a rival", picture: "states.war", slot: 0, whyNot: nil, children: []) {
                if let power = s.power(named: "states.war") { s.beginPair(power, at: p, from: subject); s.say("Choose the second kingdom.") }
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
            let give = Deed(id: "giveNext", name: "Choose", symbol: "person", hint: "Click a person", picture: "hand.spawn.human", slot: 0, whyNot: nil, children: []) {
                s.drop(); s.shut(); s.giving = subject; s.say("Choose somebody to wear it.")
            }
            var recipients = [give]
            for who in s.view.chosen.prefix(7) {
                guard let face = aim.face(who), !face.dead else { continue }
                recipients.append(Deed(id: "give.\(who.index)", name: face.name, symbol: "person", hint: "Give item", picture: "hand.spawn." + face.species, slot: recipients.count, whyNot: nil, children: []) { s.give(subject, to: .being(who), at: p) })
            }
            row(3, "gifts.edit.give", "Give to…", "gifts.arm", "gift", "Choose wearer", why: held, children: recipients)
            row(4, "gifts.edit.remove", "Remove", "hand.erase", "eraser", "Erase item", why: held)
        case .tile:
            let ids = GodSession.pinOrder.compactMap { s.slots[$0] } + s.recent
            var seen: Set<String> = []
            for id in ids where rows.count < 8 && seen.insert(id).inserted {
                guard let power = s.power(named: id), power.use != .instant, power.use != .toggle else { continue }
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
    var branch: String?, slot: Int?, leftCentre = false
    let opened = ProcessInfo.processInfo.systemUptime
}

extension GodSession {
    func openChoices(_ id: String, on subject: Subject) {
        if wheel?.subject != subject {
            let p = place(of: subject).flatMap { host.project(desk.aim.point($0)) } ?? pointerAt ?? .zero
            wheel = ActionWheel(subject: subject, origin: p, anchor: p, press: .reading)
        }
        wheel?.branch = id; wheel?.slot = nil; wheel?.leftCentre = false; wheel?.press = .reading
    }
    func place(of subject: Subject) -> SIMD2<Float>? {
        let aim = desk.aim
        switch subject {
        case let .being(id): if let p = aim.face(id)?.place { return SIMD2(p.x, p.y) }
        case let .structure(id): return aim.site(id)?.middle
        case let .group(id): return aim.village(id)?.middle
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
