import GodWorld
import SwiftUI

/// One button look for the whole desk: flat, darker while pressed, brass when it is on.
struct DeskButton: ButtonStyle { var isOn = false, isWide = false, isBad = false; @Environment(\.god) private var god; @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration c: Configuration) -> some View { Skin(c: c, isOn: isOn, isWide: isWide, isBad: isBad) }
    private struct Skin: View { let c: Configuration, isOn, isWide, isBad: Bool; @Environment(\.god) private var god; @Environment(\.isEnabled) private var isEnabled; @State private var isOver = false
        var body: some View { c.label.font(.plain).foregroundStyle(isOn ? god.brass : isBad ? Color(rgb: 0xD1493F) : god.ink).lineLimit(1).padding(.horizontal, 10).frame(maxWidth: isWide ? .infinity : nil, minHeight: 28)
            .background(isOn ? AnyShapeStyle(god.brass.opacity(0.16)) : AnyShapeStyle(god.raised.opacity(isOver ? 1 : 0.7)), in: .rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isOn ? god.brass.opacity(0.7) : god.line, lineWidth: 1))
            .brightness(c.isPressed ? -0.08 : 0).opacity(isEnabled ? 1 : 0.45).contentShape(.rect).onHover { isOver = $0 } } } }
extension ButtonStyle where Self == DeskButton { static var desk: DeskButton { .init() }; static func desk(isOn: Bool = false, isWide: Bool = false, isBad: Bool = false) -> DeskButton { .init(isOn: isOn, isWide: isWide, isBad: isBad) } }
/// A small picture that is a button.
struct SignButton: View { let sign, name: String, isOn: Bool, deed: () -> Void; @Environment(\.god) private var god; @State private var isOver = false
    let hint: String
    init(_ sign: String, _ name: String, isOn: Bool = false, hint: String = "", _ deed: @escaping () -> Void) { (self.sign, self.name, self.isOn, self.hint, self.deed) = (sign, name, isOn, hint, deed) }
    var body: some View { Button(action: deed) { Image(systemName: sign).font(.system(size: 13, weight: .medium)).foregroundStyle(isOn ? god.brass : god.ink).frame(width: 28, height: 28).background(isOn ? god.brass.opacity(0.16) : isOver ? god.raised : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect) }.buttonStyle(.plain).onHover { isOver = $0 }.deskTip(name, hint).accessibilityLabel(name).deskID(name).accessibilityAddTraits(isOn ? .isSelected : []) } }
/// Rows that break where they must.
struct Flow: SwiftUI.Layout { var gap: CGFloat = 6
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { let w = p.width ?? .infinity, r = places(w, subviews); return CGSize(width: w.isFinite ? w : r.map(\.maxX).max() ?? 0, height: r.map(\.maxY).max() ?? 0) }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { for (s, r) in zip(subviews, places(b.width, subviews)) { s.place(at: CGPoint(x: b.minX + r.minX, y: b.minY + r.minY), proposal: .init(r.size)) } }
    private func places(_ w: CGFloat, _ s: Subviews) -> [CGRect] { var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        return s.map { v in var z = v.sizeThatFits(.unspecified); if z.width > w { z = v.sizeThatFits(.init(width: w, height: nil)); z.width = min(z.width, w) }; if x > 0, x + z.width > w { x = 0; y += row + gap; row = 0 }; defer { x += z.width + gap; row = max(row, z.height) }; return CGRect(origin: CGPoint(x: x, y: y), size: z) } } }
/// Text that counts when Enter is pressed or something else is clicked.
struct EntryField: View { let label: String, now: String, limit: Int, done: (String) -> Void; @State private var text = ""; @FocusState private var isIn: Bool; @Environment(\.god) private var god
    init(_ label: String, _ now: String, limit: Int = 60, _ done: @escaping (String) -> Void) { (self.label, self.now, self.limit, self.done) = (label, now, limit, done); _text = State(initialValue: now) }
    var body: some View { TextField(label, text: $text).textFieldStyle(.plain).font(.plain).foregroundStyle(god.ink).focused($isIn).padding(.horizontal, 8).frame(minHeight: 28).background(god.ground, in: .rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isIn ? god.brass : god.line, lineWidth: isIn ? 1.5 : 1))
            .onSubmit(finish).onChange(of: isIn) { _, x in if !x { finish() } }.onChange(of: text) { _, t in if t.count > limit { text = String(t.prefix(limit)) } }.onChange(of: now) { _, n in if !isIn { text = n } }.onExitCommand { text = now; isIn = false } }
    private func finish() { if text != now { done(text) } } }
