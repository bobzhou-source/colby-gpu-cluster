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
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    public init(_ s: GodSession, theme: GodTheme) { (session, self.theme) = (s, theme) }
    public var body: some View { GeometryReader { g in let isLarge = g.size.width >= 760
            let _ = session.deskPass?("desk")
            ZStack(alignment: .topLeading) {
                if session.isHidden {
                    if session.showReturn { SignButton("rectangle.bottomthird.inset.filled", "Show the desk (H)") { session.isHidden = false }.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing) }
                }
                else { desk(g.size).environment(\.wideDesk, isLarge) }
            }
        }.tipLayer(session)
            .disabled(session.confirmation != nil).accessibilityHidden(session.confirmation != nil)
            .overlay {
                if let request = session.confirmation { ConfirmationPlate(session: session, request: request) }
            }
            .environment(\.god, theme).font(.plain).monospacedDigit().foregroundStyle(theme.ink).tint(theme.brass)
            .overlayPreferenceValue(PanelFrames.self) { panels in
                GeometryReader { proxy in
                    Color.clear.onChange(of: panels.map { proxy[$0].insetBy(dx: -4, dy: -4) }, initial: true) { _, rects in
                        session.panelRects = rects
                    }
                }.allowsHitTesting(false)
            }
            .task(id: ObjectIdentifier(session)) {
                guard session.deskPass == nil else { return }
                while !Task.isCancelled { session.tick(); try? await Task.sleep(for: .milliseconds(50)) }
            } }
    private func desk(_ size: CGSize) -> some View {
        let room = session.browsing ? nil : session.room
        let wide = size.width >= 700
        let tray = min(664, size.width - (wide ? 16 : 4))
        return ZStack(alignment: .topLeading) {
            if session.view.driven.isEmpty && !session.hasWheel {
                HStack(alignment: .top, spacing: 4) {
                    ClockPlate(session: session, wide: wide).plate(theme).reservesMapSpace()
                    Spacer(minLength: 0)
                    ToolPlate(session: session).plate(theme).reservesMapSpace()
                }.padding(8)
                if wide {
                    ZoomPlate(session: session).plate(theme).reservesMapSpace()
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 56).padding(.trailing, 8)
                }
                ZStack(alignment: .topTrailing) {
                    if session.showsMap && room == nil && !session.browsing {
                        MapPlate(session: session, width: min(640, size.width - (wide ? 64 : 16)), compact: !wide).reservesMapSpace()
                            .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 56).padding(.trailing, wide ? 56 : 8)
                            .transition(reveal)
                    }
                }.slidesIn(when: session.showsMap)
                ZStack(alignment: .topLeading) {
                    if let room {
                        if room == .page { SubjectCard(session: session, size: size).id(session.subject).transition(reveal) }
                        else {
                            window(room).frame(width: wide ? 600 : size.width - 16).plate(theme).reservesMapSpace()
                                .frame(maxHeight: wide ? size.height - 146 : size.height - 134, alignment: .top)
                                .frame(maxWidth: .infinity, alignment: .top)
                                .padding(.top, wide ? 56 : 52).transition(reveal)
                        }
                    }
                }.slidesIn(when: room != nil)
                Group {
                    if let request = session.prayer {
                        PrayerLine(session: session, request: request, onDesk: true, compact: !wide)
                            .id(request.id).padding(8).frame(width: wide ? 520 : min(414, size.width - 112))
                            .plate(theme, corners: false).reservesMapSpace().deskID("Prayer")
                            .frame(maxWidth: .infinity).padding(.top, session.showsMap ? 140 : 56)
                            .transition(reducedMotion ? .identity : .opacity.combined(with: .offset(y: -4)))
                    } else if let h = session.headline {
                        NewsPlate(session: session, event: h).plate(theme, corners: false).reservesMapSpace()
                            .frame(maxWidth: .infinity).padding(.top, session.showsMap ? 140 : 56)
                            .transition(reducedMotion ? .identity : .opacity.combined(with: .offset(y: -4)))
                    }
                }.animation(reducedMotion ? nil : .easeOut(duration: 0.16), value: session.headline?.text)
                    .animation(reducedMotion ? nil : .easeOut(duration: 0.16), value: session.prayer?.id)
                if !session.isSaving, let retry = session.retrySave, session.room != .shelf {
                    HStack { Text(session.note ?? "Not saved.").foregroundStyle(theme.bad); Button("Try again", action: retry).buttonStyle(.desk) }
                        .padding(8).frame(maxWidth: min(420, size.width - 16)).plate(theme, corners: false).reservesMapSpace()
                        .frame(maxWidth: .infinity).padding(.top, 56)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).overlay(alignment: .bottom) {
            if !session.hasWheel {
                Group {
                    if !session.view.driven.isEmpty { DrivePlate(session: session, wide: wide).padding(6).frame(width: tray) }
                    else { PowerDesk(session: session, width: tray, isLarge: wide, over: $over) }
                }.plate(theme).reservesMapSpace().padding(.bottom, wide ? 6 : 2)
            }
        }.overlay(alignment: .topLeading) {
            FirstHints(session: session)
        }.overlay(alignment: .bottom) {
            if let family = session.choosing {
                let keep: CGFloat = wide ? 86 : 82
                let dragging = session.draggedPower != nil
                VStack(spacing: 0) {
                    if dragging { QuickTools(session: session, over: $over).background(theme.surface) }
                    FamilyPicker(session: session, family: family, available: CGSize(width: size.width, height: size.height - keep - 56 - (dragging ? 34 : 0)))
                }.reservesMapSpace().padding(.bottom, keep).id(family.id)
                    .transition(reducedMotion ? .identity : .opacity.combined(with: .offset(y: 4)))
            }
        }.slidesIn(when: session.choosing != nil)
    }
    private var reveal: AnyTransition { reducedMotion ? .identity : .opacity.combined(with: .offset(y: -4)) }
    private func window(_ r: GodSession.Room) -> some View { VStack(spacing: 0) {
        if r == .basket {
            HStack(spacing: 8) {
                if let p = session.power { PowerPicture(p, size: 28) }
                PixelTitle(session.power?.name ?? "Set up").foregroundStyle(theme.ink)
                Spacer(minLength: 0)
                Button("Paint with it") { session.shut() }.buttonStyle(.desk).fixedSize()
                SignButton("xmark", "Close", hint: "Esc") { session.close() }
            }.padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6).background(theme.raised.opacity(0.5))
        }
        Group {
            switch r {
            case .basket: BasketRoom(session: session)
            default: BookView(session: session)
            }
        }.frame(maxWidth: .infinity)
    } }
}

