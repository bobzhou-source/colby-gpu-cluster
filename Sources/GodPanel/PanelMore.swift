import GodWorld
import SwiftUI

struct ChosenDrawer: View {
    let session: GodSession
    var body: some View {
        if let id = session.chosenBeing ?? session.view.chosen.first {
            Flow {
                ForEach([("Overview", "Who"), ("Traits and health", "Body"), ("Gear", "Gear"), ("Mind", "Mind"), ("Family and plots", "Ties"), ("Memories", "Past")], id: \.1) { label, tab in
                    Button(label) { session.tab = nil; session.open(.being(id), tab: tab) }.buttonStyle(.desk)
                }
                Button("Porch light") { session.favourite(.being(id)) }.buttonStyle(.desk)
                Button("Follow") { session.follow() }.buttonStyle(.desk(isOn: session.following))
                Button("Step in") { session.possess() }.buttonStyle(.desk)
            }
        }
    }
}

struct SetupDrawer: View {
    let session: GodSession
    var body: some View {
        if !session.view.setups.isEmpty, let p = session.power(named: "hand.kept") {
            Text("Kept set-ups").font(.plain.weight(.semibold))
            Flow {
                ForEach(Array(session.view.setups.enumerated()), id: \.offset) { index, name in
                    Button { session.desk.wield(Stroke("hand.world.kept", hit: .world, value: .text(String(index)))); session.drop(); session.take(p) }
                    label: { Label(name, systemImage: "shippingbox") }.buttonStyle(.desk)
                }
            }
        }
    }
}

extension GodSession {
    static let markPowers: [Mark.Kind: String] = [.name: "names", .mood: "moods", .task: "tasks", .species: "kinds", .status: "statuses", .favourite: "lights", .arrow: "threads", .family: "threads", .love: "threads"]
    func displays(_ m: Mark) -> Bool {
        if m.kind == .arrow, m.text.isEmpty, power != nil { return true }
        if m.kind == .status, m.text == "?", view.switches.contains("unknown") { return true }
        return marksShown.contains(m.kind)
    }
}
