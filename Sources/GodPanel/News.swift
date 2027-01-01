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
