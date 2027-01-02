import GodWorld
import SwiftUI
import WorldSim

extension GodSession.Room {
    var title: String {
        switch self {
        case .page: "About"
        case .basket: "Set up"
        case .keys: "Keys"
        case .hatch: "Advanced"
        default: bookTab!.rawValue
        }
    }
}

struct BookView: View {
    let session: GodSession
    @Environment(\.god) private var god
    @Environment(\.wideDesk) private var wide
    private static let tabs = BookTab.allCases.filter { $0 != .newWorld }
    var body: some View {
        let _ = session.deskPass?("book")
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: wide ? 2 : 0) {
                if session.room == .keys || session.room == .hatch || session.room == .maker {
                    Button { session.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                        .buttonStyle(.desk).deskID("Back")
                    PixelTitle(session.room!.title).padding(.top, 6).padding(.leading, 8)
                } else {
                    ForEach(Self.tabs, id: \.self) { tab in
                        let active = tab == session.book
                        ToolCell(tab.rawValue, isOn: active, action: {
                            if !active { session.book = tab }
                        }) {
                            PixelIcon(rows: tab == .album ? Art.tab(.chosen) : tab == .who ? Art.tab(.peoples) : Art.room(tab.room), size: 48)
                        }.frame(width: wide ? 75 : 57).deskID("book." + tab.rawValue)
                    }
                }
                Spacer(minLength: 0)
                SignButton("xmark", "Close", hint: "Esc") { session.close() }
            }.padding(.horizontal, wide ? 10 : 8).padding(.top, wide ? 10 : 8)
            content.padding(.bottom, 6)
        }.font(.plain).foregroundStyle(god.ink)
    }
    @ViewBuilder private var content: some View {
        switch session.room {
        case .chronicle: ChronicleRoom(session: session)
        case .list: ListRoom(session: session)
        case .graphs: GraphsRoom(session: session)
        case .laws, .hatch: LawsRoom(session: session, isHatch: session.room == .hatch)
        case .ages: AgesRoom(session: session)
        case .album: AlbumRoom(session: session)
        case .shelf: ShelfRoom(session: session)
        case .keys: KeysRoom()
        case .maker: MakerRoom(session: session)
        default: EmptyView()
        }
    }
}

struct FirstHints: View {
    let session: GodSession
    @Environment(\.god) private var god
    @State private var step = 3
    private static let prompts = ["Point at somebody", "Pick a power and use it", "Speed up time here"]
    static let key = "godBox.hintStep"
    var body: some View {
        GeometryReader { g in
            if Self.prompts.indices.contains(step), session.room == nil, !session.isHidden, !session.isSearching, session.prayer == nil,
               !session.showsMap, !session.hasWheel, session.view.driven.isEmpty, session.choosing == nil, session.tab == nil, !session.acting {
                let above = step == 2
                let anchor = step == 0 ? firstPerson(in: g.size) : nil
                let target = anchor ?? (above ? CGPoint(x: 68, y: 52) : CGPoint(x: g.size.width / 2, y: g.size.height - (session.power == nil ? 86 : 122)))
                let width: CGFloat = step == 1 ? 236 : 204
                let x = min(g.size.width - width - 8, max(8, target.x - width / 2))
                let below = above || target.y < 110
                HStack(spacing: 4) {
                    Text(Self.prompts[step]).font(.plain).fixedSize().deskID("hint.\(step)")
                    Spacer(minLength: 0)
                    Button("Skip") { advance(3) }.buttonStyle(.plain).foregroundStyle(god.soft)
                        .frame(minWidth: 32, minHeight: 28).accessibilityLabel("Skip hints").deskID("Skip hints")
                }.foregroundStyle(god.ink).padding(.horizontal, 12).frame(width: width, height: 40)
                    .plate(god, corners: false)
                    .overlay(alignment: .topLeading) {
                        Rectangle().fill(god.surface).frame(width: 10, height: 10)
                            .rotationEffect(.degrees(45)).offset(x: target.x - x - 5, y: below ? -3 : 33)
                    }
                    .offset(x: x, y: below ? target.y + 6 : target.y - 52)
            }
        }
        .onAppear { if let store = session.store { step = store.integer(forKey: Self.key) } }
        .onChange(of: session.view.hoverFact?.subject) { _, s in if step == 0, case .being = s { advance(1) } }
        .onChange(of: session.life.used) { before, after in
            if step == 1, after > before, session.room == nil { advance(session.speed > 1 ? 3 : 2) }
        }
        .onChange(of: session.speed) { before, after in if step == 2, after > max(1, before) { advance(3) } }
    }
    private func firstPerson(in size: CGSize) -> CGPoint? {
        var point: CGPoint?
        session.host.crowd? { _, body, feet in
            guard point == nil, body.kind == BodyKind.civilian.rawValue else { return }
            guard let p = session.host.project(feet + SIMD3(0, 0, 1.8)) else { return }
            if (36...max(36, size.width - 36)).contains(p.x), p.y > 64, p.y < size.height - 130 { point = p }
        }
        return point ?? CGPoint(x: size.width / 2, y: size.height / 2)
    }
    private func advance(_ next: Int) { step = next; session.store?.set(next, forKey: Self.key) }
}

