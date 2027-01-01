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
    private static let tabs = BookTab.allCases.filter { $0 != .newWorld }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if session.room == .keys || session.room == .hatch || session.room == .maker {
                    SignButton("chevron.left", "Back", hint: "Esc") { session.goBack() }
                    Text(session.room!.title).font(.head)
                    Spacer()
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 2) { tabs(Self.tabs[...], compact: false) }.fixedSize()
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 2) { tabs(Self.tabs.prefix(4), compact: true) }
                            HStack(spacing: 2) { tabs(Self.tabs.suffix(3), compact: true) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                SignButton("xmark", "Close", hint: "Esc") { session.close() }
            }.padding(6).background(god.raised.opacity(0.45))
            Divider().overlay(god.line)
            content
        }.font(.plain).foregroundStyle(god.ink)
    }
    private func tabs(_ tabs: ArraySlice<BookTab>, compact: Bool) -> some View {
        ForEach(tabs, id: \.self) { tab in
            let active = tab == session.book
            Button { if !active { session.book = tab } } label: {
                HStack(spacing: 4) {
                    PixelIcon(rows: tab == .album ? Art.tab(.gifts) : Art.room(tab.room), size: compact ? 14 : 18)
                    Text(tab.rawValue).font(compact ? .small : .plain).foregroundStyle(active ? god.brass : god.ink)
                }.fixedSize().padding(.horizontal, compact ? 5 : 7).frame(minHeight: 28)
                    .background(active ? god.brass.opacity(0.16) : Color.clear, in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
            }.buttonStyle(.plain).deskID("book." + tab.rawValue).accessibilityAddTraits(active ? .isSelected : [])
        }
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
    private static let key = "godBox.hintStep"
    var body: some View {
        Group {
            if Self.prompts.indices.contains(step), session.room == nil, !session.isHidden, !session.isSearching,
               !session.showsMap, session.view.driven.isEmpty, session.choosing == nil {
                HStack(spacing: 6) {
                    Image(systemName: step == 2 ? "arrow.up" : "arrow.down")
                    Text(Self.prompts[step]).font(.plain)
                    Button("Skip") { advance(3) }.buttonStyle(.desk)
                }.foregroundStyle(god.ink).padding(6).plate(god)
            }
        }
        .onAppear { if let store = session.store { step = store.integer(forKey: Self.key) } }
        .onChange(of: session.view.hoverFact?.subject) { _, s in if step == 0, case .being = s { advance(1) } }
        .onChange(of: session.life.used) { before, after in if step == 1, after > before { advance(2) } }
        .onChange(of: session.speed) { before, after in if step == 2, after > max(1, before) { advance(3) } }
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
                            Text(section.title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                            ForEach(section.blocks.indices, id: \.self) { i in
                                switch section.blocks[i] {
                                case let .lines(lines):
                                    ForEach(lines.indices, id: \.self) { j in
                                        LineView(line: lines[j], open: session.link, use: session.use)
                                    }
                                case let .board(cells, _, _):
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 6)], spacing: 6) {
                                        ForEach(cells, id: \.id) { cell in tile(cell) }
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
                    HStack { Text(cell.name == "?" ? "Not seen yet" : cell.name).font(.head); Spacer(); SignButton("xmark", "Close details") { reading = nil } }
                    RoomScroll { Text(cell.line).font(.plain).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 180)
                }.padding(12).frame(width: 280).foregroundStyle(god.ink).background(god.surface)
            }
        }
    }
    private func tile(_ cell: Page.Cell) -> some View {
        let hidden = cell.name == "?"
        return Button { reading = cell } label: {
            VStack(spacing: 4) {
                if hidden {
                    if let icon = Lore.byKey[cell.id]?.icon, !icon.isEmpty {
                        god.soft.mask(PixelIcon(rows: icon, size: 26)).frame(width: 26, height: 26)
                    } else { Image(systemName: "questionmark.diamond.fill").font(.system(size: 20)).frame(height: 26) }
                } else if cell.icon.isEmpty { Monogram(name: cell.name, size: 26) }
                else { PixelIcon(rows: cell.icon, size: 26) }
                Text(hidden ? "Unseen" : cell.name).font(.small).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(hidden ? god.soft : god.ink).padding(4).frame(maxWidth: .infinity, minHeight: 56)
                .background(god.raised.opacity(hidden ? 0.4 : 0.8), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }.buttonStyle(.plain).deskTip(.board(cell, power: nil))
    }
}

struct Empty: View { let title, line: String; var button: String?, deed: () -> Void = {}; @Environment(\.god) private var god
    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.head).foregroundStyle(god.ink)
            Text(line).font(.plain).foregroundStyle(god.soft).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let button { Button(button, action: deed).buttonStyle(.desk(isOn: true)).padding(.top, 4) }
        }.padding(16).frame(maxWidth: .infinity)
    }
}