struct SearchField: View { let hint: String; @Binding var text: String; var takesKeys = false; @FocusState private var isIn: Bool; @Environment(\.god) private var god
    var body: some View { HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").font(.small).foregroundStyle(god.soft).accessibilityHidden(true)
        TextField(hint, text: $text).textFieldStyle(.plain).font(.plain).foregroundStyle(god.ink).focused($isIn).accessibilityLabel(hint)
        if !text.isEmpty { SignButton("xmark.circle.fill", "Clear") { text = ""; isIn = true } }
    }
        .padding(.leading, 8).padding(.trailing, 4).frame(height: 28).background(god.ground, in: .rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isIn ? god.brass : god.line, lineWidth: isIn ? 1.5 : 1)).onAppear { if takesKeys { isIn = true } } } }
struct SlideRow: View { let label: String, range: ClosedRange<Double>, now: Double, shows: (Double) -> String, done: (Double) -> Void; @State private var draft: Double?; @Environment(\.god) private var god
    init(_ label: String, _ now: Double, _ range: ClosedRange<Double>, shows: ((Double) -> String)? = nil, _ done: @escaping (Double) -> Void) { (self.label, self.now, self.range, self.done) = (label, now, range, done); self.shows = shows ?? { range.upperBound - range.lowerBound > 5 ? "\(Int($0.rounded()))" : $0.formatted(.number.precision(.fractionLength(2))) } }
    var body: some View { VStack(spacing: 2) { HStack { Text(label).foregroundStyle(god.soft); Spacer(minLength: 8); Text(shows(draft ?? now)).monospacedDigit().foregroundStyle(god.ink) }.font(.plain)
            // A month, coin or year must still be selectable when the high end is thousands.
            let span = range.upperBound - range.lowerBound, wide = span >= 1000
            let position = Binding<Double> {
                let offset = min(span, max(0, (draft ?? now) - range.lowerBound))
                return wide ? log1p(offset) : offset
            } set: { value in
                draft = range.lowerBound + min(span, wide ? expm1(value) : value)
            }
            Slider(value: position, in: 0...(wide ? log1p(span) : span)) { isGoing in
                if !isGoing, let d = draft { done(d); draft = nil }
            }.controlSize(.small).frame(minHeight: 28).tint(god.brass).accessibilityLabel(label).accessibilityValue(shows(draft ?? now))
        }
    }
}