struct AlbumRoom: View {
    let session: GodSession
    @State private var deeds = false
    @State private var reading: Page.Cell?
    @Environment(\.god) private var god
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button("Discoveries") { deeds = false; reading = nil }.buttonStyle(.desk(isOn: !deeds))
                Button("Deeds") { deeds = true; reading = nil }.buttonStyle(.desk(isOn: deeds))
            }.padding(10)
            if let page = session.view.page, page.subject == .world {
                RoomScroll {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(page.sections.filter { $0.tab == (deeds ? "Deeds" : "Album") }, id: \.title) { section in
                            PixelTitle(section.title)
                            ForEach(section.blocks.indices, id: \.self) { i in
                                switch section.blocks[i] {
                                case let .lines(lines):
                                    ForEach(lines.indices, id: \.self) { j in
                                        if !deeds, let bar = lines[j].bar { Meter(bar, colour: god.good) }
                                        else { LineView(line: lines[j], open: session.link, use: session.use) }
                                    }
                                case let .board(cells, _, _):
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 8)], alignment: .leading, spacing: 8) {
                                        ForEach(cells.filter { $0.name != "?" }, id: \.id) { cell in tile(cell) }
                                        ForEach(cells.filter { $0.name == "?" }, id: \.id) { cell in tile(cell) }
                                    }
                                default: EmptyView()
                                }
                            }
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 12)
                }.id(deeds)
            } else { Text("Opening the album…").foregroundStyle(god.soft).padding(12) }
        }.popover(isPresented: Binding(get: { reading != nil }, set: { if !$0 { reading = nil } })) {
            if let cell = reading {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text(cell.name == "?" ? "Not met yet" : cell.name).font(.head); Spacer(); SignButton("xmark", "Close details") { reading = nil } }
                    RoomScroll { Text(cell.line).font(.plain).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 180)
                }.padding(12).frame(width: 280).foregroundStyle(god.ink).background(god.surface)
            }
        }
    }
    private func tile(_ cell: Page.Cell) -> some View {
        let hidden = cell.name == "?"
        return Button { reading = cell } label: {
            VStack(spacing: 2) {
                Group {
                    if hidden { god.line.mask(discovery(cell)) }
                    else { discovery(cell) }
                }.frame(width: 32, height: 32)
                if !hidden {
                    Text(cell.name).font(.buttonName).lineLimit(nil).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.foregroundStyle(hidden ? god.soft : god.ink).padding(.horizontal, 2).frame(maxWidth: .infinity, minHeight: 66)
                .background(hidden ? god.ground : god.raised).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(hidden ? "Not met yet" : cell.name)
            .deskTip(hidden ? "Not met yet" : cell.name, cell.line)
    }
    @ViewBuilder private func discovery(_ cell: Page.Cell) -> some View {
        let key = String(cell.id.dropFirst("species.".count))
        if cell.id.hasPrefix("species."), let species = Lore.species[key] {
            FigureView(kind: species.kind, size: 32, species: key)
        }
        else if let entry = Lore.byKey[cell.id], let icon = GearArt.picture(entry.kind, entry.id) { PixelIcon(rows: icon, size: 32) }
        else if let icon = Lore.byKey[cell.id]?.icon, !icon.isEmpty { PixelIcon(rows: icon, size: 32) }
        else if !cell.icon.isEmpty { PixelIcon(rows: cell.icon, size: 32) }
        else if cell.name != "?" { Monogram(name: cell.name, size: 32) }
        else { PixelIcon(rows: Art.tab(.chosen), size: 32) }
    }
}

struct Empty: View { let title, line: String; var button: String?, deed: () -> Void = {}; @Environment(\.god) private var god
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PixelTitle(title).foregroundStyle(god.ink)
            Text(line).font(.plain).foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true)
            if let button { Button(button, action: deed).buttonStyle(.desk) }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A basket: what a power is filled with before it is used.
struct BasketRoom: View {
    let session: GodSession
    @State private var tab = ""
    @State private var name = ""
    @Environment(\.god) private var god
    var body: some View {
        if let p = session.basketPage {
            VStack(spacing: 0) {
                if session.power?.id == "gifts.drop" { gear(p) }
                else { PageBody(page: p, tab: tab, pick: { tab = $0 }, open: { session.link($0) }, use: { session.use($0, $1) }) }
                HStack(spacing: 6) {
                    RoomField(label: "Setup name", text: $name)
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button("Save") { session.keepBasket(as: title); name = "" }.buttonStyle(.desk)
                        .disabled(title.isEmpty).deskTip("Save setup", "Find it again among your saved setups.")
                    Button("Clear") { session.confirmation = .clearBasket { [draft = $name] in draft.wrappedValue = "" } }.buttonStyle(.desk)
                        .disabled(session.power.flatMap { session.baskets[$0.id] }?.isEmpty ?? true)
                }.padding(10).overlay(alignment: .top) { Rectangle().fill(god.line).frame(height: 1) }
            }
        } else { Empty(title: "Ready to paint", line: "This power needs no setup. Choose Paint to use it on the ground.") }
    }
    private func gear(_ page: Page) -> some View {
        RoomScroll {
            VStack(alignment: .leading, spacing: 8) {
                Text("Leave a group empty to let chance decide.").foregroundStyle(god.soft)
                ForEach(page.sections, id: \.title) { section in
                    ForEach(section.blocks.indices, id: \.self) { i in
                        if case let .lines(lines) = section.blocks[i] {
                            ForEach(lines.indices, id: \.self) { j in
                                let line = lines[j]
                                if case let .choice(options, now, _) = line.control, let field = line.power {
                                    HStack(spacing: 8) {
                                        Text(section.title).font(.head)
                                        if !now.isEmpty { Text("\(now.count) chosen").foregroundStyle(god.soft) }
                                    }
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 4)], spacing: 4) {
                                        ForEach(options, id: \.id) { option in
                                            gearChoice(option.id, option.name, field, now)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }.padding(12)
        }
    }
    private func gearChoice(_ id: String, _ name: String, _ field: String, _ now: [String]) -> some View {
        let selected = now.contains(id)
        let kind: Entry.Kind = field == "give" ? .item : field == "stuff" ? .material : .quality
        let entry = Lore.find(kind, id)
        return Button { session.use(field, .list(selected ? now.filter { $0 != id } : now + [id])) } label: {
            VStack(spacing: 2) {
                if let icon = GearArt.picture(kind, id) { PixelIcon(rows: icon, size: 30) }
                else if let entry, !entry.icon.isEmpty { PixelIcon(rows: entry.icon, size: 30) }
                Text(name).font(.small).lineLimit(2).multilineTextAlignment(.center).padding(.horizontal, 4)
            }.frame(maxWidth: .infinity).contentShape(.rect)
        }.buttonStyle(PixelButton(isOn: selected, height: 72, inset: 0)).deskTip(name, entry?.line ?? "")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Large silhouettes for the small choices, in the same palette as the powers.
enum GearArt {
    static let items: [String: [String]] = [
        "sword": ["........wk",".......wck","......wck.",".....wck..",".y..wck...",".oywck....","..oyo.....",".nN.yo....","yN........","ok........"],
        "axe": ["....g.w...","...gwgwn..","..gwwnggw.","...gnNggwk","...nNgwwgk","..nN..ggk.",".nN.......","nN........","N.........",".........."],
        "hammer": ["....g.....","...gwgg...","..gwggGg..","...GgGwwg.","....nNgGg.","...nN..G..","..nN......",".nN.......","nN........","N........."],
        "spear": [".......www","......wggk","......ggk.",".....rrk..","....sn....","...sn.....","..sn......",".sn.......","sn........","N........."],
        "bow": ["..nnNN....",".s....n...","..g....n..","...g....n.","....g...n.",".....g..y.","......g.n.",".......gn.","........n.",".......N.."],
        "helmet": ["...gggg...","..gwggGg..",".gwgggGGg.",".gwwwgggg.",".ggkkkkGg.",".ggk.gkGG.",".Ggk.gkGG.",".GG..G.GG.","..........",".........."],
        "armour": ["..gg..gg..",".gwgGGggg.","gwgwgGGgGg","gggwgggGGG","GGgggygGGG","..GggggG..","..ggggGG..","..NNyyNN..","..ggggGG..","..GGGGGG.."],
        "boots": [".ggg..ggg.",".GGG..GGG.",".nNN..nNN.",".ynN..ynN.",".nNN..nNN.",".nNN..nNN.","nnnN.nnnN.","nNNN.nNNN.","kkkk.kkkk.",".........."],
        "ring": ["....ww....","...wccB...","...bcbB...","..yyBByy..",".yo....yo.",".y......o.",".y......o.",".oy....yo.","..oyyyyo..","...oooo..."],
        "amulet": [".y......y.",".o......o.","..y....y..","...y..y...","....yy....","...ywwy...","..ywmpry..","..oyppyN..","...oyoN...","....N....."],
        "stick": [".......s..",".....s.n..",".....n.n..","......nN..",".....nN...","....nN....","..nnN.....",".nn.......","nN........","N........."],
        "solderingiron": [".........w","........y.",".......o..","......r...",".....gG...","....gG....","..ggG.....",".rrRG.....","rrR.......","RR........"],
        "soldermaul": ["...oo.....","..oyyr....","..yorRrr..","...Rygoyr.","....Ngyyr.","...gnRorR.","..gn..RR..",".gn.......","gn........","N........."],
        "frostmallet": ["....cc....","...cwwc...","..wcwccc..","..bcbbcwc.","....gBwwcc","...gg.bcb.","..gg...b..",".gg.......","gb........","B........."],
        "umbrella": ["....g.....","..wwwww...",".wwrrwww..","wwrrrrwww.","rwwrrwwrrr","R..rg..r.R","....g.....","....g.....","..g.g.....","..ggg....."],
        "lanternstaff": ["...yyyyy..","..ynNNNy..","..on...g..","..nn..ggg.","..nn..wyw.","..nn..yoy.","..nn..GGG.","..nn......","..nn......","..NN......"],
        "mosscrook": ["....lll...","...leeel..","..le...e..","..e..lle..",".le..eE...","..n.......",".nN.l.....",".neE......",".n........",".N........"],
        "boilerstaff": [".....o....","...wryr...","....ooo...","..gggggg..","..GorrrG..","..GrrrrG..","..gggggg..","....nN....","....nN....","....NN...."],
        "bonerattle": ["..ww.ww...",".wwwwwg...",".wkkwkkg..",".wgwwwwg..","..gwwgg...","....rg....","...wg.....","..wg......",".wwg......",".gg......."],
        "loudhorn": [".......yy.","......yyoy","...oooyyoy",".yyyoooyoy","yooyoooyoy","...Nnoyyoy","....yooyoy","....yy.yo.",".....y....",".........."],
        "saucertorch": ["....ww....","..wccccw..","..gbccbg..",".gwggggwg.","ccggyyggcc",".GBBBBBBG.","....gg....","....cc....","....gg....","....GG...."]
    ]
    private static let materials: [String: Character] = ["twig":"n", "bone":"w", "leather":"N", "slag":"G", "copper":"o", "brass":"s", "silicon":"g", "cobalt":"b", "gold":"y", "moonstone":"c", "starmetal":"p"]
    private static let ingots = materials.mapValues { ink in
        ["..........","..........","...wwwwww.","..w######g",".w######gG",".ggggggggG",".######GG.",".GGGGGGG..","..........",".........."].map { $0.replacingOccurrences(of: "#", with: String(ink)) }
    }
    private static let qualities = [
        "burning": "gifts.ignite", "clever": "gifts.inspire", "clingy": "gifts.curse", "commanding": "states.dust.crown",
        "dizzying": "gifts.confuse", "everlasting": "gifts.mend", "freezing": "gifts.freeze", "hearty": "gifts.feast",
        "heavy": "ruin.thumper", "honest": "states.peace", "keen": "gifts.arm", "light": "ruin.gust",
        "quick": "gifts.coffee", "sticky": "gifts.slow", "stout": "gifts.shield", "sure": "gifts.drill",
        "touched": "hand.favourite", "venomous": "gifts.poison"
    ]
    static func picture(_ kind: Entry.Kind, _ id: String) -> [String]? {
        switch kind {
        case .item: items[id]
        case .material: ingots[id]
        case .quality: qualities[id].flatMap { PowerArt.art[$0] }
        default: nil
        }
    }
}

/// Live editing matters here: pressing Save or Make must use the last keystroke, even before focus moves.
struct RoomField: View {
    let label: String
    @Binding var text: String
    var limit = 30
    @FocusState private var focused: Bool
    @Environment(\.god) private var god
    var body: some View {
        TextField(label, text: $text).focused($focused)
            .font(.plain).foregroundStyle(god.ink).accessibilityLabel(label).pixelField()
            .overlay(Rectangle().strokeBorder(focused ? god.brassHi : .clear, lineWidth: 2).allowsHitTesting(false))
            .onChange(of: text) { _, s in if s.count > limit { text = String(s.prefix(limit)) } }
    }
}

/// All there are of one sort, and several of them side by side.
struct ListRoom: View { let session: GodSession; @State private var query = ""; @State private var order = Order.given; @Environment(\.god) private var god
    enum Order: String, CaseIterable { case given = "Default order", name = "By name", value = "By number" }
    @State private var peopleOnly = false
    @State private var pickingOrder = false
    @State private var choosing = false
    static let layers = [Layer.beings, .favourites, .villages] + Layer.allCases.filter { ![.beings, .favourites, .villages, .none].contains($0) }
    static let choices = [("People", "People")] + layers.map { ($0.rawValue, $0.rawValue) }
    static func sorted(_ l: [Page.Line], _ query: String, _ order: Order) -> [Page.Line] { let l = query.isEmpty ? l : l.filter { $0.label.localizedStandardContains(query) || $0.value.localizedStandardContains(query) }
        func number(_ s: String) -> Double { Double(s.prefix { $0.isNumber || $0 == "." || $0 == "-" || $0 == "," }.replacingOccurrences(of: ",", with: "")) ?? -.infinity }
        switch order {
        case .given: return l
        case .name: return l.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        case .value:
            return l.sorted { a, b in
                if case let .being(_, _, _, bornA) = a.picture, case let .being(_, _, _, bornB) = b.picture { return bornA < bornB }
                return number(a.value) > number(b.value)
            }
        }
    }
    var body: some View {
        if session.bookDetail == "Compare" { CompareView(session: session, done: session.goBack) }
        else {
            let onlyPeople = peopleOnly && session.listed == .beings
            let list = onlyPeople ? session.view.list.filter { line in
                if case .being(_, _, true, _) = line.picture { return true }; return false
            } : session.view.list
            let all = Self.sorted(list, query, order)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    ChoiceMenu(name: "What to list", all: Self.choices, now: onlyPeople ? "People" : session.listed.rawValue) {
                        query = ""; choosing = false; peopleOnly = $0 == "People"
                        session.list(peopleOnly ? .beings : Layer(rawValue: $0)!)
                    }.fixedSize()
                    SearchField(hint: "Find", text: $query)
                    Button { pickingOrder.toggle() } label: {
                        HStack(spacing: 4) { Text(orderTitle(order)); Image(systemName: "chevron.down").font(.small) }
                    }.buttonStyle(.desk(isOn: pickingOrder)).fixedSize().deskID("order." + orderTitle(order))
                    Button(choosing ? "Cancel" : "Compare") {
                        choosing.toggle()
                        if !choosing { clearComparison() }
                    }.buttonStyle(.desk).fixedSize().disabled(!choosing && list.isEmpty).deskID("chooseComparison")
                }.padding(12)
                if pickingOrder {
                    Flow(gap: 4) {
                        ForEach(Order.allCases, id: \.self) { choice in
                            Chip(orderTitle(choice)) { order = choice; pickingOrder = false }.deskID("sort." + orderTitle(choice))
                        }
                        if session.listed == .beings && !onlyPeople {
                            Chip("Oldest person") { peopleOnly = true; order = .value; pickingOrder = false }.deskID("sort.Oldest person")
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 8)
                }
                if all.isEmpty && !query.isEmpty {
                    NoMatches(kind: "matches", filter: session.listed.rawValue, query: query) { query = "" }
                } else if all.isEmpty {
                    let layer = session.listed
                    if onlyPeople {
                        Empty(title: "No people yet", line: "Choose a people and click on land to give them a home.", button: "Choose a people") {
                            session.close(); session.browse(.peoples)
                        }
                    } else if layer == .beings {
                        Empty(title: "Nobody lives here yet", line: "Choose a creature and click on land to give it a home.", button: "Choose a creature") { session.close(); session.browse(.life) }
                    } else {
                        Empty(title: layer == .sickness ? "Everyone is healthy" : "Nothing in \(layer.rawValue) yet",
                              line: layer == .favourites ? "Mark a favourite on its card to find it here." : "Look through the people and animals living here.",
                              button: "Show everyone") { session.list(.beings) }
                    }
                } else {
                    RoomScroll {
                        LazyVStack(spacing: 0) {
                            ForEach(all.indices, id: \.self) { i in row(all[i]) }
                        }.padding(.horizontal, 12).padding(.bottom, 8)
                    }.id(session.listed)
                }
                if choosing {
                    HStack(spacing: 8) {
                        let count = session.comparing.count
                        Text(count == 0 ? "Choose two to six" : count == 1 ? "Choose one more" : "\(count) of 6 selected")
                            .foregroundStyle(god.soft)
                        Spacer(minLength: 0)
                        if count > 0 { Button("Clear", action: clearComparison).buttonStyle(.desk) }
                        Button("Show comparison") {
                            choosing = false; session.bookDetail = "Compare"
                        }.buttonStyle(.desk(isOn: count >= 2)).disabled(count < 2).deskID("showComparison")
                    }.padding(10).background(god.raised.opacity(0.5))
                }
            }
        }
    }
    private func orderTitle(_ order: Order) -> String {
        guard session.listed == .beings else { return order.rawValue }
        return switch order { case .given: "Most renowned"; case .value: "Oldest first"; case .name: order.rawValue }
    }
    @ViewBuilder private func picture(_ line: Page.Line) -> some View {
        switch line.picture {
        case let .being(kind, look, _, _): FigureView(kind: kind, look: look, size: 32)
        case let .banner(banner): BannerView(banner, size: 27)
        case nil: Monogram(name: line.label, size: 32)
        }
    }
    private func clearComparison() {
        for subject in session.comparing { session.compare(subject) }
        session.desk.look(at: nil)
    }
    private func row(_ line: Page.Line) -> some View {
        Group {
            if let subject = line.link, choosing || line.control == nil {
                let included = choosing && session.comparing.contains(subject)
                Button {
                    if choosing { session.compare(subject) } else { session.link(subject) }
                } label: {
                    HStack(spacing: 8) {
                        picture(line).frame(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.label).fontWeight(.semibold).foregroundStyle(god.ink)
                            if !line.value.isEmpty { Text(value(line)).font(.small).monospacedDigit().foregroundStyle(god.soft) }
                        }.lineLimit(nil).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        if choosing {
                            Image(systemName: included ? "checkmark.square.fill" : "square")
                                .font(.head).foregroundStyle(included ? god.brass : god.soft)
                                .frame(width: 24).layoutPriority(1).accessibilityHidden(true)
                        }
                    }.frame(minHeight: 34).contentShape(.rect)
                }.buttonStyle(.plain).godDrag(choosing ? nil : subject, in: session)
                    .disabled(choosing && !included && session.comparing.count == 6)
                    .accessibilityAddTraits(included ? .isSelected : [])
                    .deskID((choosing ? "compare." : "line.") + line.label)
            } else { LineView(line: line, open: session.link, use: session.use) }
        }.padding(.vertical, 5).overlay(alignment: .bottom) { god.line.frame(height: 2) }
    }
    private func value(_ line: Page.Line) -> String {
        guard let count = Int(line.value) else { return line.value }
        switch session.listed {
        case .biomes: return "\(count.formatted()) tiles"
        case .crowds: return "\(count.formatted()) per 100 tiles"
        case .warmth: return "\(count.formatted()) heat"
        case .kingdoms, .villages, .alliances, .clans, .cultures, .religions, .languages, .families, .makes, .armies:
            return "\(count.formatted()) \(count == 1 ? "member" : "members")"
        default: return line.value
        }
    }
}
struct CompareView: View { let session: GodSession, done: () -> Void; @Environment(\.god) private var god
    static let tones: [UInt32] = [0xD1493F, 0x3E7BD1, 0x4E9A45, 0xE88A3A, 0xA35BC9, 0x5FC9D6]
    /// The same graph of each page in one, a colour to a page.
    static func graphs(_ p: [Page]) -> [(name: String, series: [(name: String, colour: UInt32, points: [Float])])] { var order: [String] = [], by: [String: [(name: String, colour: UInt32, points: [Float])]] = [:]
        for (i, page) in p.enumerated() { for case let .graph(g) in page.sections.flatMap(\.blocks) { for s in g { if by[s.name] == nil { order.append(s.name) }; by[s.name, default: []].append((page.title, tones[i % tones.count], s.points)) } } }
        return order.map { ($0, by[$0]!) } }
    /// Lines with something to read that more than one of them has.
    static func rows(_ p: [Page]) -> [(label: String, values: [String])] { var order: [String] = [], by: [String: [Int: String]] = [:]
        for (i, page) in p.enumerated() { for case let .lines(l) in page.sections.flatMap(\.blocks) { for x in l where !x.value.isEmpty { if by[x.label] == nil { order.append(x.label) }; if by[x.label]?[i] == nil { by[x.label, default: [:]][i] = x.value } } } }
        return order.compactMap { l in by[l]!.count > 1 ? (l, p.indices.map { by[l]![$0] ?? "–" }) : nil } }
    var body: some View {
        let pages = session.comparing.compactMap { session.compared[$0] }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: done) { Label("Back to list", systemImage: "chevron.left") }.buttonStyle(.desk)
                Spacer()
                Text("Comparing \(session.comparing.count)").foregroundStyle(god.soft)
            }.padding(12)
            if pages.count != session.comparing.count {
                Empty(title: "Gathering records", line: "\(pages.count) of \(session.comparing.count) ready")
            } else {
                let rows = Self.rows(pages), charts = Self.graphs(pages)
                RoomScroll {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(charts, id: \.name) { g in
                            Text(g.name).fontWeight(.semibold)
                            GraphView(g.series)
                        }
                        if pages.count <= 3 {
                            Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 8) {
                                GridRow {
                                    Color.clear.frame(width: 0, height: 0)
                                    ForEach(pages.indices, id: \.self) { i in name(pages, i) }
                                }
                                ForEach(rows, id: \.label) { row in
                                    GridRow {
                                        Text(row.label).foregroundStyle(god.soft)
                                        ForEach(pages.indices, id: \.self) { i in Text(row.values[i]).monospacedDigit() }
                                    }
                                }
                            }.fixedSize(horizontal: false, vertical: true)
                        } else {
                            ForEach(rows, id: \.label) { row in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(row.label).foregroundStyle(god.soft)
                                    ForEach(pages.indices, id: \.self) { i in
                                        HStack(alignment: .firstTextBaseline) {
                                            name(pages, i); Spacer()
                                            Text(row.values[i]).monospacedDigit().multilineTextAlignment(.trailing)
                                        }
                                    }
                                }
                            }
                        }
                        if charts.isEmpty && rows.isEmpty { Text("No shared numbers or details. Choose two of the same kind.").foregroundStyle(god.soft) }
                    }.padding(.horizontal, 12).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
    private func name(_ pages: [Page], _ i: Int) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(Color(rgb: Self.tones[i])).frame(width: 9, height: 9)
            Text(pages[i].title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension Happening {
    var signature: String { "\(year.bitPattern):\(text)" }
    @MainActor func visit(in session: GodSession) {
        session.close()
        if let place {
            session.go(to: place)
            if let subject { session.open(subject) }
        } else if let subject { session.link(subject) }
        else { session.book = .story; session.chronicleFilter = nil; session.bookQuery = text }
    }
}

struct ChronicleRoom: View {
    @Bindable var session: GodSession
    @State private var lastRead: String?
    @State private var searching = false
    @Environment(\.god) private var god
    private static let sections: [Happening.Section] = [.god, .favourites, .wars, .rulers, .horrors, .disasters, .places, .houses, .beliefs]
    @Environment(\.wideDesk) private var wide
    private var key: String {
        let world = session.kept?.uuidString ?? "\(session.view.plan.seed).\(session.view.plan.name)"
        return "godBox.story.\(world)"
    }
    var body: some View {
        let filter = session.chronicleFilter, query = session.bookQuery
        let history = session.view.history, you = filter == Happening.Section.god.rawValue
        let requests = session.view.prayers
        let prayers = query.isEmpty ? requests : requests.filter { p in
            p.words.localizedStandardContains(query) || p.name.localizedStandardContains(query) || p.line.localizedStandardContains(query)
                || p.powerName?.localizedStandardContains(query) == true
        }
        let all = history.indices.reversed().filter { i in
            history[i].isNews && (filter == nil || history[i].section.rawValue == filter) && (query.isEmpty || history[i].text.localizedStandardContains(query))
        }
        let boundary = lastRead.flatMap { mark in history.lastIndex { $0.signature == mark } }
        VStack(alignment: .leading, spacing: 0) {
            storyFilters(query)
            if you || (filter == nil && !query.isEmpty && !prayers.isEmpty) {
                stories(all, history, boundary, prayers: prayers, settings: you).id([filter ?? "", query])
            } else if filter == nil && query.isEmpty && all.isEmpty && !prayers.isEmpty {
                stories(all, history, boundary, prayers: prayers)
            } else if filter == nil && query.isEmpty && all.isEmpty {
                Empty(title: "The story starts here", line: "Bring someone into the world to see what happens.", button: "Choose a creature") {
                    session.close(); session.browse(.life)
                }
            } else if all.isEmpty {
                NoMatches(kind: "events", filter: filter, query: query) { session.chronicleFilter = nil; session.bookQuery = "" }
            } else {
                stories(all, history, boundary).id([filter ?? "", query])
            }
        }.onAppear { lastRead = session.store?.string(forKey: key) }
            .onDisappear { if let newest = history.last { session.store?.set(newest.signature, forKey: key) } }
    }
    private func storyFilters(_ query: String) -> some View {
        HStack(spacing: 4) {
                if searching || !query.isEmpty {
                    SearchField(hint: "Find a story", text: $session.bookQuery)
                    Button("Done") { session.bookQuery = ""; searching = false }.buttonStyle(.desk)
                } else {
                    FilterRow(names: Self.sections.map(\.rawValue), selection: $session.chronicleFilter, all: "Everything")
                    Spacer(minLength: 0)
                    Button("Find") { searching = true }.buttonStyle(.desk).fixedSize()
                }
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }
    private func stories(_ all: [Int], _ history: [Happening], _ boundary: Int?, prayers: [PrayerSight] = [], settings: Bool = false) -> some View {
        RoomScroll {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if settings {
                            HStack(spacing: 20) {
                                noticeSwitch("Show news", $session.showNews)
                                noticeSwitch("Show prayers", $session.showPrayers)
                            }.padding(.bottom, 4)
                        }
                        if !prayers.isEmpty {
                            separator("Prayers")
                            ForEach(prayers) { request in
                                PrayerLine(session: session, request: request, onDesk: false, compact: !wide)
                                    .padding(.vertical, 6).overlay(alignment: .bottom) { god.line.frame(height: 1) }
                            }
                        } else if settings && all.isEmpty {
                            Text(session.bookQuery.isEmpty ? "Nobody is asking for help right now." : "No matching prayers or stories.")
                                .foregroundStyle(god.soft).padding(.vertical, 8)
                        }
                        ForEach(0..<((all.count + 11) / 12), id: \.self) { batch in
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach((batch * 12)..<min(all.count, batch * 12 + 12), id: \.self) { i in
                                    let h = history[all[i]]
                                    if let boundary, i == 0, all[i] > boundary { separator("Since you last looked") }
                                    if i == 0 || Int(history[all[i - 1]].year) != Int(h.year) {
                                        separator("Year \(Int(h.year))")
                                    } else if let boundary, all[i] <= boundary, all[i - 1] > boundary {
                                        separator("Earlier")
                                    }
                                    event(h)
                                }
                            }
                        }
                    }.padding(.horizontal, 14).padding(.bottom, 8)
        }
    }
    private func noticeSwitch(_ title: String, _ setting: Binding<Bool>) -> some View {
        HStack(spacing: 6) {
            Switch(isOn: setting.wrappedValue) { setting.wrappedValue.toggle() }
                .accessibilityLabel(title).deskID(title)
            Text(title).onTapGesture { setting.wrappedValue.toggle() }.accessibilityHidden(true)
        }.deskTip(title, "Show these notices over the world. You can always read them here.")
    }
    private func separator(_ title: String) -> some View {
        HStack {
            PixelTitle(title)
            Rectangle().fill(god.line).frame(height: 2)
        }.padding(.vertical, 4).accessibilityAddTraits(.isHeader)
    }
    private func dateline(_ h: Happening) -> String {
        let when = Season.at(year: h.year).title
        guard let place = h.place else { return when }
        var nearest: Mark?, distance: Float = 24 * 24
        for mark in session.view.marks where mark.kind == .name && !mark.text.isEmpty {
            let dx = place.x - mark.at.x, dy = place.y - mark.at.y
            if dx * dx + dy * dy < distance {
                distance = dx * dx + dy * dy; nearest = mark
            }
        }
        guard let nearest else { return when }
        // Map labels carry today's headcount, not the population when the event happened.
        let count = " \(nearest.population)"
        let village = nearest.text.hasSuffix(count) ? nearest.text.dropLast(count.count) : nearest.text[...]
        return (distance > 100 ? "Near " : "") + String(village) + " · " + when
    }
    private func event(_ h: Happening) -> some View {
        let linked = h.place != nil || h.subject != nil
        let row = HStack(spacing: 12) {
            NewsPortrait(session: session, event: h, size: 40).frame(width: 40, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(h.text).font(.plain.weight(.semibold)).foregroundStyle(god.ink).deskID("story." + h.text)
                Text(dateline(h)).font(.small).foregroundStyle(god.soft)
            }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if linked {
                Text(h.place == nil ? "Look" : "Go there").foregroundStyle(god.ink)
                    .frame(width: 76, height: 28).background(god.raised)
                    .overlay(Rectangle().strokeBorder(god.edge, lineWidth: 2))
            }
        }.padding(.vertical, 6).frame(minHeight: 56).contentShape(.rect)
        return Group {
            if linked {
                Button { h.visit(in: session) } label: { row }.buttonStyle(.plain)
                    .accessibilityHint(h.place == nil ? "Open the card" : "Go to this event")
            } else { row.accessibilityElement(children: .combine) }
        }.deskID("event.\(h.section.rawValue)")
            .overlay(alignment: .bottom) { god.line.frame(height: 1) }
    }
}

struct GraphsRoom: View {
    let session: GodSession
    @State private var isRecent = false
    @State private var picked = ["monthly.People", "monthly.Animals", "died"]
    @Environment(\.wideDesk) private var wide
    @State private var query = ""
    @Environment(\.god) private var god
    struct Metric: Identifiable {
        let id, name: String, value: Int, history: [Float]
    }
    private static let first = Dictionary(uniqueKeysWithValues: ["monthly.People", "monthly.Villages", "monthly.Animals", "event.born", "died", "event.warBegan",
                                "monthly.Kingdoms", "monthly.Monsters", "souls", "monthly.Houses", "monthly.Births last month",
                                "monthly.Deaths last month", "monthly.Average mood", "monthly.Coins", "monthly.Plants"].enumerated().map { ($0.element, $0.offset) })
    /// The same event can be tallied by the world immediately and again when its story is told.
    static func metrics(_ v: Desk.View) -> [Metric] {
        var keys = Set(v.counts.keys).union(v.statistics.keys)
        keys.formUnion(["event.born", "died", "event.warBegan"])
        for (counter, source) in [("event.died", "died"), ("event.stole", "thefts"), ("event.spell", "spells")] where keys.contains(source) {
            keys.remove(counter)
        }
        var list = keys.compactMap { key -> Metric? in
            guard !key.hasPrefix("told.") else { return nil }
            return Metric(id: key, name: Desk.View.countTitle(key), value: v.counts[key] ?? 0, history: [])
        }
        if let p = v.page, p.subject == .world {
            for section in p.sections where section.tab == "Numbers" {
                for case let .graph(series) in section.blocks {
                    for line in series {
                        if line.name == "Burning tiles", keys.contains("land.fires") { continue }
                        list.append(Metric(id: "monthly." + line.name, name: line.name, value: Int(line.points.last ?? 0), history: line.points))
                    }
                }
            }
        }
        return list.sorted {
            let a = first[$0.id] ?? first.count, b = first[$1.id] ?? first.count
            return a != b ? a < b : ($0.name, $0.id) < ($1.name, $1.id)
        }
    }
    private func chart(_ selected: [Metric]) -> (series: [GraphView.Series], years: [Double]) {
        let v = session.view
        let samples = selected.map { m -> ([Float], [Double]) in
            if m.id.hasPrefix("monthly.") {
                let last = floor(v.year * 12)
                let years = m.history.indices.map { max(0, (last - Double(m.history.count - 1 - $0)) / 12) }
                return (m.history, years)
            }
            var points = (v.statistics[m.id] ?? []).map(Float.init)
            if points.isEmpty {
                if m.value == 0 && !v.sampleYears.isEmpty { return (Array(repeating: 0, count: v.sampleYears.count), v.sampleYears) }
                return ([Float(m.value)], [v.year])
            }
            var years = v.sampleYears.count < points.count ? Desk.View.years(endingAt: v.year, count: points.count) : Array(v.sampleYears.suffix(points.count))
            if let last = years.last, let current = v.counts[m.id] {
                if last < v.year { years.append(v.year); points.append(Float(current)) }
                else if last == v.year { points[points.count - 1] = Float(current) }
            }
            return (points, years)
        }
        let timeline: [Double]
        if samples.count == 1 { timeline = isRecent ? samples[0].1.filter { $0 >= v.year - 6 } : samples[0].1 }
        else { timeline = Set(samples.flatMap { $0.1 }).filter { !isRecent || $0 >= v.year - 6 }.sorted() }
        let lines = selected.indices.map { i -> GraphView.Series in
            let (values, dates) = samples[i]
            if dates == timeline { return (selected[i].name, CompareView.tones[i], values) }
            var j = 0, points = [Float]()
            for year in timeline where !dates.isEmpty && year >= dates[0] {
                while j + 1 < dates.count && dates[j + 1] <= year { j += 1 }
                points.append(values[j])
            }
            return (selected[i].name, CompareView.tones[i], points)
        }
        return (lines, timeline)
    }
    var body: some View {
        let _ = session.deskPass?("numbers")
        let all = Self.metrics(session.view), selected = picked.compactMap { id in all.first { $0.id == id } }
        let graph = chart(selected), visible = all.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        RoomScroll {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Button("All years") { isRecent = false }.buttonStyle(.desk(isOn: !isRecent))
                    Button("Last six years") { isRecent = true }.buttonStyle(.desk(isOn: isRecent))
                    Spacer()
                    Text("\(selected.count) of 6 lines").font(.small).foregroundStyle(god.soft)
                }
                if !graph.years.isEmpty {
                    GraphView(graph.series, height: wide ? 148 : 88, years: graph.years, events: session.view.history.filter { $0.isNews && ($0.section == .wars || $0.section == .disasters) }) {
                        $0.visit(in: session)
                    }
                } else {
                    Text(selected.isEmpty ? "Choose a number below to see it over time." : "The first point appears after ten seconds of play.")
                        .foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true)
                }
                if all.count > 9 { SearchField(hint: "Find a number", text: $query) }
                if visible.isEmpty && !query.isEmpty { NoMatches(kind: "numbers", filter: nil, query: query) { query = "" } }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 8)], alignment: .leading, spacing: 4) {
                    ForEach(visible) { metric in choice(metric) }
                }
                if session.view.counts.keys.contains(where: { $0.hasPrefix("died.") }) {
                    DisclosureGroup("Causes of death") {
                        WorldLines(session: session, tab: "Numbers") { $0.label.hasPrefix("Died of ") }
                    }
                }
                DisclosureGroup("Your play time and powers") {
                    fact("Worlds made", session.life.worlds.formatted())
                    fact("Powers used", session.life.used.formatted())
                    fact("Hours playing", (session.life.minutes / 60).formatted(.number.precision(.fractionLength(1))))
                }
            }.padding(14)
        }
    }
    private func choice(_ m: Metric) -> some View {
        let index = picked.firstIndex(of: m.id)
        return Button {
            if let index { picked.remove(at: index) } else if picked.count < 6 { picked.append(m.id) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: index == nil ? "square" : "checkmark.square.fill")
                    .foregroundStyle(index.map { Color(rgb: CompareView.tones[$0]) } ?? god.soft)
                Text(m.name).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text(m.value.formatted()).monospacedDigit()
            }.frame(minHeight: 28).contentShape(.rect)
        }.buttonStyle(.plain).disabled(index == nil && picked.count >= 6).accessibilityAddTraits(index != nil ? .isSelected : [])
    }
    private func fact(_ a: String, _ b: String) -> some View {
        HStack { Text(a).foregroundStyle(god.soft); Spacer(); Text(b).monospacedDigit().foregroundStyle(god.ink) }.font(.plain)
    }
}

