import GodWorld
import SwiftUI

/// The desk of the god: clock, drawers of powers, map and windows over the scene. It speaks only to the `Desk`, through its session.
public struct GodPanel: View { @Bindable var session: GodSession; let theme: GodTheme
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
            .overlay(alignment: .bottomLeading) {
                if room == nil || isLarge {
                    WordLine(session: session).padding(.leading, 10).padding(.bottom, 8)
                        .padding(.trailing, room == nil ? 54 : 510)
                }
            }
            if isLarge || room == nil {
                if !session.view.driven.isEmpty { DrivePlate(session: session).padding(10).frame(maxWidth: .infinity).background(theme.surface) }
                else {
                    PowerDesk(session: session, width: min(size.width, 980), isLarge: isLarge)
                        .frame(maxWidth: .infinity).background(theme.surface).overlay(alignment: .top) { Rectangle().fill(theme.line).frame(height: 1) }
                }
            }
        }
    }
    private func window(_ r: GodSession.Room) -> some View { VStack(spacing: 0) {
        if r != .page {
            HStack(spacing: 8) {
                PixelIcon(rows: Art.room(r), size: 22)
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
    var body: some View { HStack(spacing: 0) {
        SignButton("arrow.uturn.backward", "Undo (U)") { session.desk.undo() }.disabled(!session.view.canUndo).opacity(session.view.canUndo ? 1 : 0.4)
        SignButton("lasso", "Choose many (B)", isOn: session.tool == .loop) { session.pick(.loop) }
        SignButton("map", "Map (M)", isOn: session.showsMap && session.room == nil && !session.browsing) { session.toggleMap() }
        SignButton("books.vertical", "Worlds", isOn: session.room == .shelf) { session.toggle(.shelf) }
        if let e = session.host.enlarge { SignButton("macwindow", "Open in its own window") { e() } }
        Button("Live city") { session.leave() }.buttonStyle(.desk(isOn: true)).padding(.leading, 4)
            .help("Save and return to the live city").accessibilityIdentifier("Live city").disabled(session.isSaving)
    }.fixedSize().padding(4) }
}
struct ZoomPlate: View { let session: GodSession
    var body: some View { VStack(spacing: 0) {
        SignButton("plus", "Zoom in (+)") { session.host.zoom(1.25) }
        SignButton("minus", "Zoom out (−)") { session.host.zoom(0.8) }
        Button("Fit") { session.fit() }.buttonStyle(.plain).frame(width: 28, height: 28).help("Fit the whole world")
    }.padding(3) }
}
struct MapPlate: View { let session: GodSession, width: CGFloat; @Environment(\.god) private var god
    static let marks: [(Mark.Kind, String)] = [(.name, "Names"), (.king, "Kings"), (.leader, "Leaders"), (.army, "Armies"), (.battle, "Battles"), (.boat, "Boats"), (.plot, "Plots"), (.favourite, "Favourites"), (.mood, "Moods"), (.task, "What they do"), (.speech, "Talk"), (.coin, "Trade"), (.arrow, "Where they go"), (.species, "Species"), (.status, "Conditions"), (.capture, "Captures"), (.love, "Love"), (.family, "Families"), (.fight, "Fights")]
    var body: some View { VStack(spacing: 6) { MapView(session: session, width: width); HStack(spacing: 6) { ChoiceMenu(name: "Colours", all: GodSession.colours.map { ($0.rawValue, $0 == .none ? "Plain" : $0.rawValue) }, now: session.layer.rawValue) { session.show(Layer(rawValue: $0)!) }; Spacer(minLength: 0)
            Menu { ForEach(Self.marks, id: \.0) { k, n in Toggle(n, isOn: Binding { session.marksShown.contains(k) } set: { session.setMark(k, $0) }) } } label: { Text("Marks").font(.plain).foregroundStyle(god.ink).padding(.horizontal, 10).frame(minHeight: 28).background(god.raised.opacity(0.7), in: .rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(god.line)) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize() }.frame(width: width) }.padding(8) } }
/// One line of words above the drawer: what would happen here, or what just did.
struct WordLine: View { let session: GodSession; @Environment(\.god) private var god
    var words: String? { if session.saidAt.timeIntervalSinceNow > -4, let s = session.said { return s }; if session.tool == .loop { return "Draw a line around those you mean." }; if session.first != nil { return "Now the second one." }; if session.pointer != nil, let power = session.power, session.view.foretold == nil { return power.hint }; return session.pointer == nil ? nil : session.view.foretold }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let w = words { Text(w).lineLimit(2) }
            if session.needsGuide { Text("Pick something below, then click the land.") }
        }.font(.plain).foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 5)
            .background(words != nil || session.needsGuide ? Color.black.opacity(0.78) : .clear, in: .rect(cornerRadius: 7))
            .allowsHitTesting(false).accessibilityElement(children: .combine)
    }
}
struct DrivePlate: View { let session: GodSession; @Environment(\.god) private var god
    var body: some View { VStack(spacing: 8) { Text(session.view.driven.count == 1 ? "You are walking in somebody's shoes." : "You lead \(session.view.driven.count) of them.").font(.plain).foregroundStyle(god.ink); Flow { ForEach([("Strike", Drive.Deed.strike), ("Shoot", .shoot), ("Jump", .jump), ("Dash", .dash), ("Spring back", .back), ("Talk", .talk), ("Take", .take), ("Shout", .shout), ("Spell", .spell)], id: \.0) { n, d in Button(n) { session.act(d) }.buttonStyle(.desk) }; if let id = session.view.driven.first { Button("Inspect") { session.open(.being(id)) }.buttonStyle(.desk) }; Button("Leave them") { session.act(.leave) }.buttonStyle(.desk(isOn: true)) } } } }

/// Two whole rows per page, including when Search has the keyboard.
struct PowerDesk: View {
    @Bindable var session: GodSession
    let width: CGFloat, isLarge: Bool
    @Environment(\.god) private var god
    @State private var over: Power?
    private var cellHeight: CGFloat { isLarge ? 72 : 58 }

    var body: some View {
        VStack(spacing: 0) {
            if session.isSearching { search }
            else if let t = session.tab {
                let group = session.filters[t]
                FilterRow(names: session.groupNames(t), selection: $session.filters[t]).id(t)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                pages(DrawerItem.items(session, t), group: group) { session.filters[t] = nil }
                    .id([t.rawValue, group ?? ""])
            } else if let p = session.power { hand(p) }
            else if !session.view.chosen.isEmpty { chosen }
            HStack(spacing: 0) {
                ForEach(session.tabs, id: \.self) { t in
                    tab(t.rawValue, Art.tab(t), isOn: session.tab == t && !session.isSearching) {
                        session.tab = session.tab == t ? nil : t
                    }
                }
                tab("Search", ["..GGG...", ".GcccG..", "GcwcccG.", "GcccccG.", "GcccccG.", ".GcccG..", "..GGGnn.", ".....nnn"], isOn: session.isSearching) {
                    if session.isSearching { session.isSearching = false } else { session.search() }
                }
            }.padding(.horizontal, 8).padding(.vertical, 4)
        }.frame(width: width)
    }
    private func tab(_ n: String, _ art: [String], isOn: Bool, _ deed: @escaping () -> Void) -> some View {
        Button(action: deed) {
            VStack(spacing: 2) {
                PixelIcon(rows: art, size: isLarge ? 24 : 20)
                Text(n).font(.small).foregroundStyle(isOn ? god.brass : god.ink).lineLimit(1)
            }.frame(maxWidth: .infinity, minHeight: isLarge ? 46 : 38)
                .background(isOn ? god.brass.opacity(0.16) : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityIdentifier("tab.\(n)").accessibilityAddTraits(isOn ? .isSelected : [])
    }
    private var search: some View {
        let hits = session.hits
        let counts = hits.reduce(into: ["All": hits.count]) { $0[$1.tab.rawValue, default: 0] += 1 }
        let names = PowerTab.allCases.map(\.rawValue).filter { counts[$0] != nil }
        return VStack(spacing: 0) {
            HStack {
                Text(session.query.isEmpty && !session.catalogue ? "Recent" : "Search").fontWeight(.semibold)
                SearchField(hint: "Find a power", text: $session.query, takesKeys: true)
                    .onSubmit { session.chooseResult() }
                    .onExitCommand { _ = session.back() }
                    .onKeyPress(keys: [.leftArrow, .upArrow, .rightArrow, .downArrow]) { key in
                        guard key.modifiers.contains(.control) else { return .ignored }
                        _ = session.key(Key(key.key == .leftArrow || key.key == .upArrow ? .left : .right, control: true))
                        return .handled
                    }
            }.padding(.horizontal, 12).padding(.top, 6)
            FilterRow(names: names, selection: $session.searchTab, counts: counts)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .onChange(of: names) { _, tabs in if let t = session.searchTab, !tabs.contains(t) { session.searchTab = nil } }
            pages(session.matching(hits).map(DrawerItem.power), group: session.searchTab, reset: session.showCatalogue)
                .id([session.query, session.searchTab ?? ""])
        }
    }
    private func pages(_ items: [DrawerItem], group: String?, reset: @escaping () -> Void) -> some View {
        Group {
            if items.isEmpty {
                NoMatches(kind: session.isSearching && session.query.isEmpty ? "recent powers" : "powers", filter: group,
                          query: session.isSearching ? session.query : "", reset: reset)
            } else {
                PowerPages(session: session, items: items, columns: isLarge ? Int(width / 92) : 5, height: cellHeight, over: $over)
            }
        }.frame(height: cellHeight * 2 + 4).padding(.horizontal, 12)
        .onDisappear { over = nil }
        .overlay(alignment: .top) {
            if let p = over ?? session.candidate {
                Text(p.name + " · " + p.hint).font(.plain).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(god.ink).padding(8).background(god.surface, in: .rect(cornerRadius: 8))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12).padding(.trailing, 54)
                    .alignmentGuide(.top) { $0[.bottom] + (session.isSearching ? 80 : 46) }.allowsHitTesting(false)
            }
        }
    }
    private var chosen: some View { HStack(spacing: 6) { Text("\(session.view.chosen.count) chosen").font(.plain.weight(.semibold)).monospacedDigit().foregroundStyle(god.ink); Text("Right-click to send them.").font(.small).foregroundStyle(god.soft); Spacer(); Button("Step in") { session.possess() }.buttonStyle(.desk); Button("Let go") { session.desk.choose([]) }.buttonStyle(.desk) }.padding(.horizontal, 12).padding(.vertical, 6).overlay(alignment: .bottom) { Rectangle().fill(god.line).frame(height: 1) } }
    private func hand(_ p: Power) -> some View {
        HStack(spacing: 8) {
            PowerPicture(p, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).font(.plain.weight(.semibold)).lineLimit(2).help(p.hint)
                Text(Self.how(p.use)).font(.small).foregroundStyle(god.soft)
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if p.use == .basket { Button("Set up") { session.visit(.basket) }.buttonStyle(.desk(isOn: session.room == .basket)) }
            if [.brush, .basket, .hold].contains(p.use) || p.id == "hand.copy" {
                HStack(spacing: 0) {
                    SignButton("minus", "Narrower brush") { session.widen(-1) }
                    Text("\(session.brush.radius * 2 + 1)").frame(width: 20).accessibilityLabel("Brush \(session.brush.radius * 2 + 1) wide")
                    SignButton("plus", "Wider brush") { session.widen(1) }
                    if p.id != "hand.copy" {
                        Menu {
                            ForEach(Brush.Shape.allCases, id: \.self) { s in
                                Button { session.brush.shape = s } label: {
                                    Label(s.rawValue.capitalized, systemImage: Self.sign(s))
                                }
                            }
                        } label: { Image(systemName: Self.sign(session.brush.shape)).frame(width: 28, height: 28) }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            .help("Brush shape: \(session.brush.shape.rawValue)").accessibilityLabel("Brush shape: \(session.brush.shape.rawValue)")
                    }
                }
            }
            if p.takesAmount {
                ChoiceMenu(name: "Amount", all: ["1", "10", "100"].map { ($0, "×\($0)") }, now: String(session.amount)) { session.amount = Int($0) ?? 1 }.fixedSize()
            }
            Button("Change") { session.change() }.buttonStyle(.desk).fixedSize().accessibilityIdentifier("Change")
            SignButton("xmark", "Put away (Esc)") { session.drop() }
        }.padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6).background(god.brass.opacity(0.1))
    }
    static func sign(_ s: Brush.Shape) -> String {
        switch s { case .round: "circle"; case .square: "square"; case .diamond: "diamond"; case .spray: "aqi.medium" }
    }
    static func how(_ u: Power.Use) -> String {
        switch u { case .brush, .basket: "Hold and drag to paint"; case .click: "Click the land or hold to pour"; case .pair: "Click one, then the other"; case .hold: "Hold to let it grow"; case .sling: "Pull back and let go"; case .instant, .toggle: "" }
    }
}

private struct PowerPages: View {
    let session: GodSession, items: [DrawerItem], columns: Int, height: CGFloat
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
                VStack(spacing: 6) {
                    SignButton("chevron.up", "Previous powers") { page = now - 1 }.disabled(now == 0)
                    Text("\(now + 1)/\(count)").font(.small).foregroundStyle(god.soft)
                    SignButton("chevron.down", "Next powers") { page = now + 1 }.disabled(now + 1 >= count)
                }.frame(width: 34)
            }
        }.onChange(of: session.candidate?.id, initial: true) { _, id in
            guard let id else { return }
            if let i = items.firstIndex(where: {
                switch $0 {
                case let .power(p): return p.id == id
                case let .setup(n, _): return id == "hand.kept" && n == session.sourceSetup
                default: return false
                }
            }) { page = i / perPage }
        }
    }
    @ViewBuilder private func cell(_ item: DrawerItem) -> some View {
        switch item {
        case let .power(q):
            let active = session.isOn(q), hover = over?.id == q.id || session.candidate?.id == q.id
            card(q.name, isOn: active, hover: hover) { PowerPicture(q, size: height > 60 ? 28 : 22, isWalking: hover) } action: { session.take(q) }
                .overlay(alignment: .topTrailing) {
                    if let slot = session.slots.first(where: { $0.value == q.id })?.key { Text("\(slot)").font(.small).padding(3) }
                    else if active && q.use == .toggle { Text("On").font(.small).padding(3) }
                }.onHover { over = $0 ? q : over?.id == q.id ? nil : over }
                .accessibilityIdentifier("power.\(q.id)").accessibilityHint(q.hint)
                .contextMenu { ForEach([1, 2, 3, 4, 5, 6, 7, 8, 9, 0], id: \.self) { n in Button("Put into slot \(n)") { session.keep(n, q) } } }
        case let .menu(room):
            card(room.title) { PixelIcon(rows: Art.room(room)) } action: { session.visit(room) }.help(room.hint).accessibilityIdentifier("menu.\(room.title)")
        case .world:
            card("This world") { PixelIcon(rows: Art.tab(.world)) } action: { session.open(.world) }.help("Its name, album and achievements")
        case let .setup(i, name):
            card(name) { Image(systemName: "shippingbox") } action: {
                if let p = session.power(named: "hand.kept") {
                    session.desk.wield(Stroke("hand.world.kept", hit: .world, value: .text(String(i))))
                    session.drop(); session.take(p, setup: i)
                }
            }.accessibilityIdentifier("setup.\(i)")
        case let .page(label, tab, sign):
            card(label) { Image(systemName: sign) } action: {
                if let id = session.chosenBeing ?? session.view.chosen.first { session.open(.being(id), tab: tab) }
            }.accessibilityIdentifier("page.\(tab)")
        case let .action(label, sign):
            card(label, isOn: label == "Follow" && session.following) { Image(systemName: sign) } action: {
                if label == "Follow" { session.follow() }
                else if label == "Step in" { session.possess() }
                else if let id = session.chosenBeing ?? session.view.chosen.first { session.favourite(.being(id)) }
            }.accessibilityIdentifier("action.\(label)")
        }
    }
    private func card(_ name: String, isOn: Bool = false, hover: Bool = false, @ViewBuilder picture: () -> some View, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                picture().font(.system(size: 17)).frame(height: height - 31)
                Text(name).font(.small).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true).minimumScaleFactor(0.9)
            }.padding(.horizontal, 2).frame(maxWidth: .infinity).frame(height: height)
                .background(isOn ? god.brass.opacity(0.16) : hover ? god.raised : god.raised.opacity(0.45), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isOn || hover ? god.brass : .clear, lineWidth: 1.5)).contentShape(.rect)
        }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