/// End labels occupy separate lanes; even six coincident lines keep six readable names.
struct GraphView: View {
    typealias Series = (name: String, colour: UInt32, points: [Float])
    let series: [Series], height: CGFloat, years: [Double], events: [Happening]
    let visit: ((Happening) -> Void)?
    @State private var hidden = Set<Int>()
    @State private var hover: CGFloat?
    @Environment(\.god) private var god
    init(_ s: [Series], height: CGFloat = 110, years: [Double] = [], events: [Happening] = [], visit: ((Happening) -> Void)? = nil) {
        (series, self.height, self.years, self.events, self.visit) = (s, height, years, events, visit)
    }
    static func labels(_ ends: [CGFloat], height: CGFloat) -> [CGFloat] {
        let order = ends.indices.sorted { ends[$0] < ends[$1] }
        var result = ends, lower: CGFloat = 14
        for i in order { result[i] = max(lower, ends[i]); lower = result[i] + 28 }
        var upper = height - 14
        for i in order.reversed() { result[i] = min(upper, result[i]); upper = result[i] - 28 }
        return result
    }
    var body: some View {
        let data = series.indices.filter { !series[$0].points.isEmpty }
        let top = max(1, data.compactMap { series[$0].points.max() }.max() ?? 1)
        let low = min(0, data.compactMap { series[$0].points.min() }.min() ?? 0)
        let h = max(height, CGFloat(data.count) * 28)
        GeometryReader { proxy in
            let labels = min(210, max(104, proxy.size.width * 0.37))
            let wide = max(1, proxy.size.width - labels - 46)
            let ends = data.map { y(series[$0].points.last!, h, low, top) }
            let lanes = Self.labels(ends, height: h)
            ZStack(alignment: .topLeading) {
                Canvas { c, _ in
                    for i in 0...2 {
                        let value = top - (top - low) * Float(i) / 2, level = y(value, h, low, top)
                        c.stroke(Path { p in p.move(to: CGPoint(x: 36, y: level)); p.addLine(to: CGPoint(x: 36 + wide, y: level)) }, with: .color(god.line), lineWidth: 1)
                        c.draw(Text(Self.short(value)).font(.small).foregroundStyle(god.soft), at: CGPoint(x: 32, y: level), anchor: .trailing)
                    }
                    for j in data.indices where !hidden.contains(data[j]) {
                        let line = series[data[j]], ink = Color(rgb: line.colour)
                        let points = line.points
                        var path = Path()
                        for i in points.indices {
                            let point = CGPoint(x: 36 + wide * x(i, count: points.count), y: y(points[i], h, low, top))
                            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                        c.stroke(path, with: .color(ink), style: .init(lineWidth: 2, lineJoin: .round))
                        c.fill(Path(CGRect(x: 34 + wide, y: ends[j] - 2, width: 4, height: 4)), with: .color(ink))
                        c.stroke(Path { p in
                            p.move(to: CGPoint(x: 36 + wide, y: ends[j])); p.addLine(to: CGPoint(x: 46 + wide, y: lanes[j]))
                        }, with: .color(ink), lineWidth: 1)
                    }
                    if let hover {
                        let marker = 36 + wide * hover
                        c.stroke(Path { p in p.move(to: CGPoint(x: marker, y: 0)); p.addLine(to: CGPoint(x: marker, y: h)) }, with: .color(god.soft), lineWidth: 1)
                    }
                }.frame(height: h).contentShape(.rect).onContinuousHover { phase in
                    if case let .active(p) = phase, p.x >= 36, p.x <= wide + 36 { hover = (p.x - 36) / wide }
                    else { hover = nil }
                }
                ForEach(data.indices, id: \.self) { j in
                    let i = data[j], line = series[i], shown = !hidden.contains(i)
                    let value = Self.short(atPointer(line.points))
                    Button {
                        if shown { hidden.insert(i) } else { hidden.remove(i) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(line.name).font(.small).strikethrough(!shown).multilineTextAlignment(.leading)
                                .lineLimit(2).minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                            Text(value).font(.small).monospacedDigit().fixedSize().foregroundStyle(god.soft)
                        }.foregroundStyle(shown ? god.ink : god.soft).frame(width: labels, height: 28).contentShape(.rect)
                    }.buttonStyle(.plain).disabled(visit != nil).offset(x: wide + 46, y: lanes[j] - 14)
                        .deskTip(line.name, value, action: visit == nil ? (shown ? "Hide this line." : "Show this line.") : "Choose lines below.")
                }
                if let first = years.first, let last = years.last, last > first {
                    axis(first, last, wide).offset(x: 36, y: h)
                }
            }
        }.frame(height: h + (years.count > 1 ? 32 : 0))
    }
    private func y(_ v: Float, _ h: CGFloat, _ low: Float, _ high: Float) -> CGFloat {
        10 + (h - 20) * CGFloat((high - v) / (high - low))
    }
    private func x(_ i: Int, count: Int) -> CGFloat {
        if let first = years.first, let last = years.last, last > first, years.count >= count {
            return CGFloat((years[years.count - count + i] - first) / (last - first))
        }
        return count == 1 ? 1 : CGFloat(i) / CGFloat(count - 1)
    }
    private func atPointer(_ points: [Float]) -> Float {
        guard let hover else { return points.last! }
        var lo = 0, hi = points.count - 1
        while lo < hi { let m = (lo + hi) / 2; if x(m, count: points.count) < hover { lo = m + 1 } else { hi = m } }
        if lo > 0, hover < (x(lo, count: points.count) + x(lo - 1, count: points.count)) / 2 { lo -= 1 }
        return points[lo]
    }
    private func axis(_ first: Double, _ last: Double, _ width: CGFloat) -> some View {
        let slots = max(1, Int(width / 28))
        let buckets = Dictionary(grouping: events.filter { $0.year >= first && $0.year <= last }) { event in
            min(slots - 1, Int((event.year - first) / (last - first) * Double(slots)))
        }
        return ZStack(alignment: .topLeading) {
            HStack { Text("Year \(Int(first))"); Spacer(); Text("Year \(Int(last))") }
                .font(.small).foregroundStyle(god.soft).monospacedDigit().frame(width: width).offset(y: 12)
            ForEach(buckets.keys.sorted(), id: \.self) { slot in
                let group = buckets[slot]!, event = group.last!
                let dot = Rectangle().fill(Color(rgb: event.colour)).frame(width: 4, height: 4).frame(width: 28, height: 28).contentShape(.rect)
                Group {
                    if group.count == 1 {
                        Button { visit?(event) } label: { dot }.buttonStyle(.plain)
                    } else {
                        Menu { ForEach(group.indices, id: \.self) { i in Button(group[i].text) { visit?(group[i]) } } } label: { dot }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    }
                }.offset(x: CGFloat(slot) * width / CGFloat(slots) + width / CGFloat(slots) / 2 - 14, y: -12)
                    .accessibilityLabel(event.text).deskTip("Year \(Int(event.year))", event.text)
            }
        }
    }
    static func short(_ v: Float) -> String { abs(v) >= 10_000 ? "\(Int(v / 1000))k" : abs(v) >= 10 || v == v.rounded() ? "\(Int(v.rounded()))" : v.formatted(.number.precision(.fractionLength(1))) }
}

/// Any `Page`: its tabs, its sections and whatever can be done with their lines, without knowing what it is about.
struct PageBody: View { let page: Page, tab: String, pick: (String) -> Void, open: (Subject) -> Void, use: (String, Value?) -> Void
    @State private var reading: Page.Cell?
    @State private var entry: Entry?
    @Environment(\.god) private var god
    static func shown(_ p: Page, _ tab: String) -> [Page.Section] { let t = p.tabs, now = t.contains(tab) ? tab : t.first ?? ""; return p.sections.filter { $0.tab == now } }
    var body: some View { let tabs = page.tabs
        VStack(alignment: .leading, spacing: 0) {
            if tabs.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(tabs, id: \.self) { t in
                                let selected = t == (tabs.contains(tab) ? tab : tabs[0])
                                Button(t.isEmpty ? "Overview" : t) { pick(t) }.buttonStyle(.desk(isOn: selected))
                                    .accessibilityAddTraits(selected ? .isSelected : []).id(t)
                            }
                        }.padding(.horizontal, 12)
                    }.frame(height: 28).onChange(of: tab, initial: true) { _, t in proxy.scrollTo(t, anchor: .center) }
                }.padding(.vertical, 8)
                Divider().overlay(god.line)
            }
            RoomScroll { LazyVStack(alignment: .leading, spacing: 14) { ForEach(Array(Self.shown(page, tab).enumerated()), id: \.offset) { _, s in section(s) } }.padding(12).frame(maxWidth: .infinity, alignment: .leading) }.id(tab)
            if let c = reading {
                HStack(spacing: 6) {
                    Text(c.name).fontWeight(.semibold).foregroundStyle(god.ink)
                    Text(c.line).foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    SignButton("xmark", "Close details") { reading = nil }
                }.font(.plain).padding(.horizontal, 12).padding(.vertical, 7).background(god.raised)
            }
        }
        .onChange(of: tab) { reading = nil; entry = nil }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "god-entry", let e = Lore.byKey[url.path] else { return .discarded }
            entry = e; return .handled
        })
        .popover(item: $entry) { e in
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text(e.name).font(.head); Spacer(); SignButton("xmark", "Close entry") { entry = nil } }
                ScrollView { Text(e.explanation).font(.plain).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 180)
            }.foregroundStyle(god.ink).padding(12).frame(width: 300).background(god.surface)
        }
    }
    @ViewBuilder private func section(_ s: Page.Section) -> some View { VStack(alignment: .leading, spacing: 6) { if !s.title.isEmpty { Text(s.title).font(.plain.weight(.semibold)).foregroundStyle(god.ink).accessibilityAddTraits(.isHeader) }
        ForEach(Array(s.blocks.enumerated()), id: \.offset) { _, b in switch b {
            case let .lines(l): EditorLines(lines: l, open: open, use: use)
            case let .board(cells, across, power): BoardView(cells: cells, across: across, power: power) { i, c in
                if let power { use(power, .cell(i, c.id)) }
                else if let e = PageWords.lookup(c.name) { entry = e }
                else { reading = c }
            }
            case let .graph(g): GraphView(g) } } } }
}
/// Keep the everyday sliders together. Extra bookkeeping belongs below the main controls.
private struct EditorLines: View {
    let lines: [Page.Line], open: (Subject) -> Void, use: (String, Value?) -> Void
    @State private var more = false
    private static let secondary: Set<String> = ["hand.be.money", "hand.be.loot", "hand.be.renown", "hand.be.kills", "hand.be.generation", "hand.be.food", "hand.be.egg", "hand.be.office", "hand.thing.awake", "hand.thing.favourite", "money", "egg", "look", "favourite"]
    private static let bodyKeys: Set<String> = ["hand.be.age", "hand.be.level", "hand.be.size", "age", "level", "size", "mood"]
    var body: some View {
        let grouped = lines.contains { Self.secondary.contains($0.power ?? "") }
        VStack(alignment: .leading, spacing: 5) {
            if grouped {
                rows(lines.filter { !Self.secondary.contains($0.power ?? "") && !Self.bodyKeys.contains($0.power ?? "") })
                let body = lines.filter { Self.bodyKeys.contains($0.power ?? "") }
                if !body.isEmpty { Text("Body").font(.plain.weight(.semibold)).padding(.top, 5); rows(body) }
                DisclosureGroup("More", isExpanded: $more) { rows(lines.filter { Self.secondary.contains($0.power ?? "") }) }.padding(.vertical, 5)
            } else { rows(lines) }
        }
    }
    private func rows(_ rows: [Page.Line]) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, x in LineView(line: x, open: open, use: use) }
    }
}
struct BoardView: View { let cells: [Page.Cell], across: Int; let power: String?; let pick: (Int, Page.Cell) -> Void; @Environment(\.god) private var god
    var body: some View { let isRoomy = across <= 5
        LazyVGrid(columns: .init(repeating: GridItem(.flexible(minimum: 28, maximum: isRoomy ? 120 : 64), spacing: 4), count: max(1, across)), alignment: .leading, spacing: 4) {
            ForEach(Array(cells.enumerated()), id: \.offset) { i, c in
                Button { pick(i, c) } label: { tile(c, isRoomy) }.buttonStyle(.plain).accessibilityLabel(c.name).deskTip(.board(c, power: power))
            }
        }.frame(maxWidth: CGFloat(across) * (isRoomy ? 124 : 68), alignment: .leading)
    }
    private func tile(_ c: Page.Cell, _ isRoomy: Bool) -> some View { VStack(spacing: 3) { if c.icon.isEmpty { if !isRoomy { Monogram(name: c.name, size: 26) } } else { PixelIcon(rows: c.icon, size: 26) }; if isRoomy { Text(c.name).font(.small).foregroundStyle(god.ink).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.9) } }
            .padding(4).frame(maxWidth: .infinity, minHeight: isRoomy ? 52 : 40).background(Color(rgb: c.colour).opacity(c.glow < 0 ? 0.08 : 0.26), in: .rect(cornerRadius: 5))
            .overlay { if c.edges.isEmpty { RoundedRectangle(cornerRadius: 5).strokeBorder(c.glow > 0 ? god.brass : Color(rgb: c.colour).opacity(0.7), lineWidth: c.glow > 0 ? 2 : 1) } else { edges(c) } }
            .overlay(alignment: .topTrailing) { if c.glow != 0 { Image(systemName: c.glow > 0 ? "sparkle" : "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(c.glow > 0 ? god.brass : Color(rgb: 0xD1493F)).padding(3) } }.contentShape(.rect) }
    private func edges(_ c: Page.Cell) -> some View { Canvas { g, s in let r = CGRect(origin: .zero, size: s), t: CGFloat = 4; for (i, e) in c.edges.prefix(4).enumerated() where e != 0 { let m = i % 2 == 0 ? s.width * 0.3 : s.height * 0.3; let q = [CGRect(x: m, y: 0, width: r.width - 2 * m, height: t), CGRect(x: r.width - t, y: m, width: t, height: r.height - 2 * m), CGRect(x: m, y: r.height - t, width: r.width - 2 * m, height: t), CGRect(x: 0, y: m, width: t, height: r.height - 2 * m)][i]; g.fill(Path(roundedRect: q, cornerRadius: 1), with: .color(Color(rgb: e))) }
            if c.glow > 0 { g.stroke(Path(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 5), with: .color(god.brass), lineWidth: 1.5) } }.allowsHitTesting(false) }
}
/// Twenty-four cloths, and the one it has now.
struct SwatchRow: View { let now: UInt32, pick: (UInt32) -> Void; @Environment(\.god) private var god
    static let all: [UInt32] = [0xD1493F, 0xE88A3A, 0xF3CF55, 0x9BD45A, 0x4E9A45, 0x2C6140, 0x5FC9D6, 0x3E7BD1, 0x263F80, 0xA35BC9, 0x5D3387, 0xE889B5, 0x8A2A2C, 0x9A6A43, 0x5F4030, 0xE8C79A, 0xF4F1E6, 0x8A8F98, 0x4F5561, 0x1B1F2A]
    var body: some View { Flow(gap: 4) { ForEach(Self.all.contains(now) ? Self.all : [now] + Self.all, id: \.self) { c in Button { pick(c) } label: { RoundedRectangle(cornerRadius: 4).fill(Color(rgb: c)).frame(width: 24, height: 24).overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(god.line) }.overlay { if c == now { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle((c >> 16 & 255) * 3 + (c >> 8 & 255) * 6 + (c & 255) > 1500 ? .black : .white) } }.padding(2).contentShape(.rect) }.buttonStyle(.plain).deskTip("Colour", action: "Click to apply.").accessibilityLabel("Colour \(String(c, radix: 16))").accessibilityAddTraits(c == now ? .isSelected : []) } } } }
struct LineView: View { let line: Page.Line, open: (Subject) -> Void, use: (String, Value?) -> Void; @Environment(\.god) private var god
    private func send(_ v: Value?) { if let p = line.power { use(p, v) } }
    var body: some View { VStack(alignment: .leading, spacing: 3) {
        control.disabled(line.why != nil)
        if case .choice = line.control, let s = line.link {
            Button { open(s) } label: { Label("View \(line.value)", systemImage: "arrow.up.right").font(.small).foregroundStyle(god.brass).lineLimit(1) }.buttonStyle(.plain)
        }
        if case .number = line.control { if let s = line.link { Button { open(s) } label: { Label(line.value.isEmpty ? "View" : line.value, systemImage: "arrow.up.right").font(.small).foregroundStyle(god.brass) }.buttonStyle(.plain) } else if !line.value.isEmpty { Text(line.value).font(.small).foregroundStyle(god.soft) } }
        if let bar = line.bar { BarView(value: bar, colour: line.colour ?? 0x9BD45A) }
        if let why = line.why { Text(why).font(.small).foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true) }
    }.accessibilityElement(children: .contain).deskTip(.line(line)).deskID("line." + line.label) }
    @ViewBuilder private var control: some View { switch line.control {
        case nil: if let s = line.link { Button { open(s) } label: { words(isLink: true) }.buttonStyle(.plain) } else { words(isLink: false) }
        case .button: HStack(spacing: 8) { if let s = line.link { Button { open(s) } label: { words(isLink: true) }.buttonStyle(.plain); Button("Do it") { send(nil) }.buttonStyle(.desk) } else { Button(line.label) { send(nil) }.buttonStyle(.desk); if !line.value.isEmpty { Text(line.value).font(.small).foregroundStyle(god.soft).fixedSize(horizontal: false, vertical: true) } } }
        case let .toggle(isOn): Toggle(isOn: Binding { isOn } set: { send(.switched($0)) }) { HStack(spacing: 6) { swatch; Text(line.label).foregroundStyle(god.ink); Spacer(minLength: 8); Text(line.value).foregroundStyle(god.soft) }.font(.plain) }.toggleStyle(.switch).controlSize(.small).tint(god.brass).frame(minHeight: 28)
        case let .text(t): VStack(alignment: .leading, spacing: 3) { Text(line.label).font(.small).foregroundStyle(god.soft); EntryField(line.label, t, limit: line.label == "Name" ? 30 : 512) { send(.text($0)) } }
        case let .number(n, r):
            let months = line.power?.hasPrefix("hand.be.statusleft.") == true
            let automatic = line.power == "look" || line.power == "age"
            let fractional = line.power?.hasPrefix("hand.cloud.") == true && line.power != "hand.cloud.left" || r.upperBound - r.lowerBound <= 5
            SlideRow(line.label, n, r, shows: { value in
                if automatic && value.rounded() < 0 { return "Random" }
                if months {
                    let count = Int(value.rounded())
                    return count == 0 ? "Until cured" : count == 1 ? "1 month" : "\(count) months"
                }
                return fractional ? value.formatted(.number.precision(.fractionLength(0...2))) : String(Int(value.rounded()))
            }) { send(.number(fractional ? $0 : $0.rounded())) }
        case let .colour(c): VStack(alignment: .leading, spacing: 4) { Text(line.label).font(.small).foregroundStyle(god.soft); SwatchRow(now: c) { send(.colour($0)) } }
        case let .choice(all, now, many): if many || all.count <= 4 && all.allSatisfy({ $0.name.count < 14 }) {
            VStack(alignment: .leading, spacing: 4) {
                Text(line.label).font(.small).foregroundStyle(god.soft)
                Flow(gap: 4) {
                    ForEach(all, id: \.id) { o in
                        let isOn = now.contains(o.id)
                        Button(o.name) { send(many ? .list(isOn ? now.filter { $0 != o.id } : now + [o.id]) : .text(o.id)) }
                            .buttonStyle(.desk(isOn: isOn)).accessibilityAddTraits(isOn ? .isSelected : [])
                            .deskTip(o.name, line.label, action: many && isOn ? "Remove this choice." : "Select this choice.")
                    }
                }
            }
        }
            else { HStack { Text(line.label).font(.plain).foregroundStyle(god.soft); Spacer(minLength: 8); ChoiceMenu(name: line.label, all: all, now: now.first) { send(.text($0)) } } } } }
    @ViewBuilder private var swatch: some View { if let c = line.colour, line.bar == nil { RoundedRectangle(cornerRadius: 2).fill(Color(rgb: c)).frame(width: 9, height: 9) } }
    private func words(isLink: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            swatch
            PageWords.linked(line.label, enabled: !isLink).foregroundStyle(line.value.isEmpty ? god.ink : god.soft)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(line.value.isEmpty ? 1 : 0)
            if !line.value.isEmpty {
                Spacer(minLength: 8)
                PageWords.linked(line.value, enabled: !isLink).monospacedDigit().foregroundStyle(god.ink)
                    .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
            }
            if isLink {
                if line.value.isEmpty { Spacer(minLength: 4) }
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(god.brass)
            }
        }.font(.plain).frame(minHeight: isLink ? 24 : 18).contentShape(.rect)
    }
}
struct BarView: View { let value: Float, colour: UInt32; @Environment(\.god) private var god
    var body: some View { GeometryReader { g in ZStack(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(god.raised); RoundedRectangle(cornerRadius: 2).fill(Color(rgb: colour)).frame(width: g.size.width * CGFloat(min(1, max(0, value)))) } }.frame(height: 5).accessibilityElement().accessibilityValue("\(Int(min(1, max(0, value)) * 100)) percent") } }
struct ChoiceMenu: View { let name: String, all: [(id: String, name: String)], now: String?, pick: (String) -> Void; @Environment(\.god) private var god
    var body: some View { Menu { ForEach(all, id: \.id) { o in Button { pick(o.id) } label: { if o.id == now { Label(o.name, systemImage: "checkmark") } else { Text(o.name) } } } } label: { HStack(spacing: 6) { Text(all.first { $0.id == now }?.name ?? "Choose"); Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)) }.font(.plain).foregroundStyle(god.ink).padding(.horizontal, 10).frame(minHeight: 28).background(god.raised.opacity(0.7), in: .rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(god.line)) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).lineLimit(1).accessibilityLabel(name) } }
