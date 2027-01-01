import AppKit
import GodWorld
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WorldSim

@MainActor @Observable final class QuickHands {
    var newsTarget: SIMD2<Float>?, openNews: (() -> Void)?
    var power: Power?, subject: Subject?
    private var released = false
    func begin(_ p: Power?, _ thing: Subject?) -> NSItemProvider {
        power = p; subject = thing; released = false
        // Only powers publish a meaningful string. People and objects never leave the session.
        return NSItemProvider(object: (p?.id ?? "God Box") as NSString)
    }
    func finishDragIfReleased() {
        guard power != nil || subject != nil else { return }
        // Give AppKit's performDrop its turn before retiring a cancelled drag.
        if NSEvent.pressedMouseButtons & 1 == 0 {
            if released { clearDrag() } else { released = true }
        }
    }
    func clearDrag() { power = nil; subject = nil; released = false }
}

extension View {
    @MainActor func godDrag(_ p: Power, in s: GodSession) -> some View {
        onDrag { s.quick.begin(p, nil) }
    }
    @MainActor @ViewBuilder func godDrag(_ subject: Subject?, in s: GodSession) -> some View {
        switch subject {
        case .being?, .item?: onDrag { s.quick.begin(nil, subject) }
        default: self
        }
    }
    @MainActor public func acceptGodDrop(_ s: GodSession) -> some View {
        onDrop(of: [UTType.plainText], isTargeted: nil) { _, at in s.receiveDrop(at) }
    }
}

extension GodSession {
    func receiveDrop(_ at: CGPoint) -> Bool {
        defer { quick.clearDrag() }
        guard !acting, !hasWheel, view.driven.isEmpty, let spot = pointed(at, inspecting: true),
              let tile = desk.aim.land.index(spot.ground) else { return false }
        if let subject = quick.subject {
            switch subject {
            case let .being(id):
                guard let p = place(of: subject) else { return false }
                var start = Stroke("hand.lift", at: p, hit: subject); start.chosen = [id]
                var end = Stroke("hand.lift", at: spot.ground, isFirst: false); end.isLast = true
                usher.hand(start); usher.hand(end); life.used += 1
            case .item:
                if let seat = spot.seat {
                    guard let face = desk.aim.face(row: seat.row, generation: seat.generation), !face.dead else { return false }
                    give(subject, to: .being(face.id), at: spot.ground)
                } else { give(subject, to: .tile(tile), at: spot.ground) }
            default: return false
            }
            return true
        }
        guard let power = quick.power else { return false }
        if power.id.hasPrefix("city.") { host.cityDeed(power.id, at); return true }
        switch power.use {
        case .instant, .toggle: say("Click \(power.name) to use it everywhere."); return false
        case .pair, .hold, .sling:
            if self.power != power { take(power) }
            down(at); up(at); return true
        case .brush, .click, .basket:
            var stroke = self.stroke(power, spot, last: true)
            stroke.amount = 1; stroke.brush.radius = 0
            if let seat = spot.seat, let f = desk.aim.face(row: seat.row, generation: seat.generation) { stroke.hit = .being(f.id) }
            if power.requiresPerson(second: false) && stroke.hit == nil { say("Choose somebody first."); return false }
            desk.wield(stroke, singular: power.aim == .person, inheriting: false); life.used += 1
            return true
        }
    }
}