/// Only book and setup actions ask a question. Destructive powers still use the hold gesture.
enum DeskConfirmation {
    case delete(KeptWorld), leave, rules, removeSetup(String), clearBasket(resetName: () -> Void)
    var copy: (title: String, detail: String, action: String) {
        switch self {
        case .delete(let world): ("Delete this world?", "\(world.name) · Year \(Int(world.year))\nThis saved world cannot be brought back.", "Delete world")
        case .leave: ("Leave without saving?", "You will lose all changes since the last successful save.", "Leave without saving")
        case .rules: ("Reset the rules?", "All rules return to their defaults, even those hidden by the filter. Advanced rules stay as they are.", "Reset rules")
        case .removeSetup: ("Remove this setup?", "This removes it from your saved setups.", "Remove setup")
        case .clearBasket: ("Clear these choices?", "Saved setups stay as they are.", "Clear setup")
        }
    }
}

extension GodSession {
    func confirm() {
        guard let request = confirmation else { return }
        confirmation = nil
        switch request {
        case .delete(let world): delete(world)
        case .leave: leaveAnyway()
        case .rules: LawsRoom.resetRules(self)
        case .removeSetup(let power): use(power)
        case .clearBasket(let resetName): emptyBasket(); resetName()
        }
    }
}

private struct ConfirmationPlate: View {
    let session: GodSession, request: DeskConfirmation
    @Environment(\.god) private var god
    var body: some View {
        let copy = request.copy
        ZStack {
            Color.black.opacity(0.48).contentShape(.rect).onTapGesture { session.confirmation = nil }
            VStack(alignment: .leading, spacing: 12) {
                PixelTitle(copy.title).accessibilityAddTraits(.isHeader)
                Text(copy.detail).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Cancel") { session.confirmation = nil }.buttonStyle(.desk()).keyboardShortcut(.cancelAction).deskID("Cancel")
                    Button(copy.action, role: .destructive) { session.confirm() }.buttonStyle(.desk(isBad: true)).deskID(copy.action)
                }
            }.padding(14).frame(width: 336).plate(god).contentShape(.rect)
        }
    }
}

