import GodWorld
import SwiftUI
import WorldSim

private struct PanelFrames: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}
extension View {
    func reservesMapSpace() -> some View {
        anchorPreference(key: PanelFrames.self, value: .bounds) { [$0] }
    }
}

/// The desk of the god: clock, drawers of powers, map and windows over the scene. It speaks only to the `Desk`, through its session.
public struct GodPanel: View { @Bindable var session: GodSession; let theme: GodTheme
    @State private var over: Power?
    public init(_ s: GodSession, theme: GodTheme) { (session, self.theme) = (s, theme) }
    public var body: some View { GeometryReader { g in let isLarge = g.size.width >= 760
            ZStack(alignment: .topLeading) {
                if session.isHidden { SignButton("rectangle.bottomthird.inset.filled", "Show the desk (H)") { session.isHidden = false }.background(theme.surface, in: .rect(cornerRadius: 8)).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing) }
                else { desk(g.size, isLarge).environment(\.wideDesk, isLarge) } } }.tipLayer(session).environment(\.god, theme).font(.plain).monospacedDigit().foregroundStyle(theme.ink).tint(theme.brass)
            .overlayPreferenceValue(PanelFrames.self) { panels in
                GeometryReader { proxy in
                    Color.clear.onChange(of: panels.map { proxy[$0].insetBy(dx: -4, dy: -4) }, initial: true) { _, rects in
                        session.panelRects = rects
                    }
                }.allowsHitTesting(false)
            }
            .task(id: ObjectIdentifier(session)) { while !Task.isCancelled { session.tick(); try? await Task.sleep(for: .milliseconds(50)) } } }
    private func desk(_ size: CGSize, _ isLarge: Bool) -> some View {
        let room = session.browsing ? nil : session.room
        return VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                HStack(alignment: .top, spacing: 6) {
                    ClockPlate(session: session).plate(theme).reservesMapSpace()
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 8) {
                        ToolPlate(session: session).plate(theme).reservesMapSpace()
                        ZoomPlate(session: session).plate(theme).reservesMapSpace()
                    }
                }.padding(8)
                if session.showsMap && room == nil && !session.browsing {
                    MapPlate(session: session, width: min(460, size.width - 76)).plate(theme).reservesMapSpace()
                        .padding(.top, isLarge ? 54 : 78).padding(.trailing, 50)
                }
                if let room {
                    window(room).frame(maxWidth: isLarge ? (session.book == nil ? 448 : 660) : .infinity)
                        .plate(theme).reservesMapSpace().padding(.top, isLarge ? 56 : 76).padding(.bottom, 8)
                        .padding(.leading, 8).padding(.trailing, 50)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            if isLarge || room == nil {
                if !session.view.driven.isEmpty { DrivePlate(session: session).padding(10).frame(maxWidth: .infinity).background(theme.surface).reservesMapSpace() }
                else {
                    PowerDesk(session: session, width: min(size.width, 980), isLarge: isLarge, over: $over)
                        .frame(maxWidth: .infinity).background(theme.surface).overlay(alignment: .top) { Rectangle().fill(theme.line).frame(height: 1) }.reservesMapSpace()
                }
            }
        }.overlay(alignment: .topLeading) {
            FirstHints(session: session).padding(.top, isLarge ? 80 : 76).padding(.leading, 8)
        }.overlay(alignment: .bottom) {
            if let family = session.choosing {
                let keep: CGFloat = isLarge ? 56 : 48
                let dragging = session.draggedPower != nil
                VStack(spacing: 0) {
                    if dragging { QuickTools(session: session, over: $over).background(theme.surface) }
                    FamilyPicker(session: session, family: family, available: CGSize(width: size.width, height: size.height - keep - (dragging ? 34 : 0)))
                }.reservesMapSpace().padding(.bottom, keep).id(family.id)
            }
        }
    }
    private func window(_ r: GodSession.Room) -> some View { VStack(spacing: 0) {
        if r == .basket {
            HStack(spacing: 8) {
                if let p = session.power { PowerPicture(p, size: 20) }
                Text(session.power?.name ?? "Set up").font(.head).foregroundStyle(theme.ink)
                Spacer()
                Button("Paint with it") { session.shut() }.buttonStyle(.desk)
                Button("Close") { session.close() }.buttonStyle(.desk)
            }.padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6).background(theme.raised.opacity(0.5))
        }
        Group {
            switch r {
            case .page: PageRoom(session: session)
            case .basket: BasketRoom(session: session)
            default: BookView(session: session)
            }
        }.frame(maxWidth: .infinity)
    } }
}
extension View { func plate(_ t: GodTheme) -> some View { background(t.surface, in: .rect(cornerRadius: 10)).clipShape(.rect(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(t.line)).shadow(color: .black.opacity(0.18), radius: 6, y: 2) } }

struct ClockPlate: View { let session: GodSession; @Environment(\.god) private var god
    static func time(_ h: Double) -> String { let m = Int(h * 60) % 1440; return String(format: "%02d:%02d", m / 60, m / 10 % 6 * 10) }
    var body: some View { let v = session.view; VStack(alignment: .leading, spacing: 0) {
            Button { session.toggle(.ages) } label: { HStack(spacing: 5) { Image(systemName: !v.isNight ? "sun.max" : v.isBloodMoon ? "moon.fill" : v.isFullMoon ? "moon.circle" : "moon").foregroundStyle(god.brass); Text("Year \(Int(v.year))").fontWeight(.semibold).foregroundStyle(god.ink); Text(Self.time(v.hour)).foregroundStyle(god.soft); Text(v.age.title).foregroundStyle(god.soft) }.font(.plain).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal, 8).frame(height: 28).contentShape(.rect) }.buttonStyle(.plain).deskTip(v.age.title, v.age.line, action: "Click to choose or pause an age.")
            HStack(spacing: 0) { SignButton(session.speed == 0 ? "play.fill" : "pause.fill", session.speed == 0 ? "Play (Space)" : "Pause (Space)", isOn: session.speed == 0) { session.pause() }
                let i = session.speedIndex, speeds = GodSession.speeds
                Stepper(value: Binding { i } set: { session.setSpeed(speeds[$0]) }, in: 0...(speeds.count - 1)) {
                    Text(speeds[i] == 0.5 ? "½×" : "\(Int(speeds[i]))×").font(.plain).foregroundStyle(god.brass).frame(width: 34)
                }.fixedSize().accessibilityLabel("Speed").accessibilityValue("\(speeds[i].formatted()) times as fast").deskTip("Speed", "Time passes at \(speeds[i].formatted())×.", action: "Use the stepper, comma or period.")
            }.padding(.horizontal, 4).padding(.bottom, 4)
        }
    }
}
struct ToolPlate: View { let session: GodSession
    var body: some View { HStack(spacing: 0) {
        SignButton("arrow.uturn.backward", "Undo (U)", hint: session.view.canUndo ? "Take back the last stroke." : "There is no stroke to take back yet.") { session.desk.undo() }.disabled(!session.view.canUndo).opacity(session.view.canUndo ? 1 : 0.4)
        Button("Map") { session.toggleMap() }.buttonStyle(.desk(isOn: session.showsMap && session.room == nil && !session.browsing))
            .deskID("Map").deskTip("Map (M)", "Colour this world and choose its signs.")
        Button("World") { if session.book == nil { session.openBook() } else { session.close() } }
            .buttonStyle(.desk(isOn: session.book != nil)).deskID("World").deskTip("World", "Story, people, rules and saved worlds.")
        Button { session.leave() } label: { HStack(spacing: 3) { Image(systemName: "arrow.left"); Text("Live city") } }
            .buttonStyle(.desk).padding(.leading, 4)
            .deskID("Live city").disabled(session.isSaving).deskTip("Live city", session.isSaving ? "Wait for this world to finish saving." : "Save and return to the live city.")
    }.fixedSize().padding(4) }
}
struct ZoomPlate: View { let session: GodSession
    var body: some View { VStack(spacing: 0) {
        SignButton("plus", "Zoom in (+)") { session.host.zoom(1.25) }
        SignButton("minus", "Zoom out (−)") { session.host.zoom(0.8) }
        Button { session.fit() } label: { Text("Fit").frame(width: 28, height: 28).contentShape(.rect) }.buttonStyle(.plain).deskTip("Fit", "Bring the whole world into view.")
    }.padding(3) }
}
struct MapPlate: View { let session: GodSession, width: CGFloat; @Environment(\.god) private var god
    static let marks: [(Mark.Kind, String)] = [(.name, "Names"), (.king, "Kings"), (.leader, "Leaders"), (.army, "Armies"), (.battle, "Battles"), (.boat, "Boats"), (.plot, "Plots"), (.favourite, "Favourites"), (.mood, "Moods"), (.task, "What they do"), (.speech, "Talk"), (.coin, "Trade"), (.arrow, "Where they go"), (.species, "Species"), (.status, "Conditions"), (.capture, "Captures"), (.love, "Love"), (.family, "Families"), (.fight, "Fights")]
    static let groups: [(title: String, icon: String, layers: [Layer])] = [
        ("Land", "mountain.2", [.biomes, .warmth, .sickness]),
        ("People", "person.2", [.crowds, .families, .cultures, .religions, .languages]),
        ("Kingdoms", "crown", [.kingdoms, .villages, .alliances, .clans]),
        ("Conflict", "shield", [.armies, .wars, .plots]),
        ("Mine", "star", [.favourites, .beings, .makes])
    ]
    @State private var signs = false
    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(Self.groups.indices, id: \.self) { i in
                    let g = Self.groups[i]
                    group(g.title, g.icon, !signs && g.layers.contains(session.layer)) {
                        if !signs && g.layers.contains(session.layer) { session.show(.none) }
                        else { session.show(session.lastLayers[i] ?? g.layers[0]) }
                        signs = false
                    }.deskTip(g.title, g.layers.map(\.rawValue).joined(separator: " · "), action: "Click again to turn off.")
                }
                group("Signs", "flag", signs) { signs.toggle() }.deskTip("Signs", "Choose the names and signs that float above the world.")
            }
            if signs {
                Flow(gap: 3) {
                    ForEach(Self.marks, id: \.0) { k, title in
                        let on = session.marksShown.contains(k)
                        option(title, on, check: true) { session.setMark(k, !on) }
                    }
                    if let p = session.power(named: "tales.unknown") {
                        option(p.name, session.isOn(p), check: true) { session.take(p) }
                    }
                }
            } else if let i = session.mapGroup {
                HStack(spacing: 2) {
                    ForEach(Self.groups[i].layers, id: \.self) { layer in
                        option(layer.rawValue, session.layer == layer) { session.show(layer == session.layer ? .none : layer) }
                    }
                }
                if let scale = Self.scales[session.layer] {
                    HStack(spacing: 14) {
                        ForEach(scale, id: \.0) { word, colour in
                            HStack(spacing: 4) { Rectangle().fill(Color(rgb: colour)).frame(width: 11, height: 8); Text(word) }
                        }
                    }.font(.small)
                }
            }
        }.frame(width: width).padding(5)
    }
    static let scales: [Layer: [(String, UInt32)]] = [
        .warmth: [("Cold", 0x1E87FF), ("Mild", 0xE6EBFF), ("Hot", 0xFF1E00)],
        .crowds: [("Few", 0x503C40), ("Some", 0xA76E40), ("Crowded", 0xFFA040)],
        .sickness: [("Exposed", 0x9BD45A), ("Tainted", 0x4E9A45), ("Sick", 0xD1493F)]
    ]
    private func group(_ title: String, _ icon: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 14)).frame(height: 16)
                Text(title).font(.system(size: 11, weight: .medium)).fontWidth(.condensed).lineLimit(1)
            }.foregroundStyle(on ? god.brass : god.ink).frame(maxWidth: .infinity, minHeight: 38)
                .background(on ? god.brass.opacity(0.15) : god.raised, in: .rect(cornerRadius: 5)).contentShape(.rect)
        }.buttonStyle(.plain).deskID("map.group.\(title)").accessibilityAddTraits(on ? .isSelected : [])
    }
    private func option(_ title: String, _ on: Bool, check: Bool = false, _ deed: @escaping () -> Void) -> some View {
        Button(action: deed) {
            HStack(spacing: 3) {
                if check { Image(systemName: on ? "checkmark.square.fill" : "square") }
                Text(title).lineLimit(1)
            }.font(.system(size: 11, weight: on ? .semibold : .regular)).padding(.horizontal, 5)
                .frame(minHeight: 24).background(on ? god.raised : .clear, in: .rect(cornerRadius: 5)).contentShape(.rect)
        }.buttonStyle(.plain).deskID("map.\(title)").accessibilityAddTraits(on ? .isSelected : [])
            .deskTip(title, check ? (on ? "Hide these signs." : "Show these signs.") : "Colour the land by this layer.")
    }
}
struct DrivePlate: View { let session: GodSession; @Environment(\.god) private var god
    var body: some View { VStack(spacing: 8) { Text(session.view.driven.count == 1 ? "You are walking in somebody's shoes." : "You lead \(session.view.driven.count) of them.").font(.plain).foregroundStyle(god.ink); Flow { ForEach([("Strike", Drive.Deed.strike), ("Shoot", .shoot), ("Jump", .jump), ("Dash", .dash), ("Spring back", .back), ("Talk", .talk), ("Take", .take), ("Shout", .shout), ("Spell", .spell)], id: \.0) { n, d in Button(n) { session.act(d) }.buttonStyle(.desk) }; if let id = session.view.driven.first { Button("Inspect") { session.open(.being(id), tab: "Who") }.buttonStyle(.desk) }; Button("Leave them") { session.act(.leave) }.buttonStyle(.desk(isOn: true)) } } } }