/// The window about one thing.
struct PageRoom: View { let session: GodSession; @Environment(\.god) private var god
    var body: some View { Group {
        if let p = session.page { VStack(spacing: 0) { head(p); PageBody(page: p, tab: session.pageTab, pick: session.pickTab, open: { session.link($0) }, use: { session.use($0, $1) }) } }
        else { Empty(title: "Looking closer", line: "The desk is writing this page.") }
    }.frame(maxWidth: .infinity, maxHeight: .infinity).overlay(alignment: .topTrailing) { SignButton("xmark", "Close") { session.close() }.padding(6) } }
    private func head(_ p: Page) -> some View { VStack(spacing: 8) { HStack(spacing: 10) {
            if let b = p.banner { BannerView(b, size: 34) } else if let k = p.portrait { Button { session.use("hand.poke") } label: { FigureView(kind: k, look: p.look, size: 44, isWalking: true, coat: p.coat, metal: p.metal).frame(width: 48, height: 48).background(god.raised, in: .rect(cornerRadius: 6)) }.buttonStyle(.plain).deskTip("Poke", "Get \(p.title)’s attention.").accessibilityLabel("Poke \(p.title)") }
            VStack(alignment: .leading, spacing: 1) { HStack(spacing: 5) { Text(p.title).font(.head).foregroundStyle(p.isTouched ? god.brass : god.ink).lineLimit(1); if p.isTouched { Image(systemName: "seal").font(.small).foregroundStyle(god.brass).deskTip("Your mark", "You changed this one.").accessibilityLabel("You changed this one") } }; if !p.subtitle.isEmpty { Text(p.subtitle).font(.plain).foregroundStyle(god.soft).lineLimit(2) } }
            Spacer(minLength: 28) }.padding(.top, 8)
        if let latest = session.latest { Text(latest).font(.small).foregroundStyle(god.soft).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
        HStack(spacing: 2) { if session.trail.count > 1 { SignButton("arrow.uturn.backward", "Back to the page before") { session.goBack() } }
            if session.chosenBeing != nil { Button("Actions") { session.shut() }.buttonStyle(.desk) }
            if session.siblings.count > 1 { SignButton("chevron.left", "The one before") { session.sibling(-1) }; SignButton("chevron.right", "The next one") { session.sibling(1) } }
            Spacer(); if let s = p.subject { if s != .world { if case .tile = s {} else if case .cloud = s {} else { SignButton(p.isFavourite ? "star.fill" : "star", p.isFavourite ? "No longer a favourite" : "Make a favourite", isOn: p.isFavourite) { session.favourite(s) } } }; if case .being = s { SignButton("figure.walk.motion", "Follow", isOn: session.following) { session.follow() }; SignButton("gamecontroller", "Step into their shoes") { session.possess() } } }
            if let at = p.place { SignButton("scope", "Go there") { session.go(to: at) } } } }.padding(.horizontal, 12).padding(.bottom, 8).overlay(alignment: .bottom) { Rectangle().fill(god.line).frame(height: 1) } } }

/// A basket: what a power is filled with before it is used.
struct BasketRoom: View {
    let session: GodSession
    @State private var tab = ""
    @State private var name = ""
    @State private var resetting = false
    @Environment(\.god) private var god
    var body: some View {
        if let p = session.basketPage {
            VStack(spacing: 0) {
                PageBody(page: p, tab: tab, pick: { tab = $0 }, open: { session.link($0) }, use: { session.use($0, $1) })
                HStack(spacing: 6) {
                    Text("Setup name").foregroundStyle(god.soft)
                    RoomField(label: "Setup name", text: $name)
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button("Save") { session.keepBasket(as: title); name = "" }.buttonStyle(.desk)
                        .disabled(title.isEmpty).deskTip("Save setup", "Find it again among your saved setups.")
                    Button("Clear") { resetting = true }.buttonStyle(.desk)
                        .disabled(session.power.flatMap { session.baskets[$0.id] }?.isEmpty ?? true)
                }.padding(10).overlay(alignment: .top) { Rectangle().fill(god.line).frame(height: 1) }
            }.confirmationDialog("Clear these choices?", isPresented: $resetting, titleVisibility: .visible) {
                Button("Clear setup", role: .destructive) { session.emptyBasket(); name = "" }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Saved setups stay as they are.") }
        } else { Empty(title: "Ready to paint", line: "This power needs no setup. Choose Paint to use it on the ground.") }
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
        TextField(label, text: $text).textFieldStyle(.plain).focused($focused)
            .font(.plain).foregroundStyle(god.ink).accessibilityLabel(label)
            .padding(.horizontal, 8).frame(minHeight: 28).background(god.ground, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? god.brass : god.line, lineWidth: focused ? 1.5 : 1))
            .onChange(of: text) { _, s in if s.count > limit { text = String(s.prefix(limit)) } }
    }
}

/// All there are of one sort, and several of them side by side.
struct ListRoom: View { let session: GodSession; @State private var query = ""; @State private var order = Order.given; @Environment(\.god) private var god
    enum Order: String, CaseIterable { case given = "Default order", name = "By name", value = "By number" }
    static let layers = Layer.allCases.filter { $0 != .none }
    static func sorted(_ l: [Page.Line], _ query: String, _ order: Order) -> [Page.Line] { let l = query.isEmpty ? l : l.filter { $0.label.localizedStandardContains(query) || $0.value.localizedStandardContains(query) }
        func number(_ s: String) -> Double { Double(s.prefix { $0.isNumber || $0 == "." || $0 == "-" || $0 == "," }.replacingOccurrences(of: ",", with: "")) ?? -.infinity }
        switch order { case .given: return l; case .name: return l.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }; case .value: return l.sorted { number($0.value) > number($1.value) } } }
    var body: some View {
        if session.bookDetail == "Compare" { CompareView(session: session, done: session.goBack) }
        else {
            let all = Self.sorted(session.view.list, query, order)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    ChoiceMenu(name: "What to list", all: Self.layers.map { ($0.rawValue, $0.rawValue) }, now: session.listed.rawValue) {
                        query = ""; session.list(Layer(rawValue: $0)!)
                    }.fixedSize()
                    SearchField(hint: "Find", text: $query)
                    ChoiceMenu(name: "Order", all: Order.allCases.map { ($0.rawValue, $0.rawValue) }, now: order.rawValue) { order = Order(rawValue: $0)! }.fixedSize()
                }.padding(12)
                if all.isEmpty && !query.isEmpty {
                    NoMatches(kind: "matches", filter: session.listed.rawValue, query: query) { query = "" }
                } else if all.isEmpty {
                    let layer = session.listed
                    if layer == .beings {
                        Empty(title: "Nobody lives here yet", line: "Choose a creature and click on land to give it a home.", button: "Choose a creature") { session.browse(.life) }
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
                if !session.comparing.isEmpty {
                    HStack(spacing: 8) {
                        Text(session.comparing.count == 1 ? "Choose one more" : "\(session.comparing.count) of 6 selected").foregroundStyle(god.soft)
                        Spacer()
                        Button("Clear") { for s in session.comparing { session.compare(s) } }.buttonStyle(.desk)
                        Button("Compare") { session.bookDetail = "Compare" }.buttonStyle(.desk(isOn: true)).disabled(session.comparing.count < 2)
                    }.padding(10).background(god.raised.opacity(0.5))
                }
            }
        }
    }
    private func row(_ line: Page.Line) -> some View {
        HStack(spacing: 10) {
            if let subject = line.link, case nil = line.control {
                Button { session.link(subject) } label: {
                    VStack(spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(line.label).fontWeight(.semibold).foregroundStyle(god.ink)
                            Spacer(minLength: 4)
                            Text(value(line)).monospacedDigit().foregroundStyle(god.soft)
                            Image(systemName: "chevron.right").font(.small).foregroundStyle(god.soft)
                        }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        if let bar = line.bar { BarView(value: bar, colour: line.colour ?? 0x4E9A45) }
                    }.frame(minHeight: 32).contentShape(.rect)
                }.buttonStyle(.plain).deskID("line." + line.label)
            } else { LineView(line: line, open: { session.link($0) }, use: { session.use($0, $1) }) }
            if let s = line.link {
                let included = session.comparing.contains(s)
                Button(included ? "Remove" : session.comparing.isEmpty ? "Compare" : "Add") { session.compare(s) }
                    .buttonStyle(.desk(isOn: included)).disabled(!included && session.comparing.count == 6)
                    .accessibilityLabel((included ? "Remove " : "Compare ") + line.label)
                    .deskID("compare." + line.label)
            }
        }.padding(.vertical, 5)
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
    @Environment(\.god) private var god
    private static let sections: [Happening.Section] = [.favourites, .rulers, .wars, .horrors, .disasters, .god, .places, .houses, .beliefs]
    private var key: String {
        let world = session.kept?.uuidString ?? "\(session.view.plan.seed).\(session.view.plan.name)"
        return "godBox.story.\(world)"
    }
    var body: some View {
        let filter = session.chronicleFilter, query = session.bookQuery
        let history = session.view.history
        let all = history.indices.reversed().filter { i in
            (filter == nil || history[i].section.rawValue == filter) && (query.isEmpty || history[i].text.localizedStandardContains(query))
        }
        let boundary = lastRead.flatMap { mark in history.lastIndex { $0.signature == mark } }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                SearchField(hint: "Find a story", text: $session.bookQuery)
                FilterRow(names: Self.sections.map(\.rawValue), selection: $session.chronicleFilter)
            }.padding(10)
            if history.isEmpty {
                Empty(title: "The story starts here", line: "Bring someone into the world to see what happens.", button: "Choose a creature") {
                    session.close(); session.browse(.life)
                }
            } else if all.isEmpty {
                NoMatches(kind: "events", filter: filter, query: query) { session.chronicleFilter = nil; session.bookQuery = "" }
            } else {
                RoomScroll {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(all.indices, id: \.self) { i in
                            let h = history[all[i]]
                            if let boundary, i == 0, all[i] > boundary { separator("Since you last looked") }
                            if i == 0 || Int(history[all[i - 1]].year) != Int(h.year) {
                                separator("Year \(Int(h.year))")
                            } else if let boundary, all[i] <= boundary, all[i - 1] > boundary {
                                separator("Earlier")
                            }
                            event(h)
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 8)
                }.id([filter ?? "", query])
            }
        }.onAppear { lastRead = session.store?.string(forKey: key) }
            .onDisappear { if let newest = history.last { session.store?.set(newest.signature, forKey: key) } }
    }
    private func separator(_ title: String) -> some View {
        HStack {
            Text(title).font(.small.weight(.semibold)).monospacedDigit().foregroundStyle(god.soft).fixedSize()
            Rectangle().fill(god.line).frame(height: 1)
        }.padding(.vertical, 4).accessibilityAddTraits(.isHeader)
    }
    private func event(_ h: Happening) -> some View {
        let linked = h.place != nil || h.subject != nil
        return Button { h.visit(in: session) } label: {
            HStack(spacing: 10) {
                portrait(h).frame(width: 32, height: 32).accessibilityHidden(true)
                Text(h.text).foregroundStyle(god.ink).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if linked { Image(systemName: "chevron.right").font(.small).foregroundStyle(god.soft) }
            }.padding(.vertical, 3).contentShape(.rect)
        }.buttonStyle(.plain).disabled(!linked).deskID("event.\(h.section.rawValue)")
            .accessibilityHint(linked ? "Go to this event" : "")
    }
    @ViewBuilder private func portrait(_ h: Happening) -> some View {
        if let raw = h.portrait, let kind = BodyKind(rawValue: raw) {
            FigureView(kind: kind, look: h.look ?? 0, size: 32, coat: h.coat ?? 0, metal: h.metal ?? 0)
        } else if let flag = h.banner { BannerView(flag, size: 28) }
        else {
            let tool = switch h.section {
            case .rulers: "states.crown"
            case .favourites: "hand.favourite"
            case .places: "hand.village"
            case .wars: "states.war"
            case .houses: "towns.found"
            case .beliefs: "states.dust.faith"
            case .horrors: "hand.spawn.zombie"
            case .disasters: "ruin.meteor"
            case .god: "hand.magnet"
            }
            if let p = session.power(named: tool) { PowerPicture(p, size: 24) }
            else { PixelIcon(rows: Art.room(.chronicle), size: 24) }
        }
    }
}