struct ClockPlate: View {
    let session: GodSession, wide: Bool
    @Environment(\.god) private var god
    static func time(_ h: Double) -> String { let m = Int(h * 60) % 1440; return String(format: "%02d:%02d", m / 60, m / 10 % 6 * 10) }
    static func date(_ v: Desk.View, compact: Bool) -> String {
        let index = Int((v.year * 12 + 1e-9).rounded(.down)) % 12
        let name = compact ? String(Month.common[index].prefix(3)) : Month.names[index]
        guard v.laws["sky.seasons"] != false else { return name }
        return name + (compact ? " " : " · ") + Season.at(year: v.year).title
    }
    var body: some View {
        let _ = session.deskPass?("clock")
        let v = session.view, paused = session.speed == 0
        let i = session.speedIndex, speeds = GodSession.speeds
        HStack(spacing: 4) {
            SignButton(paused ? "play.fill" : "pause.fill", paused ? "Play (Space)" : "Pause (Space)", isOn: paused) { session.pause() }
            Menu {
                ForEach(speeds, id: \.self) { speed in
                    Button { session.setSpeed(speed) } label: {
                        let title = speed == 0.5 ? "½×" : "\(Int(speed))×"
                        if session.speed == speed { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
            } label: {
                Text(speeds[i] == 0.5 ? "½×" : "\(Int(speeds[i]))×").frame(width: 40)
            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(PixelButton(inset: 0)).deskTip("Speed", "Choose a speed. Comma slows time, period speeds it up.")
            let year = "Year \(Int(v.year))", date = Self.date(v, compact: false)
            let status = session.isSaving ? "Saving" : paused ? "Paused" : Self.time(v.hour)
            Button { session.toggle(.ages) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(wide || (!session.isSaving && !paused) ? year : status).fontWeight(.semibold)
                        if wide {
                            ZStack { Text("Paused").hidden(); Text("Saving").hidden(); Text(status) }
                            Text("Age of \(v.age.title)").foregroundStyle(god.soft)
                        }
                    }.font(.small)
                    ZStack(alignment: .leading) {
                        if wide { Text("Filter Change · Summer").hidden() }
                        Text(wide ? date : Self.date(v, compact: true)).deskID("Calendar")
                    }.font(wide ? .small : .buttonName).foregroundStyle(god.soft)
                }.frame(width: wide ? nil : 64, alignment: .leading).lineLimit(1).minimumScaleFactor(0.85)
            }.buttonStyle(.plain).accessibilityLabel("\(year), \(date), \(status), Age of \(v.age.title)")
                .accessibilityHint("Choose or pause an age")
                .deskTip(v.age.title, year + " · " + date, action: v.age.line + " Click to choose or pause an age.")
        }.padding(6).frame(height: 40)
    }
}
struct ToolPlate: View {
    let session: GodSession
    var body: some View {
        HStack(spacing: 4) {
            let _ = session.deskPass?("tools")
            let redo = session.view.redoName, undo = session.view.undoName
            Button { if session.view.canUndo { session.desk.undo() } else { session.desk.redo() } } label: {
                Text(!session.view.canUndo && redo != nil ? "Redo" : "Undo").frame(width: 52)
            }.buttonStyle(PixelButton(inset: 0)).disabled(!session.view.canUndo && redo == nil).deskID("Undo (U)")
                .deskTip(undo.map { "Undo \($0) (U)" } ?? "Undo (U)", redo.map { "Shift-U to redo \($0)." } ?? (session.view.canUndo ? "Take back the last stroke." : "Nothing to undo yet."))
                .contextMenu { Button("Redo " + (redo ?? "")) { session.desk.redo() }.disabled(redo == nil) }
            Button { session.toggleMap() } label: { Text("Map").frame(width: 48) }
                .buttonStyle(PixelButton(isOn: session.showsMap && session.room == nil && !session.browsing, inset: 0))
                .deskID("Map").deskTip("Map (M)", "Colour this world and choose its signs.")
            Button { if session.book == nil { session.openBook() } else { session.close() } } label: { Text("World").frame(width: 58) }
                .buttonStyle(PixelButton(isOn: session.book != nil, inset: 0)).deskID("World").deskTip("World", "Story, people, rules and saved worlds.")
            Button { session.leave() } label: { Text("‹  Live city").frame(width: 100) }
                .buttonStyle(PixelButton(inset: 0)).deskID("Live city").disabled(session.isSaving)
                .deskTip("Live city", session.isSaving ? "Wait for this world to finish saving." : "Save and return to the live city.")
        }.padding(6).frame(width: 286, height: 40)
    }
}
private struct PanelMotion: ViewModifier {
    let open: Bool
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    func body(content: Content) -> some View {
        content.animation(reducedMotion ? nil : .easeOut(duration: open ? 0.12 : 0.08), value: open)
    }
}
private extension View {
    func slidesIn(when open: Bool) -> some View { modifier(PanelMotion(open: open)) }
}
struct ZoomPlate: View {
    let session: GodSession
    var body: some View {
        VStack(spacing: 4) {
            SignButton("plus", "Zoom in (+)") { session.host.zoom(1.25) }
            SignButton("minus", "Zoom out (−)") { session.host.zoom(0.8) }
            Button { session.fit() } label: { Text("Fit").font(.small).frame(width: 28) }.buttonStyle(PixelButton(inset: 0)).deskTip("Fit", "Bring the whole world into view.")
        }.padding(6)
    }
}
struct MapPlate: View { let session: GodSession, width: CGFloat, compact: Bool; @Environment(\.god) private var god
    static let marks: [(Mark.Kind, String)] = [(.name, "Names"), (.king, "Kings"), (.leader, "Leaders"), (.army, "Armies"), (.battle, "Battles"), (.boat, "Boats"), (.plot, "Plots"), (.favourite, "Favourites"), (.mood, "Moods"), (.task, "What they do"), (.speech, "Talk"), (.coin, "Trade"), (.arrow, "Where they go"), (.species, "Species"), (.status, "Conditions"), (.capture, "Captures"), (.love, "Love"), (.family, "Families"), (.fight, "Fights")]
    static let groups: [(title: String, layers: [Layer])] = [
        ("Land", [.biomes, .warmth, .sickness]),
        ("People", [.crowds, .families, .cultures, .religions, .languages]),
        ("Kingdoms", [.kingdoms, .villages, .alliances, .clans]),
        ("Conflict", [.armies, .wars, .plots]),
        ("Mine", [.favourites, .beings, .makes])
    ]
    private var signs: Bool { session.mapSigns }
    var body: some View {
        let _ = session.deskPass?("map")
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 4) {
                ForEach(Self.groups.indices, id: \.self) { i in
                    let g = Self.groups[i]
                    group(g.title, !signs && g.layers.contains(session.layer)) {
                        if !signs && g.layers.contains(session.layer) { session.show(.none) }
                        else { session.show(session.lastLayers[i] ?? g.layers[0]) }
                        session.mapSigns = false
                    }.deskTip(g.title, g.layers.map(\.rawValue).joined(separator: " · "), action: "Click again to turn off.")
                }
                group("Signs", signs) { session.mapSigns.toggle() }.deskTip("Signs", "Choose the names and signs that float above the world.")
                if compact { Button("Fit") { session.fit() }.buttonStyle(PixelButton(height: 24, inset: 6)).deskID("Fit") }
            }.padding(.horizontal, 8).frame(height: 36).plate(god)
            if signs {
                Flow(gap: 4) {
                    ForEach(Self.marks, id: \.0) { k, title in
                        let on = session.marksShown.contains(k)
                        option(title, on, check: true) { session.setMark(k, !on) }
                    }
                    if let p = session.power(named: "tales.unknown") { option(p.name, session.isOn(p), check: true) { session.take(p) } }
                }.padding(8).frame(width: width).plate(god, corners: false)
            } else if let i = session.mapGroup {
                HStack(spacing: 4) {
                    ForEach(Self.groups[i].layers, id: \.self) { layer in
                        option(layer.rawValue, session.layer == layer) { session.show(layer == session.layer ? .none : layer) }
                    }
                    if let scale = Self.scales[session.layer] {
                        let dense = compact && session.layer == .crowds
                        ForEach(scale, id: \.0) { word, colour in
                            HStack(spacing: 3) {
                                Rectangle().fill(colour == 0 ? .clear : Color(rgb: colour)).frame(width: 12, height: 12)
                                    .overlay(Rectangle().strokeBorder(god.soft, lineWidth: 1))
                                if !dense || word != "Some" { Text(dense && word == "Crowded" ? "Many" : word).font(.buttonName) }
                            }.fixedSize().accessibilityLabel(word)
                        }
                    }
                }.padding(.horizontal, 8).frame(height: 36).plate(god, corners: false)
                if session.layer == .kingdoms && !session.view.hasKingdoms {
                    Text("No kingdoms yet. They form when a village crowns someone.")
                        .font(.small).foregroundStyle(god.ink).padding(.horizontal, 10).padding(.vertical, 6).plate(god, corners: false)
                }
            }
        }.frame(maxWidth: width, alignment: .trailing).fixedSize(horizontal: !compact, vertical: true)
    }
    static let scales: [Layer: [(String, UInt32)]] = [
        .warmth: [("Cold", 0x2030C4), ("Mild", 0), ("Hot", 0xC43020)],
        .crowds: [("Few", 0x503C40), ("Some", 0xA76E40), ("Crowded", 0xFFA040)],
        .sickness: [("Clear", 0), ("Tainted", 0x4E9A45), ("Sick", 0xD1493F)]
    ]
    private func group(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(compact ? .small : .plain) }
            .buttonStyle(PixelButton(isOn: on, height: 24, inset: compact ? 6 : 10)).deskID("map.group.\(title)")
    }
    private func option(_ title: String, _ on: Bool, check: Bool = false, _ deed: @escaping () -> Void) -> some View {
        Button(action: deed) {
            HStack(spacing: 3) {
                if check { Image(systemName: on ? "checkmark.square.fill" : "square") }
                Text(title).font(compact ? .buttonName : .plain).fixedSize()
            }
        }.buttonStyle(PixelButton(isOn: !check && on, height: 24, inset: compact ? 4 : 10)).deskID("map.\(title)")
            .deskTip(title, check ? (on ? "Hide these signs." : "Show these signs.") : "Colour the land by this layer.")
    }
}
struct DrivePlate: View {
    let session: GodSession
    @Environment(\.god) private var god
    let wide: Bool
    private static let moves: [(String, String, String, Drive.Deed)] = [
        ("Strike", "Click", "hand.fight", .strike), ("Shoot", "V", "gifts.arm", .shoot), ("Jump", "Space", "land.gliderUp", .jump),
        ("Dash", "F", "gifts.coffee", .dash), ("Back", "C", "hand.flick", .back), ("Talk", "T", "hand.befriend", .talk),
        ("Take", "E", "hand.magnet", .take), ("Shout", "Q", "gifts.fear", .shout), ("Spell", "R", "gifts.sparks", .spell)
    ]
    var body: some View {
        if let id = session.view.driven.first {
            let face = session.desk.aim.face(id)
            let page = session.view.page.flatMap { $0.subject == .being(id) ? $0 : nil }
            let health = face?.health ?? page?.summary.meters.first?.bar
            let extra = session.view.driven.count - 1
            let name = (face?.name ?? page?.title ?? "Leading") + (extra == 0 ? "" : " + \(extra)")
            HStack(spacing: 4) {
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        if let kind = face?.kind ?? page?.portrait {
                            FigureView(kind: kind, look: face?.look ?? page?.look ?? 0, size: wide ? 40 : 32)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(wide ? name : String(name.prefix { $0 != " " })).font(.small.weight(.semibold)).lineLimit(1)
                                .deskTip(name, "Move with W, A, S, D or the arrow keys.")
                            if let health {
                                Meter(health, colour: health < 0.3 ? god.bad : god.good)
                                    .deskTip("Health", "\(Int(health * 100)) of 100")
                            }
                        }
                    }
                    Button("Leave  Esc") { session.act(.leave) }.buttonStyle(PixelButton(inset: 4, isWide: true))
                }.frame(width: wide ? 146 : 96)
                HStack(spacing: 2) {
                    ForEach(Self.moves, id: \.0) { name, key, art, deed in
                        Button { session.act(deed) } label: {
                            VStack(spacing: 0) {
                                if let rows = PowerArt.art[art] { PixelIcon(rows: rows, size: 32) }
                                Text(name).font(.buttonName)
                                Text(key).font(.buttonName).foregroundStyle(god.soft)
                            }.frame(maxWidth: .infinity)
                        }.buttonStyle(PixelButton(height: 64, inset: 0)).accessibilityLabel("\(name), \(key)")
                    }
                }
            }
        }
    }
}