struct LawsRoom: View {
    @Bindable var session: GodSession
    var isHatch = false
    @State private var showsAdvanced = false
    @Environment(\.god) private var god
    private static func groups(_ advanced: Bool) -> [(name: String, laws: [Law])] {
        var names: [String] = [], by: [String: [Law]] = [:]
        for l in Realm.lawBook where ["Hatch", "Maintenance hatch"].contains(l.group) == advanced {
            let name = advanced ? "Advanced" : l.group
            if by[name] == nil { names.append(name) }
            by[name, default: []].append(l)
        }
        return names.map { ($0, by[$0]!) }
    }
    private static let standard = groups(false), advanced = groups(true)
    static func resetRules(_ session: GodSession) {
        for group in standard {
            for law in group.laws where (session.view.laws[law.id] ?? law.isOnAtFirst) != law.isOnAtFirst {
                session.setLaw(law.id, law.isOnAtFirst)
            }
        }
    }
    private var selection: Binding<String?> { isHatch ? $session.advancedFilter : $session.lawFilter }
    private func on(_ law: Law) -> Bool { session.view.laws[law.id] ?? law.isOnAtFirst }
    var body: some View {
        let query = session.bookQuery, filter = selection.wrappedValue
        let groups = isHatch ? Self.advanced : (query.isEmpty && filter != "Changed" ? Self.standard : Self.standard + Self.advanced)
        let matches = groups.compactMap { group -> (name: String, laws: [Law])? in
            let laws = group.laws.filter { law in
                (filter != "Changed" || on(law) != law.isOnAtFirst) &&
                (query.isEmpty || law.name.localizedStandardContains(query) || law.hint.localizedStandardContains(query))
            }
            return laws.isEmpty ? nil : (group.name, laws)
        }
        let shown = matches.filter { filter == nil || filter == "Changed" || filter == $0.name }
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    SearchField(hint: "Find a rule", text: $session.bookQuery)
                    if !isHatch {
                        Button("Reset rules") { session.confirmation = .rules }.buttonStyle(.desk).fixedSize()
                            .disabled(!Self.standard.contains { $0.laws.contains { on($0) != $0.isOnAtFirst } })
                    }
                }
                FilterRow(names: isHatch ? ["Changed"] : ["Changed"] + (query.isEmpty ? groups.map(\.name) : matches.map(\.name)), selection: selection)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(12)
            if shown.isEmpty {
                NoMatches(kind: "rules", filter: filter, query: query) { session.bookQuery = ""; selection.wrappedValue = nil }
            } else {
                RoomScroll {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(shown, id: \.name) { g in laws(g.name, g.laws) }
                        if !isHatch, query.isEmpty, filter == nil {
                            DisclosureGroup("Advanced", isExpanded: $showsAdvanced) {
                                ForEach(Self.advanced, id: \.name) { group in lawGrid(group.laws) }
                            }
                        }
                    }.padding(.horizontal, 14).padding(.bottom, 14)
                }.id([filter ?? "", query])
            }
        }
    }
    private func laws(_ name: String, _ laws: [Law]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(.plain.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(laws.count(where: { on($0) })) of \(laws.count) on").font(.small).foregroundStyle(god.soft)
            }
            lawGrid(laws)
        }
    }
    private func lawGrid(_ laws: [Law]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 272), spacing: 8)], spacing: 4) {
            ForEach(laws) { l in
                HStack(spacing: 4) {
                    FuseRow(law: l, isOn: on(l)) { session.setLaw(l.id, $0) }.deskID("law.\(l.id)")
                    if on(l) != l.isOnAtFirst {
                        Button("Reset") { session.setLaw(l.id, l.isOnAtFirst) }.buttonStyle(.desk).fixedSize()
                            .accessibilityLabel("Reset \(l.name)")
                    }
                }.frame(minHeight: 52)
            }
        }
    }
}
/// Switch and effect form one large target.
struct FuseRow: View {
    let law: Law, isOn: Bool, flip: (Bool) -> Void
    @Environment(\.god) private var god
    var body: some View {
        HStack(spacing: 8) {
            Switch(isOn: isOn) { flip(!isOn) }.accessibilityLabel(law.name).deskID("switch." + law.name)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if isOn != law.isOnAtFirst { Rectangle().fill(god.brass).frame(width: 6, height: 6) }
                    Text(law.name).font(.plain.weight(.semibold)).foregroundStyle(god.ink)
                }
                Text(law.hint).font(.small).foregroundStyle(god.soft)
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect).onTapGesture { flip(!isOn) }
        }.frame(minHeight: 52).accessibilityElement(children: .combine).accessibilityValue(isOn ? "On" : "Off")
    }
}