struct GraphsRoom: View {
    let session: GodSession
    @State private var isRecent = false
    @State private var picked = ["souls"]
    @State private var query = ""
    @Environment(\.god) private var god
    private struct Metric: Identifiable {
        let id, name: String, value: Int, history: [Float], years: [Double]
    }
    private var metrics: [Metric] {
        let v = session.view
        var list = v.counts.map { k, n in
            Metric(id: k, name: Desk.View.countTitle(k), value: n, history: [], years: [])
        }
        if let p = v.page, p.subject == .world {
            for section in p.sections where section.tab == "Numbers" {
                for case let .graph(series) in section.blocks {
                    for line in series {
                        let times = line.points.indices.map { max(0, (floor(v.year * 12) - Double(line.points.count - 1 - $0)) / 12) }
                        list.append(Metric(id: "monthly." + line.name, name: line.name, value: Int(line.points.last ?? 0), history: line.points, years: times))
                    }
                }
            }
        }
        return list.sorted { ($0.value, $1.name) > ($1.value, $0.name) }
    }
    private func chart(_ selected: [Metric]) -> (series: [GraphView.Series], years: [Double]) {
        let v = session.view
        let samples = selected.map { m -> ([Float], [Double]) in
            if !m.history.isEmpty { return (m.history, m.years) }
            let points = (v.statistics[m.id] ?? []).map(Float.init)
            let years = v.sampleYears.count < points.count ? Desk.View.years(endingAt: v.year, count: points.count) : Array(v.sampleYears.suffix(points.count))
            return (points, years)
        }
        let timeline = Set(samples.flatMap { $0.1 }).filter { !isRecent || $0 >= v.year - 6 }.sorted()
        let lines = selected.indices.map { i -> GraphView.Series in
            let (values, dates) = samples[i]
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
        let all = metrics, selected = picked.compactMap { id in all.first { $0.id == id } }
        let graph = chart(selected), visible = all.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        RoomScroll {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Button("All years") { isRecent = false }.buttonStyle(.desk(isOn: !isRecent))
                    Button("Last six years") { isRecent = true }.buttonStyle(.desk(isOn: isRecent))
                    Spacer()
                    Text("\(picked.count) of 6 lines").font(.small).foregroundStyle(god.soft)
                }
                if !graph.years.isEmpty {
                    GraphView(graph.series, height: 180, years: graph.years, events: session.view.history.filter { $0.section == .wars || $0.section == .disasters }) {
                        $0.visit(in: session)
                    }
                } else {
                    Text(selected.isEmpty ? "Choose a number below to see it over time." : "The first point appears after ten seconds of play.")
                        .foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true)
                }
                SearchField(hint: "Find a number", text: $query)
                if visible.isEmpty && !query.isEmpty { NoMatches(kind: "numbers", filter: nil, query: query) { query = "" } }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 8)], alignment: .leading, spacing: 4) {
                    ForEach(visible) { metric in choice(metric) }
                }
                DisclosureGroup("World totals and causes of death") { WorldLines(session: session, tab: "Numbers") }
                DisclosureGroup("You, in all worlds") {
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
    @State private var reset = false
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
    private var selection: Binding<String?> { isHatch ? $session.advancedFilter : $session.lawFilter }
    private func on(_ law: Law) -> Bool { session.view.laws[law.id] ?? law.isOnAtFirst }
    var body: some View {
        let query = session.bookQuery, filter = selection.wrappedValue
        let groups = isHatch ? Self.advanced : (query.isEmpty && filter != "Changed" ? Self.standard : Self.standard + Self.advanced)
        let shown = groups.compactMap { group -> (name: String, laws: [Law])? in
            guard filter == nil || filter == "Changed" || filter == group.name else { return nil }
            let laws = group.laws.filter { law in
                (filter != "Changed" || on(law) != law.isOnAtFirst) &&
                (query.isEmpty || law.name.localizedStandardContains(query) || law.hint.localizedStandardContains(query))
            }
            return laws.isEmpty ? nil : (group.name, laws)
        }
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    SearchField(hint: "Find a rule", text: $session.bookQuery)
                    if !isHatch { Button("Reset laws") { reset = true }.buttonStyle(.desk).fixedSize() }
                }
                FilterRow(names: ["Changed"] + groups.map(\.name), selection: selection)
            }.padding(12)
            if shown.isEmpty {
                NoMatches(kind: "rules", filter: filter, query: query) { session.bookQuery = ""; selection.wrappedValue = nil }
            } else {
                RoomScroll {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(shown, id: \.name) { g in laws(g.name, g.laws) }
                        if !isHatch, query.isEmpty, filter == nil {
                            Button("Advanced") { session.visit(.hatch) }.buttonStyle(.desk)
                        }
                    }.padding(.horizontal, 14).padding(.bottom, 14)
                }.id([filter ?? "", query])
            }
        }.confirmationDialog("Reset all laws to their defaults?", isPresented: $reset, titleVisibility: .visible) {
            Button("Reset laws", role: .destructive) {
                for group in Self.standard { for law in group.laws where on(law) != law.isOnAtFirst { session.setLaw(law.id, law.isOnAtFirst) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This resets every group, including laws hidden by the current filter. Advanced settings stay as they are.") }
    }
    private func laws(_ name: String, _ laws: [Law]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(.plain.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(laws.count(where: { on($0) })) of \(laws.count) on").font(.small).foregroundStyle(god.soft)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 282), spacing: 8)], spacing: 4) {
                ForEach(laws) { l in
                    HStack(spacing: 4) {
                        FuseRow(law: l, isOn: on(l)) { session.setLaw(l.id, $0) }.deskID("law.\(l.id)")
                        if on(l) != l.isOnAtFirst {
                            Button("Reset") { session.setLaw(l.id, l.isOnAtFirst) }.buttonStyle(.desk)
                                .accessibilityLabel("Reset \(l.name)")
                        }
                    }.frame(minHeight: 52)
                }
            }
        }
    }
}
/// A fuse with its label: up and lit, or down and dark.
struct FuseRow: View { let law: Law, isOn: Bool, flip: (Bool) -> Void; @Environment(\.god) private var god; @State private var isOver = false
    var body: some View { Button { flip(!isOn) } label: { HStack(spacing: 10) { ZStack(alignment: isOn ? .top : .bottom) { RoundedRectangle(cornerRadius: 3).fill(god.ground).frame(width: 18, height: 28); RoundedRectangle(cornerRadius: 2).fill(isOn ? god.brass : god.soft.opacity(0.6)).frame(width: 12, height: 12).padding(3) }.overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(god.line)).animation(.easeOut(duration: 0.12), value: isOn)
            VStack(alignment: .leading, spacing: 0) { Text(law.name).font(.plain).foregroundStyle(god.ink); Text(law.hint).font(.small).foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true) }; Spacer(minLength: 4); Text(isOn ? "On" : "Off").font(.small).foregroundStyle(isOn ? god.brass : god.soft) }.padding(5).background(isOver ? god.raised.opacity(0.6) : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect) }.buttonStyle(.plain).onHover { isOver = $0 }.accessibilityElement().accessibilityLabel(law.name).deskTip(law.name, law.hint, action: isOn ? "Click to turn off." : "Click to turn on.").accessibilityValue(isOn ? "On" : "Off").accessibilityAddTraits(.isToggle) } }

