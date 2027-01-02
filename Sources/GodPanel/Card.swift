import GodWorld
import SwiftUI
import WorldSim

extension GodSession {
    var cardPoint: CGPoint? {
        guard let subject, let position = place(of: subject) else { return nil }
        return host.project(desk.aim.point(position))
    }
    /// In a narrow window a centred figure would be behind either side of the card.
    public func cardPan(in size: CGSize) -> CGFloat {
        guard size.width < 700, let point = cardPoint else { return 0 }
        let x = SubjectCard.origin(for: point, in: size, height: 0).x
        guard point.x > x - 20 && point.x < x + 320 else { return 0 }
        let free = x == 8 ? (size.width + 308) / 2 : x / 2
        return free - point.x
    }
}

/// Keep the card still while the subject moves. Reposition only if it would walk underneath.
struct SubjectCard: View {
    let session: GodSession, size: CGSize
    @State private var home: CGPoint?
    @State private var measured: CGFloat = 0
    @State private var lastPan: CGPoint?
    @Environment(\.god) private var god
    private var small: Bool { size.width < 700 }
    private var limit: CGFloat { small ? min(256, size.height - 134) : size.height - 146 }
    static func origin(for point: CGPoint, in size: CGSize, height: CGFloat) -> CGPoint {
        let compact = size.width < 700
        let right = compact ? point.x < size.width / 2 : point.x + 332 <= size.width - 56
        let wanted = right ? point.x + 32 : point.x - 332
        let x = compact ? (right ? size.width - 308 : 8) : max(8, min(size.width - 356, wanted))
        let y = compact ? 52 : max(56, min(size.height - height - 90, point.y - height / 2))
        return CGPoint(x: (x / 2).rounded() * 2, y: (y / 2).rounded() * 2)
    }
    private func place(_ point: CGPoint) {
        let height = measured > 0 ? measured : min(326, limit)
        if lastPan != point { lastPan = nil }
        if let home, home.x + 300 <= size.width - 8, home.y + height <= size.height - 80,
           !CGRect(origin: home, size: CGSize(width: 300, height: height)).insetBy(dx: -20, dy: -24).contains(point) { return }
        let next = Self.origin(for: point, in: size, height: height)
        if next != home { home = next }
        if small, lastPan != point {
            let by = session.cardPan(in: size)
            if by != 0 { lastPan = point; session.host.pan(CGSize(width: by, height: 0)) }
        }
    }
    var body: some View {
        let _ = session.deskPass?("placement")
        if let subject = session.subject {
            let placed = session.cardPoint, point = placed ?? CGPoint(x: size.width / 2, y: size.height / 2)
            let origin = home ?? Self.origin(for: point, in: size, height: min(326, limit))
            Group {
                if let page = session.page {
                    CardContent(session: session, page: page, subject: subject, compact: small)
                } else {
                    HStack { Text("Looking closer…"); Spacer(); SignButton("xmark", "Close") { session.close() } }.padding(14)
                }
            }.frame(width: 300).plate(god).reservesMapSpace().deskID("Subject card")
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in measured = h; place(point) }
                .frame(maxHeight: max(120, limit), alignment: .top)
                .onChange(of: placed, initial: true) { _, p in place(p ?? point) }
                .onChange(of: size) { _, _ in home = nil; lastPan = nil; place(point) }
                .offset(x: origin.x, y: origin.y)
        }
    }
}