extension Age {
    var line: String {
        switch self {
        case .morning: "Mild weather helps families grow and keeps villages loyal."
        case .longNoon: "The sun never sets and fires spread faster."
        case .blackout: "The long night stops crops from growing."
        case .greatRain: "Wild plants grow twice as fast in the rain."
        case .twinMoons: "Every night brings a full moon."
        case .overclock: "The heat makes fires spread faster."
        case .strayMagic: "Magic clouds drift in more often."
        case .deepFreeze: "The land freezes and harvests stop."
        case .smog: "People cough and fields yield less."
        case .yellowSign: "The land turns cold and crops fail."
        }
    }
}

struct AgesRoom: View {
    let session: GodSession
    @State private var picked: Int?
    @FocusState private var focused: Int?
    @Environment(\.god) private var god
    static func swap(_ c: AgeClock, _ i: Int, by: Int) -> (AgeClock, Int) {
        var c = c
        let n = c.slots.count, j = (i + by + n) % n
        c.slots.swapAt(i, j)
        if c.now == i { c.now = j } else if c.now == j { c.now = i }
        return (c, j)
    }
    private func move(_ c: AgeClock, _ i: Int, by offset: Int) {
        let (next, j) = Self.swap(c, i, by: offset)
        session.setAges(next); picked = j; focused = j
    }
    var body: some View {
        let c = session.view.ages, current = session.view.age, i = picked ?? c.now
        RoomScroll {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    PixelTitle(current.title)
                    Text(c.isHeld ? "Held" : "\(Int(c.left.rounded(.up))) \(c.left <= 1 ? "year" : "years") left").foregroundStyle(god.soft)
                    Spacer(minLength: 0)
                    Button(c.isHeld ? "Let it change" : "Hold this age") {
                        var next = c; next.isHeld.toggle(); session.setAges(next)
                    }.buttonStyle(.desk(isOn: c.isHeld)).fixedSize()
                }
                Text(current.line).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Button("Next age") { picked = nil; session.use("sky.next") }.buttonStyle(.desk)
                    Button("Shuffle ages") { picked = nil; session.use("sky.shuffle") }.buttonStyle(.desk)
                    Menu("Start an age") {
                        ForEach(Age.allCases, id: \.rawValue) { age in
                            Button(age.title) { picked = nil; session.use("sky.age." + age.rawValue) }
                        }
                    }.fixedSize()
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 88), spacing: 8), count: 4), spacing: 8) {
                    ForEach(c.slots.indices, id: \.self) { k in card(c, k) }
                }
                if c.slots.indices.contains(i), i != c.now || current != c.slots[i] {
                    HStack {
                        Text(c.slots[i].line).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Begin now") { session.beginAge(c, at: i) }.buttonStyle(.desk).fixedSize()
                    }
                }
                DisclosureGroup("Time and weather") {
                    WorldLines(session: session, tab: "World") { line in
                        line.power == "hand.world.ageLeft" || line.power == "hand.world.month" || line.power == nil
                    }
                    WorldLines(session: session, tab: "Sky") { $0.power != "sky.next" && $0.power != "sky.hold" && $0.label != current.title && $0.label != "Ends in" && $0.label != "Month" }
                }
            }.padding(14)
        }
    }
    private func card(_ c: AgeClock, _ i: Int) -> some View {
        let age = c.slots[i]
        let selected = picked == i
        return ZStack {
            Button { picked = i; focused = i } label: {
                VStack(spacing: 2) {
                    Text(i == c.now ? "Now" : "\(i + 1)").font(.small)
                    if let power = session.power(named: "sky.age." + age.rawValue) { PowerPicture(power, size: selected ? 36 : 48) }
                    Text(age.title).font(.small).minimumScaleFactor(0.9).opacity(selected ? 0 : 1)
                }.frame(maxWidth: .infinity)
            }.buttonStyle(PixelButton(isOn: i == c.now, height: 96, inset: 0))
                .focused($focused, equals: i)
                .onMoveCommand { direction in
                    if direction == .left { move(c, i, by: -1) }
                    if direction == .right { move(c, i, by: 1) }
                }
            if selected {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        SignButton("chevron.left", "Move earlier") { move(c, i, by: -1) }
                        Spacer(minLength: 0)
                        SignButton("chevron.right", "Move later") { move(c, i, by: 1) }
                    }
                    Spacer(minLength: 0)
                    Menu {
                        ForEach(Age.allCases, id: \.rawValue) { choice in
                            Button(choice.title) {
                                var next = c; next.slots[i] = choice; session.setAges(next)
                            }
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(age.title).font(.small).minimumScaleFactor(0.9)
                            Image(systemName: "chevron.down").font(.small)
                        }.frame(maxWidth: .infinity).frame(height: 24).background(god.raised)
                    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("Change \(age.title)")
                }.padding(3)
            }
        }.frame(height: 96)
            .overlay { if selected && i != c.now { Rectangle().strokeBorder(god.light, lineWidth: 2).allowsHitTesting(false) } }
            .deskTip(age.title, age.line, action: "Drag to exchange places. Click to change the age or move it with the arrow keys.")
            .draggable("age:\(i)")
            .dropDestination(for: String.self) { values, _ in
                guard let from = values.first, from.hasPrefix("age:"), let source = Int(from.dropFirst(4)), c.slots.indices.contains(source) else { return false }
                move(c, source, by: i - source)
                return true
            }
    }
}