extension Age {
    var colour: UInt32 { switch self { case .morning: 0xF3CF55; case .longNoon: 0xE88A3A; case .blackout: 0x4F5561; case .greatRain: 0x3E7BD1; case .twinMoons: 0x8E7BD0; case .overclock: 0xD1493F; case .strayMagic: 0xA35BC9; case .deepFreeze: 0x5FC9D6; case .smog: 0x8C8262; case .yellowSign: 0xC9B23E } }
    var line: String { switch self { case .morning: "The usual: mild days and dark nights."; case .longNoon: "Sun without end. Land dries, tempers too."; case .blackout: "Night and no current. Things come out."; case .greatRain: "It rains until everyone has learned to swim."; case .twinMoons: "Two moons, both full. Wolves approve."; case .overclock: "Everything runs hot and faster than it should."; case .strayMagic: "Sparks land where they please."; case .deepFreeze: "Snow over everything, ice on the river."; case .smog: "The air has a colour. Lungs object."; case .yellowSign: "Somebody painted it. Nobody saw who." } }
    var sign: String { switch self { case .morning: "sunrise"; case .longNoon: "sun.max"; case .blackout: "lightbulb.slash"; case .greatRain: "cloud.heavyrain"; case .twinMoons: "moon.stars"; case .overclock: "gauge.with.dots.needle.100percent"; case .strayMagic: "sparkles"; case .deepFreeze: "snowflake"; case .smog: "smoke"; case .yellowSign: "eye" } }
}
/// The tower clock: eight places round the dial, one age in each.
struct AgesRoom: View { let session: GodSession; @State private var picked: Int?; @Environment(\.god) private var god
    static func swap(_ c: AgeClock, _ i: Int, by: Int) -> (AgeClock, Int) { var c = c; let n = c.slots.count, j = (i + by + n) % n; c.slots.swapAt(i, j); if c.now == i { c.now = j } else if c.now == j { c.now = i }; return (c, j) }
    var body: some View { let c = session.view.ages, i = picked ?? c.now; ScrollView { VStack(spacing: 14) {
            ZStack { Circle().strokeBorder(god.line, lineWidth: 1).padding(22); Circle().fill(god.ground).padding(52)
                // The hand points at the age that is on.
                Capsule().fill(god.brass).frame(width: 3, height: 42).offset(y: -21).rotationEffect(.degrees(Double(c.now) / Double(max(1, c.slots.count)) * 360)); Circle().fill(god.brass).frame(width: 9, height: 9)
                ForEach(Array(c.slots.enumerated()), id: \.offset) { k, a in let t = Double(k) / Double(c.slots.count) * 2 * .pi; Button { picked = k } label: { Image(systemName: a.sign).font(.system(size: 17)).foregroundStyle(.white).frame(width: 44, height: 44).background(Color(rgb: a.colour).mix(with: .black, by: 0.18), in: .circle).overlay { Circle().strokeBorder(k == i ? god.brass : .clear, lineWidth: 3).padding(-4) } }.buttonStyle(.plain).offset(x: 88 * sin(t), y: -88 * cos(t)).deskTip(a.title, a.line, action: "Choose this place in the clock.").accessibilityLabel("Place \(k + 1): \(a.title)" + (k == c.now ? ", now" : "")) } }.frame(width: 232, height: 232)
            HStack(spacing: 6) { Text(c.isHeld ? "\(session.view.age.title) stays until you let it go." : "\(session.view.age.title) for \(Int(c.left.rounded(.up))) more \(c.left <= 1 ? "year" : "years").").font(.plain).foregroundStyle(god.ink).monospacedDigit(); Spacer(); Button(c.isHeld ? "Let it go on" : "Hold this age") { var c = c; c.isHeld.toggle(); session.setAges(c) }.buttonStyle(.desk(isOn: c.isHeld)) }
            HStack {
                Button("Next age") { picked = nil; session.use("sky.next") }.buttonStyle(.desk)
                Button("Shuffle ages") { picked = nil; session.use("sky.shuffle") }.buttonStyle(.desk)
                Spacer()
                Menu("Start an age") {
                    ForEach(Age.allCases, id: \.rawValue) { age in
                        Button(age.title) { picked = nil; session.use("sky.age." + age.rawValue) }
                    }
                }.fixedSize()
            }
            if c.slots.indices.contains(i) { VStack(alignment: .leading, spacing: 8) { HStack { Text("Place \(i + 1)").font(.plain.weight(.semibold)).foregroundStyle(god.ink); Spacer(); ChoiceMenu(name: "Age in this place", all: Age.allCases.map { ($0.rawValue, $0.title) }, now: c.slots[i].rawValue) { var c = c; c.slots[i] = Age(rawValue: $0)!; session.setAges(c) } }; Text(c.slots[i].line).font(.plain).foregroundStyle(god.soft)
                HStack(spacing: 6) { Button("Earlier") { let (n, j) = Self.swap(c, i, by: -1); session.setAges(n); picked = j }.buttonStyle(.desk); Button("Later") { let (n, j) = Self.swap(c, i, by: 1); session.setAges(n); picked = j }.buttonStyle(.desk); Spacer(); Button("Begin it now") { session.beginAge(c, at: i) }.buttonStyle(.desk(isOn: true)).disabled(i == c.now && session.view.age == c.slots[i]) } }.padding(12).background(god.raised.opacity(0.5), in: .rect(cornerRadius: 8)) }
        }.padding(12) } } }