private struct CardContent: View {
    let session: GodSession, page: Page, subject: Subject, compact: Bool
    @Environment(\.god) private var god
    @State private var draft = ""
    @FocusState private var renaming: Bool
    @FocusState private var focusedLink: Subject?
    @State private var hoveredLink: Subject?
    @State private var editsName = false
    private var many: [BodyID] {
        guard case let .being(id) = subject, session.view.chosen.count > 1, session.view.chosen.contains(id) else { return [] }
        return session.view.chosen
    }
    private var facts: Page.Summary { page.summary }
    private var namePower: String? {
        for section in page.sections {
            for case let .lines(rows) in section.blocks {
                if let name = rows.first(where: { $0.label == "Name" && $0.power != nil }) { return name.power }
            }
        }
        return nil
    }
    private var primary: [String] {
        if !many.isEmpty { return ["hand.lift", "hand.send", "changeAll", "hand.erase"] }
        switch subject {
        case .being where facts.isDead: return ["hand.revive", "gore.bury", "gore.raise", "hand.erase"]
        case let .being(id) where session.desk.aim.face(id)?.giant == true: return ["follow", "hand.possess", "change", "life.leave"]
        case .being: return ["hand.lift", "follow", "hand.possess", "change"]
        case .structure: return ["towns.repair", "hand.thing.health", "towns.burn", "hand.thing.fire", "hand.thing.raze"]
        case let .group(id):
            switch session.desk.aim.groupKind(id) {
            case .kingdom: return ["states.ally", "states.war", "states.peace", "change"]
            case .village, nil: return ["go", "rename", "change", "borders"]
            default: return ["show", "change"]
            }
        case .item: return ["gifts.edit.give", "gifts.edit.mend", "gifts.edit.remove"]
        default: return []
        }
    }
    private var canStar: Bool {
        switch subject { case .being, .group, .structure, .item: true; default: false }
    }
    var body: some View {
        let _ = session.deskPass?("card")
        let deeds = Deeds.of(subject, in: session)
        VStack(alignment: .leading, spacing: 0) {
            if session.pageTab.isEmpty {
                header.padding(.horizontal, 14).padding(.top, compact ? 10 : 14)
                RoomScroll {
                    VStack(alignment: .leading, spacing: compact ? 4 : 9) {
                        if many.isEmpty { reading } else { counts }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, compact ? 4 : 10)
                }
                Rectangle().fill(god.line).frame(height: 2).padding(.horizontal, 8)
                HStack(spacing: 3) {
                    ForEach(primary, id: \.self) { id in
                        if let d = deeds.first(where: { $0.id == id }) { button(d) }
                        else if id == "rename", namePower != nil { action("Rename", "hand.kept") { beginRename() } }
                    }
                    action("More", "room.list") { session.pickTab("More") }
                }.padding(.horizontal, 9).padding(.top, 6).padding(.bottom, 10)
            } else {
                HStack(spacing: 8) {
                    SignButton("chevron.left", "Back", hint: "Esc") { session.goBack() }
                    PixelTitle(session.pageTab); Spacer(minLength: 0)
                    SignButton("xmark", "Close") { session.close() }
                }.padding(10)
                expanded(deeds).id(session.pageTab).padding(.bottom, 8)
            }
        }.font(.plain).foregroundStyle(god.ink)
            .onChange(of: hoveredLink ?? focusedLink) { _, target in session.cardRelation = target }
            .onDisappear { session.cardRelation = nil }
    }
    private func point(_ target: Subject, _ over: Bool) {
        if over { hoveredLink = target } else if hoveredLink == target { hoveredLink = nil }
    }
    private func beginRename() { draft = page.title; editsName = true }
    private func finishRename() {
        if let power = namePower, editsName, !draft.isEmpty, draft != page.title { session.use(power, .text(draft)) }
        editsName = false
    }
    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            if session.trail.count > 1 { SignButton("chevron.left", "Back to the page before") { session.goBack() } }
            if many.isEmpty {
                portrait.frame(width: 48, height: 48).background(god.ground).overlay(Rectangle().stroke(god.edge, lineWidth: 2)).godDrag(subject, in: session)
                VStack(alignment: .leading, spacing: compact ? 2 : 6) {
                    HStack(spacing: 4) {
                        if editsName {
                            TextField("Name", text: $draft).pixelField().focused($renaming).onAppear { renaming = true }
                                .onSubmit(finishRename).onExitCommand { editsName = false }
                                .onChange(of: renaming) { _, focused in if !focused { finishRename() } }
                        } else if namePower != nil {
                            Button(action: beginRename) { PixelTitle(page.title) }.buttonStyle(.plain).deskTip("Rename", page.title)
                        } else { PixelTitle(page.title) }
                        if canStar && !editsName {
                            let text = page.isFavourite ? "No longer a favourite" : "Make a favourite"
                            Button { session.favourite(subject) } label: {
                                Image(systemName: page.isFavourite ? "star.fill" : "star").font(.system(size: 17)).foregroundStyle(page.isFavourite ? god.brass : god.soft).frame(width: 28, height: 28)
                            }.buttonStyle(.plain).accessibilityLabel(text).deskTip(text, page.title)
                        }
                    }
                    HStack(spacing: 3) {
                        if let age = facts.age {
                            let words = facts.stage ?? String(age)
                            // A beast without a name already says its kind in the title.
                            let alone = facts.stage ?? (age == 1 ? "1 year old" : "\(age) years old")
                            Text(facts.home != nil ? "\(words), from" : facts.kind.isEmpty ? alone : "\(facts.kind), \(words)").foregroundStyle(god.soft)
                        }
                        else if !facts.kind.isEmpty { Text(facts.kind).foregroundStyle(god.soft) }
                        if let home = facts.home, let link = home.link {
                            Button { session.link(link) } label: { Text(home.value).underline() }.buttonStyle(.plain).deskTip(home.label, home.value)
                                .focused($focusedLink, equals: link).onHover { point(link, $0) }
                        }
                    }.font(.plain).fixedSize(horizontal: false, vertical: true)
                }
            } else { PixelTitle("\(many.count) chosen") }
            Spacer(minLength: 0)
            SignButton("xmark", "Close", hint: "Esc") { if !many.isEmpty { session.letGo() }; session.close() }
        }
    }
    @ViewBuilder private var portrait: some View {
        if let banner = page.banner { BannerView(banner, size: 38) }
        else if let kind = page.portrait {
            Button { session.use("hand.poke") } label: {
                FigureView(kind: kind, look: page.look, size: 48, coat: page.coat, metal: page.metal)
            }.buttonStyle(.plain).deskTip("Poke", page.title).accessibilityLabel("Poke \(page.title)")
        } else if case .item? = page.subject, let id = facts.objectKind, let rows = GearArt.picture(.item, id) {
            PixelIcon(rows: rows, size: 40).frame(width: 48, height: 48)
        } else if case .structure? = page.subject, let id = facts.objectKind,
                  let power = session.power(named: "towns.raise." + id) ?? session.power(named: "life.place." + id) {
            PowerPicture(power, size: 48)
        } else { Monogram(name: page.title, size: 44) }
    }
    @ViewBuilder private var reading: some View {
        if !facts.now.isEmpty || page.isTouched {
            HStack(spacing: 4) {
                if page.isTouched { Image(systemName: "seal").foregroundStyle(god.soft).deskTip("Your mark", "You changed this one.").accessibilityLabel("You changed this one") }
                Text(facts.now).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
            }
        }
        if !facts.meters.isEmpty {
            HStack(spacing: 4) {
                ForEach(facts.meters.indices, id: \.self) { i in
                    let line = facts.meters[i], value = line.bar ?? 0
                    let word = line.label == "Mood" || line.label == "Food" && Int(line.value) == nil ? "" : line.label + " "
                    let label = word + String(line.value.prefix { $0 != ":" && !(line.label == "Food" && $0 == ",") })
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 3) {
                            if let art = meterPicture(line.label), let rows = PowerArt.art[art] { PixelIcon(rows: rows, size: 16) }
                            Text(label).font(.small).lineLimit(1)
                        }
                        if line.bar != nil { Meter(value, colour: value < 0.3 ? god.bad : value < 0.6 ? god.warn : god.good) }
                    }.frame(maxWidth: .infinity, alignment: .leading).deskTip(line.label, line.value)
                }
            }
        }
        if !facts.wants.isEmpty { Text(facts.wants).foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true) }
        if !facts.links.isEmpty {
            Flow(gap: 4) {
                ForEach(facts.links.indices, id: \.self) { i in
                    let line = facts.links[i]
                    if let target = line.link {
                        Button { session.link(target) } label: {
                            HStack(spacing: 4) {
                                if case let .banner(banner)? = line.picture { BannerView(banner, size: 28) }
                                else if case let .being(kind, look, _, _)? = line.picture {
                                    FigureView(kind: kind, look: look, size: 32).background(god.ground)
                                }
                                else if case let .being(id) = target {
                                    let face = session.desk.aim.face(id)
                                    FigureView(kind: face?.kind ?? .civilian, look: face?.look ?? 0, size: 32).background(god.ground)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(line.value).font(.small.weight(.semibold)); Text(line.label.lowercased()).font(.buttonName).foregroundStyle(god.soft)
                                }
                            }.frame(minWidth: 86, minHeight: 32, alignment: .leading).contentShape(.rect)
                        }.buttonStyle(.plain).deskTip(line.label, line.value).godDrag(target, in: session)
                            .focused($focusedLink, equals: target).onHover { point(target, $0) }
                    }
                }
            }
        }
        if !facts.traits.isEmpty {
            Flow(gap: 4) {
                ForEach(facts.traits, id: \.id) { trait in
                    Button { session.pickTab("Traits") } label: {
                        HStack(spacing: 4) {
                            if !trait.icon.isEmpty { PixelIcon(rows: trait.icon, size: 16) }
                            Text(trait.name).font(.small).lineLimit(1)
                        }
                    }.buttonStyle(PixelButton(height: 24, inset: 6)).deskTip(trait.name, trait.line)
                }
            }
        }
    }
    private func meterPicture(_ label: String) -> String? {
        switch label {
        case "Health", "Condition": "hand.heal"
        case "Mood": "hand.favourite"
        case "Food": "gifts.feed"
        case "Wood": "land.axe"
        default: nil
        }
    }
    private var counts: some View {
        let aim = session.desk.aim
        let groups = Dictionary(grouping: many, by: { aim.face($0)?.species ?? "" })
        let villages = Set(many.compactMap { aim.face($0)?.village })
        return Flow(gap: 4) {
            if villages.count == 1, let id = villages.first, let v = aim.village(id) {
                Chip(v.name) { session.link(.group(id)) }
            }
            ForEach(groups.keys.sorted(), id: \.self) { key in
                let name = Lore.find(.species, key)?.name ?? "Beings"
                Chip("\(groups[key]?.count ?? 0) \(name)") { session.pickTab("List") }
            }
        }
    }
    private func button(_ d: Deed) -> some View {
        let follow = d.id == "follow" && session.following
        return action(d.name, d.picture, isOn: follow, perform: d.perform)
            .disabled(d.whyNot != nil).deskTip(d.name, d.whyNot ?? d.hint)
    }
    @ViewBuilder private func action(_ name: String, _ art: String, isOn: Bool = false, perform: @escaping () -> Void) -> some View {
        Group {
            if compact {
                Button(action: perform) { Text(name).font(.buttonName).frame(maxWidth: .infinity) }
                    .buttonStyle(PixelButton(isOn: isOn, inset: 2))
            } else {
                ToolCell(name, isOn: isOn, action: perform) {
                    if let p = session.power(named: art) { PowerPicture(p, size: 48) }
                    else if let rows = PowerArt.controls[art] { PixelIcon(rows: rows, size: 48) }
                    else { Monogram(name: name, size: 36) }
                }
            }
        }.deskID("action." + name)
    }
    private func topic(_ section: Page.Section) -> String {
        switch section.title {
        case "Traits", "Genes", "Gear": return section.title
        case "Statuses": return "Conditions"
        case "Spells it knows", "Spells and moves": return "Skills"
        case "Who it is", "Change", "About it": return "Name and looks"
        case "Banner": return "Banner"
        case "Its kind": return "Kind"
        case "Belongs to": return "Belongs to"
        default: break
        }
        switch section.tab {
        case "Past": return "Story"
        case "": return section.title.isEmpty ? "Details" : section.title
        default: return section.tab
        }
    }
    private func topics(_ tab: String, _ deeds: [Deed]) -> [String] {
        let edit = ["Name and looks", "Banner", "Traits", "Conditions", "Gear", "Genes", "Body", "Skills", "Kind", "Belongs to"]
        var names: [String] = [], editing: [String] = []
        for section in page.sections {
            let name = topic(section)
            if !names.contains(name) { names.append(name) }
            if !editing.contains(name), section.blocks.contains(where: { block in
                switch block {
                case let .board(_, _, power): power != nil
                case let .lines(lines): lines.contains { $0.control != nil }
                case .graph: false
                }
            }) { editing.append(name) }
        }
        let grouped = edit.filter(names.contains)
        let hasChange = deeds.contains { $0.id == "change" || $0.id == "changeAll" }
        let editable = grouped + editing.filter { !grouped.contains($0) }
        return tab == "More" ? names.filter { !hasChange || !editable.contains($0) } : editable
    }
    @ViewBuilder private func expanded(_ deeds: [Deed]) -> some View {
        let tab = session.pageTab
        if tab == "Change" || tab == "More" || tab == "Change all" {
            let choices = topics(tab, deeds)
            RoomScroll {
                VStack(alignment: .leading, spacing: 6) {
                    if tab == "More" {
                        Flow(gap: 4) { ForEach(deeds.filter { !primary.contains($0.id) && $0.id != "story" }) { d in
                            Button(d.name, action: d.perform).buttonStyle(.desk).disabled(d.whyNot != nil).deskTip(d.name, d.whyNot ?? d.hint).deskID("action." + d.name)
                        } }
                        if let p = page.place, !deeds.contains(where: { $0.id == "go" }) { Button("Go there") { session.go(to: p) }.buttonStyle(.desk) }
                    }
                    if !many.isEmpty && tab == "More" { topicButton("List") }
                    ForEach(choices, id: \.self) { name in topicButton(name) }
                }.padding(.horizontal, 14).padding(.bottom, 6)
            }
        } else if tab == "List" {
            RoomScroll { VStack(alignment: .leading) { ForEach(many, id: \.self) { id in
                Button(session.desk.aim.face(id)?.name ?? "Being") { session.desk.choose([]); session.link(.being(id)) }.buttonStyle(.desk(isWide: true))
            } }.padding(.horizontal, 14) }
        } else {
            let sections = page.sections.filter { topic($0) == tab || (tab == "Inside" && $0.tab.isEmpty) }
            let shown = sections.isEmpty ? page.sections : sections
            let detail = Page(subject, page.title, page.subtitle, shown.map { var section = $0; section.tab = ""; if section.title == tab { section.title = "" }; return section })
            PageBody(page: detail, tab: "", pick: session.pickTab, open: session.link, use: session.use)
        }
    }
    private func topicButton(_ name: String) -> some View {
        Button { session.pickTab(name) } label: {
            HStack { Text(name); Spacer(); Image(systemName: "chevron.right").font(.buttonName) }
        }.buttonStyle(.desk).deskID("topic." + name)
    }
}