private struct WorldLines: View {
    let session: GodSession
    let tab: String
    var include: (Page.Line) -> Bool = { _ in true }
    var body: some View {
        if let p = session.view.page, p.subject == .world {
            ForEach(p.sections.filter { $0.tab == tab }, id: \.title) { s in
                ForEach(s.blocks.indices, id: \.self) { i in
                    if case let .lines(lines) = s.blocks[i] {
                        ForEach(lines.indices, id: \.self) { j in
                            if include(lines[j]) {
                                let line = lines[j]
                                LineView(line: line, open: session.link) { power, value in
                                    if power.hasPrefix("hand.world.keptDrop.") { session.confirmation = .removeSetup(power) }
                                    else { session.use(power, value) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct ShelfRoom: View {
    let session: GodSession
    @State private var renaming: UUID?
    @State private var name = ""
    @Environment(\.god) private var god
    @Environment(\.godViewMenu) private var viewMenu
    @State private var currentPreview: CGImage?
    var body: some View {
        RoomScroll {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Button { session.visit(.maker) } label: {
                        HStack(spacing: 4) {
                            PixelIcon(rows: Art.room(.maker), size: 16)
                            Text("New world")
                        }
                    }.buttonStyle(.desk).deskID("New world")
                    Spacer(minLength: 4)
                    if !session.view.failedToOpen {
                        Button("Save") { session.saveNow() }.buttonStyle(.desk).fixedSize().disabled(session.isSaving)
                        Button("Save a copy") { session.saveNow(copy: true) }.buttonStyle(.desk).fixedSize().disabled(session.isSaving)
                    }
                }
                if let note = session.note, !session.isSaving {
                    Text(note).font(.plain).foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true)
                    if session.retrySave != nil || session.backup != nil || session.isStuck {
                        Flow(gap: 4) {
                            if let retry = session.retrySave { Button("Try again", action: retry).buttonStyle(.desk) }
                            if let backup = session.backup {
                                Button("Open backup · Year \(Int(backup.year))") { session.reopen(backup, recovering: true) }.buttonStyle(.desk)
                            }
                            if session.isStuck { Button("Leave without saving") { session.confirmation = .leave }.buttonStyle(.desk(isBad: true)) }
                            Button("Dismiss") { session.forgive() }.buttonStyle(.desk)
                        }
                    }
                }
                let playing = session.activeSave
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 184, maximum: 184), spacing: 6, alignment: .top)], alignment: .leading, spacing: 8) {
                    if !session.view.failedToOpen {
                        card(session.worlds.first { $0.id == playing }, current: true)
                    }
                    ForEach(session.worlds) { w in
                        if w.id != playing { card(w, current: false) }
                    }
                }.onChange(of: session.view.ground.isEmpty, initial: true) { _, empty in
                    guard !empty, !session.view.failedToOpen else { return }
                    let (map, width) = Shrink.map(session.view.ground, session.view.width, to: 64)
                    currentPreview = Self.preview(map, width)
                }
                if !session.view.failedToOpen, let page = session.view.page, page.subject == .world {
                    DisclosureGroup("Edit this world") {
                        WorldLines(session: session, tab: "World") { $0.power == "hand.world.name" }
                        WorldLines(session: session, tab: "Set-ups")
                    }
                }
                god.line.frame(height: 1)
                Flow(gap: 4) {
                    Text("This app").font(.small).foregroundStyle(god.soft).frame(height: 28)
                    if let viewMenu {
                        viewMenu.padding(.horizontal, 4).frame(height: 28)
                            .background(god.raised).overlay(Rectangle().strokeBorder(god.edge, lineWidth: 2).allowsHitTesting(false))
                    }
                    else if let enlarge = session.host.enlarge { Button("Own window", action: enlarge).buttonStyle(.desk) }
                    Button("Keys") { session.visit(.keys) }.buttonStyle(.desk)
                    Button("Copy picture") { session.picture(copy: true) }.buttonStyle(.desk)
                    if viewMenu == nil { Button("Hide interface") { session.isHidden = true }.buttonStyle(.desk) }
                }
            }.padding(.horizontal, 10).padding(.vertical, 12)
        }
    }
    private static func preview(_ map: [UInt32], _ width: Int) -> CGImage? {
        Pictures.image(map.map { $0 | 0xFF00_0000 }, width)
    }
    private func card(_ saved: KeptWorld?, current: Bool) -> some View {
        let snapshot = current ? nil : saved
        let title = snapshot?.name ?? session.view.plan.name
        let year = snapshot?.year ?? session.view.year
        let alive = snapshot?.souls ?? session.view.counts["souls"] ?? 0
        let image = current ? currentPreview : snapshot.flatMap { Self.preview($0.map, $0.mapWidth) }
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if current { session.close() } else if let saved { session.reopen(saved) }
            } label: {
                ZStack(alignment: .bottomLeading) {
                    if let image {
                        Image(decorative: image, scale: 1).interpolation(.none).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: 176, height: 96).clipped()
                    } else { PixelIcon(rows: Art.room(.shelf), size: 48).frame(width: 176, height: 96) }
                    Text(current ? "Playing now" : "Open").font(.plain.weight(.semibold)).padding(.horizontal, 8)
                        .frame(height: 28).background(god.surface)
                }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel((current ? "Resume " : "Open ") + title)
                .deskID(current ? "playingWorld" : "world." + title).disabled(!current && session.isSaving)
            if let w = saved, renaming == w.id {
                HStack(spacing: 4) {
                    RoomField(label: "Name", text: $name)
                    Button("Done") { session.rename(w, name); renaming = nil }.buttonStyle(.desk)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Button("Cancel") { renaming = nil }.buttonStyle(.desk)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(title).font(.plain.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let w = saved {
                        Menu("More") {
                            if current { Button("Open saved version") { session.reopen(w) } }
                            Button("Rename") { name = w.name; renaming = w.id }
                            Button("Duplicate") { session.duplicate(w) }
                            Button("Delete", role: .destructive) { session.confirmation = .delete(w) }
                        }.fixedSize().disabled(session.isSaving).accessibilityLabel("More for \(w.name)")
                    }
                }
            }
            Text("Year \(Int(year)) · \(alive.formatted()) alive" + (!current && saved?.autosaveOf != nil ? " · Auto" : ""))
                .font(.small).monospacedDigit().foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true)
        }.padding(4).frame(width: 184, alignment: .leading).background(god.raised)
            .overlay {
                if current {
                    Rectangle().strokeBorder(god.brass, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .deskTip(title, saved.map { $0.summary + " · " + $0.date.formatted(date: .abbreviated, time: .shortened) } ?? "Not yet saved")
    }
}

/// The same seed and shape as the new ground, revealed from the centre out.
public struct GrowingLand: View {
    let plan: WorldPlan, theme: GodTheme
    @State private var image: CGImage?
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public init(plan: WorldPlan, theme: GodTheme) { self.plan = plan; self.theme = theme }
    public var body: some View {
        VStack(spacing: 16) {
            if let image {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: 168, height: 168)
                    .mask { Rectangle().scaleEffect(grown || reduceMotion ? 1 : 0.12) }
                    .rotationEffect(.degrees(45)).scaleEffect(x: 1, y: 0.62)
                    .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.26)) { grown = true } }
            }
            Text(plan.name).font(.head).foregroundStyle(theme.ink)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.ground)
            .task(id: plan) {
                let p = plan
                let pixels = await Task.detached { Realm.sketch(p, side: 48).map { $0 | 0xFF00_0000 } }.value
                if !Task.isCancelled { image = Pictures.image(pixels, 48) }
            }
    }
}