/// A world in a globe of glass.
struct Globe: View { let map: [UInt32], width: Int; var size: CGFloat = 56; @Environment(\.god) private var god
    var body: some View { VStack(spacing: -2) { ZStack { Circle().fill(Color(rgb: 0x9FC4D6).opacity(0.35)); if let i = Pictures.image(map.map { $0 | 0xFF00_0000 }, width) { Image(decorative: i, scale: 1).interpolation(.none).resizable().frame(width: size * 0.6, height: size * 0.6).rotationEffect(.degrees(45)).scaleEffect(x: 1, y: 0.62).offset(y: size * 0.1) }; Ellipse().fill(.white.opacity(0.35)).frame(width: size * 0.2, height: size * 0.1).rotationEffect(.degrees(-35)).offset(x: -size * 0.26, y: -size * 0.28); Circle().strokeBorder(god.line, lineWidth: 1) }.frame(width: size, height: size); UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 4, bottomTrailingRadius: 4, topTrailingRadius: 2).fill(Color(rgb: 0x9A6A43)).frame(width: size * 0.62, height: size * 0.14) }.accessibilityHidden(true) } }
private struct WorldLines: View {
    let session: GodSession
    let tab: String
    var include: (Page.Line) -> Bool = { _ in true }
    @State private var discarding: Page.Line?
    var body: some View {
        if let p = session.view.page, p.subject == .world {
            ForEach(p.sections.filter { $0.tab == tab }, id: \.title) { s in
                ForEach(s.blocks.indices, id: \.self) { i in
                    if case let .lines(lines) = s.blocks[i] {
                        ForEach(lines.indices, id: \.self) { j in
                            if include(lines[j]) {
                                let line = lines[j]
                                LineView(line: line, open: session.link) { power, value in
                                    if power.hasPrefix("hand.world.keptDrop.") { discarding = line }
                                    else { session.use(power, value) }
                                }
                            }
                        }
                    }
                }
            }.confirmationDialog("Remove this saved setup?", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), titleVisibility: .visible) {
                Button("Remove setup", role: .destructive) { if let power = discarding?.power { session.use(power) } }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

struct ShelfRoom: View {
    let session: GodSession
    @State private var gone: KeptWorld?
    @State private var leaving = false
    @State private var renaming: UUID?
    @State private var name = ""
    @Environment(\.god) private var god
    @Environment(\.godViewMenu) private var viewMenu
    var body: some View {
        RoomScroll {
            VStack(alignment: .leading, spacing: 8) {
                if !session.view.failedToOpen {
                    HStack(spacing: 4) {
                        Text(session.view.plan.name).font(.head).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if session.isSaving { Text("Saving…").foregroundStyle(god.soft) }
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
                            if session.isStuck { Button("Leave without saving") { leaving = true }.buttonStyle(.desk(isBad: true)) }
                            Button("Dismiss") { session.forgive() }.buttonStyle(.desk)
                        }
                    }
                }
                Flow(gap: 4) {
                    if let viewMenu { viewMenu }
                    else if let enlarge = session.host.enlarge { Button("Own window", action: enlarge).buttonStyle(.desk) }
                    Button("Keys") { session.visit(.keys) }.buttonStyle(.desk)
                    if viewMenu == nil { Button("Hide interface") { session.isHidden = true }.buttonStyle(.desk) }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 184, maximum: 184), spacing: 8)], alignment: .leading, spacing: 8) {
                    Button { session.visit(.maker) } label: {
                        VStack(spacing: 8) {
                            PixelIcon(rows: Art.room(.maker), size: 48)
                            Text("New world").font(.head)
                            if session.worlds.isEmpty { Text("Choose the land and who lives there.").font(.small).foregroundStyle(god.soft).multilineTextAlignment(.center) }
                        }.padding(8).frame(width: 184, height: 152).background(god.raised).contentShape(.rect)
                    }.buttonStyle(.plain).deskID("New world")
                    ForEach(session.worlds) { w in card(w) }
                }
                if !session.view.failedToOpen {
                    DisclosureGroup("World name and saved setups") {
                        WorldLines(session: session, tab: "World") { $0.power == "hand.world.name" }
                        WorldLines(session: session, tab: "Set-ups")
                    }
                }
            }.padding(14)
        }
        .confirmationDialog("Delete \(gone?.name ?? "")?", isPresented: Binding(get: { gone != nil }, set: { if !$0 { gone = nil } }), titleVisibility: .visible, presenting: gone) { w in
            Button("Delete world", role: .destructive) { session.delete(w) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This saved world cannot be brought back.") }
        .confirmationDialog("Leave without saving?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Leave without saving", role: .destructive) { session.leaveAnyway() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("You will lose everything since the last successful save.") }
    }
    private func card(_ w: KeptWorld) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { session.reopen(w) } label: {
                ZStack(alignment: .bottomLeading) {
                    if let image = Pictures.image(w.map.map { $0 | 0xFF00_0000 }, w.mapWidth) {
                        Image(decorative: image, scale: 1).interpolation(.none).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: 176, height: 96).clipped()
                    } else { PixelIcon(rows: Art.room(.shelf), size: 48).frame(width: 176, height: 96) }
                    Text("Open").font(.plain.weight(.semibold)).padding(.horizontal, 8).frame(height: 28).background(god.surface)
                }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel("Open \(w.name)").disabled(session.isSaving)
            if renaming == w.id {
                HStack(spacing: 4) {
                    RoomField(label: "Name", text: $name)
                    Button("Done") { session.rename(w, name); renaming = nil }.buttonStyle(.desk)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Button("Cancel") { renaming = nil }.buttonStyle(.desk)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(w.name).font(.plain.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Menu("More") {
                        Button("Rename") { name = w.name; renaming = w.id }
                        Button("Duplicate") { session.duplicate(w) }
                        Button("Delete", role: .destructive) { gone = w }
                    }.fixedSize().disabled(session.isSaving).accessibilityLabel("More for \(w.name)")
                }
            }
            Text("Year \(Int(w.year)) · \(w.souls.formatted()) alive" + (w.autosaveOf == nil ? "" : " · Auto"))
                .font(.small).monospacedDigit().foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true)
        }.padding(4).frame(width: 184, alignment: .leading).background(god.raised)
            .deskTip(w.name, w.summary + " · " + w.date.formatted(date: .abbreviated, time: .shortened))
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
struct MakerRoom: View { let session: GodSession; @State private var plan = MakerRoom.fresh(); @State private var map: [UInt32] = []; @State private var shapes: [WorldPlan.Shape: [UInt32]] = [:]; @State private var showsMore = false; @Environment(\.god) private var god
    static let amounts = [("water", "Water"), ("mountains", "Mountains"), ("forest", "Forest"), ("wildlife", "Wildlife"), ("ores", "Ores"), ("roughness", "Roughness"), ("warmth", "Warmth"), ("ruins", "Ruins")], switches = [("animals", "Animals", true), ("plants", "Plants", true), ("ores", "Ores", true), ("rivers", "Rivers", true), ("peoples", "Peoples from the start", false), ("monsters", "Monsters from the start", false)]
    static let names = ["Humble Hollow", "Little Overflow", "Kettle Reach", "Solder Bay", "Mosswick", "Upper Static", "Lantern Flats", "Quiet Fan", "Copper Yawn", "Byte Meadow", "Tin Harbour", "Old Uptime"]
    static let sizes = [(64, "Pocket"), (80, "Small"), (96, "Cosy"), (128, "Medium"), (160, "Broad"), (192, "Large"), (224, "Vast"), (256, "Huge")]
    static func fresh() -> WorldPlan { var p = WorldPlan(); p.seed = UInt64.random(in: 1...999_999); p.name = names.randomElement()!; return p }
    var body: some View { VStack(spacing: 0) { ScrollView { VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) { Globe(map: map, width: 64, size: 128); VStack(alignment: .leading, spacing: 8) { labelled("Name") { EntryField("Name", plan.name, limit: 30) { plan.name = $0.isEmpty ? "New world" : $0 } }; labelled("Seed") { HStack(spacing: 4) { EntryField("Seed", String(plan.seed), limit: 12) { t in plan.seed = UInt64(t) ?? t.unicodeScalars.reduce(5381) { $0 &* 33 &+ UInt64($1.value) } % 1_000_000 }; SignButton("dice", "Another seed") { plan.seed = .random(in: 1...999_999) } } } } }
            labelled("Shape") { LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: 6)], spacing: 6) { ForEach(WorldPlan.Shape.allCases, id: \.self) { s in shape(s) } } }
            if plan.shape != .city {
                let index = Self.sizes.firstIndex { $0.0 == plan.side } ?? 3
                SlideRow("Size", Double(index), 0...Double(Self.sizes.count - 1), shows: { value in
                    let (side, name) = Self.sizes[Int(value.rounded())]; return "\(name) · \(side)×\(side)"
                }) { plan.side = Self.sizes[Int($0.rounded())].0 }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 16)], spacing: 8) { ForEach(Self.amounts.prefix(4), id: \.0) { k, n in amount(k, n) } }
                DisclosureGroup("More", isExpanded: $showsMore) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 16)], spacing: 8) { ForEach(Self.amounts.dropFirst(4), id: \.0) { k, n in amount(k, n) } }
                    ForEach(Self.switches, id: \.0) { k, n, d in flip(k, n, d) }
                    ForEach(Realm.knobs, id: \.key) { amount($0.key, $0.name) }
                    ForEach(Realm.switches, id: \.key) { flip($0.key, $0.name, false) }
                }
            }
            else { Text("The live city as it stands now, with open country around it.").font(.plain).foregroundStyle(god.soft) } }.padding(12) }
        HStack { Text(session.isSaving ? "Keeping the old world first" : "The world you are in is kept first.").font(.small).foregroundStyle(god.soft); Spacer(); Button("Make this world") { session.make(plan) }.buttonStyle(.desk(isOn: true)).disabled(session.isSaving) }.padding(12).background(god.surface).overlay(alignment: .top) { Rectangle().fill(god.line).frame(height: 1) } }
        .task(id: plan) { let p = plan; try? await Task.sleep(for: .milliseconds(120)); guard !Task.isCancelled else { return }; let m = await Task.detached { Realm.sketch(p, side: 64) }.value; if !Task.isCancelled { map = m } }
        .task(id: plan.seed) { var p = plan; for s in WorldPlan.Shape.allCases where s != .city { p.shape = s; let q = p; let m = await Task.detached { Realm.sketch(q, side: 32) }.value; if Task.isCancelled { return }; shapes[s] = m } } }
    private func labelled(_ t: String, @ViewBuilder _ v: () -> some View) -> some View { VStack(alignment: .leading, spacing: 4) { Text(t).font(.small).foregroundStyle(god.soft); v() } }
    private func shape(_ s: WorldPlan.Shape) -> some View { let isOn = plan.shape == s; return Button { plan.shape = s } label: { VStack(spacing: 4) { if let i = Pictures.image((shapes[s] ?? []).map { $0 | 0xFF00_0000 }, 32) { Image(decorative: i, scale: 1).interpolation(.none).resizable().frame(width: 30, height: 30).rotationEffect(.degrees(45)).scaleEffect(x: 1, y: 0.62).frame(width: 46, height: 30) } else { Image(systemName: s == .city ? "building.2" : "map").font(.system(size: 18)).foregroundStyle(god.soft).frame(width: 46, height: 30) }; Text(s.rawValue).font(.small).foregroundStyle(isOn ? god.brass : god.ink).lineLimit(1) }.frame(maxWidth: .infinity).padding(.vertical, 6).background(isOn ? god.brass.opacity(0.16) : god.raised.opacity(0.5), in: .rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isOn ? god.brass : god.line)).contentShape(.rect) }.buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : []) }
    private func amount(_ k: String, _ n: String) -> some View { SlideRow(n, plan.amounts[k] ?? 0.5, 0...1, shows: { "\(Int(($0 * 100).rounded())) %" }) { plan.amounts[k] = $0 } }
    private func flip(_ k: String, _ n: String, _ d: Bool) -> some View { Toggle(isOn: Binding { plan.switches[k] ?? d } set: { plan.switches[k] = $0 }) { Text(n).font(.plain).foregroundStyle(god.ink).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small).tint(god.brass).frame(minHeight: 28) }
}