/// The tray stays put when the drawer folds into a hand.
struct PowerDesk: View {
    @Bindable var session: GodSession
    let width: CGFloat, isLarge: Bool
    @Environment(\.god) private var god
    @Binding var over: Power?
    private var feedback: String? {
        if session.grip != nil { return "Let go to drop" }
        if session.saidAt.timeIntervalSinceNow > -4, let s = session.said { return s }
        if session.tool == .loop { return "Draw a line around those you mean." }
        if session.first != nil { return "Now the second one." }
        return nil
    }
    var body: some View {
        let _ = session.deskPass?("tray")
        VStack(spacing: 0) {
            Group {
                if session.room == nil && session.choosing == nil {
                    if !session.browsing && (session.power != nil || feedback != nil) {
                    HStack(spacing: 6) {
                        if let p = session.power { hand(p) }
                        else if let text = feedback { Text(text).lineLimit(1) }
                    }.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).padding(.top, 4)
                    .padding(.horizontal, 10)
                    }
                }
                if session.choosing == nil, session.isSearching { search }
                else if session.choosing == nil, let t = session.tab {
                    powerGrid(session.strip(t).map(session.variant), group: nil) { session.search() }.id(t)
                }
            }
            if session.room == nil, session.choosing == nil, !session.isSearching {
                if session.tab == .chosen {
                    HStack(spacing: 8) {
                        Button(session.tool == .loop ? "Stop choosing" : "Choose many") { session.pick(.loop) }
                            .buttonStyle(.desk(isOn: session.tool == .loop)).deskTip("Choose many (B)", "Draw around the people you want.")
                        Text("Draw around the people you want.").font(.small).foregroundStyle(god.soft)
                    }.padding(.top, 6)
                }
                if !session.slots.isEmpty || session.draggedPower != nil {
                    QuickTools(session: session, over: $over).padding(.top, 4)
                }
            }
            HStack(spacing: 0) {
                ForEach(session.tabs, id: \.self) { t in
                    tab(t.trayName, Art.tab(t), isOn: session.tab == t && !session.isSearching && session.choosing == nil) { session.browse(t) }
                }
                tab("Search", Art.search, isOn: session.isSearching && session.choosing == nil) {
                    if session.isSearching { session.isSearching = false } else { session.search() }
                }
            }.padding(.horizontal, isLarge ? 8 : 4).padding(.vertical, 6)
        }.frame(width: width).slidesIn(when: session.browsing)
    }
    private func tab(_ n: String, _ art: [String], isOn: Bool, _ deed: @escaping () -> Void) -> some View {
        Button(action: deed) {
            VStack(spacing: 0) {
                PixelIcon(rows: art, size: 48)
                Text(n).font(.buttonName).lineLimit(1)
            }.frame(maxWidth: .infinity, minHeight: 64)
                .foregroundStyle(isOn ? god.onInk : god.ink).background(isOn ? god.brass : .clear).contentShape(.rect)
        }.buttonStyle(.plain).deskID("tab.\(n)").deskTip(n, n == "Search" ? "Find any power by name or effect. Press /." : isOn ? "Click to put this row away." : "Click to see these powers.").accessibilityAddTraits(isOn ? .isSelected : [])
    }
    private var search: some View {
        let hits = session.hits, matches = session.matching(hits)
        let starting = !session.catalogue && session.query.trimmingCharacters(in: .whitespaces).isEmpty
        let names = starting ? [] : Set(hits.lazy.map { session.destination($0) }).sorted()
        return VStack(spacing: 0) {
            if session.choosing == nil {
                HStack(spacing: 6) {
                SearchField(hint: "Find anything", text: $session.query, takesKeys: true)
                    .frame(width: isLarge ? 220 : 145)
                    .onSubmit { session.chooseResult() }
                    .onExitCommand { _ = session.back() }
                    .onKeyPress(keys: [.leftArrow, .upArrow, .rightArrow, .downArrow]) { key in
                        guard key.modifiers.contains(.control) else { return .ignored }
                        _ = session.key(Key(key.key == .leftArrow || key.key == .upArrow ? .left : .right, control: true))
                        return .handled
                    }
                if starting {
                    Button("All powers", action: session.showCatalogue).buttonStyle(.desk)
                } else if names.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            ForEach(["All"] + names, id: \.self) { n in
                                let on = n == (session.searchTab ?? "All")
                                Button(n) { session.searchTab = on || n == "All" ? nil : n }
                                    .buttonStyle(.desk(isOn: on)).fixedSize().deskID("filter.\(n)")
                            }
                        }.fixedSize()
                        ChoiceMenu(name: "Filter powers", all: (["All"] + names).map { ($0, $0 == "All" ? "All tools" : $0) }, now: session.searchTab ?? "All") { session.searchTab = $0 == "All" ? nil : $0 }
                    }
                }
                if matches.count > GodSession.stripLimit {
                    SearchFamilies(session: session, matches: matches)
                }
                }.padding(.horizontal, 10).padding(.top, 8)
                    .onChange(of: names) { _, tabs in if let t = session.searchTab, tabs.count < 2 || !tabs.contains(t) { session.searchTab = nil } }
            }
            if !session.places.isEmpty && session.searchTab == nil {
                WorldMatches(session: session, power: matches.first).padding(.horizontal, 8)
            }
            if !matches.isEmpty || session.places.isEmpty || session.searchTab != nil {
                powerGrid(session.suggestions(matches), group: session.searchTab, reset: session.showCatalogue)
                    .id([session.query, session.searchTab ?? ""])
            }
        }
    }
    private func powerGrid(_ powers: [Power], group: String?, reset: @escaping () -> Void) -> some View {
        let height: CGFloat = !isLarge && session.isSearching && !session.places.isEmpty ? 58 : 64
        return Group {
            if powers.isEmpty {
                NoMatches(kind: "powers", filter: group,
                          query: session.isSearching ? session.query : "", reset: reset)
            } else {
                PowerGrid(session: session, items: powers, height: height, columns: isLarge ? (powers.count > 14 ? 8 : 7) : 6, over: $over).padding(.top, 6)
            }
        }.padding(.horizontal, 8)
        .onDisappear { over = nil }
    }
    @ViewBuilder private func hand(_ p: Power) -> some View {
        if let f = session.family(of: p), !f.single {
            Text(f.name).fontWeight(.semibold).lineLimit(1).deskTip(.tool(p, in: session))
            Chip(Families.short(p) + " ▴") { session.showGrid(f) }.fixedSize().deskID("Choices")
        } else { Text(Families.short(p)).fontWeight(.semibold).lineLimit(1).deskTip(.tool(p, in: session)) }
        if p.needsHold { Text("Hold 0.6 s").foregroundStyle(god.warn).fixedSize() }
        else if session.first != nil { Text(p.id.hasPrefix("states.") ? "Choose the second kingdom" : "Choose the second one").foregroundStyle(god.soft).lineLimit(1) }
        else if isLarge, let feedback { Text(feedback).foregroundStyle(god.soft).lineLimit(1) }
        Spacer(minLength: 0)
        if p.use == .basket { Button("Set up") { session.visit(.basket) }.buttonStyle(.desk).fixedSize() }
        if p.id == "hand.kept", !session.view.setups.isEmpty {
            let names = session.view.setups
            ChoiceMenu(name: "Saved setups", all: names.indices.map { (String($0), names[$0]) }, now: String(session.sourceSetup ?? 0)) {
                if let i = Int($0) { session.selectSetup(i) }
            }.frame(maxWidth: 95)
        }
        let settings = ToolSettings(p, count: session.amount)
        if let footprint = settings.footprint {
            SignButton("minus", "Smaller brush") { session.widen(-1) }.disabled(session.brush.radius == 0)
            BrushControl(session: session, footprint: footprint)
            SignButton("plus", "Bigger brush") { session.widen(1) }.disabled(session.brush.radius == GodSession.widest)
        }
        if settings.count {
            SpawnCount(session: session).fixedSize()
        }
        if session.canChange { Button("Change") { session.change() }.buttonStyle(.desk).fixedSize().deskID("Change") }
        SignButton("xmark", "Put away (Esc)") { session.drop() }
    }
    static func how(_ u: Power.Use) -> String {
        switch u { case .brush, .basket: "Hold and drag to paint"; case .click: "Click the land or hold to pour"; case .pair: "Click one, then the other"; case .hold: "Hold to let it grow"; case .sling: "Pull back and let go"; case .instant, .toggle: "" }
    }
}

