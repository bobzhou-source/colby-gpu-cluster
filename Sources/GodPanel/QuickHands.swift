import AppKit
import GodWorld
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WorldSim

@MainActor @Observable final class QuickHands {
    var stop: Int?
    var adds = false
    var toggle: BodyID?
    var look = 0
    var erasing = false
    var restoreOnRelease = false
    var previous: Power?
    var takingPicture = false
    var power: Power?
    var subject: Subject?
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
        if power.needsHold {
            choose(power); say("Hold to use this power."); return true
        }
        switch power.use {
        case .instant, .toggle: take(power); return true
        case .pair:
            choose(power); down(at); up(at); return true
        case .hold, .sling:
            choose(power); say(power.use == .hold ? "Hold to use this power." : "Drag and release to throw."); return true
        case .brush, .click, .basket:
            if power.id.hasPrefix("city.") { host.cityDeed(power.id, at); return true }
            var stroke = self.stroke(power, spot, last: true)
            stroke.amount = 1; stroke.brush = Brush(radius: 0)
            if let seat = spot.seat, let f = desk.aim.face(row: seat.row, generation: seat.generation) { stroke.hit = .being(f.id) }
            if power.requiresPerson(second: false) && stroke.hit == nil { say("Choose somebody first."); return false }
            if power.id == "hand.magnet", let loose = spot.loose { stroke.hit = loose }
            desk.wield(stroke, singular: power.aim == .person, inheriting: false); life.used += 1
            return true
        }
    }
}