/// Plans a world and shows what it would be.
struct MakerRoom: View {
    let session: GodSession
    @State private var plan = MakerRoom.fresh()
    @State private var shapes: [WorldPlan.Shape: CGImage] = [:]
    @State private var showsMore = false
    @Environment(\.god) private var god
    static let amounts = [("water", "Water"), ("mountains", "Mountains"), ("forest", "Forest"), ("wildlife", "Wildlife"), ("ores", "Ores"), ("roughness", "Roughness"), ("warmth", "Warmth"), ("ruins", "Ruins")], switches = [("animals", "Animals", true), ("plants", "Plants", true), ("ores", "Ores", true), ("rivers", "Rivers", true), ("peoples", "Peoples from the start", false), ("monsters", "Monsters from the start", false)]
    static let names = ["Humble Hollow", "Little Overflow", "Kettle Reach", "Solder Bay", "Mosswick", "Upper Static", "Lantern Flats", "Quiet Fan", "Copper Yawn", "Byte Meadow", "Tin Harbour", "Old Uptime"]
    static let sizes = [(64, "Pocket"), (80, "Small"), (96, "Cosy"), (128, "Medium"), (160, "Broad"), (192, "Large"), (224, "Vast"), (256, "Huge")]
    static func fresh() -> WorldPlan { var p = WorldPlan(); p.seed = UInt64.random(in: 1...999_999); p.name = names.randomElement()!; return p }
    @State private var seedText: String?
    private var seed: Binding<String> {
        Binding(get: { seedText ?? String(plan.seed) }, set: { text in
            seedText = text
            plan.seed = UInt64(text) ?? text.unicodeScalars.reduce(5381) { $0 &* 33 &+ UInt64($1.value) } % 1_000_000
        })
    }
    var body: some View {
        VStack(spacing: 0) {
            RoomScroll {
                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 4)], spacing: 8) {
                        ForEach(WorldPlan.Shape.allCases, id: \.self) { value in shape(value) }
                    }
                    HStack { Text("Name"); RoomField(label: "World name", text: $plan.name, limit: 30) }
                    if plan.shape != .city {
                        HStack { Text("Size"); Text("\(plan.side) × \(plan.side)").foregroundStyle(god.soft) }
                        Flow(gap: 4) {
                            ForEach(Self.sizes, id: \.0) { side, name in Chip(name, isOn: plan.side == side) { plan.side = side } }
                        }
                    } else { Text("The live city with open country around it.").foregroundStyle(god.soft) }
                    DisclosureGroup("More choices", isExpanded: $showsMore) {
                        HStack {
                            Text("Seed")
                            RoomField(label: "Seed", text: seed, limit: 12)
                            Button("Another seed") { seedText = nil; plan.seed = .random(in: 1...999_999) }.buttonStyle(.desk).fixedSize()
                        }
                        if plan.shape != .city {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 174), spacing: 12)], spacing: 8) {
                                ForEach(Self.amounts, id: \.0) { k, n in amount(k, n) }
                                ForEach(Realm.knobs, id: \.key) { amount($0.key, $0.name) }
                            }
                            ForEach(Self.switches, id: \.0) { k, n, d in flip(k, n, d) }
                            ForEach(Realm.switches, id: \.key) { flip($0.key, $0.name, false) }
                        }
                    }
                }.padding(14)
            }
            HStack {
                Text(session.isSaving ? "Saving…" : "Your current world is saved first.").font(.small).foregroundStyle(god.soft)
                Spacer(minLength: 0)
                Button { session.make(plan) } label: { Text("Create").frame(width: 120) }
                    .buttonStyle(PixelButton(isOn: true, height: 36, inset: 0)).deskID("Create")
                    .disabled(session.isSaving || plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(.horizontal, 14).padding(.vertical, 8).overlay(alignment: .top) { god.line.frame(height: 2) }
        }
        .task(id: previewSettings) {
            var p = previewSettings
            let chosen = plan.shape
            if !shapes.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
            }
            let order = [chosen] + WorldPlan.Shape.allCases.filter { $0 != chosen }
            for s in order where s != .city {
                p.shape = s
                let q = p
                let pixels = await Task.detached { Realm.sketch(q, side: 48).map { $0 | 0xFF00_0000 } }.value
                if Task.isCancelled { return }
                shapes[s] = Pictures.image(pixels, 48)
            }
        }
    }
    private var previewSettings: WorldPlan {
        var p = plan; p.name = ""; p.shape = .valley
        return p
    }
    private func shape(_ s: WorldPlan.Shape) -> some View {
        let selected = plan.shape == s
        return Button { plan.shape = s } label: {
            VStack(spacing: 2) {
                if let image = shapes[s] {
                    Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: 58, height: 58)
                        .rotationEffect(.degrees(45)).scaleEffect(x: 1, y: 0.62).frame(height: 54)
                } else { PixelIcon(rows: s == .city ? PowerArt.controls["tab.skyline"]! : Art.room(.maker), size: 48).frame(height: 54) }
                Text(s.rawValue).font(.small).lineLimit(2).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity)
        }.buttonStyle(PixelButton(isOn: selected, height: 80, inset: 0))
    }
    private func amount(_ k: String, _ n: String) -> some View { SlideRow(n, plan.amounts[k] ?? 0.5, 0...1, shows: { "\(Int(($0 * 100).rounded())) %" }) { plan.amounts[k] = $0 } }
    private func flip(_ k: String, _ n: String, _ d: Bool) -> some View {
        let value = plan.switches[k] ?? d
        return HStack { Text(n); Spacer(); Switch(isOn: value) { plan.switches[k] = !value }.accessibilityLabel(n) }
    }
}