private struct SpawnCount: View {
    let session: GodSession
    private static let stops = [1, 5, 10, 25, 50, 75, 100, 125, 150, 175, 200]
    @State private var draft = ""
    @FocusState private var editing: Bool
    var body: some View {
        HStack(spacing: 2) {
            step(false)
            TextField("Count", text: Binding(get: { editing ? draft : String(session.amount) }, set: { value in
                draft = String(value.filter(\.isNumber).prefix(3))
                if let n = Int(draft) { session.amount = min(200, max(1, n)) }
            })).textFieldStyle(.plain).multilineTextAlignment(.center).frame(width: 32, height: 28)
                .focused($editing).onChange(of: editing) { _, now in if now { draft = String(session.amount) } }
                .onSubmit { editing = false }.accessibilityLabel("Count").deskID("Count")
            step(true)
        }.deskTip("Count", "Type 1 to 200, or hold + or −. You can also search for ‘10 sheep’.")
    }
    private func step(_ up: Bool) -> some View {
        let title = up ? "More at once" : "Fewer at once"
        return Button {
            editing = false
            let n = session.amount
            if let next = up ? Self.stops.first(where: { $0 > n }) : Self.stops.last(where: { $0 < n }) { session.amount = next }
        } label: {
            Image(systemName: up ? "plus" : "minus").frame(width: 26, height: 28)
        }.buttonStyle(PixelButton(inset: 0)).buttonRepeatBehavior(.enabled).disabled(session.amount == (up ? 200 : 1))
            .accessibilityLabel(title).deskID(title)
    }
}