struct KeysRoom: View { @Environment(\.god) private var god
    static let all: [(String, [(String, String)])] = [
        ("Mouse", [("Click", "Look at somebody or use the power in hand"), ("Right-click", "Inspect, even with a power in hand"), ("Pinch or wheel", "Zoom"), ("Two fingers", "Pan, or Shift-scroll with a mouse"), ("Drag the ground", "Move the view"), ("Drag a body", "Pick them up"), ("Shift-drag", "Draw a loop around many"), ("Send", "Click where the chosen should go"), ("Hold", "Go on pouring"), ("Brush picture", "Drag sideways or scroll here to resize. Click for settings."), ("Pin", "Drag a power to a number, or right-click its picture.")]),
        ("Time and view", [("Space", "Play or pause"), (", and .", "Slower, faster"), ("W A S D, arrows", "Move the view"), ("+ and -", "Zoom in or out"), ("H", "Hide the desk"), ("M", "Map"), ("Z and X", "Turn through the map's colours"), ("Esc", "One step back")]),
        ("Powers", [("Control-arrows", "Choose a power; Return to take it"), ("Delete", "Life eraser, then demolition"), ("Option-Return", "Move the game to its own window"), ("C", "List for this map layer"), ("`", "Advanced"), ("1 to 9, 0", "Take what is in that slot"), ("Control-1", "Put the power in hand into slot 1"), ("/", "Search"), ("[ and ]", "Brush size"), ("Tab", "Next drawer, or next of the chosen"), ("U, Command-Z", "Undo"), ("B", "Choose many")]),
        ("Windows", [("Left, right", "The next one of its kind"), ("Up, down", "Next tab"), ("Delete", "The page before"), ("L", "Laws"), ("J", "Chronicle"), ("F", "Follow"), ("G", "Step into their shoes"), ("Command-S", "Save"), ("?", "This list")]),
        ("In somebody's shoes", [("W A S D, arrows", "Walk"), ("Click", "Strike"), ("V", "Shoot or throw"), ("Space", "Jump"), ("Shift", "Dash"), ("C", "Spring back"), ("T", "Talk"), ("E", "Take"), ("Q", "Shout"), ("R", "Spell"), ("Esc", "Leave them to it")])]
    var body: some View { ScrollView { VStack(alignment: .leading, spacing: 14) { ForEach(Self.all, id: \.0) { t, rows in VStack(alignment: .leading, spacing: 4) { Text(t).font(.plain.weight(.semibold)).foregroundStyle(god.ink); ForEach(rows, id: \.0) { k, w in HStack(alignment: .firstTextBaseline, spacing: 10) { Text(k).foregroundStyle(god.brass).frame(width: 126, alignment: .leading); Text(w).foregroundStyle(god.ink).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0) }.font(.plain) } } } }.padding(12) } } }