extension GodSession {
    func person(_ spot: Spot?) -> AimWorld.Face? {
        guard let seat = spot?.seat else { return nil }
        return desk.aim.face(row: seat.row, generation: seat.generation)
    }
    func toggleChoice(_ id: BodyID) {
        var chosen = desk.view.chosen
        if chosen.isEmpty, let old = chosenBeing { chosen = [old] }
        if let i = chosen.firstIndex(of: id) { chosen.remove(at: i) } else { chosen.append(id) }
        quick.look &+= 1; letGo(); desk.choose(chosen); refresh()
    }
    func chooseKind(_ at: CGPoint) -> Bool {
        guard let face = person(pointed(at, inspecting: true)), !face.dead else { return false }
        let bounds = CGRect(origin: .zero, size: playSize)
        let ids = desk.aim.companions(of: face.id) { p in host.project(p).map { bounds.contains($0) } ?? false }
        guard !ids.isEmpty else { return false }
        quick.look &+= 1; letGo(); desk.choose(ids); refresh(); return true
    }
    func sample(_ at: CGPoint) {
        guard let spot = pointed(at, inspecting: true) else { return }
        let aim = desk.aim
        func takeFirst(_ ids: String...) {
            guard let p = ids.lazy.compactMap({ self.power(named: $0) }).first else { say("There is no tool for that."); return }
            shut(); choose(p); say(p.name)
        }
        if let who = person(spot) { takeFirst("hand.spawn." + who.species) }
        else if let x = aim.site(at: spot.ground) { takeFirst("towns.raise." + x.kind, "life.place." + x.kind, "ruin." + x.kind) }
        else if let i = aim.land.index(spot.ground) {
            let t = aim.land[i]
            if t.cover != .none, let p = power(named: "land.\(t.cover)") ?? power(named: "ruin.\(t.cover)") { takeFirst(p.id) }
            else if t.growth != .none, let p = power(named: "land.plant.\(t.growth)") { takeFirst(p.id) }
            else if t.biome != .none, t.soil.isFertile { takeFirst("land.seed.\(t.biome)", "land.\(t.soil)") }
            else { takeFirst("land.\(t.soil)") }
        }
    }
    func jump(back: Bool) {
        let stars = desk.aim.favourites, news = prayer != nil || headline?.place != nil ? 1 : 0, n = stars.count + news
        guard n > 0 else { say("No recent news or favourites yet."); return }
        let i = ((quick.stop ?? (back ? 0 : -1)) + (back ? -1 : 1) + n) % n
        quick.stop = i
        if i < news { if let prayer { visitPrayer(prayer) } else { readHeadline() } }
        else { let thing = stars[i - news]; go(to: place(of: thing)); link(thing) }
    }
    func picture(copy: Bool = false) {
        guard !quick.takingPicture else { return }
        quick.takingPicture = true
        host.photograph { [weak self] image in
            guard let self else { return }
            guard let image else { quick.takingPicture = false; say("The view isn't ready yet."); return }
            if copy {
                quick.takingPicture = false
                let board = NSPasteboard.general; board.clearContents()
                say(board.writeObjects([NSImage(cgImage: image, size: .zero)]) ? "Picture copied." : "Could not copy the picture.")
                return
            }
            Task {
                let message = await Task.detached(priority: .utility) {
                    do {
                        let dir = try FileManager.default.url(for: .picturesDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appending(path: "God Box", directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let file = dir.appending(path: "God Box \(Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")) \(UUID().uuidString.prefix(4)).png")
                        guard let writer = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else { return "Cannot write to Pictures." }
                        CGImageDestinationAddImage(writer, image, nil)
                        return CGImageDestinationFinalize(writer) ? "Picture saved in Pictures › God Box." : "Could not save the picture."
                    } catch { return error.localizedDescription }
                }.value
                self.quick.takingPicture = false; self.say(message)
            }
        }
    }
}

/// Camera-relative notices. Keep the world clickable everywhere but on a visible portrait.
public struct GodDirections: View {
    let session: GodSession, god: GodTheme
    public init(_ session: GodSession, theme: GodTheme) { self.session = session; god = theme }
    struct Way: Identifiable {
        var id: Subject, title: String, face: AimWorld.Face?, at: CGPoint, angle: Angle, place: SIMD2<Float>
        var request: PrayerSight?
    }
    public var body: some View {
        GeometryReader { g in
            let _ = session.deskPass?("directions")
            if !session.hasWheel, !session.acting, !session.isHidden, session.room == nil, session.view.driven.isEmpty,
               session.following || session.prayer != nil || session.headline?.place != nil || !session.desk.aim.favourites.isEmpty {
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    ForEach(ways(g.size)) { way in
                        Button {
                            if let request = way.request { session.visitPrayer(request) }
                            else if way.id == .world { session.readHeadline() }
                            else {
                                let keep = session.following && session.subject == way.id
                                session.go(to: way.place); session.open(way.id)
                                if keep { session.follow() }
                            }
                        } label: {
                            ZStack {
                                if let request = way.request { PrayerFace(session: session, request: request, size: 32) }
                                else if let f = way.face { FigureView(kind: f.kind, look: f.look, size: 32) }
                                else { PixelTitle("!").foregroundStyle(god.ink) }
                                Path { p in
                                    for j in 0...2 { p.addRect(CGRect(x: 38 - 2 * j, y: 21 - 2 * j, width: 2, height: 2 + 4 * j)) }
                                }.fill(way.face?.danger == true ? god.bad : god.brassHi).rotationEffect(way.angle)
                            }.frame(width: 44, height: 44).background(PixelPanel(corners: false))
                        }.buttonStyle(.plain).accessibilityLabel("Go to \(way.title)").help(way.title).position(way.at)
                    }
                }
            }
        }.environment(\.god, god)
    }
    func ways(_ size: CGSize) -> [Way] {
        let aim = session.desk.aim, screen = CGRect(origin: .zero, size: size)
        let left: CGFloat = 30, right = size.width - 30, top: CGFloat = session.showsMap ? 166 : 76
        let bottom = size.height - (session.power == nil ? 112 : 148) - (session.slots.isEmpty ? 0 : 32)
        guard right > left, bottom > top else { return [] }
        let c = CGPoint(x: (right + left) / 2, y: (top + bottom) / 2)
        var result: [Way] = []
        func add(_ subject: Subject, _ p: SIMD3<Float>, _ name: String, _ face: AimWorld.Face?, request: PrayerSight? = nil) {
            guard let point = session.host.project(p), !screen.contains(point) else { return }
            let dx = point.x - c.x, dy = point.y - c.y
            let scale = max(abs(dx) / (right - c.x), abs(dy) / (bottom - c.y))
            let edge = CGPoint(x: c.x + dx / scale, y: c.y + dy / scale)
            let horizontal = abs(dx / scale) < right - c.x - 1
            for i in 0...max(1, Int(max(size.width, size.height) / 22)) {
                let delta = CGFloat((i + 1) / 2 * (i.isMultiple(of: 2) ? 44 : -44))
                let x = min(right, max(left, edge.x + (horizontal ? delta : 0)))
                let y = min(bottom, max(top, edge.y + (horizontal ? 0 : delta)))
                let bounds = CGRect(x: x - 22, y: y - 22, width: 44, height: 44)
                guard !(size.width >= 700 && x > right - 50 && y < 186),
                      !session.panelRects.contains(where: { $0.intersects(bounds) }),
                      !result.contains(where: { abs(x - $0.at.x) < 43 && abs(y - $0.at.y) < 43 }) else { continue }
                result.append(Way(id: subject, title: name, face: face, at: CGPoint(x: x.rounded(), y: y.rounded()), angle: .radians(atan2(dy, dx)), place: [p.x, p.y], request: request)); return
            }
        }
        let watch = session.following ? session.chosenBeing ?? session.view.chosen.first : nil
        if let watch, let f = aim.face(watch) { add(.being(watch), session.followed ?? f.place, f.name, f) }
        let prayer = session.prayer
        if let prayer { add(.world, aim.point(prayer.place), prayer.name + "’s prayer", nil, request: prayer) }
        else if let at = session.headline?.place { add(.world, aim.point(at), "Latest news", nil) }
        for case let .being(id) in aim.favourites where id != watch && prayer?.subject != .being(id) {
            if let f = aim.face(id), f.danger { add(.being(id), f.place, f.name + " is in danger", f) }
        }
        return result
    }
}
