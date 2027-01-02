import GodWorld
import SwiftUI
import WorldSim

struct NewsPortrait: View {
    let session: GodSession, event: Happening, size: CGFloat
    var body: some View {
        if let raw = event.portrait, let kind = BodyKind(rawValue: raw) {
            FigureView(kind: kind, look: event.look ?? 0, size: size, coat: event.coat ?? 0, metal: event.metal ?? 0)
        } else if let flag = event.banner { BannerView(flag, size: size) }
        else {
            let tool = switch event.section {
            case .rulers: "states.crown"
            case .favourites: "hand.favourite"
            case .places: "hand.village"
            case .wars: "states.war"
            case .houses: "towns.found"
            case .beliefs: "states.dust.faith"
            case .horrors: "hand.spawn.zombie"
            case .disasters: Age.allCases.first { event.text.contains($0.title) }.map { "sky.age." + $0.rawValue } ?? "ruin.meteor"
            case .god: "hand.magnet"
            }
            if let p = session.power(named: tool) {
                PowerPicture(p, size: size == 40 ? 48 : size).frame(width: size, height: size)
            } else { PixelIcon(rows: Art.room(.chronicle), size: size) }
        }
    }
}

struct PrayerFace: View {
    let session: GodSession, request: PrayerSight, size: CGFloat
    var body: some View {
        if let raw = request.portrait, let kind = BodyKind(rawValue: raw) {
            FigureView(kind: kind, look: request.look ?? 0, size: size, coat: request.coat ?? 0, metal: request.metal ?? 0)
        } else if case let .being(id) = request.subject, let face = session.desk.aim.face(id) {
            FigureView(kind: face.kind, look: face.look, size: size)
        }
    }
}

/// The same request lives on in the book after its notice has gone away.
struct PrayerLine: View {
    let session: GodSession, request: PrayerSight, onDesk: Bool, compact: Bool
    @Environment(\.god) private var god
    @FocusState private var focused: Bool
    @State private var hovering = false
    private var byline: String { request.line.isEmpty ? request.name : request.name + " · " + request.line }
    var body: some View {
        HStack(spacing: 8) {
            PrayerFace(session: session, request: request, size: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(request.words).font(.plain.weight(.semibold)).foregroundStyle(god.ink)
                    Text(byline).font(.small).foregroundStyle(god.soft)
                    if let hint = request.hint { Text(hint).font(.small).foregroundStyle(god.soft) }
                }.lineLimit(onDesk ? 2 : nil).fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore).accessibilityLabel("Prayer from \(byline): \(request.words)\(request.hint.map { " " + $0 } ?? "")")
                    .deskTip(request.words, byline, action: "Prayers are kept in Story, under You.")
                if compact { actions }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !compact { actions }
        }.onHover { hovering = $0 }
            .onChange(of: hovering || focused) { _, reading in
                if onDesk { session.readingPrayer = reading ? request.id : nil }
            }
            .onDisappear { if onDesk && session.readingPrayer == request.id { session.readingPrayer = nil } }
            .onChange(of: request.id, initial: true) { if !onDesk { session.desk.sawPrayer(request.id) } }
            .deskID("prayer.\(request.id)")
    }
    private var actions: some View {
        HStack(spacing: 4) {
            Button("Go there") { session.visitPrayer(request) }
                .accessibilityLabel("Go to \(request.name)").deskID("prayer.go.\(request.id)")
                .deskTip("Go there", onDesk ? "N centres the view on this prayer." : "Centre the view on this prayer.")
            if let p = session.suggestion(request) {
                let name = request.powerName ?? p.name
                Button(Families.short(p)) { session.prepare(request) }
                    .accessibilityLabel("Take \(name) into your hand").accessibilityHint("Click in the world to use it.")
                    .deskTip(name, onDesk ? "K takes this power. Click in the world to use it." : "Go there with this power in hand.")
                    .deskID("prayer.take.\(request.id)")
            }
            if onDesk {
                Button("Later") { session.dismiss(request) }.accessibilityLabel("Hide this prayer")
                    .deskTip("Later", "Find this prayer again in Story, under You.").deskID("prayer.later")
            }
        }.buttonStyle(PixelButton(inset: 8)).fixedSize().focused($focused)
    }
}

struct NewsPlate: View {
    let session: GodSession, event: Happening
    @Environment(\.god) private var god
    var body: some View {
        Button { session.readHeadline() } label: {
            HStack(spacing: 8) {
                NewsPortrait(session: session, event: event, size: 32).accessibilityHidden(true)
                Text(event.text).font(.plain).foregroundStyle(god.ink).lineLimit(1).truncationMode(.tail)
            }.padding(.horizontal, 10).frame(height: 44).frame(maxWidth: 360).contentShape(.rect)
        }.buttonStyle(.plain).deskID("news").deskTip(event.text, event.place != nil ? "Go there." : "Open in the book.")
    }
}