private struct SearchFamilies: View {
    let session: GodSession, matches: [Power]
    var body: some View {
        Menu("All \(matches.count) results") {
            let groups = session.searchGroups(matches)
            ForEach(groups.keys.sorted(), id: \.self) { tab in
                Menu(tab) {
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
    let session: GodSession, items: [Power], height: CGFloat, columns: Int
    @Binding var over: Power?
    @Environment(\.god) private var god
    var body: some View {
        LazyVGrid(columns: .init(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 2) {
            ForEach(items) { q in cell(q) }
        }.frame(maxWidth: CGFloat(columns * 72 - 4))
    }
    private func cell(_ q: Power) -> some View {
        let f = session.isSearching ? nil : session.family(of: q)
        let active = session.isOn(q), hover = over?.id == q.id || session.candidate?.id == q.id
        let name = f?.name ?? q.name
        return Button {
            if let f { session.take(f) } else { session.take(q) }
        } label: {
            VStack(spacing: 0) {
                NamedPicture(power: q, name: f?.name ?? Families.short(q), height: height - (session.isSearching ? 18 : 0), walking: hover)
                if session.isSearching {
                    Text(session.destination(q)).font(.buttonName).foregroundStyle(god.soft).frame(height: 16).padding(.bottom, 2)
                }
            }
                .overlay(alignment: .topTrailing) {
                    if let slot = session.slots.first(where: { $0.value == q.id })?.key {
                        Text("\(slot)").font(.small).padding(2).background(god.ground).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.contentShape(.rect)
        }.buttonStyle(PixelButton(isOn: active && q.use == .toggle, height: height, inset: 0)).accessibilityLabel(name).deskTip(.tool(q, family: f, in: session), pointed: session.candidate?.id == q.id && session.choosing == nil)
            .accessibilityAddTraits(active ? .isSelected : []).deskID("power.\(q.id)")
            .onHover { over = $0 ? q : over?.id == q.id ? nil : over }
            .pinActions(q, session)
            .overlay(alignment: .topTrailing) {
                if let f, !f.single {
                    Button { session.showGrid(f) } label: {
                        Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold)).padding(2).background(god.ground)
                            .frame(width: 28, height: 28, alignment: .topTrailing).contentShape(.rect(cornerRadius: 14))
                    }.buttonStyle(.plain).accessibilityLabel("Choose \(f.name)").deskID("choices.\(f.id)")
                }
            }
    }
}
