import GodWorld
import SwiftUI
import WorldSim

/// The desk of the god: clock, drawers of powers, map and windows over the scene. It speaks only to the `Desk`, through its session.
public struct GodPanel: View { @Bindable var session: GodSession; let theme: GodTheme
    @State private var over: Power?
    public init(_ s: GodSession, theme: GodTheme) { (session, self.theme) = (s, theme) }
    public var body: some View { GeometryReader { g in let isLarge = g.size.width >= 760
            ZStack(alignment: .topLeading) {
                if session.isHidden { SignButton("rectangle.bottomthird.inset.filled", "Show the desk (H)") { session.isHidden = false }.background(theme.surface, in: .rect(cornerRadius: 8)).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing) }
                else { desk(g.size, isLarge).environment(\.wideDesk, isLarge) } } }.environment(\.god, theme).font(.plain).monospacedDigit().foregroundStyle(theme.ink).tint(theme.brass)
            .task(id: ObjectIdentifier(session)) { while !Task.isCancelled { session.tick(); try? await Task.sleep(for: .milliseconds(50)) } } }
    private func desk(_ size: CGSize, _ isLarge: Bool) -> some View {
        let room = session.browsing ? nil : session.room
        return VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                HStack(alignment: .top, spacing: 6) {
                    ClockPlate(session: session).plate(theme)
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 8) {
                        ToolPlate(session: session).plate(theme)
                        HStack(alignment: .top, spacing: 8) {
                            if session.showsMap && room == nil && !session.browsing {
                                MapPlate(session: session, width: isLarge ? 232 : 190).plate(theme)
                            }
                            ZoomPlate(session: session).plate(theme)
                        }
                    }
                }.padding(8)
                if let room {
                    window(room).frame(maxWidth: isLarge ? 448 : .infinity, maxHeight: .infinity)
                        .plate(theme).padding(.top, isLarge ? 56 : 76).padding(.bottom, 8)
                        .padding(.leading, 8).padding(.trailing, 50)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            if isLarge || room == nil {
                if !session.view.driven.isEmpty { DrivePlate(session: session).padding(10).frame(maxWidth: .infinity).background(theme.surface) }
                else {
                    PowerDesk(session: session, width: min(size.width, 980), isLarge: isLarge, over: $over)
                        .frame(maxWidth: .infinity).background(theme.surface).overlay(alignment: .top) { Rectangle().fill(theme.line).frame(height: 1) }
                }
            }
        }
    }
    private func window(_ r: GodSession.Room) -> some View { VStack(spacing: 0) {
        if r != .page {
            HStack(spacing: 8) {
                if r == .basket, let p = session.power { PowerPicture(p, size: 20) }
                else { PixelIcon(rows: r == .start ? Art.tab(.world) : Art.room(r), size: 22) }
                Text(r == .basket ? session.power?.name ?? r.title : r.title).font(.head).foregroundStyle(theme.ink)
                Spacer()
                if r == .basket { Button("Paint with it") { session.shut() }.buttonStyle(.desk(isOn: true)) }
                SignButton("xmark", "Close") { session.close() }
            }.padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6).background(theme.raised.opacity(0.5))
        }
            Group { switch r { case .page: PageRoom(session: session); case .list: ListRoom(session: session); case .chronicle: ChronicleRoom(session: session); case .graphs: GraphsRoom(session: session); case .laws: LawsRoom(session: session); case .hatch: LawsRoom(session: session, isHatch: true); case .ages: AgesRoom(session: session); case .shelf: ShelfRoom(session: session); case .start: ShelfRoom(session: session, isStart: true); case .maker: MakerRoom(session: session); case .basket: BasketRoom(session: session); case .keys: KeysRoom() } }.frame(maxWidth: .infinity, maxHeight: .infinity) } }
}
extension View { func plate(_ t: GodTheme) -> some View { background(t.surface, in: .rect(cornerRadius: 10)).clipShape(.rect(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(t.line)).shadow(color: .black.opacity(0.18), radius: 6, y: 2) } }

struct ClockPlate: View { let session: GodSession; @Environment(\.god) private var god
    static func time(_ h: Double) -> String { let m = Int(h * 60) % 1440; return String(format: "%02d:%02d", m / 60, m / 10 % 6 * 10) }
    var body: some View { let v = session.view; VStack(alignment: .leading, spacing: 0) {
            Button { session.toggle(.ages) } label: { HStack(spacing: 5) { Image(systemName: v.isBloodMoon ? "moon.fill" : v.age != .blackout && v.hour >= 6 && v.hour < 20 ? "sun.max" : v.isFullMoon ? "moon.circle" : "moon").foregroundStyle(god.brass); Text("Year \(Int(v.year))").fontWeight(.semibold).foregroundStyle(god.ink); Text(Self.time(v.hour)).foregroundStyle(god.soft); Text(v.age.title).foregroundStyle(god.soft) }.font(.plain).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal, 8).frame(height: 28).contentShape(.rect) }.buttonStyle(.plain).help("Ages")
            HStack(spacing: 0) { SignButton(session.speed == 0 ? "play.fill" : "pause.fill", session.speed == 0 ? "Play (Space)" : "Pause (Space)", isOn: session.speed == 0) { session.pause() }
                ForEach(GodSession.speeds, id: \.self) { s in Button { session.setSpeed(s) } label: { Text(s == 0.5 ? "½×" : "\(Int(s))×").font(.plain).monospacedDigit().foregroundStyle(session.speed == s ? god.brass : god.soft).frame(width: 30, height: 28).background(session.speed == s ? god.brass.opacity(0.16) : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("\(s.formatted()) times as fast").accessibilityAddTraits(session.speed == s ? .isSelected : []) } }.padding(.horizontal, 4).padding(.bottom, 4) } } }
struct ToolPlate: View { let session: GodSession
    @Environment(\.godViewMenu) private var viewMenu
    var body: some View { HStack(spacing: 0) {
        SignButton("arrow.uturn.backward", "Undo (U)") { session.desk.undo() }.disabled(!session.view.canUndo).opacity(session.view.canUndo ? 1 : 0.4)
        SignButton("map", "Map (M)", isOn: session.showsMap && session.room == nil && !session.browsing) { session.toggleMap() }
        Menu {
            Button(session.tool == .loop ? "Stop choosing" : "Choose many (B)") { session.pick(.loop) }
            Button("This world") { session.open(.world) }
            Divider()
            ForEach(GodSession.Room.shelfOrder, id: \.self) { r in Button(r.title) { session.toggle(r) }.help(r.hint) }
            if viewMenu == nil, let e = session.host.enlarge { Divider(); Button("Open in its own window", action: e) }
        } label: { Text("More").padding(.horizontal, 6).frame(height: 28) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Choose many, worlds and settings")
        if let viewMenu { viewMenu.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().padding(.horizontal, 4) }
        Button("Live city") { session.leave() }.buttonStyle(.desk(isOn: true)).padding(.leading, 4)
            .help("Save and return to the live city").deskID("Live city").disabled(session.isSaving)
    }.fixedSize().padding(4) }
}
struct ZoomPlate: View { let session: GodSession
    var body: some View { VStack(spacing: 0) {
        SignButton("plus", "Zoom in (+)") { session.host.zoom(1.25) }
        SignButton("minus", "Zoom out (−)") { session.host.zoom(0.8) }
        Button { session.fit() } label: { Text("Fit").frame(width: 28, height: 28).contentShape(.rect) }.buttonStyle(.plain).help("Fit the whole world")
    }.padding(3) }
}
struct MapPlate: View { let session: GodSession, width: CGFloat; @Environment(\.god) private var god
    static let marks: [(Mark.Kind, String)] = [(.name, "Names"), (.king, "Kings"), (.leader, "Leaders"), (.army, "Armies"), (.battle, "Battles"), (.boat, "Boats"), (.plot, "Plots"), (.favourite, "Favourites"), (.mood, "Moods"), (.task, "What they do"), (.speech, "Talk"), (.coin, "Trade"), (.arrow, "Where they go"), (.species, "Species"), (.status, "Conditions"), (.capture, "Captures"), (.love, "Love"), (.family, "Families"), (.fight, "Fights")]
    var body: some View { VStack(spacing: 6) { MapView(session: session, width: width); HStack(spacing: 6) { ChoiceMenu(name: "Colours", all: GodSession.colours.map { ($0.rawValue, $0 == .none ? "Plain" : $0.rawValue) }, now: session.layer.rawValue) { session.show(Layer(rawValue: $0)!) }; Spacer(minLength: 0)
            Menu {
                ForEach(Self.marks, id: \.0) { k, n in Toggle(n, isOn: Binding { session.marksShown.contains(k) } set: { session.setMark(k, $0) }) }
                if let p = session.power(named: "tales.unknown") {
                    Divider()
                    Toggle(p.name, isOn: Binding { session.isOn(p) } set: { _ in session.take(p) }).help(p.hint)
                }
            } label: { Text("Marks").font(.plain).foregroundStyle(god.ink).padding(.horizontal, 10).frame(minHeight: 28).background(god.raised.opacity(0.7), in: .rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(god.line)) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize() }.frame(width: width) }.padding(8) } }
struct DrivePlate: View { let session: GodSession; @Environment(\.god) private var god
    var body: some View { VStack(spacing: 8) { Text(session.view.driven.count == 1 ? "You are walking in somebody's shoes." : "You lead \(session.view.driven.count) of them.").font(.plain).foregroundStyle(god.ink); Flow { ForEach([("Strike", Drive.Deed.strike), ("Shoot", .shoot), ("Jump", .jump), ("Dash", .dash), ("Spring back", .back), ("Talk", .talk), ("Take", .take), ("Shout", .shout), ("Spell", .spell)], id: \.0) { n, d in Button(n) { session.act(d) }.buttonStyle(.desk) }; if let id = session.view.driven.first { Button("Inspect") { session.open(.being(id), tab: "Who") }.buttonStyle(.desk) }; Button("Leave them") { session.act(.leave) }.buttonStyle(.desk(isOn: true)) } } } }

/// Hover, the hand and its variants share a single line above two rows of pictures.
struct PowerDesk: View {
    @Bindable var session: GodSession
    let width: CGFloat, isLarge: Bool
    @Environment(\.god) private var god
    @Binding var over: Power?
    private var hovering: Power? { over ?? session.candidate }
    private var feedback: String? {
        if session.saidAt.timeIntervalSinceNow > -4, let s = session.said { return s }
        if session.tool == .loop { return "Draw a line around those you mean." }
        if session.first != nil { return "Now the second one." }
        if session.pointer != nil { return session.view.foretold }
        return nil
    }
    var body: some View {
        VStack(spacing: 0) {
            if let who = session.selected { being(who) }
            else if !session.browsing && session.power == nil && !session.view.chosen.isEmpty { chosen }
            else {
                if session.room == nil {
                    HStack(spacing: 6) {
                        if let family = session.choosing {
                            Text(family.name).fontWeight(.semibold)
                            variants(family)
                            SignButton("xmark", "Cancel") { _ = session.back() }
                        } else if let p = session.power { hand(p) }
                        else if let q = hovering {
                            let f = session.isSearching ? nil : session.family(of: q)
                            PowerPicture(q, size: 22)
                            Text(f?.name ?? q.name).fontWeight(.semibold).fixedSize()
                            Text(f?.line ?? q.hint).foregroundStyle(god.soft).lineLimit(1)
                        } else if let text = feedback { Text(text).lineLimit(1) }
                        else if session.needsGuide { Text("Pick something below, then click the land.") }
                        else if session.isSearching && session.query.isEmpty && !session.catalogue { Text("Recent") }
                    }.frame(maxWidth: .infinity, minHeight: isLarge ? 40 : 34, alignment: .leading)
                    .padding(.horizontal, 10).background(god.brass.opacity(session.power == nil ? 0 : 0.08))
                }
                if session.isSearching { search }
                else if let t = session.tab {
                    let group = session.filters[t], names = session.groupNames(t)
                    if !names.isEmpty {
                        FilterRow(names: names, selection: $session.filters[t]).id(t)
                            .environment(\.wideDesk, false).padding(.horizontal, 10).padding(.bottom, 3)
                    }
                    pages(session.strip(t).map(session.variant), compact: !names.isEmpty, group: group) { session.filters[t] = nil }
                        .id([t.rawValue, group ?? ""])
                }
            }
            HStack(spacing: 0) {
                ForEach(session.tabs, id: \.self) { t in
                    tab(t.rawValue, Art.tab(t), isOn: session.tab == t && !session.isSearching) { session.browse(t) }
                }
                tab("Search", ["..GGG...", ".GcccG..", "GcwcccG.", "GcccccG.", "GcccccG.", ".GcccG..", "..GGGnn.", ".....nnn"], isOn: session.isSearching) {
                    if session.isSearching { session.isSearching = false } else { session.search() }
                }
            }.padding(.horizontal, 8).padding(.vertical, 2)
        }.frame(width: width)
    }
    private func tab(_ n: String, _ art: [String], isOn: Bool, _ deed: @escaping () -> Void) -> some View {
        Button(action: deed) {
            VStack(spacing: 1) {
                PixelIcon(rows: art, size: isLarge ? 24 : 18)
                Text(n).font(.small).foregroundStyle(isOn ? god.brass : god.ink).lineLimit(1)
            }.frame(maxWidth: .infinity, minHeight: isLarge ? 44 : 34)
                .background(isOn ? god.brass.opacity(0.16) : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }.buttonStyle(.plain).deskID("tab.\(n)").accessibilityAddTraits(isOn ? .isSelected : [])
    }
    private var search: some View {
        let hits = session.hits
        let counts = hits.reduce(into: ["All": hits.count]) { $0[$1.tab.rawValue, default: 0] += 1 }
        let names = PowerTab.allCases.map(\.rawValue).filter { counts[$0] != nil }
        return VStack(spacing: 0) {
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
                FilterRow(names: names, selection: $session.searchTab, counts: counts)
                    .environment(\.wideDesk, false)
                    .onChange(of: names) { _, tabs in if let t = session.searchTab, !tabs.contains(t) { session.searchTab = nil } }
            }.padding(.horizontal, 10).padding(.bottom, 3)
            pages(session.matching(hits), compact: true, group: session.searchTab, reset: session.showCatalogue)
                .id([session.query, session.searchTab ?? ""])
        }
    }
    private func pages(_ powers: [Power], compact: Bool, group: String?, reset: @escaping () -> Void) -> some View {
        let height: CGFloat = isLarge ? 58 : compact ? 34 : 46
        return Group {
            if powers.isEmpty {
                NoMatches(kind: session.isSearching && session.query.isEmpty ? "recent powers" : "powers", filter: group,
                          query: session.isSearching ? session.query : "", reset: reset)
            } else {
                PowerPages(session: session, items: powers, height: height, over: $over)
            }
        }.frame(height: height * 2 + 4).padding(.horizontal, 10)
        .onDisappear { over = nil }
    }
    private var chosen: some View {
        HStack(spacing: 6) {
            Text("\(session.view.chosen.count) chosen").fontWeight(.semibold)
            Text("Right-click to send them.").font(.small).foregroundStyle(god.soft)
            Spacer()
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
        }.buttonStyle(.plain).deskID("action.\(name)").accessibilityAddTraits(active ? .isSelected : [])
    }
    @ViewBuilder private func hand(_ p: Power) -> some View {
        PowerPicture(p, size: 22)
        Text(Families.short(p)).fontWeight(.semibold).lineLimit(1).help(p.name + " · " + Self.how(p.use))
        if let f = session.family(of: p), !f.single {
            variants(f)
        } else {
            Text(hovering.map { $0.name + " · " + $0.hint } ?? feedback ?? Self.how(p.use))
                .foregroundStyle(god.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        if p.use == .basket { Button("Set up") { session.visit(.basket) }.buttonStyle(.desk).fixedSize() }
        if p.id == "hand.kept", !session.view.setups.isEmpty {
            let names = session.view.setups
            ChoiceMenu(name: "Saved setups", all: names.indices.map { (String($0), names[$0]) }, now: String(session.sourceSetup ?? 0)) {
                if let i = Int($0) { session.selectSetup(i) }
            }.frame(maxWidth: 95)
        }
        if [.brush, .basket, .hold].contains(p.use) || p.id == "hand.copy" { brush(p) }
        if p.takesAmount {
            ChoiceMenu(name: "Amount", all: ["1", "10", "100"].map { ($0, "×\($0)") }, now: String(session.amount)) { session.amount = Int($0) ?? 1 }.fixedSize()
        }
        Button("Change") { session.change() }.buttonStyle(.desk).fixedSize().deskID("Change")
        SignButton("xmark", "Put away (Esc)") { session.drop() }
    }
    private func variants(_ f: PowerFamily) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 3) {
                    ForEach(session.members(f)) { q in
                        let on = session.isOn(q)
                        Button { if !on || q.use == .toggle { session.take(q) } } label: {
                            PowerPicture(q, size: 22).frame(width: 28, height: 28)
                                .background(on ? god.brass.opacity(0.18) : god.raised, in: .rect(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(on ? god.brass : .clear))
                                .contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityLabel(q.name).help(q.name + " · " + q.hint)
                            .accessibilityAddTraits(on ? .isSelected : []).deskID("variant.\(q.id)").id(q.id)
                    }
                }
            }.scrollIndicators(.hidden)
            .onChange(of: session.power?.id, initial: true) { _, id in if let id { reader.scrollTo(id, anchor: .center) } }
        }.frame(minWidth: 62, maxWidth: .infinity).frame(height: 28)
    }
    private func brush(_ p: Power) -> some View {
        HStack(spacing: 0) {
            SignButton("minus", "Narrower brush") { session.widen(-1) }
            Text("\(session.brush.radius * 2 + 1)").frame(width: 18).accessibilityLabel("Brush \(session.brush.radius * 2 + 1) wide")
            SignButton("plus", "Wider brush") { session.widen(1) }
            if p.id != "hand.copy" {
                Menu {
                    ForEach(Brush.Shape.allCases, id: \.self) { s in
                        Button { session.brush.shape = s } label: { Label(s.rawValue.capitalized, systemImage: Self.sign(s)) }
                    }
                } label: { Image(systemName: Self.sign(session.brush.shape)).frame(width: 28, height: 28) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("Brush shape: \(session.brush.shape.rawValue)").accessibilityLabel("Brush shape: \(session.brush.shape.rawValue)")
            }
        }.fixedSize()
    }
    static func sign(_ s: Brush.Shape) -> String {
        switch s { case .round: "circle"; case .square: "square"; case .diamond: "diamond"; case .spray: "aqi.medium" }
    }
    static func how(_ u: Power.Use) -> String {
        switch u { case .brush, .basket: "Hold and drag to paint"; case .click: "Click the land or hold to pour"; case .pair: "Click one, then the other"; case .hold: "Hold to let it grow"; case .sling: "Pull back and let go"; case .instant, .toggle: "" }
    }
}

private struct PowerPages: View {
    let session: GodSession, items: [Power], height: CGFloat
    private let columns = 8
    @Binding var over: Power?
    @State private var page: Int? = 0
    @Environment(\.god) private var god
    private var perPage: Int { columns * 2 }
    var body: some View {
        let count = (items.count + perPage - 1) / perPage, now = page ?? 0
        HStack(spacing: 6) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { i in
                        LazyVGrid(columns: .init(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
                            ForEach((i * perPage)..<min(items.count, (i + 1) * perPage), id: \.self) { j in
                                cell(items[j])
                            }
                        }.frame(height: height * 2 + 4, alignment: .top).id(i)
                    }
                }.scrollTargetLayout()
            }.scrollIndicators(.hidden).scrollTargetBehavior(.paging).scrollPosition(id: $page, anchor: .top)
            if count > 1 {
                VStack(spacing: 0) {
                    SignButton("chevron.up", "Previous powers") { page = now - 1 }.disabled(now == 0)
                    Text("\(now + 1)/\(count)").font(.small).foregroundStyle(god.soft)
                    SignButton("chevron.down", "Next powers") { page = now + 1 }.disabled(now + 1 >= count)
                }.frame(width: 34)
            }
        }.onChange(of: session.candidate?.id, initial: true) { _, id in
            guard let id else { return }
            if let i = items.firstIndex(where: { $0.id == id }) { page = i / perPage }
        }
    }
    private func cell(_ q: Power) -> some View {
        let f = session.isSearching ? nil : session.family(of: q)
        let active = session.isOn(q), hover = over?.id == q.id || session.candidate?.id == q.id
        let name = f?.name ?? q.name, hint = f?.line ?? q.hint
        return Button {
            if let f { session.take(f) } else { session.take(q) }
        } label: {
            PowerPicture(q, size: height - 6, isWalking: hover)
                .frame(maxWidth: .infinity).frame(height: height)
                .background(active ? god.brass.opacity(0.16) : hover ? god.raised : god.raised.opacity(0.5), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(active || hover ? god.brass : .clear, lineWidth: 1.5))
                .overlay(alignment: .topTrailing) {
                    if let slot = session.slots.first(where: { $0.value == q.id })?.key { Text("\(slot)").font(.small).padding(2) }
                    else if f?.single == false { Image(systemName: "ellipsis").font(.system(size: 9, weight: .bold)).padding(3).foregroundStyle(god.soft) }
                }.contentShape(.rect)
        }.buttonStyle(.plain).help(name + " · " + hint).accessibilityLabel(name).accessibilityHint(hint)
            .accessibilityAddTraits(active ? .isSelected : []).deskID("power.\(q.id)")
            .onHover { over = $0 ? q : over?.id == q.id ? nil : over }
            .contextMenu { ForEach([1, 2, 3, 4, 5, 6, 7, 8, 9, 0], id: \.self) { n in Button("Put into slot \(n)") { session.keep(n, q) } } }
    }
}