/// Hover, the hand and its variants share a single line above two rows of pictures.
struct PowerDesk: View {
    @Bindable var session: GodSession
    let width: CGFloat, isLarge: Bool
    @Environment(\.god) private var god
    @Binding var over: Power?
    private var feedback: String? {
        if session.saidAt.timeIntervalSinceNow > -4, let s = session.said { return s }
        if session.tool == .loop { return "Draw a line around those you mean." }
        if session.first != nil { return "Now the second one." }
        return nil
    }
    var body: some View {
        VStack(spacing: 0) {
            if let who = session.selected { being(who) }
            else if !session.browsing && session.power == nil && !session.view.chosen.isEmpty { chosen }
            else {
                if session.room == nil && session.choosing == nil {
                    if (!session.slots.isEmpty && !session.isSearching) || session.draggedPower != nil {
                        QuickTools(session: session, over: $over)
                    }
                    if session.power != nil || feedback != nil {
                    HStack(spacing: 6) {
                        if let p = session.power { hand(p) }
                        else if let text = feedback { Text(text).lineLimit(1) }
                    }.frame(maxWidth: .infinity, minHeight: isLarge ? 40 : 32, alignment: .leading)
                    .padding(.horizontal, 10).background(god.brass.opacity(session.power == nil ? 0 : 0.08))
                    }
                }
                if session.choosing == nil, session.isSearching { search }
                else if session.choosing == nil, let t = session.tab {
                    if t == .chosen {
                        Button(session.tool == .loop ? "Stop choosing" : "Choose many") { session.pick(.loop) }
                            .buttonStyle(.desk(isOn: session.tool == .loop)).deskTip("Choose many (B)", "Draw around the people you want.")
                    }
                    powerGrid(session.strip(t).map(session.variant), group: nil) { session.search() }.id(t)
                }
            }
            HStack(spacing: 0) {
                ForEach(session.tabs, id: \.self) { t in
                    tab(t == .chosen ? "Hand" : t.rawValue, Art.tab(t), isOn: session.tab == t && !session.isSearching) { session.browse(t) }
                }
                tab("Search", Art.search, isOn: session.isSearching) {
                    if session.isSearching { session.isSearching = false } else { session.search() }
                }
            }.padding(.horizontal, 8).padding(.vertical, 2)
        }.frame(width: width)
    }
    private func tab(_ n: String, _ art: [String], isOn: Bool, _ deed: @escaping () -> Void) -> some View {
        Button(action: deed) {
            VStack(spacing: 1) {
                PixelIcon(rows: art, size: 24)
                Text(n).font(.small).foregroundStyle(isOn ? god.brass : god.ink).lineLimit(1)
            }.frame(maxWidth: .infinity, minHeight: isLarge ? 44 : 34)
                .background(isOn ? god.brass.opacity(0.16) : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }.buttonStyle(.plain).deskID("tab.\(n)").deskTip(n, n == "Search" ? "Find any power by name or effect. Press /." : isOn ? "Click to put this row away." : "Click to see these powers.").accessibilityAddTraits(isOn ? .isSelected : [])
    }
    private var search: some View {
        let hits = session.hits, matches = session.matching(hits)
        let counts = hits.reduce(into: ["All": hits.count]) { $0[$1.tab.rawValue, default: 0] += 1 }
        let names = PowerTab.allCases.map(\.rawValue).filter { counts[$0] != nil }
        return VStack(spacing: 0) {
            if session.choosing == nil {
                HStack(spacing: 6) {
                SearchField(hint: "Find a power", text: $session.query, takesKeys: true)
                    .frame(width: isLarge ? 220 : 145)
                    .onSubmit { session.chooseResult() }
                    .onExitCommand { _ = session.back() }
                    .onKeyPress(keys: [.leftArrow, .upArrow, .rightArrow, .downArrow]) { key in
                        guard key.modifiers.contains(.control) else { return .ignored }
                        _ = session.key(Key(key.key == .leftArrow || key.key == .upArrow ? .left : .right, control: true))
                        return .handled
                    }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        ForEach(["All"] + names, id: \.self) { n in
                            let on = n == (session.searchTab ?? "All")
                            Button("\(n) \(counts[n] ?? 0)") { session.searchTab = on || n == "All" ? nil : n }
                                .buttonStyle(.desk(isOn: on)).fixedSize().deskID("filter.\(n)")
                        }
                    }.fixedSize()
                    ChoiceMenu(name: "Filter powers", all: (["All"] + names).map { ($0, "\($0) · \(counts[$0] ?? 0)") }, now: session.searchTab ?? "All") { session.searchTab = $0 == "All" ? nil : $0 }
                }.onChange(of: names) { _, tabs in if let t = session.searchTab, !tabs.contains(t) { session.searchTab = nil } }
                if matches.count > GodSession.stripLimit {
                    SearchFamilies(session: session, matches: matches)
                }
                }.padding(.horizontal, 10).padding(.bottom, 3)
            }
            powerGrid(session.suggestions(matches), group: session.searchTab, reset: session.showCatalogue)
                .id([session.query, session.searchTab ?? ""])
        }
    }
    private func powerGrid(_ powers: [Power], group: String?, reset: @escaping () -> Void) -> some View {
        let height: CGFloat = isLarge ? 58 : 44
        return Group {
            if powers.isEmpty {
                NoMatches(kind: session.isSearching && session.query.isEmpty ? "recent powers" : "powers", filter: group,
                          query: session.isSearching ? session.query : "", reset: reset)
            } else {
                PowerGrid(session: session, items: powers, height: height, over: $over)
            }
        }.padding(.horizontal, 8)
        .onDisappear { over = nil }
    }
    private var chosen: some View {
        HStack(spacing: 6) {
            Text("\(session.view.chosen.count) chosen").fontWeight(.semibold)
            Spacer()
            if let send = session.power(named: "hand.send") { Button("Send") { session.take(send) }.buttonStyle(.desk) }
            Button("Step in") { session.possess() }.buttonStyle(.desk)
            Button("Let go") { session.letGo() }.buttonStyle(.desk)
        }.padding(.horizontal, 12).padding(.vertical, 6)
    }
    private func being(_ who: BodyID) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(session.page?.title ?? "Selected").fontWeight(.semibold)
                Text(session.activity ?? "").foregroundStyle(god.soft).lineLimit(1)
                Spacer()
                Button("Let go") { session.letGo() }.buttonStyle(.desk).fixedSize()
            }
            if let latest = session.latest { Text(latest).font(.small).foregroundStyle(god.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
            LazyVGrid(columns: .init(repeating: GridItem(.flexible(), spacing: 4), count: isLarge ? 9 : 5), spacing: 4) {
                action("Inspect", "person.text.rectangle") { session.inspect() }
                action("Follow", "figure.walk.motion", session.following) { session.follow() }
                ForEach(GodSession.deeds, id: \.power) { d in
                    action(d.name, d.sign, d.power == "hand.favourite" && session.page?.isFavourite == true) { session.deed(d.power, on: who) }
                }
                action("Traits", "heart") { session.inspect("Body") }
                action("Gear", "shield") { session.inspect("Gear") }
            }
        }.padding(.horizontal, 10).padding(.top, 4)
    }
    private func action(_ name: String, _ sign: String, _ active: Bool = false, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 4) { Image(systemName: sign); Text(name).font(.small).lineLimit(1) }
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(active ? god.brass.opacity(0.2) : god.raised.opacity(0.55), in: .rect(cornerRadius: 6)).contentShape(.rect)
        }.buttonStyle(.plain).deskID("action.\(name)").deskTip(name, session.page?.title ?? "Selected being").accessibilityAddTraits(active ? .isSelected : [])
    }
    @ViewBuilder private func hand(_ p: Power) -> some View {
        PowerPicture(p, size: 24)
        Text(Families.short(p)).fontWeight(.semibold).lineLimit(1).deskTip(.tool(p, in: session))
        if let f = session.family(of: p), !f.single {
            if f.isCreature || f.members.count > 5 || (!isLarge && f.members.count > 4) {
                Button("Choices") { session.showGrid(f) }.buttonStyle(.desk).fixedSize().deskID("Choices")
            } else { variants(f) }
            Spacer(minLength: 0)
        } else {
            Text(feedback ?? Self.how(p.use))
                .foregroundStyle(god.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        if p.use == .basket { Button("Set up") { session.visit(.basket) }.buttonStyle(.desk).fixedSize() }
        if p.id == "hand.kept", !session.view.setups.isEmpty {
            let names = session.view.setups
            ChoiceMenu(name: "Saved setups", all: names.indices.map { (String($0), names[$0]) }, now: String(session.sourceSetup ?? 0)) {
                if let i = Int($0) { session.selectSetup(i) }
            }.frame(maxWidth: 95)
        }
        let settings = ToolSettings(p, count: session.amount)
        if let footprint = settings.footprint { BrushControl(session: session, footprint: footprint) }
        if settings.count {
            Stepper(value: $session.amount, in: 1...200) { Text("×\(session.amount)").frame(minWidth: 32) }
                .fixedSize().accessibilityLabel("Count").accessibilityValue(String(session.amount)).deskTip("Count", "Place up to 200 at once. Choose more than one to spread them with the brush.")
        }
        if session.canChange { Button("Change") { session.change() }.buttonStyle(.desk).fixedSize().deskID("Change") }
        SignButton("xmark", "Put away (Esc)") { session.drop() }
    }
    private func variants(_ f: PowerFamily) -> some View {
        HStack(spacing: 3) {
            if f.id == "hand.magnet" { SignButton("hand.raised", "Empty hand") { session.drop() } }
            ForEach(session.members(f)) { q in
                        let on = session.isOn(q)
                        Button { if !on || q.use == .toggle { session.take(q) } } label: {
                            PowerPicture(q, size: 24).frame(width: 28, height: 28)
                                .background(on ? god.brass.opacity(0.18) : god.raised, in: .rect(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(on ? god.brass : .clear))
                                .contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityLabel(q.name).deskTip(.tool(q, in: session))
                            .accessibilityAddTraits(on ? .isSelected : []).deskID("variant.\(q.id)").pinActions(q, session)
            }
        }.fixedSize()
    }
    static func how(_ u: Power.Use) -> String {
        switch u { case .brush, .basket: "Hold and drag to paint"; case .click: "Click the land or hold to pour"; case .pair: "Click one, then the other"; case .hold: "Hold to let it grow"; case .sling: "Pull back and let go"; case .instant, .toggle: "" }
    }
}

private struct SearchFamilies: View {
    let session: GodSession, matches: [Power]
    var body: some View {
        Menu("By family") {
            let groups = session.searchGroups(matches)
            ForEach(PowerTab.allCases.filter { groups[$0] != nil }, id: \.self) { tab in
                Menu(tab == .chosen ? "Hand" : tab.rawValue) {
                    ForEach(groups[tab]!) { f in
                        if f.single {
                            let p = session.variant(f)
                            Button(p.name) { session.take(p) }
                        } else {
                            Button("\(f.name) · \(f.members.count)") { session.showGrid(f) }
                        }
                    }
                }
            }
        }.fixedSize().deskID("Search families")
            .deskTip("All \(matches.count) matches", "The first \(GodSession.stripLimit) are below. Choose a family to see all its matches.")
    }
}

private struct PowerGrid: View {
    let session: GodSession, items: [Power], height: CGFloat
    @Binding var over: Power?
    @Environment(\.god) private var god
    var body: some View {
        LazyVGrid(columns: .init(repeating: GridItem(.flexible(), spacing: 4), count: GodSession.stripLimit / 2), spacing: 4) {
            ForEach(items) { q in cell(q) }
        }
    }
    private func cell(_ q: Power) -> some View {
        let f = session.isSearching ? nil : session.family(of: q)
        let active = session.isOn(q), hover = over?.id == q.id || session.candidate?.id == q.id
        let name = f?.name ?? q.name
        return Button {
            if let f { session.take(f) } else { session.take(q) }
        } label: {
            NamedPicture(power: q, name: f?.name ?? Families.short(q), height: height, walking: hover)
                .background(active ? god.brass.opacity(0.16) : hover ? god.raised : god.raised.opacity(0.5), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(active || hover ? god.brass : .clear, lineWidth: 1.5))
                .overlay(alignment: .topTrailing) {
                    if let slot = session.slots.first(where: { $0.value == q.id })?.key { Text("\(slot)").font(.small).padding(2) }
                    else if f?.single == false { Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold)).padding(3).foregroundStyle(god.soft) }
                }.contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(name).deskTip(.tool(q, family: f, in: session), pointed: session.candidate?.id == q.id && session.choosing == nil)
            .accessibilityAddTraits(active ? .isSelected : []).deskID("power.\(q.id)")
            .onHover { over = $0 ? q : over?.id == q.id ? nil : over }
            .pinActions(q, session)
    }
}