struct KeysRoom: View { @Environment(\.god) private var god
    static let all: [(String, [(String, String)])] = [
        ("Mouse", [
            ("Click", "Look at somebody or use your power"),
            ("Right-click or Control-click", "Open actions. Flick and release, or click to choose."),
            ("Double-click", "Choose this kind in view"), ("Shift-click", "Add or remove one"),
            ("Option-click", "Take the matching tool"), ("Drag into world", "Place a person, item or power"),
            ("Pinch or wheel", "Zoom"), ("Two fingers", "Pan, or Shift-scroll with a mouse"),
            ("Drag the ground", "Move the view"), ("Drag a body", "Pick them up"),
            ("Shift-drag", "Draw a loop around many"), ("Send", "Click where the chosen should go"),
            ("Hold", "Go on pouring"), ("Pin", "Drag a power to a number, or right-click its picture.")]),
        ("Time and view", [
            ("Space", "Play or pause"), (", and .", "Slower, faster"), ("W A S D, arrows", "Move the view"),
            ("+ and −", "Zoom in and out"), ("Q and E", "Zoom out and in"), ("H", "Hide the desk"),
            ("M", "Map"), ("Z and X", "Turn through the map's colours"), ("N / Shift-N", "Prayers, news and favourites, forward or back"),
            ("K", "Take the power suggested by a prayer"),
            ("P", "Save picture"), ("Esc", "One step back")]),
        ("Powers", [
            ("R", "Actions here. Arrows or 1–8, Return to choose."), ("T", "Previous tool"), ("Hold V", "Erase temporarily"),
            ("Control-arrows", "Choose a power; Return to take it"), ("Delete", "Life eraser, then demolition"),
            ("Option-Return", "Move the game to its own window"), ("C", "List for this map layer"), ("`", "Advanced rules"),
            ("1 to 9, 0", "Take what is in that slot"), ("Control-1", "Put the power in hand into slot 1"),
            ("/ or Command-K", "Search"), ("[ and ]", "Brush size"), ("Tab", "Next drawer, or next of the chosen"),
            ("U, Command-Z", "Undo"), ("Shift-Command-Z", "Redo"), ("B", "Choose many")]),
        ("Cards and world book", [
            ("Left, right", "The next one of its kind"), ("Up, down", "Next tab"), ("Delete", "The page before"),
            ("L", "Rules"), ("J", "Story"), ("F", "Follow"), ("G", "Step into their shoes"), ("Command-S", "Save"), ("?", "This list")]),
        ("In somebody's shoes", [
            ("W A S D, arrows", "Walk"), ("Click", "Strike"), ("V", "Shoot or throw"), ("Space", "Jump"), ("Shift", "Dash"),
            ("C", "Spring back"), ("T", "Talk"), ("E", "Take"), ("Q", "Shout"), ("R", "Spell"), ("Esc", "Leave them to it")])]
    var body: some View {
        RoomScroll {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Self.all, id: \.0) { title, rows in
                    PixelTitle(title)
                    ForEach(rows, id: \.0) { key, text in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(key).font(.small.weight(.semibold)).frame(width: 128, alignment: .leading)
                            Text(text).foregroundStyle(god.soft)
                            Spacer(minLength: 0)
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.padding(14)
        }
    }
}
