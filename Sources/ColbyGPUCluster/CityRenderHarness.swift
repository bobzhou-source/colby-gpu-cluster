import AppKit
import AVFoundation
@_spi(Capture) import GodPanel
import GodWorld
import os
import VoxelEngine
import WorldSim
import SwiftUI
import simd

private struct ArgumentError: LocalizedError { let errorDescription: String?
    init(_ message: String) { errorDescription = message } }
private let captureDate = Date(timeIntervalSince1970: 1_788_998_400), fantasyWarmup = [-110.0, -75, -40, -20, -8]
private extension CityVehicleFrame {
    func forEachRoadVehicle(_ visit: (CityVehicle) -> Void) {
        ambient.forEach(visit); queue.forEach(visit); commuteByPlotID.values.joined().forEach(visit) } }
private func captureTime<T>(_ work: () -> T) -> (value: T, ms: Double) {
    let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), value = work()
    return (value, Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1_000_000) }
private func p95(_ sorted: [Double]) -> Double { sorted.isEmpty ? 0 : sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1] }
private func pinned<T>(_ dayFraction: Double, dayOfYear: Double = CityPalette.midsummer, _ body: () throws -> T) rethrows -> T {
    try CityPalette.$pinnedDayFraction.withValue(dayFraction) {
        try CityPalette.$pinnedDayOfYear.withValue(dayOfYear, operation: body) } }
/// Deterministic PNG, video and benchmark captures of the live simulation.
@MainActor enum CityRenderHarness {
    private enum Weather: String {
        case auto, clear, active, rain, storm, lightning
        static let effects: [Weather: (tier: WeatherTier, flash: Double)] = [.clear: (.calm, 0), .active: (.active, 0), .rain: (.surge, 0), .storm: (.storm, 0), .lightning: (.storm, 1)] }
    private struct Options { let flags: Set<String>, values: [String: String], outputPath: String
        let dayFraction, dayOfYear, duration, preRoll, speed: Double, endFraction, airCelsius: Double?
        let date: Date, weather: Weather, nightWeather: Weather?, theme: AppTheme
        let size: CGSize, zoom, renderScale: CGFloat, cameraScale: CGFloat?, cameraCenter: CGPoint?
        let fantasy: CityFantasyShowcase?, fps: Int32, jobElapsedSeconds: Int?, benchFrames: Int
        var scenario: String { values["--city-scenario"] ?? "default" }
        var isCycle: Bool { scenario == "demo-cycle" || scenario == "tour" }
        var arrivals: String? { values["--city-arrivals"] }
        func focuses(_ subject: String) -> Bool { flags.contains("--city-focus-" + subject) }
        @MainActor var identity: ClusterIdentity { .init(clusterUsername: values["--city-identity"] ?? "", localUsername: "") }
        /// Night may swap in its own weather; both capture paths render the same storm tier and lightning.
        @MainActor func weatherFrame(_ director: CityWorldSimulation, _ scape: CityScape, _ paths: CitySceneStaticPaths, date: Date, band: ZoomBand,
                                     sample: CityPalette.Sample, fantasy: CityFantasyShowcase?) -> CityFrameState {
            let effect = Weather.effects[sample.night >= 0.3 ? nightWeather ?? weather : weather]
            return director.frame(scape: scape, staticPaths: paths, date: date, band: band, reduceMotion: false,
                moodOverride: effect.map { director.mood.withWeatherTier($0.tier) }, lightningFlashOverride: effect?.flash,
                sample: sample, fantasyShowcase: fantasy) }
        init(_ args: [String], command: String) throws {
            let switches = Set(["titan", "camp", "port", "kaiju", "ufo", "balloon", "fantasy", "hospital", "ambulance"]
                .map { "--city-focus-" + $0 } + ["--city-healthy", "--city-frame-log"] + (command == "--render-god" ? ["--desk", "--light"] : []))
            var params = [String: String](), iterator = args.makeIterator()
            while let key = iterator.next() { guard key.hasPrefix("--"), !switches.contains(key) else { continue }
                guard let value = iterator.next(), !value.hasPrefix("--") else { throw ArgumentError("\(key) requires a value") }
                params[key] = value }
            (flags, values) = (switches.intersection(args), params)
            func parse<T>(_ key: String, _ convert: (String) -> T?) throws -> T? { guard let value = params[key] else { return nil }
                guard let result = convert(value) else { throw ArgumentError("Invalid \(key): \(value)") }
                return result }
            func number(_ key: String, positive: Bool = false) throws -> Double? {
                try parse(key) { Double($0).flatMap { $0.isFinite && (!positive || $0 > 0) ? $0 : nil } } }
            func count(_ key: String) throws -> Int? { try parse(key) { Int($0).flatMap { $0 >= 0 ? $0 : nil } } }
            func coordinates<T>(_ key: String, count: ClosedRange<Int>, separator: Character = ",", _ convert: ([Double]) -> T?) throws -> T? {
                try parse(key) { value in
                    let parts = (separator == "x" ? value.lowercased() : value).split(separator: separator, omittingEmptySubsequences: false)
                    guard count.contains(parts.count) else { return nil }
                    let numbers = parts.compactMap { Double($0.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil } }
                    return numbers.count == parts.count ? convert(numbers) : nil } }
            guard let path = params[command] else { throw ArgumentError("Missing output path") }
            outputPath = path
            (dayFraction, endFraction) = try (number("--city-t") ?? 0.55, number("--city-t-end"))
            dayOfYear = try number("--city-day-of-year") ?? CityPalette.midsummer
            airCelsius = try number("--city-air-celsius")
            guard (1...366).contains(dayOfYear) else { throw ArgumentError("Day of year must be between 1 and 366") }
            (duration, speed) = try (number("--duration", positive: true) ?? 4, number("--city-speed", positive: true) ?? 1)
            guard speed <= 12 else { throw ArgumentError("Simulation speed is limited to 12×") }
            preRoll = try number("--city-preroll") ?? 0
            fps = try parse("--fps") { Int32($0).flatMap { $0 > 0 ? $0 : nil } } ?? 30
            date = try number("--city-date").map(Date.init(timeIntervalSince1970:)) ?? captureDate
            zoom = try number("--city-zoom", positive: true) ?? 1
            renderScale = try number("--city-scale", positive: true) ?? 2
            cameraScale = try number("--city-camera-scale", positive: true).map { CGFloat($0) }
            size = try coordinates("--city-size", count: 2...2, separator: "x") { p in
                p[0] > 0 && p[1] > 0 ? CGSize(width: p[0], height: p[1]) : nil } ?? CGSize(width: 1600, height: 1000)
            cameraCenter = try coordinates("--city-center", count: 2...3) { p in
                IsoProjection.project(p[0], p[1], p.count == 3 ? p[2] : 0) }
            (weather, nightWeather) = try (parse("--city-weather", Weather.init(rawValue:)) ?? .auto, parse("--city-night-weather", Weather.init(rawValue:)))
            theme = try parse("--theme", AppTheme.init(rawValue:)) ?? .graphite
            fantasy = try parse("--city-fantasy", CityFantasyShowcase.init(rawValue:))
            (jobElapsedSeconds, benchFrames) = try (count("--city-job-elapsed-seconds"), count("--bench-frames") ?? 0)
            let maxPreRoll = isCycle ? 360 : 120
            guard (0...Double(maxPreRoll)).contains(preRoll) else { throw ArgumentError("Pre-roll must be between 0 and \(maxPreRoll) seconds") } } }
    static func runIfRequested(_ args: [String] = CommandLine.arguments) -> Int32? {
        guard let command = ["--record-video", "--render-city", "--render-god", "--replay-corpus", "--render-audio", "--island-classes", "--engine-models", "--engine-live-models", "--engine-ground"].first(where: args.contains) else { return nil }
        do {
            if command == "--render-god" { try renderGod(args); return 0 }
            if command == "--render-audio" { return try audio(args.filter { $0 != command }) }
            if command == "--engine-ground" {
                guard let s = args.firstIndex(of: "--city-scenario"), s+1 < args.count else { throw ArgumentError("--engine-ground [--ground-dir DIR] --city-scenario SNAPSHOT.json") }
                let place = args.firstIndex(of: "--ground-dir").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1], isDirectory: true) : nil } ?? EngineFeeder.ground
                guard let place else { throw ArgumentError("no caches folder; pass --ground-dir") }
                print(try MainActor.assumeIsolated { try CityEngineFeed.writeGround(of: CityScenario.readSnapshot(URL(fileURLWithPath: args[s+1])), to: place) })
                return 0 }
            if command.hasPrefix("--engine-") {
                guard let i = args.firstIndex(of: command), i+1 < args.count, let s = args.firstIndex(of: "--city-scenario"), s+1 < args.count else { throw ArgumentError("\(command) OUT.boxes --city-scenario SNAPSHOT.json") }
                print("\(command.dropFirst(2)): \(try CityEngineFeed.writeModels(of: CityScenario.readSnapshot(URL(fileURLWithPath: args[s+1])), live: command == "--engine-live-models", to: URL(fileURLWithPath: args[i+1])))")
                return 0 }
            if command == "--island-classes" {
                guard let i = args.firstIndex(of: command), i+1 < args.count, let s = args.firstIndex(of: "--city-scenario"), s+1 < args.count else { throw ArgumentError("--island-classes DIR --city-scenario SNAPSHOT.json") }
                try IslandClasses.capture(CityScenario.readSnapshot(URL(fileURLWithPath: args[s+1])), directory: URL(fileURLWithPath: args[i+1], isDirectory: true))
                return 0 }
            let options = try Options(args, command: command)
            if command == "--replay-corpus" { return try auditCorpus(options) ? 0 : 1 }
            try pinned(options.dayFraction, dayOfYear: options.dayOfYear) { try render(options: options, video: command == "--record-video") }
            print("\(command.dropFirst(2)): wrote \(options.outputPath)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("\(command): \(error.localizedDescription)\n".utf8))
            return 1 } }
    /// --render-god DIR [--kept FILE | --seed N --side N --shape islands] [--years Y --steps N --hour H --city-date EPOCH]
    /// [--law id=on|off ...] [--at-step N --radius R --amount N --power id@x,y ...]
    /// [--view whole|x,y[,z]|village|fight|boat|building:KIND ...] [--layer kingdoms] [--inspect Body]
    /// [--desk] [--desk-state map|world[:TAB]|tray:GROUP|drawer:BUTTON|card:nearest|card:NAME|wheel:nearest|prayer|prayer-edge] [--light]
    /// [--desk-bench TICKS --desk-speed 1|10] (one view and frame; also measures a frozen mailbox)
    /// [--frames N --step N --city-size WxH --city-scale N --city-camera-scale N --city-scenario colby]
    /// Positions are world coordinates, not tile indices. An explicit hour pins the lighting, not the simulation.
    private struct GodOptions {
        var plan = WorldPlan(), views = [String](), strokes = [Int: [Stroke]](), layer = Layer.none
        var inspector: String?
        enum DeskState {
            case plain, map, world(BookTab), tray(PowerTab), search, drawer(String), card(String), wheel(String), prayer(edge: Bool)
            var needsResidents: Bool {
                switch self { case .card(let who): return who.lowercased() == "nearest"; case .wheel, .prayer: return true; default: return false }
            }
            init(_ value: String) throws {
                let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let rest = parts.count == 2 ? String(parts[1]) : ""
                switch value.lowercased() {
                case "map": self = .map
                case "prayer": self = .prayer(edge: false)
                case "prayer-edge": self = .prayer(edge: true)
                case "world": self = .world(.story)
                case let s where s.hasPrefix("world:"):
                    let aliases: [String: BookTab] = ["list": .who, "who": .who, "graphs": .numbers, "laws": .rules,
                                                      "shelf": .worlds, "maker": .newWorld, "new": .newWorld]
                    guard let tab = aliases[rest.lowercased()] ?? BookTab.allCases.first(where: { $0.rawValue.lowercased() == rest.lowercased() }) else {
                        throw ArgumentError("Unknown book tab: \(rest)")
                    }
                    self = .world(tab)
                case "wheel:nearest", "wheel:hover", "wheel:disabled", "wheel:bless": self = .wheel(rest.lowercased())
                case let s where s.hasPrefix("card:") && !rest.isEmpty: self = .card(rest)
                case "tray:search": self = .search
                case let s where s.hasPrefix("drawer:") && !rest.isEmpty: self = .drawer(rest)
                case let s where s.hasPrefix("tray:"):
                    let name = ["hand": "chosen", "people": "peoples", "city": "world"][rest.lowercased()] ?? rest.lowercased()
                    guard let tab = PowerTab.allCases.first(where: { $0.rawValue.lowercased() == name }) else { throw ArgumentError("Unknown tray group: \(rest)") }
                    self = .tray(tab)
                default: throw ArgumentError("Expected map, world, tray:GROUP, drawer:BUTTON, card:NAME, card:nearest, wheel:nearest, prayer or prayer-edge")
                }
            }
        }
        var state: DeskState?
        var deskTicks = 0, deskSpeed = 1
        var laws: [(String, Bool)] = []
        let city: Options, frames, step, advance: Int, hour: Double?
        var villages = 0
        static func point(_ text: String) throws -> SIMD3<Float> {
            let parts = text.split(separator: ",", omittingEmptySubsequences: false)
            let v = parts.compactMap { Float($0) }
            guard (2...3).contains(v.count), v.count == parts.count, v.allSatisfy({ $0.isFinite && abs($0) <= 8192 }) else { throw ArgumentError("Expected x,y or x,y,z: \(text)") }
            return [v[0], v[1], v.count == 3 ? v[2] : 1]
        }
        init(_ args: [String]) throws {
            let o = try Options(args, command: "--render-god"); city = o
            var it = args.makeIterator(), brush = Brush(), amount = 1, at = 0
            func integer(_ key: String, _ value: String, _ range: ClosedRange<Int>) throws -> Int {
                guard let x = Int(value), range.contains(x) else { throw ArgumentError("Invalid \(key): \(value)") }; return x }
            while let key = it.next() {
                guard key.hasPrefix("--"), !o.flags.contains(key), let value = it.next() else { continue }
                switch key {
                case "--seed": guard let n = UInt64(value) else { throw ArgumentError("Invalid seed") }; plan.seed = n
                case "--side": plan.side = try integer(key, value, 16...512)
                case "--shape":
                    guard let shape = WorldPlan.Shape.allCases.first(where: { "\($0)".lowercased() == value.lowercased() || $0.rawValue.lowercased() == value.lowercased() }) else { throw ArgumentError("Unknown shape \(value)") }
                    plan.shape = shape
                case "--layer":
                    guard let l = Layer.allCases.first(where: { $0.rawValue.lowercased() == value.lowercased() }) else { throw ArgumentError("Unknown layer \(value)") }; layer = l
                case "--law":
                    let parts = value.split(separator: "=", omittingEmptySubsequences: false)
                    guard parts.count == 2, ["on", "off"].contains(String(parts[1])), Realm.lawBook.contains(where: { $0.id == parts[0] }) else { throw ArgumentError("Expected a known law id=on|off: \(value)") }
                    laws.append((String(parts[0]), parts[1] == "on"))
                case "--radius": brush.radius = try integer(key, value, 0...64)
                case "--amount": amount = try integer(key, value, 1...100)
                case "--at-step": at = try integer(key, value, 0...100000000)
                case "--inspect": inspector = value
                case "--desk-state": state = try DeskState(value)
                case "--villages": villages = try integer(key, value, 1...8)
                case "--desk-bench": deskTicks = try integer(key, value, 1...100000)
                case "--desk-speed":
                    guard value == "1" || value == "10" else { throw ArgumentError("--desk-speed expects 1 or 10") }
                    deskSpeed = value == "10" ? 10 : 1
                case "--power":
                    let pair = value.split(separator: "@")
                    guard pair.count == 2, Realm.powers.contains(where: { $0.id == pair[0] }) else { throw ArgumentError("Expected a known God Box power id@x,y: \(value)") }
                    let p = try Self.point(String(pair[1]))
                    var stroke = Stroke(String(pair[0]), at: [p.x, p.y], brush: brush)
                    stroke.amount = amount; strokes[at, default: []].append(stroke)
                case "--view":
                    if !["whole", "village", "fight", "boat"].contains(value), !value.hasPrefix("building:") { _ = try Self.point(value) }
                    views.append(value)
                case "--render-god", "--kept", "--city-date", "--city-size", "--city-scale", "--city-camera-scale", "--city-scenario", "--years", "--audit", "--villages", "--steps", "--frames", "--step", "--hour": break
                default: throw ArgumentError("Unknown render-god option: \(key)")
                }
            }
            if views.isEmpty { views = ["whole"] }
            if inspector != nil, let state { guard case .card = state else { throw ArgumentError("--inspect needs a card") } }
            if state == nil, o.flags.contains("--desk") || deskTicks > 0 { state = .plain }
            if o.values["--city-scenario"] != nil { plan.shape = .city }
            guard let years = Double(o.values["--years"] ?? "0"), (0...10000).contains(years),
                  (1...8192).contains(o.size.width * o.renderScale), (1...8192).contains(o.size.height * o.renderScale),
                  (o.cameraScale ?? 1) <= 100 else { throw ArgumentError("Invalid years, size or scale") }
            advance = try Int((years * Realm.secondsPerYear / SimDriver.dt).rounded()) + integer("--steps", o.values["--steps"] ?? "0", 0...10000000)
            frames = try integer("--frames", o.values["--frames"] ?? "1", 1...100000)
            step = try integer("--step", o.values["--step"] ?? "1", 1...100000)
            if deskTicks > 0, frames != 1 || views.count != 1 { throw ArgumentError("--desk-bench needs one frame and one view") }
            if deskTicks == 0, o.values["--desk-speed"] != nil { throw ArgumentError("--desk-speed requires --desk-bench") }
            if (strokes.keys.max() ?? 0) > advance + (frames - 1) * step { throw ArgumentError("Power scheduled after the last frame") }
            if let text = o.values["--hour"] { guard let h = Double(text), (0..<24).contains(h) else { throw ArgumentError("Invalid hour") }; hour = h } else { hour = nil }
        }
    }
    /// The public save is a consistent snapshot between beats. Only request one for tracking and inspection.
    private struct Residents: Decodable {
        struct Person: Decodable { let id: BodyID, health: Float }
        let beings: [Person]
    }
    private struct Subjects: Decodable {
        let groups: [Ref: GodWorld.Group], membership: [Ref: [BodyID]], structures: [Ref: GodWorld.Structure]
        var village: SIMD2<Float>? {
            groups.values.filter { $0.kind == .village && $0.ended == nil }.max {
                (membership[$0.id]?.count ?? 0, $0.id) < (membership[$1.id]?.count ?? 0, $1.id)
            }?.middle
        }
        func building(_ kind: String) -> SIMD2<Float>? { structures.values.filter { $0.kind == kind && $0.health > 0 && $0.done >= 1 }.min { $0.id < $1.id }?.middle }
        var boat: SIMD2<Float>? { structures.values.filter { $0.kind.hasSuffix("Boat") && $0.health > 0 }.min { $0.id < $1.id }?.middle }
    }
    private static func renderGod(_ args: [String]) throws {
        let g = try GodOptions(args), o = g.city, dir = URL(fileURLWithPath: o.outputPath, isDirectory: true)
        // An audit counts a world and needs no graphics card; only its picture does.
        let canvas = EngineStage.capture
        guard canvas != nil || o.values["--audit"] != nil else { throw ArgumentError("Metal renderer unavailable") }
        let director = CityWorldSimulation(), box: GodBox
        director.decree = CityDecree()
        if let file = o.values["--kept"] {
            guard ["--seed", "--shape", "--side", "--city-scenario"].allSatisfy({ o.values[$0] == nil }) else { throw ArgumentError("Choose a kept world or a new world, not both") }
            let saved = try Shelf.read(URL(fileURLWithPath: file))
            let header = try JSONDecoder().decode(KeptWorld.self, from: saved.header)
            box = try GodBox(.kept(header, city: saved.city, world: saved.world))
        } else { box = try GodBox(g.plan.shape == .city ? .city(g.plan) : .world(g.plan)) }
        var prior: ClusterSnapshot?
        let copy = box.isWild || box.city != nil ? nil : try CityScenario.replay(o.values["--city-scenario"] ?? "colby", at: o.date, prior: &prior, ledger: director.siteLedger)
        let preview = CityScenePreview(.godBox, date: o.date, copying: copy, box: box)
        let observation = preview.observation(at: o.date), snapshot = observation.snapshot
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape)
        director.reconcile(scape: scape, date: o.date, reduceMotion: false, identity: o.identity, observation: observation)
        let clock = OSAllocatedUnfairLock(initialState: 0.0), fight = OSAllocatedUnfairLock<SIMD3<Float>?>(initialState: nil)
        box.prepareCapture(on: paths, clock: { clock.withLock { $0 } }) { events in
            for e in events { switch e {
            case let .severed(_, _, p, _): fight.withLock { $0 = p }; return
            case let .wound(_, p, _, _, _): fight.withLock { $0 = p }
            default: break } }
        }
        guard let ground = box.ground, let session = box.session else { throw ArgumentError("World did not open") }
        let desk = session.desk, wild = ground.isWild
        let feed = box.feeder, size = o.size, scale = o.renderScale
        let whole = CityCamera.fitting(worldScreenBounds: ground.projected, in: size, margin: 16)
        let tracking = g.views.contains { $0 == "village" || $0 == "boat" || $0.hasPrefix("building:") }
        if let canvas { feed.populate(canvas.world) } else { Figures.fitCity(CityWardrobe.shared.models, CityWardrobe.shared.costumes) }; feed.life.show(); defer { feed.life.hide() }
        session.show(g.layer)
        for (id, on) in g.laws { desk.setLaw(id, on) }
        for group in g.strokes.values {
            for s in group where ground.land.index(s.at) == nil { throw ArgumentError("\(s.at) outside \(ground.bounds)") }
        }
        func publish(_ date: Date) -> CityScenePublication {
            director.watch(feed.life.road)
            box.updateWeather { director.decree?.weather = $0 }
            return CityScenePublication(director: director, scape: scape, paths: paths, date: date, band: .street, reduceMotion: false, preview: .godBox, hour: g.hour ?? box.hour, wind: desk.view.wind, lightning: desk.lightning)
        }
        func send(_ p: CityScenePublication, _ camera: CityCamera) {
            feed.step(.init(scape: scape, paths: paths, frame: p.frame, sample: p.palette.sample, stages: p.densityStages,
                            date: p.date, density: camera.scale * scale, window: CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size), god: ground))
        }
        send(publish(o.date), whole)
        func tick(_ count: Int) {
            desk.setHaste(Double(count))
            clock.withLock { $0 += SimDriver.dt }
            let changes = { feed.life.stepOnce(); return feed.take() }(); canvas?.apply(changes)
        }
        var schedule = g.strokes.keys.sorted(by: >)
        var elapsed = 0
        func applyPowers() {
            guard schedule.last == elapsed else { return }
            for stroke in g.strokes[schedule.removeLast()]! { desk.wield(stroke) }
            tick(0)
            if let said = desk.view.said { print(said) }
        }
        tick(0)
        // The same villages in the same places, for counting one version against another.
        var seats: [SIMD2<Float>] = []
        for k in 0..<g.villages * 400 where seats.count < g.villages {
            let i = (k &* 7919 &+ 4001) % ground.land.tiles.count, t = ground.land[i], at = ground.land.middle(i)
            guard t.isOpen, t.soil.isFertile, seats.allSatisfy({ simd_distance($0, at) > 28 }) else { continue }
            var stroke = Stroke("hand.village", at: at, brush: Brush()); stroke.amount = 14
            stroke.value = .fields(["species": .text(["human", "dwarf", "elf", "orc"][seats.count % 4])]); desk.wield(stroke); tick(0)
            if let said = desk.view.said { print(said) }; seats.append(at)
        }
        applyPowers()
        if o.values["--audit"] != nil { desk.startAudit(); desk.sampleAudit() }
        let halfYear = Int((Realm.secondsPerYear / SimDriver.dt / 2).rounded())
        guard desk.view.width > 0 else { throw ArgumentError("God Box simulation did not start") }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for frame in 0..<g.frames {
            var n = frame == 0 ? g.advance : g.step
            while n > 0 {
                var k = frame == 0 && n > 30 ? 10 : 1
                if let next = schedule.last { k = min(k, next - elapsed) }
                if o.values["--audit"] != nil { k = min(k, halfYear - elapsed % halfYear) }
                tick(k); n -= k; elapsed += k
                if elapsed % halfYear == 0 { desk.sampleAudit() }
                applyPowers()
            }
            var subjects: Subjects?
            var residents: Residents?
            if tracking || g.inspector != nil || g.state?.needsResidents == true {
                desk.requestSave(); tick(0)
                guard let data = desk.takeSaved() else { throw ArgumentError("World unavailable for inspection") }
                let decoder = PropertyListDecoder()
                if tracking { subjects = try decoder.decode(Subjects.self, from: data) }
                if g.state?.needsResidents == true || (g.inspector != nil && o.values["--desk-state"] == nil) { residents = try decoder.decode(Residents.self, from: data) }
                if let tab = g.inspector, g.city.values["--desk-state"] == nil {
                    guard let person = residents?.beings.first(where: { $0.health > 0 }) else { throw ArgumentError("Nobody to inspect") }
                    session.open(.being(person.id), tab: tab)
                    for _ in 0..<8 where desk.view.page?.subject != session.subject { tick(0) }
                    session.refresh()
                    guard desk.view.page?.subject == session.subject else { throw ArgumentError("Inspector page unavailable") }
                }
            }
            if frame == 0, let file = o.values["--audit"] { try desk.auditReport().write(to: URL(fileURLWithPath: file)) }
            guard let stage = canvas else { print("counted without a picture"); return }
            let view = desk.view, time = clock.withLock { $0 }, p = publish(o.date + Double(frame * g.step) * SimDriver.dt)
            feed.veil = view.veil
            _ = stage.lay(feed.veil)
            let surface = Surface(scape: scape, paths: paths, stages: p.densityStages, snapshot: snapshot, size: size, scale: scale)
            for (index, name) in g.views.enumerated() {
                try autoreleasepool {
                    var camera: CityCamera
                    if name == "whole" { camera = whole }
                    else {
                        let point: SIMD3<Float>?
                        switch name {
                        case "village": point = subjects?.village.map { SIMD3($0, 1) }
                        case "boat": point = subjects?.boat.map { SIMD3($0, 1) }
                        case _ where name.hasPrefix("building:"): point = subjects?.building(String(name.dropFirst(9))).map { SIMD3($0, 1) }
                        case "fight": point = fight.withLock { $0 }
                        default: point = try GodOptions.point(name)
                        }
                        guard let point else { throw ArgumentError("No \(name) to follow at year \(view.year)") }
                        camera = .centered(on: IsoProjection.project(point), scale: o.cameraScale ?? 6, in: size)
                    }
                    if g.state != nil || g.inspector != nil {
                        installLens(session, camera, size, scale)
                        if let state = g.state { try prepareDesk(state, session, size, residents, g.inspector, tick) }
                        if case let .prayer(edge)? = g.state, let request = session.view.prayers.first {
                            let p = IsoProjection.project(desk.aim.point(request.place))
                            let centre = camera.apply(p)
                            if edge {
                                camera = .centered(on: p, scale: o.cameraScale ?? max(6, camera.scale), in: size)
                                camera.translation.width += (p.x < ground.projected.midX ? -1 : 1) * (size.width / 2 + 64)
                            } else if !CGRect(origin: .zero, size: size).insetBy(dx: 32, dy: 120).contains(centre) {
                                camera = .centered(on: p, scale: camera.scale, in: size)
                            }
                            installLens(session, camera, size, scale)
                        }
                        let by = session.cardPan(in: size)
                        if by != 0 { camera.translation.width += by; installLens(session, camera, size, scale) }
                    }
                    send(p, camera)
                    let plate = wild ? nil : CityGroundPlate.render(surface.request(at: camera, state: p.frame))
                    let scene = EngineScene(frame: p.frame, date: p.date, colors: p.palette, skySample: p.skySample, stages: p.densityStages,
                                            scape: scape, paths: paths, ground: plate, camera: camera, band: ZoomBand(scale: camera.scale),
                                            viewport: size, scale: scale, isWild: wild)
                    feed.life.look(at: scene.closeUp); stage.apply(feed.take())
                    let stem = "\(index + 1)-\(name)" + (g.frames > 1 ? String(format: "-%05d", frame) : "")
                    let url = dir.appendingPathComponent(stem + ".png")
                    let image = stage.image(scene, time: time)
                    if g.state != nil || g.inspector != nil, let image {
                        let bench = g.deskTicks > 0 ? DeskBench(ticks: g.deskTicks, speed: g.deskSpeed, step: tick) : nil
                        try save(withDesk(image, session, size, scale, light: o.flags.contains("--light"), bench: bench), to: url)
                    } else { try save(image, to: url) }
                    print("\(url.path) year \(view.year), \(view.counts["souls"] ?? 0) souls")
                }
            }
        }
    }
    private static func installLens(_ session: GodSession, _ camera: CityCamera, _ size: CGSize, _ scale: CGFloat) {
        var picture = GodPicture()
        picture.presented(Camera(scale: camera.scale, translation: camera.translation, viewport: size, displayScale: scale), at: 0)
        session.host.project = picture.project
    }
    private static func prepareDesk(_ state: GodOptions.DeskState, _ session: GodSession, _ size: CGSize,
                                    _ residents: Residents?, _ inspector: String?, _ tick: (Int) -> Void) throws {
        if session.hasWheel { _ = session.key(Key(.escape)) }
        session.refresh()
        let desk = session.desk
        func nearest() throws -> (AimWorld.Face, CGPoint) {
            let world = desk.aim, bounds = CGRect(origin: .zero, size: size)
            var best: (AimWorld.Face, CGPoint)?, distance = CGFloat.infinity
            for person in residents?.beings ?? [] where person.health > 0 {
                guard let f = world.face(person.id), !f.dead, !f.indoors, let p = session.host.project(f.place), bounds.contains(p) else { continue }
                let d = hypot(p.x - bounds.midX, p.y - bounds.midY)
                if d < distance || (d == distance && best.map({ person.id < $0.0.id }) == true) { best = (f, p); distance = d }
            }
            guard let best else { throw ArgumentError("No living being in this view") }
            return best
        }
        switch state {
        case .plain: break
        case .map: session.showsMap = true
        case .prayer:
            if let request = desk.prayers.first(where: { !$0.isIgnored }) {
                session.capturePrayer(request)
            } else {
                // Old saves have no prayers. Use a real resident for this render only.
                let world = desk.aim
                let resident = residents?.beings.lazy.compactMap { world.face($0.id) }.first {
                    !$0.dead && !$0.indoors && Lore.species[$0.species]?.isSapient == true
                }
                guard let f = resident else { throw ArgumentError("A prayer picture needs a living person outside.") }
                let example = PrayerSight(id: 0, words: "Rain, please.", name: f.name, line: world.village(f.village)?.name ?? "",
                                          power: "sky.rain", powerName: "Rain", subject: .being(f.id), place: [f.place.x, f.place.y],
                                          portrait: f.kind.rawValue, look: f.look)
                print("No open notice; rendering a prayer example only, not an event in the world.")
                session.capturePrayer(example)
            }
        case let .world(tab):
            session.book = tab
            // A paused desk publishes the requested list or page once every eight beats.
            if tab == .who { for _ in 0..<8 { tick(0) } }
            if [.ages, .numbers, .album, .worlds].contains(tab) {
                for _ in 0..<8 where desk.view.page?.subject != .world { tick(0) }
            }
            session.refresh()
        case let .tray(tab):
            guard tab != .world || !session.host.cityPowers.isEmpty else { throw ArgumentError("The City tray needs a city world") }
            session.tab = tab
        case .search: session.search()
        case let .drawer(name):
            guard session.openDrawer(named: name) else { throw ArgumentError("No tray drawer named \(name)") }
        case let .card(name):
            let target: Subject
            if name.lowercased() == "nearest" { target = .being(try nearest().0.id) }
            else {
                let matches = desk.aim.matchingNames(name)
                guard let subject = matches.first?.link else { throw ArgumentError("No person or place named \(name)") }
                target = subject
            }
            session.open(target, tab: inspector ?? "")
            for _ in 0..<8 where desk.view.page?.subject != target { tick(0) }
            session.refresh()
            guard session.view.page?.subject == target else { throw ArgumentError("Card unavailable for \(name)") }
        case let .wheel(mode):
            if mode == "disabled" {
                let world = desk.aim, bounds = CGRect(origin: .zero, size: size)
                var best: (SIMD2<Float>, CGPoint)?, distance = CGFloat.infinity
                for i in world.land.tiles.indices where world.land[i].isBuilt {
                    let ground = world.land.middle(i)
                    guard let p = session.host.project(world.point(ground)), bounds.contains(p) else { continue }
                    let d = hypot(p.x - bounds.midX, p.y - bounds.midY)
                    if d < distance, let site = world.site(at: ground), !site.needsRepair { best = (site.middle, p); distance = d }
                }
                guard let (place, p) = best else { throw ArgumentError("No undamaged building in this view") }
                session.host.spot = { _ in Spot(ground: place) }
                session.rightDown(p)
            } else {
                let (face, p) = try nearest()
                let seat = Usher.Seat(row: Int(face.id.index), generation: UInt8(truncatingIfNeeded: face.id.generation))
                session.host.spot = { _ in Spot(ground: [face.place.x, face.place.y], seat: seat, height: face.place.z) }
                session.rightDown(p)
            }
            guard session.hasWheel else { throw ArgumentError("Could not open the wheel") }
            if mode == "bless" { _ = session.key(Key(.char("8"))); _ = session.key(Key(.enter)) }
            if mode != "nearest" { _ = session.key(Key(.char("2"))) }
        }
    }
    /// Measure the real persistent host, not repeated construction of an image renderer.
    /// The fixed 30 Hz simulation runs outside the timed region; the interface samples it
    /// at 20 Hz. Also tick the same host without advancing the world as a negative control.
    @MainActor private final class DeskBench {
        let ticks, speed: Int
        let step: (Int) -> Void
        var passes: [String: Int] = [:]
        init(ticks: Int, speed: Int, step: @escaping (Int) -> Void) {
            (self.ticks, self.speed, self.step) = (ticks, speed, step)
        }
        func run(_ session: GodSession, in host: NSView) {
            func cpu() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
            func flush() {
                host.layoutSubtreeIfNeeded()
                // Drain SwiftUI's run-loop observer and layout preferences. Sleep does
                // not contribute to CLOCK_THREAD_CPUTIME_ID, unlike elapsed time.
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.0002))
                host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            }
            func sample(playing: Bool, count: Int) {
                var updates = 0.0, layout = 0.0, costs = [Double](), quiet = 0, unchanged = 0, quietBodies = 0
                costs.reserveCapacity(count)
                passes.removeAll(keepingCapacity: true)
                for i in 0..<count {
                    if playing {
                        step(speed)
                        if !i.isMultiple(of: 2) { step(speed) }
                    }
                    let revision = session.view.revision
                    let before = passes.values.reduce(0, +) - (passes["canvas"] ?? 0)
                    let a = cpu()
                    session.tick(0.05)
                    let b = cpu()
                    flush()
                    let c = cpu()
                    updates += Double(b - a) / 1e6; layout += Double(c - b) / 1e6
                    costs.append(Double(c - a) / 1e6)
                    if revision == session.view.revision {
                        unchanged += 1
                        let bodies = passes.values.reduce(0, +) - (passes["canvas"] ?? 0) - before
                        quietBodies += bodies
                        if bodies == 0 { quiet += 1 }
                    }
                }
                let n = Double(count), label = playing ? "play" : "frozen"
                let names = passes.keys.sorted().map { "\($0)=\(passes[$0]!)" }.joined(separator: " ")
                let times = String(format: "tick=%.4f ui=%.4f total=%.4f p95=%.4f", updates / n, layout / n, (updates + layout) / n, p95(costs.sorted()))
                print("DESK \(label) \(speed)x n=\(count) main-thread ms \(times) unchanged=\(unchanged) unchangedBodyPasses=\(quietBodies) zeroBodyTicks=\(quiet) [\(names)]")
            }
            for _ in 0..<8 { session.tick(0.05); flush() }
            sample(playing: false, count: min(ticks, 40))
            sample(playing: true, count: ticks)
        }
    }
    private static func withDesk(_ image: CGImage, _ session: GodSession, _ size: CGSize, _ scale: CGFloat, light: Bool, bench: DeskBench?) throws -> CGImage? {
        if let bench {
            session.setSpeed(Double(bench.speed))
            session.deskPass = { bench.passes[$0, default: 0] += 1 }
        }
        defer { session.deskPass = nil }
        let theme: GodTheme = light ? .parchment : .walnut
        let content = ZStack {
            Image(decorative: image, scale: scale)
            GodOverlay(session, theme: theme)
            GodDirections(session, theme: theme)
            GameDesk(session: session, theme: theme)
            GodWheel(session, theme: theme)
        }.frame(width: size.width, height: size.height).environment(\.displayScale, scale).environment(\.colorScheme, light ? .light : .dark)
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(origin: .zero, size: size)
        // Keep the window off screen. Two layout passes let cards measure and labels avoid the resulting HUD rectangles.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: .now + 0.25); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: image.width, pixelsHigh: image.height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw ArgumentError("Desk bitmap unavailable") }
        rep.size = size; host.cacheDisplay(in: host.bounds, to: rep)
        bench?.run(session, in: host)
        return rep.cgImage
    }
    private static func audio(_ args: [String]) throws -> Int32 {
        typealias Sound = CitySoundscape
        let defaults = ["--audio-out", "/tmp/cgc-sound-qa"]
        let request = try Options(defaults + args, command: "--audio-out")
        let name = request.values["--audio-regime"] ?? "all"
        let regimes = Sound.Regime.allCases.filter { name == "all" || name == $0.rawValue }
        guard !regimes.isEmpty else { throw ArgumentError("Unknown audio regime: \(name)") }
        let directory = URL(fileURLWithPath: request.outputPath, isDirectory: true)
        var runs = [(Sound.Regime, Sound.Rendered)]()
        for regime in regimes {
            let options = try Options(defaults + regime.arguments + args, command: "--audio-out")
            let duration = request.values["--duration"] == nil ? regime.duration : options.duration
            let rendered = try pinned(options.dayFraction, dayOfYear: options.dayOfYear) {
                let director = CityWorldSimulation(), warm = max(4, options.preRoll), start = options.date - warm
                director.airOverride = options.airCelsius
                var prior: ClusterSnapshot?
                let snapshot = try CityScenario.replay(options.scenario, at: start, prior: &prior, ledger: director.siteLedger, observedAt: start).stamped(at: start)
                let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape)
                director.reconcile(scape: scape, date: start, reduceMotion: false, identity: options.identity, observation: snapshot.fixtureObservation())
                if regime == .outbreakHospital { seedMedical(director, scape: scape, paths: paths, overload: 0, age: 0) }
                let fitted = fittedCamera(scape, paths, in: options.size), center = fitted.invert(CGRect(origin: .zero, size: options.size).cityCenter)
                var tracker = Sound.Tracker(), follow: ((CityFrameState) -> CGPoint?)?
                return try Sound.renderOffline(regime: regime, duration: duration, preroll: warm) { t in
                    let fraction = options.endFraction.map { options.dayFraction + ($0 - options.dayFraction) * (t / duration).clamped(to: 0...1) } ?? options.dayFraction
                    return try pinned(fraction, dayOfYear: options.dayOfYear) {
                        let date = options.date + t * options.speed, sample = CityPalette.frame(date: date, demo: false).sample
                        let scale = (options.cameraScale ?? regime.scale(at: t, duration: duration)) * options.zoom
                        let frame = options.weatherFrame(director, scape, paths, date: date, band: ZoomBand(scale: scale), sample: sample, fantasy: options.fantasy)
                        if follow == nil, let query = options.values["--city-focus-live"], query != "overview" { follow = try liveFocus(query, frame, scape, paths) }
                        let focus = options.cameraCenter ?? follow?(frame) ?? (regime == .kaijuStorm ? frame.kaiju.strikeFocus : nil) ?? center
                        let camera = CityCamera.centered(on: focus, scale: scale, in: options.size)
                        return Sound.Scene.make(frame: frame, scape: scape, camera: camera, viewport: options.size, night: sample.night,
                                                prefs: .init(enabled: true, volume: 1), tracker: &tracker)
                    }
                }
            }
            runs.append((regime, rendered))
        }
        let index = try Sound.writeQA(runs, to: directory)
        for entry in index { print("\(entry.wav): \(entry.failures.isEmpty ? "pass" : entry.failures.joined(separator: ", "))") }
        return index.allSatisfy { $0.failures.isEmpty } ? 0 : 1
    }

    /// A snapshot may open mid-incident. Debit the same ledger used for live street
    /// transfers; the ordinary hiring, dispatch, pathfinding and recovery loops run on it.
    private static func seedMedical(_ director: CityWorldSimulation, scape: CityScape, paths: CitySceneStaticPaths, overload: Int, age: Double) {
        let labor = director.crewLedger.labor, agents = director.agentSystem(scape: scape, staticPaths: paths)
        var seeded = false
        director.benchmarkInputs = { world, _ in
            guard !seeded, let site = paths.hospitalSites.first, !labor.ids.isEmpty else { return }
            seeded = true
            let residents = labor.ids.prefix(overload + 20).compactMap { labor.people[$0]?.body }
            labor.transferStreet(residents.map(\.id), agents: agents)
            let admitted = residents.prefix(overload).map { body in
                var b = body; b.fatigue = 3.8; b.trauma = 0.75; return b
            }
            world.medicine.intake(admitted, duration: age)
            for (i, body) in residents.dropFirst(overload).enumerated() {
                var b = body
                let point: CGPoint
                if i < 8 { point = site.door.cityShift(site.along, CGFloat(i % 4) * -1.3).cityShift(site.street, CGFloat(i / 4 + 1)) }
                else {
                    point = site.curb.cityShift(site.along, 14 + CGFloat(i - 8) * 1.4)
                    b.fatigue = 4.2; b.trauma = 0.8
                }
                CityMedicine.place(&b, point); world.motion.bodies.append(b)
            }
        }
    }
    // Archived polls use 'node' in telemetry and omit redundant host/reason
    // fields on running, node-local jobs. Normalize only at the replay boundary.
    private struct Corpus: Decodable {
        struct Season: Decodable { let label: String, dayOfYear, dayFraction: Double }
        let snapshots: [String], dates_to_test: [Season]
        var transitions: [[String]]? }
    private final class ReplayAudit {
        var previous = [String: SIMD3<Float>](), failures = [String: Int](), maxSpeed: Float = 0
        var samples = 0, images = 0, ticks = 0, context = ""
        func fail(_ kind: String, _ detail: String) {
            failures[kind, default: 0] += 1
            if failures[kind]! <= 36 { print("VIOLATION \(context) \(kind): \(detail)") } }
        var snowImages = 0
        func inspectSnow(_ image: CGImage) {
            guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { fail("snow", "empty bitmap"); return }
            snowImages += 1
            let row = image.bytesPerRow
            // An isolated hole cannot be part of a continuous plow lane or heat gradient.
            for y in 1..<(image.height - 1) {
                var i = y * row + 7
                for _ in 1..<(image.width - 1) {
                    if bytes[i] == 0, bytes[i - 4] > 160, bytes[i + 4] > 160, bytes[i - row] > 160, bytes[i + row] > 160 {
                        fail("snow lattice", "transparent texel surrounded by opaque snow at \(i/4)"); return }
                    i += 4 } } }
        func check(_ frame: CityFrameState, _ scape: CityScape, _ system: CityAgentSystem, settled: Bool) {
            ticks += 1
            let world = frame.directives.world, motion = world.motion
            if system.visiblePassengers > 0 { fail("visible passenger", "step \(world.step)") }
            var current = [String: SIMD3<Float>](minimumCapacity: frame.agents.count)
            let piers = scape.worksGate.map(CityPlacementResolver.worksGatePiers) ?? []
            let trucks = world.crews.compactMap { $0.groundHull(world.alpha) }
            let fleet = frame.vehicles.ambient + frame.vehicles.queue + frame.vehicles.commuteByPlotID.values.joined()
            for a in frame.agents where a.opacity > 0 && !a.shelteredIndoors && !a.afloat && a.remains == nil && a.scaffoldLift == nil {
                let p = SIMD3(Float(a.x), Float(a.y), Float(a.z)), foot = CGPoint(city: p)
                if a.strain == nil, let old = previous[a.id] {
                    let speed = simd_distance(old, p) / Float(WorldClock.dt)
                    samples += 1; maxSpeed = max(maxSpeed, speed)
                    if speed > 4.201 { fail("speed", "\(a.id) \(a.state) \(old) -> \(p) at \(speed) step \(world.step)") } }
                if a.strain == nil { current[a.id] = p }
                let r: CGFloat = a.archetype == .corgi ? 0.18 : 0.28
                func intersects(_ box: CityWorldBox) -> Bool {
                    a.z < box.maxZ - 0.01 && a.z + 0.55 >= box.minZ && box.footprint.cityDistance(to: foot) < r - 0.01 }
                motion.nearby(foot.citySquare(r)) { _, box in
                    if intersects(box) { fail("building", "\(a.id) \(a.reasonText) \(p) \(box)") } }
                if motion.barriers.contains(where: intersects) { fail("wall", "\(a.id) \(p)") }
                if piers.contains(where: { $0.cityDistance(to: foot) < r - 0.01 }) { fail("pier", "\(a.id) \(p)") }
                for hull in trucks where hull.push(p, radius: Float(r) - 0.02) != p {
                    fail("truck", "\(a.id) \(p) vs \(hull.center)") } }
            previous = current
            let walkers = world.crews.filter { $0.role.isWalker }
            for (i, giant) in walkers.enumerated() {
                let p = giant.position(world.alpha), r = CGFloat(giant.body.kind.trait.radius)
                for car in fleet where abs(giant.height(world.alpha) - car.surfaceZ) < 2 && car.groundFootprint.cityDistance(to: p) < r - 0.01 {
                    fail("giant vehicle", "\(giant.role) \(p) vs \(car.id) \(car.worldPosition)") }
                for hull in trucks where hull.center.cityDistance(p) < r + hull.style.width / 2 {
                    fail("giant truck", "\(giant.role) \(p) vs \(hull.center)") }
                for actor in frame.agents where actor.opacity > 0 && !actor.shelteredIndoors && !actor.afloat && actor.remains == nil && abs(actor.z - giant.height(world.alpha)) < 2 {
                    let foot = CGPoint(x: actor.x, y: actor.y)
                    if foot.cityDistance(p) < r + 0.26 { fail("giant pedestrian", "\(giant.role) \(p) vs \(actor.id) \(foot)") } }
                for other in walkers.prefix(i) where p.cityDistance(other.position(world.alpha)) + 0.01 < CityScale.kaijuReach + CityScale.titanReach {
                    fail("giants", "\(p) \(other.position(world.alpha))") }
                motion.nearby(p.citySquare(r)) { _, box in
                    if box.maxZ > giant.height(world.alpha) + 0.55 && box.footprint.cityDistance(to: p) < r - 0.01 {
                        fail("giant building", "\(giant.role) \(p) \(box)") } } }
            guard settled else { return }
            for plot in scape.plots {
                // Healthy reservations have a staffed cordon with zero infection, not an outbreak.
                if plot.node.plannedMaintenance && !plot.node.cityOutage && (plot.mode == .closed || frame.directives.ruinTiers[plot.id] != nil || (world.containments[plot.id]?.strength ?? 0) > 0) {
                    fail("reservation", plot.id) }
                if plot.node.plannedMaintenance, !plot.node.cityOutage, !plot.isCivic, plot.mode == .lit,
                   world.plots[plot.id]?.allocated != true { fail("unpowered tenant", plot.id) }
                guard plot.isCivic else { continue }
                guard let pose = frame.sitePoses[plot.id] else { fail("missing deck", plot.id); continue }
                if plot.node.cityOutage {
                    if pose.powered || pose.wreck < 0.5 || pose.tilt == .zero { fail("wreck", plot.id) }
                } else if plot.mode != .unknown {
                    let busy = (plot.facts.cpuFraction ?? 0) > 0 || (plot.facts.ramFraction ?? 0) > 0 || plot.facts.jobs.contains(where: \.holdsAllocation)
                    if busy ? !pose.powered || pose.deckZ <= pose.site.restingDeckZ : pose.h != 0 || abs(pose.deckZ - pose.site.restingDeckZ) > 0.001 || pose.tilt != .zero || pose.wreck != 0 {
                        fail("lift", "\(plot.id) h=\(pose.h) z=\(pose.deckZ) busy=\(busy)") } } } }
    }
    private static func auditCorpus(_ options: Options) throws -> Bool {
        let root = URL(fileURLWithPath: options.outputPath, isDirectory: true)
        let manifest = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: root.appendingPathComponent("manifest.json")))
        let out = options.values["--replay-out"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("renders")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let audit = ReplayAudit(), size = options.size, bands: [ZoomBand] = [.province, .city, .street, .city, .province]
        var data = [String: ClusterSnapshot]()
        for name in manifest.snapshots { data[name] = try CityScenario.readSnapshot(root.appendingPathComponent("snapshots").appendingPathComponent(name)) }
        guard !data.isEmpty, !manifest.dates_to_test.isEmpty else { throw ArgumentError("Empty replay corpus") }
        let transitions = manifest.transitions ?? zip(manifest.snapshots, manifest.snapshots.dropFirst()).compactMap { a, b in
            let prefix = a.prefix(while: \.isNumber)
            return a.hasPrefix(prefix + "a-") && b.hasPrefix(prefix + "b-") ? [a, b] : nil }
        for season in manifest.dates_to_test { try pinned(season.dayFraction, dayOfYear: season.dayOfYear) {
            for run in manifest.snapshots.map({ [$0] }) + transitions { try autoreleasepool {
                let sim = CityWorldSimulation(); audit.previous.removeAll(keepingCapacity: true)
                var layout: (CityScape, CitySceneStaticPaths)?, date = captureDate
                for (stage, name) in run.enumerated() {
                    guard let snapshot = data[name]?.stamped(at: date) else { throw ArgumentError("Missing transition input \(name)") }
                    let scape = layout?.0.updatingActivity(from: snapshot) ?? CityScape.build(snapshot: snapshot)
                    let paths = layout?.1 ?? CitySceneStaticPaths(scape: scape)
                    layout = (scape, paths)
                    sim.reconcile(scape: scape, date: date, reduceMotion: false, observation: snapshot.fixtureObservation())
                    let system = sim.agentSystem(scape: scape, staticPaths: paths)
                    audit.context = season.label + "/" + run.prefix(stage + 1).joined(separator: "+")
                    let count = run.count == 1 ? 10 : 32
                    for tick in 0..<count {
                        let band = bands[tick % bands.count], palette = CityPalette.frame(date: date, demo: false)
                        let zoom: CGFloat = band == .province ? 1 : band == .city ? 1.8 : 2.6
                        let focus = system.crowdAnchor.cityProjection
                        var lod = CrowdLOD()
                        lod.update(.centered(on: focus, scale: zoom, in: size), size, display: 1, dt: WorldClock.dt)
                        let frame = sim.frame(scape: scape, staticPaths: paths, date: date, band: band, lod: lod, reduceMotion: false, sample: palette.sample)
                        audit.check(frame, scape, system, settled: tick == 0 && stage == 0)
                        if tick == count - 1 && stage == run.count - 1 {
                            let gpuIncident = scape.plots.first { !$0.isCivic && $0.node.cityOutage }
                            let islands = scape.plots.filter(\.isCivic)
                            let active = islands.filter { frame.sitePoses[$0.id]?.powered == true }
                            let cpu = (active.isEmpty ? islands : active).max { $0.w < $1.w }
                            let hottest = scape.plots.max { (frame.directives.world.plots[$0.id]?.compute ?? 0) < (frame.directives.world.plots[$1.id]?.compute ?? 0) }
                            let reservation = scape.plots.first { !$0.isCivic && $0.node.plannedMaintenance }
                            let focusDeck = active.count > 2 || active.isEmpty && snapshot.gpuPending.isEmpty
                            let target = gpuIncident ?? reservation ?? (focusDeck ? cpu : hottest) ?? cpu ?? scape.plots[0]
                            var point = target.footprint.cityCenter
                            var z = frame.sitePoses[target.id]?.deckZ ?? 0
                            if !focusDeck, reservation == nil, gpuIncident == nil,
                               let wave = frame.directives.world.tentacles.first { point = wave.point; z = wave.z + 3 }
                            let camera = CityCamera.centered(on: IsoProjection.project(point.x, point.y, z), scale: options.cameraScale ?? 2.6, in: size)
                            let surface = Surface(scape: scape, paths: paths, stages: sim.stages, snapshot: snapshot, size: size, scale: options.renderScale)
                            let plate = CityGroundPlate.render(surface.request(at: camera, state: frame), inspectSnow: audit.inspectSnow)
                            let image = composite(surface.renderer, date: date, frame: frame, sample: palette.sample, camera: camera, band: ZoomBand(scale: camera.scale), plate: plate, size: size, scale: options.renderScale)
                            let file = run.map { ($0 as NSString).deletingPathExtension }.joined(separator: "+") + "-" + season.label + ".png"
                            try save(image, to: out.appendingPathComponent(file)); audit.images += 1
                            if palette.sample.night > 0.95, let image {
                                var rgb = [UInt8](repeating: 0, count: 64 * 40 * 4)
                                rgb.withUnsafeMutableBytes { bytes in
                                    let ctx = CGContext(data: bytes.baseAddress, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                                    ctx?.draw(image, in: .init(x: 0, y: 0, width: 64, height: 40)) }
                                let mean = stride(from: 0, to: rgb.count, by: 4).reduce(0) { $0 + Int(rgb[$1 + 1]) } / (64 * 40)
                                if mean > 90 || mean < 4 { audit.fail("night exposure", "mean green \(mean)") } } }
                        date += WorldClock.dt }
                } } } } }
        print("replay: \(audit.images) images, \(audit.snowImages) snow plates, \(audit.ticks) ticks, \(audit.samples) human steps, max speed \(audit.maxSpeed), violations \(audit.failures)")
        return audit.failures.isEmpty }
    @discardableResult static func auditPlacement(scape: CityScape, staticPaths: CitySceneStaticPaths,
        vehicles: CityVehicleFrame? = nil, fantasy: CityFantasyLayout? = nil, carcosa: CityFantasyFrame.YellowKing? = nil,
        ruinTiers: [String: RuinTier]? = nil) -> Int {
        let occupancy = staticPaths.occupancy, plan = staticPaths.placement
        var errors = 0
        func violation(_ message: String) {
            errors += 1
            print("placement-audit VIOLATION: \(message)") }
        func check(_ rect: CGRect, _ tag: WorldSpace.Statics.Tag, _ limits: [WorldSpace.Statics.Tag: CGFloat]) {
            for item in occupancy.footprints { guard let clearance = limits[item.tag], tag != item.tag || item.rect != rect else { continue }
                let dx = max(item.rect.minX - rect.maxX, 0, rect.minX - item.rect.maxX)
                let dy = max(item.rect.minY - rect.maxY, 0, rect.minY - item.rect.maxY)
                if hypot(dx, dy) < clearance - 0.001 || (clearance == 0 && rect.intersects(item.rect)) {
                    violation("\(tag) at \(rect) vs \(item.tag) at \(item.rect)") } }
            for shape in occupancy.polygons { guard let gap = limits[shape.tag] else { continue }
                if shape.intersects(rect: rect.insetBy(dx: 0.001 - gap, dy: 0.001 - gap)) {
                    violation("\(tag) at \(rect) vs \(shape.tag)") } } }
        func surface(_ rect: CGRect, _ z: CGFloat) {
            if CityPlacementResolver.surfaceZ(of: rect, scape: scape, occupancy: occupancy) != z {
                violation("Wrong elevation \(z) at \(rect)") } }
        for prop in plan.props { let rect = prop.rotatedFootprintRect
            check(rect, .prop, WorldSpace.Statics.propBlockers)
            surface(rect, prop.z) }
        let control = scape.trafficControl
        let signals = control.controls.filter { $0.kind == .signal }.flatMap(\.approaches)
        if plan.trafficSignals.map(\.approach).sorted() != signals.sorted() ||
            plan.stopSigns.count != control.stopApproachCount { violation("Missing traffic poles") }
        for rect in plan.trafficSignals.map(\.footprint) + plan.stopSigns.map(\.footprint) {
            check(rect, .lamp, CityPlacementResolver.trafficPostBlockers)
            surface(rect, 0) }
        let slabs = occupancy.footprints.filter { $0.tag == .plot }
        func street(_ rect: CGRect, _ z: CGFloat, parked: Bool) { if parked { check(rect, .parkedCar, WorldSpace.Statics.parkedCarBlockers) }
            if z != 0 || slabs.contains(where: { $0.rect.intersects(rect) }) { violation("Off street: \(rect)") } }
        for spot in plan.fleetSpots.values { street(spot.footprint, spot.surfaceZ, parked: true) }
        for spot in plan.commuteSpots.values.joined() { street(spot.footprint, spot.surfaceZ, parked: true) }
        if let vehicles {
            for car in vehicles.commuteByPlotID.values.joined() {
                street(car.groundFootprint, car.surfaceZ - CityBridge.shared.surfaceZ(at: car.worldPosition), parked: false) }
            for unit in vehicles.ambient where unit.response != nil { let body = unit.groundFootprint
                street(body, unit.surfaceZ, parked: false)
                vehicles.forEachRoadVehicle { other in
                    if other.id != unit.id && body.intersects(other.groundFootprint) { violation("Response vehicle \(unit.id) overlaps \(other.id)") } } } }
        let gaps = Dictionary(uniqueKeysWithValues: CityWorldDirector.meadowActivityBlockers.map { ($0, CityFantasySites.siteGap) })
        for site in plan.fantasy.footprints { check(site.rect, .activity, gaps) }
        fantasy?.eldritchViolations(bounds: staticPaths.groundWorldBounds).forEach(violation)
        if let king = carcosa { let court = scape.plots.first { $0.id == king.plotID }.flatMap { plot in
                (ruinTiers?[plot.id] ?? RuinTier.tier(for: plot))?.dark == true
                    ? CityCarcosaCourt(plot: plot, world: staticPaths.worldLayout, occupancy: occupancy) : nil }
            if court != king.court { violation("Carcosa has no dry drained courtyard on \(king.plotID)") }
            else { for beat in 0..<4 {
                let stage = CityVoxelEldritch.theaterModel(beat).worldBox(at: king.court.center, z: king.floor)
                let body = CityVoxelEldritch.yellowKingModel(beat).worldBox(at: king.court.throne, z: king.z)
                if stage.minZ != king.floor || !king.footprint.cityInset(-0.001).contains(stage.footprint)
                    || !king.footprint.contains(body.footprint) || body.minZ <= king.court.paving {
                    violation("Carcosa pose \(beat) leaves its grounded courtyard on \(king.plotID)") } } } }
        errors += CityVoxelCivic.auditPlacement(scape: scape) + CityVoxelTerrain.auditHills(staticPaths: staticPaths)
        errors += CanyonTerrain.auditPlacement(plots: scape.plots, terrain: staticPaths.canyon)
        print("placement-audit: \(plan.props.count) props, total violations=\(errors)")
        return errors }
    private static func shamblerFocus(_ agents: [CityAgentFrame]) -> CGPoint? {
        agents.first { $0.state == .shambleZombie || $0.state == .mutateBurst || $0.state == .climb }
            .map { IsoProjection.project($0.x, $0.y, $0.z + 0.5) } }
    private static func fantasyFocus(_ fantasy: CityFantasyFrame, kaiju: CityWorldDirector.KaijuPose,
                                     agents: [CityAgentFrame], showcase: CityFantasyShowcase?) -> CGPoint? {
        switch showcase {
        case .alien: return fantasy.alien.map { IsoProjection.project($0.landing.center.x, $0.landing.center.y, 3) }
        case .meteor: return fantasy.meteor.map { IsoProjection.project($0.site.x, $0.site.y, 3) }
        case .zombies: return shamblerFocus(agents); case .kaijuBeam: return kaiju.strikeFocus
        case .golemWard:
            let p = fantasy.golem.center
            return IsoProjection.bounds(CityVoxelTitan.resting.silhouette, at: IsoProjection.project(p.x, p.y, CityVoxelGolemMeadow.floorZ)).cityCenter
        case .dragon: return fantasyHoverPoint(fantasy, agents: agents, kind: .dragon)
        case .cthulhu: return fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 10) }
        case .yellowKing: return fantasyHoverPoint(fantasy, agents: agents, kind: .yellowKing)
        case .eldritch:
            return [
                fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 5) },
                fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z) }, IsoProjection.project(kaiju.x, kaiju.y, 10),
                IsoProjection.project(fantasy.golem.center.x, fantasy.golem.center.y, 3),
            ].reduce(CGRect.null) { bounds, p in p.map { bounds.union(CGRect(origin: $0, size: .zero)) } ?? bounds }.cityCenter
        case nil:
            return fantasyFocus(fantasy, kaiju: kaiju, agents: agents, showcase: .yellowKing) ?? fantasyFocus(fantasy, kaiju: kaiju, agents: agents, showcase: .cthulhu)
                ?? fantasy.meteor.map { IsoProjection.project($0.site.x, $0.site.y, 4) } } }
    /// Projected point over a mythic entity.
    private static func fantasyHoverPoint(_ fantasy: CityFantasyFrame, agents: [CityAgentFrame], kind: CityFantasyKind) -> CGPoint? {
        switch kind {
        case .cthulhu:
            return fantasy.cthulhu.map {
                IsoProjection.project($0.site.x, $0.site.y, $0.elevation
                    + ($0.stage == .risen ? CityVoxelEldritch.cthulhuHeight * 0.5 : 0.8)) }
        case .yellowKing:
            return fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z + CityVoxelEldritch.yellowKingHeight * 0.5) }
        case .meteor: return fantasy.meteor.map { IsoProjection.project($0.site.x, $0.site.y, 0.3) }
        case .dragon: return fantasy.dragon.map { IsoProjection.project($0.x, $0.y, $0.z) }
        case .alien: return fantasy.alien?.scouts.first.map { IsoProjection.project($0.x, $0.y, $0.z + 0.3) }
        case .zombie: return shamblerFocus(agents)
        case .fairyRing: return fantasy.fairy.map { IsoProjection.project($0.center.x, $0.center.y, 0.15) } } }
    private static func render(options: Options, video: Bool) throws {
        let paletteFrame = CityPalette.frame(date: options.date, demo: false)
        let shot = options.scenario, drill = CityScenario.drills[shot], scenario = shot == "w36-kaiju-crush" ? "idle" : drill?.source ?? shot, finish = CityScenario.handoffPlots[scenario] != nil
        let fireDrill = scenario == "w29-fire" && drill == nil
        let cycle = options.isCycle ? CityRenderBenchmark.Cycle(start: options.date - options.preRoll) : nil
        let director = cycle?.director ?? CityWorldSimulation()
        director.airOverride = options.airCelsius
        let leadTime = options.preRoll > 0 || drill != nil ? options.preRoll : (options.arrivals == nil ? 10 : 3.5)
        let observedAt = options.date - (scenario == "shroud" ? 190 : leadTime)
        var prior: ClusterSnapshot?
        var snapshot = try cycle?.snapshot ?? CityScenario.replay(scenario, at: options.date, prior: &prior, ledger: director.siteLedger, observedAt: observedAt)
        if cycle == nil {
            if options.flags.contains("--city-healthy") { snapshot = CityScenario.healthySnapshot(snapshot) }
            if let node = options.values["--city-drain"] ?? (options.fantasy == .zombies ? snapshot.nodes.first?.name : nil) {
                snapshot = try CityScenario.drainedSnapshot(snapshot, node: node) }
            if let seconds = options.jobElapsedSeconds { snapshot = CityScenario.withRunningElapsed(snapshot, seconds: seconds) } }
        var scape = cycle?.scape ?? CityScape.build(snapshot: snapshot)
        let requestedSubjects = options.values["--city-subject-plots"]
        let hasSubjects = cycle == nil && (requestedSubjects != nil || shot.hasPrefix("w33-")
            || ["w32-green-continuum", "w32-allocated-underused", "w32-down-curve", "w32-camp-laidoff"].contains(shot))
        let subjectCamp = hasSubjects && (shot.hasSuffix("-camp-laidoff") || options.focuses("camp"))
        let names = Set((requestedSubjects ?? options.values["--city-focus"] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) })
        let subjectPlots: Set<String> = hasSubjects ? Set(scape.plots.lazy.filter { names.isEmpty || names.contains($0.id) || names.contains($0.node.name) }.map(\.id)) : []
        if requestedSubjects != nil, !hasSubjects || names.isEmpty || !names.allSatisfy({ name in scape.plots.contains { $0.id == name || $0.node.name == name } }) {
            throw ArgumentError("--city-subject-plots requires a non-cycle capture and valid comma-separated plot IDs or host names") }
        let staticPaths = cycle?.paths ?? CitySceneStaticPaths(scape: scape, subjectPlots: subjectPlots, subjectCamp: subjectCamp)
        func primaryCamp(_ roster: LaborLedger.Camps) -> Int? {
            staticPaths.campgrounds.indices.max { roster.count($0) < roster.count($1) } }
        let idleHours = [0.0, 0.5, 6, 24, 168], milestones = scenario == "lifecycle" ? [18, 23, 29, 35] : [4, 9, 14, 20]
        func observe(_ input: ClusterSnapshot, in world: CityScape, settled: Bool, crashes: [Crash] = []) {
            if scenario == "incidents" || scenario != "w32-down-curve" && (options.fantasy == .yellowKing || options.fantasy == .eldritch) {
                for p in world.plots where RuinTier.tier(for: p)?.dark == true { director.siteLedger.inject(p.id, down: 86_400) } }
            director.reconcile(scape: world, date: input.generatedAt, reduceMotion: settled, identity: options.identity,
                observation: input.fixtureObservation(crashes: crashes, kaijuStrike: fireDrill && input.generatedAt >= observedAt,
                    islandDrill: ["outbreak", "w29-fire"].contains(scenario) && input.generatedAt >= observedAt)) }
        // Seed the incident, not the response. All movement, damage, wall work and arrivals use live ticks.
        switch shot {
        case _ where shot.hasPrefix("w44-") && ["hospital", "triage", "ambulance", "overflow"].contains(where: shot.contains):
            let count = shot.contains("triage") || shot.contains("overflow") ? 84 : 0
            seedMedical(director, scape: scape, paths: staticPaths, overload: count, age: count == 0 ? 0 : 3600)
        case _ where shot.hasPrefix("w43-parking") || shot.hasPrefix("w43-freight"):
            let labor = director.crewLedger.labor
            var imported = false
            director.benchmarkInputs = { world, _ in
                guard !imported, world.fleet != nil else { return }; imported = true
                world.fleet?.replayParking(elapsed: CityScenario.fixtureAge(shot, fallback: 3 * 3600), population: labor.cap)
            }
        case "w36-kaiju-crush":
            guard let junction = scape.trafficControl.controls.first(where: { $0.kind == .signal })?.intersection.point else { throw ArgumentError("No crossing in scene") }
            let pose = CityWorldDirector.KaijuPose(x: junction.x, y: junction.y, heading: -1, bob: 0, step: 0, stride: 0)
            let p = KaijuRig(pose, still: false).footContact(near: true)
            var traffic = CityVehicleSystem()
            traffic.park("demo-sedan", at: p.cityShift(.init(dx: 1, dy: 0), 1.7))
            let agents = director.agentSystem(scape: scape, staticPaths: staticPaths)
            director.benchmarkInputs = { w, inputs in
                if w.clock.step == 1 { agents.evacuate(at: p.cityShift(.init(dx: 1, dy: 0), 3.5), count: 60, incident: "plaza") }
                guard w.clock.step >= 3 else { return }
                w.stageKaiju(pose, lure: nil)
                w.latch(pose: pose, plots: [], showcase: nil, crater: nil)
                inputs.crashes += traffic.takeCrushed(w.motion.planted, field: w.field) }
        case "w32-corpses", "w32-truck-reinforcement", "w32-heli-reinforcement":
            var hit = false
            director.benchmarkInputs = { w, _ in
                if shot == "w32-heli-reinforcement", w.clock.step == 1, let island = w.field.islands.sorted().last { w.seedZone(island, strength: 1) }
                guard !hit, let b = w.motion.bodies.first(where: { $0.kind == .rifle && !$0.winching && $0.surface == .ground && $0.hp > 0
                    && (w.crews[$0.slot].air != nil) == (shot == "w32-heli-reinforcement") }) else { return }
                w.motion.impulses.append(.init(o: b.p, dir: nil, radius: 0.6, force: 0, damage: b.hp, body: b.id)); hit = true }
        case "w32-spill-overwhelm":
            let ids = ["n15", "n16", "n8"].map { scape.allocations.plotIDsByHost[$0]!.first! }
            director.benchmarkInputs = { w, _ in if w.clock.step == 1 { for id in ids { w.seedZone(id, strength: 1) } } }
        case "w32-embers", "w32-moss-fire-scorch":
            let r = scape.plots[0].footprint, wind = simd_normalize(SIMD2<Float>(1, -0.48))
            director.benchmarkInputs = { w, input in
                input.wind = w.wind == wind ? nil : wind
                if w.clock.step == 25 { for i in w.field.cells(in: r) where w.field.moss[i] >= 128 && w.field.center(i).x < r.minX + r.width / 4 { w.ignite(i) } } }
        case "w32-wall-tiers", "w32-wall-breach":
            let plot = scape.plots[0], id = plot.id
            director.benchmarkInputs = { w, _ in
                guard w.clock.step == 1, let ord = w.field.ordinal[id] else { return }
                w.seedZone(id, strength: shot == "w32-wall-tiers" ? 0 : 1)
                let front = w.field.cordon(id, stop: plot.footprint.cityCenter, heading: .zero).0.filter { w.field.center($0).y >= plot.footprint.maxY + 1 - w.field.cell }.sorted()
                let hp: [UInt8] = shot == "w32-wall-tiers" ? [64, 128, 255, 219] : [255]
                for (k, i) in front.enumerated() { w.field.setWall(i, hp[k % hp.count]) }
                guard shot == "w32-wall-breach", !front.isEmpty else { return }
                let p = w.field.center(front[front.count / 2]), z = Float(w.field.plotZ[Int(ord)])
                w.motion.rebuildBarriers(w.field, changed: front)
                w.motion.spawned[ord] = 2; w.motion.spawnedAt[ord] = w.clock.step
                for x: Float in [-0.3, 0.3] { w.motion.spawn(.zombie, ord, .init(Float(p.x) + x, Float(p.y) - 1.2, z)) }
                w.motion.spawn(.runner, ord, .init(Float(p.x), Float(p.y) + 1.3, 0)) }
        case "wall-fire", "ruin-repair":
            let plot = scape.plots.first { !$0.isCivic }!
            var climber = false
            director.benchmarkInputs = { w, _ in
                let ord = w.field.ordinal[plot.id]!, range = w.motion.boxRange[Int(ord)]
                guard let wall = w.motion.boxes[range].last else { return }
                let point = CGPoint(x: wall.maxX - 0.01, y: wall.footprint.midY)
                if w.clock.step == 1 {
                    func distance(_ k: Int) -> CGFloat { plot.buildings[k].footprint(at: plot.footprint.origin).cityCenter.cityDistance(wall.footprint.cityCenter) }
                    let id = BuildingID(plotID: plot.id, slot: plot.buildings.indices.min { distance($0) < distance($1) }!)
                    if scenario == "ruin-repair" { w.damage(id, by: 1) }
                    else { w.strike(id, at: point, z: wall.minZ + 0.9, origin: plot.footprint.origin) } }
                if !climber, scenario == "wall-fire", w.clock.step >= 14, w.crews.contains(where: { $0.role == .fire && $0.phase == .rolling }) {
                    let start = SIMD3(Float(wall.maxX - 1.95), Float(wall.maxY + 0.31), Float(w.field.plotZ[Int(ord)]))
                    guard w.motion.standable(start, w.field) else { return }
                    w.motion.spawn(.zombie, ord, start); climber = true
                    var b = w.motion.bodies.last!
                    _ = w.motion.climb(&b, w.clock.step, w.field)
                    w.motion.bodies[w.motion.bodies.count - 1] = b } }
        default: break }
        var nextPoll = 1.0
        func fixtureFrame(_ date: Date, _ band: ZoomBand, _ palette: CityPaletteFrame) -> CityFrameState {
            let elapsed = date.timeIntervalSince(observedAt)
            if fireDrill, elapsed >= 3, nextPoll == 1, let state = director.worldState,
               let firefighter = state.motion.bodies.first(where: { $0.kind == .fireman }) {
                let f = state.field, p = CGPoint(x: CGFloat(firefighter.p.x), y: CGFloat(firefighter.p.y))
                if let cell = f.cells(in: p.citySquare(6)).filter({ f.flags[$0] & WorldField.road != 0 })
                    .min(by: { f.center($0).cityDistance(p) < f.center($1).cityDistance(p) }) {
                    nextPoll = .infinity; snapshot.stamp(at: date)
                    observe(snapshot, in: scape, settled: false, crashes: [.init(cell: cell, id: "drill-wreck", ignites: true)]) } }
            if scenario == "w43-conduit-cascade", elapsed >= 10, nextPoll == 1 {
                nextPoll = .infinity
                if let name = snapshot.nodes.first(where: { $0.jobs.contains(where: { $0.id == "fabric-run" }) })?.name,
                   var host = snapshot.telemetry?.nodes[name] {
                    for i in host.devices.indices { host.devices[i].throttleMask = 0x60; host.devices[i].clockMHz = 800 }
                    snapshot.telemetry?.nodes[name] = host
                }
                snapshot.stamp(at: date); observe(snapshot, in: scape, settled: false)
            }
            if scenario == "w32-camp-laidoff", date >= options.date + 1, nextPoll == 1 {
                nextPoll = .infinity; snapshot = CityScenario.decaySnapshot(date: date, used: 3, count: 8)
                scape = scape.updatingActivity(from: snapshot); observe(snapshot, in: scape, settled: false) }
            if finish, elapsed >= nextPoll {
                if scenario != "handoff", let k = milestones.lastIndex(where: { Double($0) <= elapsed && Double($0) >= nextPoll }) {
                    for p in scape.plots where p.mode == .vacant { director.siteLedger.inject(p.id, idle: idleHours[k + 1] * 3600) } }
                nextPoll = floor(elapsed) + 1
                if elapsed >= CityWorldDirector.handoffDelay, let prior, CityScenario.promoteHandoff(&snapshot, prior: prior) {
                    scape = scape.updatingActivity(from: snapshot) }
                snapshot.stamp(at: date)
                observe(snapshot, in: scape, settled: false) }
            return options.weatherFrame(director, scape, staticPaths, date: date, band: band, sample: palette.sample,
                fantasy: scenario == "w29-gpu" ? .zombies : options.fantasy) }
        if cycle == nil {
            snapshot.stamp(at: observedAt)
            if let prior = prior?.stamped(at: observedAt - 12) {
                let before = scape.updatingActivity(from: prior)
                observe(prior, in: before, settled: true)
                _ = director.frame(scape: before, staticPaths: staticPaths, date: prior.generatedAt, band: .city, reduceMotion: true) }
            let delays = scenario == "decay" ? [4, 3, 2, 1] : ["shift", "stalled"].contains(scenario) ? [32, 16] : []
            for delay in delays { let instant = observedAt - Double(delay)
                var poll = scenario == "decay" ? CityScenario.decaySnapshot(date: instant, used: delay + 1, count: 8) : scenario == "shift" ? CityScenario.shiftSnapshot(date: instant) : snapshot
                poll.stamp(at: instant)
                observe(poll, in: scenario == "decay" ? scape.updatingActivity(from: poll) : scape, settled: true) }
            if let name = options.arrivals { var before = snapshot.stamped(at: observedAt - 6.5)
                guard let index = before.nodes.firstIndex(where: { $0.name == name && !$0.jobs.isEmpty }) else {
                    throw ArgumentError("No jobs to replay on \(name)") }
                before.nodes[index].jobs = []
                observe(before, in: CityScape.build(snapshot: before), settled: false) }
            if scenario == "decay" || scenario == "canyon" {
                for p in scape.plots where p.mode == .vacant {
                    director.siteLedger.inject(p.id, idle: idleHours[scenario == "canyon" ? 4 : (p.gpuIndex - 2).clamped(to: 0...4)] * 3600) } }
            observe(snapshot, in: scape, settled: false)
            if shot.contains("shanty") {
                let age = CityScenario.fixtureAge(shot, fallback: 2_592_000, strictSuffix: true)
                for person in director.crewLedger.labor.people.values where person.releasedFrom != nil { person.jobless.seed(age) }
            }
            if options.fantasy == .eldritch { director.triggerUFOInvestigate(at: options.date - 6) }
            if options.preRoll > 0 || options.arrivals != nil {
                for i in 0..<Int(ceil(leadTime * 12)) { _ = fixtureFrame(observedAt + Double(i) / 12, .city, paletteFrame) }
            } else if options.fantasy != nil { for offset in fantasyWarmup { _ = fixtureFrame(options.date + offset, .province, paletteFrame) }
            } else if scenario == "incidents" { for i in -16..<0 { _ = fixtureFrame(options.date + Double(i) / 8, .city, paletteFrame) } } }
        func tick(_ elapsed: Double, _ band: ZoomBand, _ palette: CityPaletteFrame) -> CityFrameState {
            guard let cycle else { return fixtureFrame(options.date + elapsed, band, palette) }
            let frame = cycle.frame(options.preRoll + elapsed, band: band)
            (scape, snapshot) = (cycle.scape, cycle.snapshot)
            return frame }
        var camera = Self.fittedCamera(scape, staticPaths, in: options.size)
        let viewportCenter = CGPoint(x: options.size.width / 2, y: options.size.height / 2)
        func centerCamera(on point: CGPoint) { camera = .centered(on: point, scale: camera.scale, in: options.size) }
        if let fixedScale = options.cameraScale {
            camera = .centered(on: camera.invert(viewportCenter),
                scale: fixedScale.clamped(to: CityCamera.minimumScale...CityCamera.scaleRange.upperBound), in: options.size)
        } else if options.zoom != 1 { camera.zoom(by: options.zoom, anchor: viewportCenter) }
        let overview = camera, band = ZoomBand(scale: camera.scale), frame = tick(0, band, paletteFrame)
        if scenario.hasSuffix("-green-continuum") {
            let counts = scape.plots.map { CitySiteSuccession.trees(for: $0, green: director.sites[$0.id]?.green ?? 0).count }
            print("succession.trees", Dictionary(uniqueKeysWithValues: zip(scape.plots.map(\.id), counts)))
            guard counts.count == 6, counts.allSatisfy({ $0 == 0 }) else { throw ArgumentError("Idle site grew canopy: \(counts)") } }
        if scenario.hasSuffix("-camp-laidoff"), primaryCamp(director.campground).map(director.campground.count) != 6 { throw ArgumentError("Expected three tents") }
        if let focusNode = options.values["--city-focus"] ?? drill?.node {
            guard let plot = scape.plots.first(where: { $0.id == focusNode || $0.node.name == focusNode }) else {
                throw ArgumentError("No plot matches --city-focus \(focusNode)") }
            let deck = plot.isCivic ? frame.sitePoses[plot.id]?.deckZ : nil
            centerCamera(on: IsoProjection.project(plot.footprint.midX, shot.hasPrefix("w32-wall-") ? plot.footprint.maxY : plot.footprint.midY, deck ?? 0)) }
        if options.focuses("port") { let pier = CityVoxelWaterfront.pivot, berth = CityVehicleSystem.ferryDock.mooring
            centerCamera(on: IsoProjection.project((pier.x + berth.x) / 2, (pier.y + berth.y) / 2)) }
        if options.focuses("camp"), let k = primaryCamp(director.campground) { centerCamera(on: staticPaths.campgrounds[k].center.cityProjection) }
        if options.focuses("titan"), let p = fantasyFocus(frame.fantasy, kaiju: frame.kaiju, agents: frame.agents, showcase: .golemWard) { centerCamera(on: p) }
        if options.focuses("fantasy"), let point = fantasyFocus(frame.fantasy, kaiju: frame.kaiju, agents: frame.agents, showcase: options.fantasy) { centerCamera(on: point) }
        else if options.focuses("ufo") { centerCamera(on: IsoProjection.project(frame.ufo.x, frame.ufo.y, frame.ufo.altitude * 0.45)) }
        else if options.focuses("kaiju") { centerCamera(on: IsoProjection.project(frame.kaiju.x, frame.kaiju.y, 8)) }
        else if options.focuses("balloon") {
            let a = CityRenderer.balloonAnchor(model: frame.balloon, bounds: staticPaths.groundWorldBounds)
            centerCamera(on: IsoProjection.project(a.x, a.y, a.z)) }
        func target(_ query: String, traffic: Bool) throws -> CGPoint {
            let parts = query.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let kind = String(parts[0]), index = parts.count == 2 ? Int(parts[1]) ?? 0 : 0
            if traffic { let points: [CGPoint] = switch kind {
                case "signal": scape.trafficControl.controls.filter { $0.kind == .signal }.map(\.intersection.point)
                case "bridge": [CGPoint(x: CityBridge.deck.midX, y: CityBridge.deck.midY)]
                case "stop": staticPaths.placement.stopSigns.map(\.position)
                default: [] }
                if points.indices.contains(index) { return IsoProjection.project(points[index].x, points[index].y, 0.6) }
            } else { let matches = scape.plots.compactMap { staticPaths.placement.activities[$0.id] }.filter { "\($0.kind)" == kind }
                if matches.indices.contains(index) { let a = matches[index]; return IsoProjection.project(a.x, a.y, a.z + 0.7) } }
            throw ArgumentError("No matching focus target: \(query)") }
        if let query = options.values["--city-focus-activity"] { centerCamera(on: try target(query, traffic: false)) }
        if let query = options.values["--city-focus-traffic"] { centerCamera(on: try target(query, traffic: true)) }
        var stages = director.stages
        // Hold massing constant for state comparisons.
        if CityScenario.scenarioPlots[shot]?.inDemo == true { stages = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, 10) }) }
        if ProcessInfo.processInfo.environment["CITY_PLACEMENT_AUDIT"] != nil {
            auditPlacement(scape: scape, staticPaths: staticPaths, vehicles: frame.vehicles,
                           fantasy: director.fantasyLayout(scape: scape, staticPaths: staticPaths),
                           carcosa: frame.fantasy.yellowKing, ruinTiers: frame.directives.ruinTiers) }
        if let id = options.values["--city-focus-agent"] {
            let parts = id.split(separator: "#", maxSplits: 1), pose = parts.first.map(String.init) ?? id
            let ordinal = parts.count > 1 ? Int(parts[1]) ?? 0 : 1
            let matches = frame.agents.filter { $0.opacity > 0.5 && (pose == "hoist" ? $0.scaffoldLift != nil : $0.state.rawValue == pose) }
            guard let agent = frame.agents.first(where: { $0.id == id })
                ?? (ordinal > 0 && ordinal <= matches.count ? matches[ordinal - 1] : nil) else {
                throw ArgumentError("No agent \(id). Available: \(frame.agents.map { "\($0.id):\($0.state.rawValue)" }.joined(separator: ", "))") }
            centerCamera(on: IsoProjection.project(agent.x, agent.y, agent.z + 0.75)) }
        let focus = options.values["--city-focus-live"] ?? drill?.live ?? ["hospital", "ambulance"].first(where: options.focuses)
        let track = try focus.flatMap { $0 == "overview" ? nil : try liveFocus($0, frame, scape, staticPaths) }
        if focus == "overview" { camera = overview }
        if let point = track?(frame) { centerCamera(on: point) }
        if let center = options.cameraCenter { centerCamera(on: center) }
        let sweep = options.values["--city-sweep-to"]; let endFocus = try sweep.map { try liveFocus($0, frame, scape, staticPaths) }
        let cameraSnapshot = camera
        let queuePlot = options.values["--city-queue-hud"].flatMap { name in scape.plots.first { $0.node.name == name } }
        func makeSurface(interacting: Bool) -> Surface {
            Surface(scape: scape, paths: staticPaths, stages: stages, interacting: interacting,
                    snapshot: snapshot, size: options.size, scale: options.renderScale) }
        var surface = makeSurface(interacting: false)
        func refreshRenderer(interacting: Bool) { if cycle != nil || finish || prior != nil { stages = director.stages }
            if surface.renderer.scape.observationID != scape.observationID || surface.renderer.isInteracting != interacting {
                surface = makeSurface(interacting: interacting)
            } else { surface.renderer.densityStages = stages } }
        var plate: CityBaseFrame?, trace = Data(), loggedWorld: WorldSnapshot?, auditedElapsed = 0.0, loggedViolations = Set<String>()
        let captureMap = ProcessInfo.processInfo.environment["CITY_CAPTURE_MAP"], audit = captureMap == "1" ? TourCheck.Audit() : nil
        func image(_ index: Int, _ count: Int) throws -> CGImage {
            let u = Double(index) / Double(max(1, count - 1))
            guard let end = options.endFraction else { return try renderFrame(index, count, u) }
            return try CityPalette.$pinnedDayFraction.withValue(options.dayFraction + (end - options.dayFraction) * u) {
                try renderFrame(index, count, u) } }
        func renderFrame(_ index: Int, _ count: Int, _ u: Double) throws -> CGImage {
            let elapsed = options.speed * Double(index) / Double(options.fps), date = options.date + elapsed
            if let endFocus, let goal = endFocus(frame) { let pan = Curve.ease((u - 0.12) / 0.76)
                let start = cameraSnapshot.invert(viewportCenter), wide = min(1.04, cameraSnapshot.scale)
                camera.scale = wide + (cameraSnapshot.scale - wide) * Curve.ease(abs(2 * u - 1))
                centerCamera(on: CGPoint(x: start.x + (goal.x - start.x) * pan, y: start.y + (goal.y - start.y) * pan)) }
            let band = ZoomBand(scale: camera.scale), palette = CityPalette.frame(date: date, demo: false)
            while let audit, auditedElapsed + WorldClock.dt < elapsed {
                auditedElapsed += WorldClock.dt
                audit.checkFrame(tick(auditedElapsed, band, palette)) }
            let state = index == 0 ? frame : tick(elapsed, band, palette), w = state.directives.world
            if index > 0 { refreshRenderer(interacting: sweep != nil && index + 1 < count) }
            let renderer = surface.renderer
            if let audit {
                audit.checkFrame(state); auditedElapsed = elapsed
                if w.step != loggedWorld?.step { audit.buildingParity(state, renderer) }
                func coords(_ p: SIMD3<Float>) -> [Float] { [p.x, p.y, p.z] }
                func xy(_ p: CGPoint) -> [CGFloat] { [p.x, p.y] }
                func bodies<S: Sequence>(_ entries: S) -> [[String: Any]] where S.Element == Locomotion.Body { entries.map { b in
                    let crew = b.winching ? w.crews[b.slot] : nil
                    let rendered = crew.flatMap { $0.air?.point(b.member, $0, w.field.plotZ[Int(b.plot)], w.beat) } ?? b.position(w.alpha)
                    return ["id": b.id, "kind": "\(b.kind)", "plot": b.plot == 0 ? "" : w.field.plotIDs[Int(b.plot) - 1],
                     "p": coords(b.p), "renderP": coords(rendered), "v": coords(b.v), "hp": b.hp,
                     "tactic": "\(b.tactic)", "surface": "\(b.surface)", "slot": b.slot, "member": b.member, "load": b.load, "loose": w.motion.loose(b, w.field),
                     "since": b.since, "floor": b.floor, "target": b.target, "aim": b.aim.map(coords) ?? [], "winching": b.winching, "camp": b.camp] } }
                let events: [[String: Any]] = (w.motion.events + w.motion.retirements.values.sorted { $0.body < $1.body })
                    .filter { $0.step > (loggedWorld?.step ?? -1) }.map {
                        ["kind": "\($0.kind)", "step": $0.step, "body": $0.body, "from": coords($0.from), "to": coords($0.to)] }
                let crews: [[String: Any]] = w.crews.map { c in
                    let p = c.position(w.alpha)
                    return ["id": c.id, "role": c.role.rawValue, "slot": c.slot, "phase": "\(c.phase)", "plot": c.plot,
                            "p": [p.x, p.y, c.height(w.alpha)], "target": c.target, "deployed": c.deployed, "reserve": c.reserve, "deployedMask": c.deployedMask] }
                func parcels(_ entries: [WorldState.Parcel], at step: Double) -> [[String: Any]] { entries.map { p in
                    ["p": coords(p.position(step)), "aim": p.aim.map(coords) ?? [], "zone": p.zone, "kind": "\(p.kind)",
                     "src": p.src, "t0": p.t0, "land": p.land, "cell": p.cell, "mass": p.mass] } }
                let haul: [[String: Any]] = w.wrecks.values.sorted { $0.cell < $1.cell }.map { crash in
                    ["id": crash.id, "cell": crash.cell, "tow": crash.tow, "p": xy(CityRenderer.wreckPose(crash, in: w).point)] }
                let repairs = w.plots.compactMapValues { plot -> [String: Any]? in
                    guard plot.repairing || plot.buildings.contains(where: {
                        $0.integrity < 1 || (loggedWorld?.building($0.id)?.integrity ?? $0.integrity) != $0.integrity
                    }) else { return nil }
                    return ["repairing": plot.repairing, "integrity": plot.buildings.map(\.integrity), "breaches": plot.buildings.map { $0.breaches.count }] }
                let cleared = loggedWorld.map { old in w.field.rubble.indices.compactMap { i -> [String: Any]? in
                    let before = old.field.rubble[i], after = w.field.rubble[i]
                    return before > after ? ["cell": i, "p": xy(w.field.center(i)), "from": before, "to": after] : nil } } ?? []
                let k = state.kaiju
                let row: [String: Any] = ["step": w.step, "time": w.simTime, "alpha": w.alpha, "frame": index, "events": events,
                    "bodies": bodies(w.motion.bodies.lazy.filter { !$0.prone }), "corpses": bodies(w.motion.remains), "impulseSites": w.motion.sites.map(xy), "spillCount": w.spillCount,
                    "walls": w.field.barrierBases.keys.sorted().map { [$0, Int(w.field.sealed[$0])] },
                    "parcels": ["alive": w.parcels.count, "landed": w.landed.count, "flight": parcels(w.parcels, at: Double(w.step) + w.alpha),
                                "impacts": parcels(w.landed, at: Double(w.step))] as [String: Any],
                    "audit": ["comparedSteps": audit.comparedSteps, "violations": audit.violations.subtracting(loggedViolations).sorted()] as [String: Any],
                    "wrecks": w.wrecks.keys.sorted(), "wreckPoses": haul, "crews": crews, "repairs": repairs, "rubbleDrops": cleared,
                    "craters": w.craters.keys.sorted(), "zones": w.containments.keys.reduce(into: [String: String]()) { $0[$1] = w.phase($1).map { "\($0)" } },
                    "abyss": state.fantasy.cthulhu.map { ["stage": "\($0.stage)", "site": xy($0.site)] as [String: Any] } ?? [:],
                    "kaiju": ["p": [k.x, k.y], "stride": k.stride, "phase": k.step, "feet": w.motion.feet.map(xy)] as [String: Any],
                    "thermal": k.target.map { [$0.x, $0.y, k.targetZ] } ?? []]
                trace.append(try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)); trace.append(10)
                (loggedWorld, loggedViolations) = (w, audit.violations) }
            if options.cameraCenter == nil && sweep == nil {
                if let point = track?(state) { centerCamera(on: point) }
                else if focus == nil, options.focuses("titan"), let foot = state.fantasy.golem.location {
                    centerCamera(on: IsoProjection.project(foot.x, foot.y, 5)) } }
            if let request = surface.updateRequest(at: camera, state: state, replacing: plate) {
                plate = CityGroundPlate.render(request) }
            guard let plate else { throw ArgumentError("Missing plate at frame \(index)") }
            guard let output = composite(renderer, date: date, frame: state, sample: palette.sample, camera: camera, band: band, plate: plate,
                          size: options.size, scale: options.renderScale, theme: options.theme, queuePlot: queuePlot) else { throw ArgumentError("Could not render frame \(index)") }
            return output }
        let output = URL(fileURLWithPath: options.outputPath)
        if video { try record(options, to: output, image: image) } else { try save(image(0, 1), to: output) }
        if audit != nil { try trace.write(to: output.deletingPathExtension().appendingPathExtension("combat.jsonl"), options: .atomic) }
        guard !video else { return }
        print("render-city: weather=\(frame.mood.tier) scale=\(cameraSnapshot.scale) band=\(band)")
        if captureMap != nil { for p in scape.plots { print("\(p.id): \(p.footprint.cityCenter) \(frame.activityText(for: p.id))") }
            for car in frame.vehicles.queue { print("\(car.reasonText): \(car.worldPosition)") }
            for car in frame.vehicles.ambient where car.response != nil {
                print("response \(car.id) \(car.reasonText) \(car.incidentPlot ?? "") parked=\(car.parked) \(car.worldPosition)") }
            let world = frame.directives.world
            for k in staticPaths.campgrounds.indices { print("camp \(k) \(staticPaths.campgrounds[k].center) \(director.campground.reasonText(k))") }
            for a in frame.agents where !a.shelteredIndoors && a.opacity > 0 {
                print("agent \(a.id) \(a.state) \(a.infectionOrigin ?? a.plotID ?? "-") \(a.x),\(a.y),\(a.z) \(a.reasonText)") }
            for c in world.crews where c.air != nil { print("\(c.id) \(c.phase) \(c.plot) \(c.position(world.alpha)) \(c.air!)") }
            for (id, zone) in world.containments {
                if let phase = world.phase(id) { print("cordon \(id) \(phase) walls=\(zone.blueprint.count { world.field.sealed[$0] > 0 })/\(zone.blueprint.count) cells=\(zone.cells.count)") } }
            for event in world.log.events { print("world \(event)") }
            for stop in CityRenderBenchmark.stops(frame, scape, staticPaths) { print("stop \(stop.kind) \(stop.id) \(IsoProjection.unproject(stop.focus))") }
            for fire in world.fires { print("fire \(fire.plotID) \(fire.point) intensity=\(fire.intensity) mass=\(fire.mass)") }
            print("construction \(world.plots.filter { $0.value.life == .foundations }.keys.sorted()) occupied rooms \(frame.occupiedRooms.count)")
            let f = frame.fantasy
            print("kaiju \(frame.kaiju.x),\(frame.kaiju.y) beam \(f.kaiju.skyBeam) target \(String(describing: f.kaiju.target)) z \(frame.kaiju.targetZ) \(String(describing: frame.kaiju.strike))")
            print("UFO \(frame.ufo.x),\(frame.ufo.y) z=\(frame.ufo.altitude) golem \(f.golem.center)")
            print("rim \(String(describing: f.cthulhu?.site)) king \(String(describing: f.yellowKing)) meteor \(String(describing: f.meteor))") }
        if options.benchFrames > 0 {
            benchmarkFrames(options: options, camera: cameraSnapshot, band: band, paletteFrame: paletteFrame) { elapsed in
                let state = tick(elapsed, band, paletteFrame)
                refreshRenderer(interacting: true)
                return (state, surface) } } }
    fileprivate static func fittedCamera(_ scape: CityScape, _ paths: CitySceneStaticPaths, in size: CGSize) -> CityCamera {
        CitySceneView.fitCamera(to: CitySceneView.framedWorldBounds(scape: scape, staticPaths: paths), in: size) }
    /// Frame actual actors and response geometry without changing their simulation.
    private static func liveFocus(_ query: String, _ frame: CityFrameState, _ scape: CityScape, _ paths: CitySceneStaticPaths) throws -> (CityFrameState) -> CGPoint? {
        let parts = query.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let shot = parts.first.map(String.init) ?? "", scope = parts.dropFirst().first.map(String.init), world = frame.directives.world
        func match(_ id: String?) -> Bool { guard let scope else { return true }
            return scope == id || scape.plots.contains { $0.id == id && $0.node.name == scope } }
        func vehicle(_ car: CityVehicle) -> CGPoint { IsoProjection.project(car.x, car.y, car.surfaceZ + 0.7) }
        func fixed(_ point: CGPoint) -> (CityFrameState) -> CGPoint? { { _ in point } }
        switch shot {
        case "tentacles":
            if let p = world.tentacles.first { return fixed(IsoProjection.project(p.point.x, p.point.y, p.z + 4)) }
        case "fireHeli", "milHeli":
            if let c = world.crews.first(where: { $0.id == shot }),
               let plot = scape.plots.first(where: { $0.isCivic && (scope == nil ? c.plot == $0.id : match($0.id)) }) {
                let p = c.plot == plot.id && c.phase != .returning ? c.lane.end : plot.footprint.cityCenter
                return fixed(IsoProjection.project(p.x, p.y, (frame.sitePoses[plot.id]?.deckZ ?? CivicArchetype.slabHeight) + (c.role == .fire ? 5 : 7))) }
        case "thermal":
            if let strike = frame.kaiju.strike, match(strike.plotID) { return fixed(frame.kaiju.strikeFocus) }
        case "meteor":
            if let m = frame.fantasy.meteors.first(where: { match($0.plotID) }) { let entry = CityWorldDirector.meteorPosition(site: m.site, fall: 0)
                let sky = IsoProjection.project(entry.x, entry.y, entry.z), land = IsoProjection.project(m.site.x, m.site.y, 2)
                return { state in
                    let fall = state.fantasy.meteors.first { $0.plotID == m.plotID }?.fall ?? 1
                    let u = 0.53 * (1 - Curve.ss(0.05, 1, fall))
                    return CGPoint(x: land.x + (sky.x - land.x) * u, y: land.y + (sky.y - land.y) * u) } }
        case "wreck", "wall", "boat", "crater", "closure", "foundations", "reservation":
            if let stop = CityRenderBenchmark.stops(frame, scape, paths).first(where: { $0.kind == shot && match($0.id) }) { return fixed(stop.focus) }
        case "depot":
            if !world.field.depot.isNull { return fixed(world.field.depot.cityCenter.cityProjection) }
        case "airfield", "skyport":
            let shuttles = shot == "skyport"
            let pads = world.crews.compactMap { c in c.role != .ufo && (c.role == .shuttle) == shuttles ? c.air?.home : nil }
            if !pads.isEmpty { return fixed(pads.reduce(CGRect.null) { $0.union($1.citySquare(0.1)) }.cityCenter.cityProjection) }
        case "gate":
            if let gate = scape.worksGate { return fixed(gate.cityProjection) }
        case "ferry":
            return { vehicle($0.vehicles.ferry) }
        case "freight":
            if let truck = frame.vehicles.ambient.first(where: { $0.paintRow == .freightTruck && $0.loaded })
                ?? frame.vehicles.ambient.first(where: { $0.paintRow == .freightTruck }) {
                return { $0.vehicles.ambient.first(where: { $0.id == truck.id }).map(vehicle) }
            }
        case "waterfall":
            if let spill = frame.sitePoses.values.compactMap(\.waterfall).max(by: { $0.dropTexels < $1.dropTexels }) {
                let a = spill.lip, b = spill.impact
                return fixed(IsoProjection.project((a.x + b.x) / 2, (a.y + b.y) / 2, (a.z + b.z) / 2)) }
        case "fire":
            if let id = world.fires.first(where: { match($0.plotID) || scope == String($0.id) })?.id {
                return { $0.directives.world.fires.first { $0.id == id }.map { IsoProjection.project($0.point.x, $0.point.y, $0.z) } } }
        case "hospital":
            if let site = paths.hospitalSites.first { return fixed(site.door.cityProjection) }
        case "ambulance":
            if let id = world.medicine.ambulances.filter({ scope == nil || scope == $0.id }).max(by: { $0.responding < $1.responding })?.id {
                return { $0.directives.world.medicine.ambulances.first { $0.id == id }?.p.cityProjection }
            }
        case "garage":
            let point = world.fleet?.lotModels().max(by: { $0.garage.levels < $1.garage.levels })?.anchor ?? scape.parkingLots.first?.rect.cityCenter
            if let point { return fixed(point.cityProjection) }
        case "district":
            if let d = world.field.districts.filter({ match($0.id) }).max(by: { $0.stamps.count < $1.stamps.count }),
               let stamp = d.stamps.first { return fixed(stamp.center.cityProjection) }
        case "crew", "utility", "military", "tow":
            if let role = CityResponse(rawValue: (shot == "crew" ? scope : shot) ?? ""),
               let id = frame.vehicles.ambient.first(where: { $0.response == role && (shot == "crew" || match($0.incidentPlot)) })?.id {
                return { $0.vehicles.ambient.first { $0.id == id }.map(vehicle) } }
        case "commute":
            if let plot = scape.plots.first(where: { match($0.id) && frame.vehicles.commuteByPlotID[$0.id]?.contains(where: { !$0.parked }) == true }),
               let car = frame.vehicles.commuteByPlotID[plot.id]?.first(where: { !$0.parked }) {
                return { $0.vehicles.commuteByPlotID[plot.id]?.first { $0.id == car.id }.map(vehicle) } }
        case "cafe", "corgi":
            if let a = frame.agents.first(where: { $0.opacity > 0.5 && match($0.plotID)
                && (shot == "cafe" ? $0.activity == .cafe : $0.archetype == .corgi && $0.activity == .dogWalk) }) {
                return fixed(IsoProjection.project(a.x, a.y, a.z + 0.7)) }
            if shot == "cafe" {
                for plot in scape.plots where match(plot.id) {
                    if let cafe = plot.shops.first(where: { $0.kind == .cafe }) {
                        return fixed(CityPlacementResolver.cafeSeating(for: cafe).0.cityProjection)
                    }
                }
            }
        default: break }
        throw ArgumentError("No live focus target: \(query)") }
    fileprivate static func shaken(_ renderer: CityRenderer, _ camera: CityCamera, _ size: CGSize, _ display: CGFloat, _ fantasy: CityFantasyFrame) -> CityCamera {
        CityRenderer.impactCamera(camera, size: size, display: display, fantasy: fantasy, reduceMotion: renderer.reduceMotion, interacting: renderer.isInteracting) }
    /// Use the same tile, scale and road revision in every capture mode.
    @MainActor struct Surface {
        fileprivate(set) var renderer: CityRenderer
        let signature: String, size: CGSize, displayScale: CGFloat, bounds: CGRect
        init(_ renderer: CityRenderer, snapshot: ClusterSnapshot, size: CGSize, scale: CGFloat) {
            self.renderer = renderer
            signature = CityScape.geometrySignature(of: snapshot)
            self.size = size
            displayScale = scale
            bounds = CityBaseLayerPolicy.contentBounds(staticPaths: renderer.staticPaths) }
        fileprivate init(scape: CityScape, paths: CitySceneStaticPaths, stages: [String: Int], interacting: Bool = false,
                         snapshot: ClusterSnapshot, size: CGSize, scale: CGFloat) {
            self.init(CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false, densityStages: stages, isInteracting: interacting),
                      snapshot: snapshot, size: size, scale: scale) }
        func request(at camera: CityCamera, state: CityFrameState) -> CityGroundPlateRequest {
            let roads = state.roadCondition, field = state.directives.world.field
            let key = CityBaseRenderKey.make(geometrySignature: signature, viewport: size,
                displayScale: displayScale, camera: camera,
                band: ZoomBand(scale: camera.scale), grade: state.atmosphere.grade, snowEpoch: field.snowEpoch,
                content: bounds, roadConditionID: roads?.id)
            return .init(scape: renderer.scape, staticPaths: renderer.staticPaths, key: key, cameraScale: camera.scale, roadCondition: roads, snow: CitySnowSnapshot(field)) }
        fileprivate func updateRequest(at camera: CityCamera, state: CityFrameState, replacing plate: CityBaseFrame?) -> CityGroundPlateRequest? {
            let desired = request(at: camera, state: state)
            let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size)
            return CityBaseLayerPolicy.needsRequest(displayed: plate?.key, desired: desired.key, visible: visible, scale: camera.scale) ? desired : nil
        }
    }
    static func save(_ image: CGImage?, to url: URL) throws {
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw ArgumentError("PNG encoding failed: \(url.lastPathComponent)") }
        try data.write(to: url, options: .atomic) }
    /// The same frame through the engine, finished to full detail.
    private static func engineImage(_ renderer: CityRenderer, date: Date, frame: CityFrameState, sample: CityPalette.Sample, camera: CityCamera, band: ZoomBand,
                                    plate: CityBaseFrame?, size: CGSize, scale: CGFloat) -> CGImage? {
        MainActor.assumeIsolated { let (scene, input) = engineScene(renderer, date: date, frame: frame, sample: sample, camera: camera, band: band, plate: plate, size: size, scale: scale)
            return EngineStage.capture?.image(scene, input) } }
    @MainActor private static func engineScene(_ renderer: CityRenderer, date: Date, frame: CityFrameState, sample: CityPalette.Sample, camera: CityCamera, band: ZoomBand,
                                               plate: CityBaseFrame?, size: CGSize, scale: CGFloat) -> (EngineScene, CityEngineFeed.Input) {
        (EngineScene(frame: frame, date: date, colors: .init(key: CityPixelLighting.Sky.epoch(sample), sample: sample), skySample: sample,
                stages: renderer.densityStages, scape: renderer.scape, paths: renderer.staticPaths, ground: plate, camera: camera, band: band,
                viewport: size, scale: scale, still: renderer.reduceMotion, interacting: renderer.isInteracting),
                .init(scape: renderer.scape, paths: renderer.staticPaths, frame: frame, sample: sample, stages: renderer.densityStages, date: date, reduceMotion: renderer.reduceMotion,
                      density: camera.scale * scale, window: CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size))) }
    static func composite(_ renderer: CityRenderer, date: Date, frame: CityFrameState, sample: CityPalette.Sample,
                          camera: CityCamera, band: ZoomBand, plate: CityBaseFrame?, size: CGSize, scale: CGFloat,
                          theme: AppTheme = .graphite, queuePlot: CityPlot? = nil) -> CGImage? {
        let displayCamera = shaken(renderer, camera, size, scale, frame.fantasy)
        guard let image = engineImage(renderer, date: date, frame: frame, sample: sample, camera: displayCamera, band: band, plate: plate, size: size, scale: scale) else { return nil }
        guard let queuePlot, let blocker = frame.directives.telemetry.ledger.fullNodeBlocker(for: queuePlot) else { return image }
        let content = ZStack {
            Image(decorative: image, scale: scale).interpolation(.none)
            QueueBlockerReadout(blocker: blocker, palette: theme.palette)
                .padding(10).background(theme.palette.surface, in: RoundedRectangle(cornerRadius: 8))
                .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.frame(width: size.width, height: size.height).environment(\.displayScale, scale)
        let output = ImageRenderer(content: content); output.scale = scale; return output.cgImage }
    private static func record(_ options: Options, to destination: URL, image: (Int, Int) throws -> CGImage) throws {
        guard let count = Int(exactly: (options.duration * Double(options.fps)).rounded()), count > 0,
              let w = Int(exactly: options.size.width * options.renderScale),
              let h = Int(exactly: options.size.height * options.renderScale), w.isMultiple(of: 2), h.isMultiple(of: 2) else {
            throw ArgumentError("Video requires at least one frame and even pixel dimensions") }
        let temp = destination.deletingLastPathComponent().appendingPathComponent("\(UUID()).mp4")
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        defer { if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: temp) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: options.fps,
                                              AVVideoAverageBitRateKey: max(2_000_000, w * h * 6)] as [String: Any]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw ArgumentError("Unsupported H.264 output settings") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ArgumentError("Cannot start video") }
        func time(_ i: Int) -> CMTime { CMTime(value: Int64(i), timescale: options.fps) }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw ArgumentError("No video buffer pool") }
        let space = CGColorSpaceCreateDeviceRGB()
        for index in 0..<count {
            try autoreleasepool { let frame = try image(index, count)
                while !input.isReadyForMoreMediaData { guard writer.status == .writing else { throw writer.error ?? ArgumentError("Video encoder stopped") }
                    Thread.sleep(forTimeInterval: 0.001) }
                var pixelBuffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                      let pixelBuffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
                    throw ArgumentError("Cannot allocate video frame") }
                do { defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
                    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: w, height: h,
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), space: space,
                        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
                    else { throw ArgumentError("Cannot draw video frame") }
                    context.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h)) }
                guard adaptor.append(pixelBuffer, withPresentationTime: time(index)) else {
                    throw writer.error ?? ArgumentError("Failed to encode video frame \(index)") } } }
        writer.endSession(atSourceTime: time(count))
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? ArgumentError("Incomplete video") }
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) { _ = try files.replaceItemAt(destination, withItemAt: temp) }
        else { try files.moveItem(at: temp, to: destination) } }
    private static func benchmarkFrames(options: Options, camera: CityCamera, band: ZoomBand, paletteFrame: CityPaletteFrame,
        sample: (Double) -> (CityFrameState, Surface)) {
        func printStats(_ label: String, _ samples: [Double]) { let stats = CityRenderBenchmark.stats(samples)
            let mean = stats["mean"]!
            print(String(format: "bench-frames: %@ n=%d p50=%.2fms p95=%.2fms mean=%.2fms/frame max=%.2fms %.1f FPS",
                label, samples.count, stats["p50"]!, stats["p95"]!, mean, stats["max"]!, 1000 / mean)) }
        MainActor.assumeIsolated {
            // The camera stands still and the city lives: twelve steps a second, as in the app.
            let (first, surface) = sample(0), plate = CityGroundPlate.render(surface.request(at: camera, state: first))
            @MainActor func scene(_ state: CityFrameState, _ surface: Surface, _ elapsed: Double) -> (EngineScene, CityEngineFeed.Input) {
                engineScene(surface.renderer, date: options.date + elapsed, frame: state, sample: paletteFrame.sample, camera: camera, band: band,
                            plate: plate, size: options.size, scale: options.renderScale) }
            let opening = scene(first, surface, 0)
            guard let stage = EngineStage.capture, stage.image(opening.0, opening.1) != nil else { return }
            var feed: [Double] = [], life: [Double] = [], cpu: [Double] = [], gpu: [Double] = []
            for step in 1...options.benchFrames { let (state, surface) = sample(Double(step) / 12), next = scene(state, surface, Double(step) / 12)
                if let cost = stage.bench(next.0, next.1) { feed.append(cost.feed); life.append(cost.life); cpu.append(cost.cpu); gpu.append(cost.gpu) } }
            if let passes = EngineStage.passes { print("bench-engine: gpu per step:", passes) }
            // Then half a second of zooming in and half a second of rest, at display rate. The app never waits for a chore, so neither does this.
            stage.hurries = true; defer { stage.hurries = false }
            var zoom: [Double] = [], settle: [Double] = [], drag: [Double] = [], zoomCPU: [Double] = [], dragCPU: [Double] = [], frames = 0
            var (turned, _) = scene(first, surface, 0); let began = first.beat + Double(options.benchFrames) / 12
            for i in 0..<60 { if i < 30 { turned.camera.zoom(by: 1.02, anchor: CGPoint(x: options.size.width / 2, y: options.size.height / 2)) }
                guard let cost = stage.bench(turned, nil, time: began + Double(i) / 60) else { continue }
                if i < 30 { zoom.append(cost.gpu); zoomCPU.append(cost.cpu) } else { settle.append(cost.gpu); if !cost.finished { frames += 1 } } }
            printStats("engine zoom gpu", zoom); printStats("engine after zoom gpu", settle); print("bench-engine: finished \(frames) frames after the zoom ended")
            if let passes = EngineStage.passes { print("bench-engine: gpu per zoom frame:", passes) }
            // And a second of dragging, there and back, at a hand's brisk pace.
            for i in 0..<max(60, options.benchFrames * 2) { let way: CGFloat = i % 60 < 30 ? 1 : -1; turned.camera.translation.width += 9 * way; turned.camera.translation.height += 6 * way
                if let cost = stage.bench(turned, nil, time: began + 1 + Double(i) / 60) { drag.append(cost.gpu); dragCPU.append(cost.cpu) } }
            printStats("engine zoom main thread", zoomCPU); printStats("engine drag gpu", drag); printStats("engine drag main thread", dragCPU)
            if let passes = EngineStage.passes { print("bench-engine: gpu per drag frame:", passes) }
            printStats("engine feed", feed); printStats("engine people (2 or 3 steps)", life); printStats("engine main thread", cpu); printStats("engine gpu", gpu)
            print(String(format: "bench-engine: %.1f MB of Metal memory", Double(stage.engine.queue.device.currentAllocatedSize) / 1_048_576)) }
    }
}
enum TourCheck: String, CaseIterable {
    case boatClear = "A1 boatClear", aerialOverIsland = "A2 aerialOverIsland", partialNoImpact = "A3 partialNoImpact"
    case blastSiloed = "A4 blastSiloed", destructionCliff = "A4b destructionCliff", surfaceZ = "A5 surfaceZ", tooltipCoherent = "A6 tooltipCoherent"
    case noTeleport = "A7 noTeleport", perf = "A8 perf", crewBudget = "A9 crewBudget"
    case containmentSealed = "A10 containmentSealed", cycleDeterminism = "A11 cycleDeterminism", ballistic = "A12 ballistic"
    case noPop = "A13 noPop", continuity = "A14 continuity + solid parity", locality = "A15 no-action-at-a-distance", skyOrder = "A17 skyOrder"
    case worldStep = "world step > 1.0 ms"

    @MainActor final class Audit {
        private var before: WorldSnapshot?
        private(set) var violations = Set<String>(), comparedSteps = 0, spillCount = 0, counts = [String: Int](), changes = [String]()
        func fail(_ check: TourCheck, _ detail: String) { violations.insert("\(check.rawValue): \(detail)") }
        func resetLifecycle() { before = nil; counts.removeAll(keepingCapacity: true) }
        private func home(_ c: Crew, _ w: WorldSnapshot) -> Bool { guard c.phase == .idle else { return false }
            let p = c.position(1)
            if let air = c.air { return p == air.home }
            if c.role == .kaiju { let bank = w.kaijuHome; return p.cityDistance(bank.sampleTangent(distance: bank.projection(of: p)).0) < 0.001 }
            return c.role == .golem ? p.cityDistance(c.berth.start) < 0.001 : w.field.depot.contains(p) }
        fileprivate func summary(dropped drops: UInt32) -> [String: Any] {
            if spillCount > 0 { fail(.containmentSealed, "\(spillCount) unexpected spills") }
            return ["parcelsAnalytic": drops, "spillCount": spillCount, "auditedSteps": comparedSteps, "combatCounts": counts, "violations": violations.sorted()] }
        private func lifecycle(_ w: WorldSnapshot) { guard before?.step != w.step else { return }
            let old = before
            (before, spillCount) = (w, max(spillCount, w.spillCount))
            changes.removeAll(keepingCapacity: true)
            checkBodies(w, previous: old?.step == w.step - 1 ? old : nil)
            for p in w.landed where Int(p.land) > (old?.step ?? -1) {
                let label = "\(p.kind) src \(p.src) step \(p.land)", cell = Int(p.cell)
                guard let aim = p.aim else { fail(.ballistic, "\(label) missing aim"); continue }
                let hit = p.position(Double(p.land)), error = simd_distance(aim, hit)
                if !(error <= (p.kind == .debris ? 1.5 : 1)) { fail(.ballistic, "\(label) aim error \(error) u") }
                if !w.field.center(cell).citySquare(w.field.cell / 2 + 0.002).contains(CGPoint(city: hit)) {
                    fail(.locality, "\(label) contact outside cell \(cell)") }
                guard p.kind == .water || p.kind == .decon else { continue }
                let plot = w.field.plot[cell]
                if plot == 0 ? (w.field.flags[cell] & WorldField.walkable == 0 || w.field.index(CGPoint(city: aim)) != cell) : plot != p.zone {
                    fail(.ballistic, "\(label) landed on \(plot) cell \(cell), expected zone \(p.zone)") } }
            func pop(_ detail: String) { fail(.noPop, "step \(w.step): \(detail)") }
            guard let old else { return }
            guard w.step == old.step + 1 else { pop("missed steps after \(old.step)"); return }
            comparedSteps += 1
            checkLocality(old, w)
            for (id, plot) in w.plots {
                if let before = old.plots[id], before.massing != plot.massing || before.course != plot.course || before.level != plot.level,
                   plot.lastMasonStep != w.step || plot.locked { pop("\(id) envelope changed without scaffold workers") }
                if w.damagePlots.contains(id) { continue }
                for b in plot.buildings where b.integrity < (old.building(b.id)?.integrity ?? b.integrity) { pop("\(b.id) lost integrity without damage") } }
            for (i, wreck) in old.wrecks { let slot = Int(wreck.tow)
                if let next = w.wrecks[i], next.id == wreck.id {
                    if slot >= 0 && next.tow != wreck.tow { pop("wreck \(wreck.id) changed its tow assignment") }
                } else if !w.crews.indices.contains(slot) || w.crews[slot].role != .tow || !home(w.crews[slot], w) {
                    pop("wreck \(wreck.id) disappeared before its tow returned") } } }
        private func checkBodies(_ w: WorldSnapshot, previous: WorldSnapshot?) { let c = w.motion, f = w.field
            func event(_ b: Locomotion.Body) -> Locomotion.Event? { c.retirements[b.id].flatMap { $0.step == w.step ? $0 : nil } }
            func invalid(_ id: UInt32, _ why: String) { fail(.locality, "step \(w.step): body \(id) \(why)") }
            var old: [UInt32: Locomotion.Body] = [:], dead: [UInt32: Locomotion.Body] = [:]
            if let previous { for body in previous.motion.bodies {
                if body.prone { dead[body.id] = body } else { old[body.id] = body } } }
            // A first impact can kill on the handoff tick. Match the previous
            // street sample before auditing either living bodies or remains.
            if let previous {
                for body in c.bodies where old[body.id] == nil && dead[body.id] == nil {
                    if let patient = previous.medicine.patientOrStaff(body.id) {
                        guard patient.owner == body.owner, body.kind == .civilian, body.slot < 0,
                              w.medicine.patientOrStaff(body.id) == nil, !c.citizens.contains(where: { $0.id == body.id }) else {
                            invalid(body.id, "invalid medical discharge"); continue }
                        old[body.id] = patient; changes.append("discharge"); continue
                    }
                    guard body.owner == .citizen(body.id) else { continue }
                    guard var source = previous.motion.citizens.first(where: { $0.id == body.id }), source.kind == .civilian,
                          source.owner == body.owner, body.kind == .runner else { invalid(body.id, "no street origin"); continue }
                    if source.lastStep > 0 { source.p = source.position((Double(w.step - source.lastStep) / Double(source.stride)).clamped(to: 0...1)) }
                    if simd_distance_squared(body.prev, source.p) > 0.0001 || c.citizens.contains(where: { $0.id == body.id }) {
                        invalid(body.id, "discontinuous or duplicated street handoff") }
                    source.kind = .runner; old[body.id] = source
                }
            }
            var members = SIMD16<UInt8>.zero, used = SIMD16<Int>.zero
            for b in c.bodies where !b.prone { let start = old.removeValue(forKey: b.id), p = CGPoint(city: b.p), ord = Int(b.plot)
                if b.kind.crew || b.slot >= 0 { guard w.crews.indices.contains(b.slot) else { invalid(b.id, "invalid crew"); continue }
                    let crew = w.crews[b.slot], squad = Locomotion.squad(crew.role), bit = UInt8(1) << b.member
                    if !squad.indices.contains(b.member) || squad[b.member] != b.kind || members[b.slot] & bit != 0 { fail(.crewBudget, "combat-\(b.id) invalid squad slot") }
                    members[b.slot] |= bit
                    if b.surface == .water { fail(.noPop, "step \(w.step): crew \(b.id) in water") }
                    if start == nil, let previous {
                        let origin = CGPoint(city: b.prev), bounds = b.kind == .worker && f.islandOrd[ord] ? f.plotRects[ord] : nil
                        if let air = crew.air {
                            if !b.winching || crew.phase != .onScene || air.extracting || origin.cityDistance(crew.position(1)) > 0.01
                                || abs(b.prev.z - Float(crew.height(1))) > 0.01 { invalid(b.id, "not winching under \(crew.id)") }
                        } else if let bounds {
                            if !crew.deployed || origin.cityDistance(CGPoint(city: c.gate(crew, f, bounds))) > 2.0001 { invalid(b.id, "not at \(crew.id)") }
                        } else if !crew.deployed || c.serviceDock(crew, member: b.member, field: f).map({ origin.cityDistance(CGPoint(city: $0)) <= 0.8501 }) != true {
                            invalid(b.id, "not at the service dock of \(crew.id)") }
                        if previous.motion.table.seats[b.slot]?.contains(where: { $0.id == b.id }) != true { invalid(b.id, "not aboard \(crew.id)") }
                        if previous.crews[b.slot].deployedMask & bit != 0 { used[b.slot] += 1; changes.append("reinforcement") } }
                } else if start == nil, previous != nil, c.spawnedAt[b.plot] != w.step,
                          !(b.camp >= 0 && b.kind == .runner && c.bodies.contains { $0.plot == b.plot && c.loose($0, f) }) { invalid(b.id, "no outbreak or spill") }
                if let start, start.surface == .air {
                    if b.surface == .air ? b.since != start.since : c.boxes.contains(where: {
                        $0.footprint.cityInset(0.001).contains(p) && CGFloat(b.p.z) > $0.minZ && CGFloat(b.p.z) < $0.maxZ }) { fail(.ballistic, "combat-\(b.id) invalid flight or landing") }
                    if w.simTime - WorldClock.dt + Double(b.impactTime) - start.since > 3 { fail(.ballistic, "combat-\(b.id) airborne over 3s") } }
                guard grounded(b, w) else { continue }
                if b.kind == .zombie, b.hp > 0, b.surface == .ground {
                    if f.islandOrd[ord] && !f.plotRects[ord].contains(p) { fail(.containmentSealed, "step \(w.step): \(b.id) left island \(ord)") }
                    if let start, start.surface == .ground, b.impactTime == 0, start.p != b.p {
                        let a = CGPoint(city: start.p), m = CGPoint(city: b.position(0.5))
                        if previous!.motion.held(start, to: b.p, f, step: w.step) || w.motion.barriers.contains(where: {
                            start.p.z < Float($0.maxZ) - 0.001 && start.p.z + 0.55 >= Float($0.minZ)
                                && (citySegmentIntersects(a, m, $0.footprint) || citySegmentIntersects(m, p, $0.footprint))
                        }) { fail(.containmentSealed, "step \(w.step): \(b.id) crossed a held line or wall") } } }
                if b.impactTime == 0 && start.map({ grounded($0, previous!) }) != false { let limit = b.kind.vmax * Float(WorldClock.dt) + 0.02
                    if max(simd_distance_squared(b.p, b.prev), simd_distance_squared(b.p, start?.p ?? b.prev)) > limit * limit {
                        fail(.continuity, "step \(w.step): body \(b.id) exceeds \(limit)u from \(start?.p ?? b.prev) to \(b.p)") } }
                checkSolid(b, at: b.p, world: w) }
            guard let previous else { return }
            for (a, b) in zip(previous.crews, w.crews) where b.phase == .idle ? !home(b, w) || b.reserve != b.defaultReserve || b.deployedMask != 0
                : Int(a.reserve) - Int(b.reserve) != used[b.slot] || b.deployedMask != a.deployedMask | members[b.slot] {
                fail(.locality, "step \(w.step): \(b.id) invalid reserve or deployment mask") }
            for b in c.remains { let prior = dead.removeValue(forKey: b.id), source = prior ?? old.removeValue(forKey: b.id)
                if b.load == 2 && !c.bodies.contains(where: { $0.id == b.target && $0.target == b.id && $0.load == 2
                    && ($0.kind == .worker || $0.kind == .hazmat) && CGPoint(city: b.p).cityDistance(CGPoint(city: $0.p)) < 0.01 }) { invalid(b.id, "without carrier") }
                if b.slot != -1 || source?.kind != b.kind || b.since != (prior?.since ?? w.simTime)
                    || prior == nil && event(b)?.kind != .settle { invalid(b.id, "unexplained corpse") } }
            for b in previous.motion.bodies where dead[b.id] != nil || old[b.id] != nil {
                let exit = event(b), age = w.simTime - b.since, corpse = dead[b.id] != nil
                if let held = w.medicine.patientOrStaff(b.id) {
                    guard held.owner == b.owner, previous.medicine.patientOrStaff(b.id) == nil,
                          !c.citizens.contains(where: { $0.id == b.id }), b.slot < 0, b.surface != .air else {
                        invalid(b.id, "invalid medical handoff"); continue }
                    changes.append("admission"); continue
                }
                switch exit?.kind {
                case .board where b.kind.crew && b.hp > 0 && b.surface != .air:
                    if b.load == 2, let cargo = previous.motion.remains.first(where: { $0.id == b.target }), event(cargo)?.kind != .haul { invalid(b.id, "boarded without cargo") }
                case .evacuate where b.kind == .runner && b.hp > 0 && b.surface != .air: break
                case .decay where !corpse && !b.kind.crew && b.surface == .water && age >= 1: break
                case .decay where corpse && f.index(CGPoint(city: b.p)).map({ f.gore[$0] > 0 }) == true: break
                case .haul where corpse && b.load == 2 && c.retirements[UInt32(bitPattern: b.target)].map({ $0.step == w.step && $0.kind == .board && $0.to == exit?.to }) == true: break
                case .salvage where corpse && b.load == 0 && b.target < 0 && previous.crews.contains(where: { ship in
                    guard ship.role == .shuttle, ship.job == 2, ship.phase == .working, let since = ship.onTask,
                          Double(w.step) * WorldClock.dt - since >= 6, ship.position(1).cityDistance(CGPoint(city: b.p)) < 0.01 else { return false }
                    return w.crews[ship.slot].position(1).cityDistance(CGPoint(city: b.p)) < 0.01 }): break
                case .absorb where corpse && b.load == 0 && w.crews.contains(where: {
                    $0.role == .golem && $0.deployed && $0.handContact(in: f).cityDistance(CGPoint(city: exit!.from)) < 1.8 }): break
                default: invalid(b.id, "disappeared without a valid retirement")
                    fail(b.surface == .air ? .ballistic : .noPop, "step \(w.step): lost \(b.id)") } }
            for e in c.retirements.values where e.step == w.step { changes.append("\(e.kind)") }
            for key in changes { counts[key, default: 0] += 1 } }
        private func grounded(_ b: Locomotion.Body, _ w: WorldSnapshot) -> Bool { b.surface != .air && b.surface != .water && !winching(b, w) }
        private func checkSolid(_ b: Locomotion.Body, at position: SIMD3<Float>, world w: WorldSnapshot) {
            let p = CGPoint(city: position), z = CGFloat(position.z), own = b.surface == .roof || b.surface == .wall || b.surface == .mantle ? Int(b.box) : -1
            func inside(_ box: CityWorldBox) -> Bool { z >= box.minZ && z < box.maxZ - 0.001 && box.footprint.cityInset(-0.28).contains(p) }
            var hit = w.motion.barriers.contains(where: inside)
            w.motion.nearby(p.citySquare(0.28)) { i, box in if i != own && inside(box) { hit = true } }
            if hit { fail(.continuity, "step \(w.step) alpha \(w.alpha): body \(b.id) (\(b.kind) \(b.surface)) inside a solid at \(position), travelling to \(b.p)") } }
        private func checkLocality(_ old: WorldSnapshot, _ w: WorldSnapshot) { let a = old.field, b = w.field
            guard a.w == b.w, a.h == b.h, a.origin == b.origin, a.cell == b.cell else {
                fail(.locality, "step \(w.step): field changed geometry"); return }
            if a.sealed != b.sealed {
                for i in a.sealed.indices where a.sealed[i] != b.sealed[i] { let delta = Int(b.sealed[i]) - Int(a.sealed[i]), p = b.center(i)
                    let builders = old.motion.bodies.count { body in
                        (body.kind == .heavy || body.kind == .hazmat || body.kind == .worker) && body.hp > 0 && body.surface == .ground
                            && (delta < 0 || body.load == 1) && p.cityDistance(CGPoint(city: body.p)) <= 0.9001 }
                    let pounders = old.motion.bodies.count { body in
                        body.kind == .zombie && body.hp > 0 && body.surface == .ground && old.motion.barrierCell.indices.contains { k in
                            old.motion.barrierCell[k] == i && old.motion.barriers[k].footprint.cityDistance(to: CGPoint(city: body.p)) <= 2.5 } }
                    let breach = b.sealed[i] == 0 && b.flags[i] & WorldField.walled != 0 && a.sealed[i] >= 200
                    let valid = breach ? a.flags[i] & WorldField.walled != 0 && Int(a.sealed[i]) - 12 * pounders < 200
                        && w.motion.events.contains { $0.kind == .breach && $0.step == w.step && b.index(CGPoint(city: $0.to)) == i }
                        : (0...pounders).contains { hits in (0...builders).contains { n in
                            let base = Int(a.sealed[i]) - 12 * hits
                            return UInt8(clamping: base + n * 64) == b.sealed[i] || UInt8(clamping: base - n * 128) == b.sealed[i] } }
                    if !valid {
                        fail(.locality, "step \(w.step): wall \(i) \(a.sealed[i])→\(b.sealed[i]) with \(builders) builders and \(pounders) pounders") } } }
            let sporesChanged = a.infection != b.infection
            guard sporesChanged || a.water != b.water || a.rubble != b.rubble || a.heat != b.heat || a.scorch != b.scorch || a.fire != b.fire || a.moss != b.moss else { return }
            let current = b.plotIDs.isEmpty ? -1 : 1 + (w.step - 1) % b.plotIDs.count
            var local = Set<Int>(), charred = Set<Int>()
            func allow(_ i: Int) { local.insert(i); b.neighbors(i) { local.insert($0) } }
            for (id, p) in w.craters where old.craters[id] != p || w.pendingImpacts[id] == w.step {
                guard let i = b.index(p) else { continue }
                allow(i)
                // The impact chars the core and its four same-plot neighbours
                // immediately, before ordinary fire and decal decay run.
                let fade = w.step.isMultiple(of: 12) ? 1 : 0
                func impactChar(_ j: Int) {
                    let level = j == i ? 255 : 128
                    if b.plot[j] == b.plot[i], Int(b.scorch[j]) == level - fade { charred.insert(j) } }
                impactChar(i); b.neighbors(i, impactChar) }
            var deposits = local
            for p in w.landed where Int(p.land) == w.step { let i = Int(p.cell)
                if p.kind == .water || p.kind == .decon { allow(i) } else { local.insert(i) }
                if p.kind == .debris { deposits.insert(i) }
                if p.kind == .ember || p.hot { charred.insert(i) } }
            for world in [old, w] { for body in world.motion.bodies { if let i = b.index(CGPoint(city: body.p)) { allow(i) } }
                for c in world.crews where c.air == nil && c.deployed { if let i = b.index(c.position(1)) { allow(i) } }
                for i in world.wrecks.keys { allow(i) } }
            let golem = w.crews.first { $0.role == .golem && $0.deployed }?.handContact(in: b)
            func inputsChanged(_ id: String) -> Bool {
                guard let a = old.plots[id], let b = w.plots[id] else { return true }
                return (a.allocated, a.handoffPending, a.health, a.fortified, a.downFor) != (b.allocated, b.handoffPending, b.health, b.fortified, b.downFor)
                    || (a.compute, a.vram, a.thermal, a.duty, a.wear) != (b.compute, b.vram, b.thermal, b.duty, b.wear) }
            let changing = old.changing.union(w.changing).union(w.plots.keys.filter(inputsChanged))
            let reconcile = changing.compactMap { b.perimeters[$0]?.cityInset(-b.cell) }
            let spores = sporesChanged && w.step.isMultiple(of: 2)
                ? Set(old.containments.keys).union(w.containments.keys).compactMap { b.perimeters[$0] } : []
            for i in b.heat.indices { let infection = a.infection[i] != b.infection[i]
                let other = a.water[i] != b.water[i] || a.heat[i] != b.heat[i] || a.fire[i] != b.fire[i] || a.scorch[i] > b.scorch[i]
                guard infection || other || a.rubble[i] != b.rubble[i] || a.moss[i] != b.moss[i] || a.scorch[i] != b.scorch[i] else { continue }
                let p = b.center(i)
                func near(_ test: (Int) -> Bool) -> Bool { var found = test(i); b.neighbors(i) { if !found { found = test($0) } }; return found }
                func clearing() -> Bool { golem.map({ p.cityDistance($0) <= 3 }) == true || w.motion.bodies.contains {
                    $0.kind == .worker && $0.surface == .ground && $0.hp > 0 && p.cityDistance(CGPoint(city: $0.p)) <= 1.2 }
                    || w.crews.contains { c in
                        guard c.role == .shuttle, c.phase == .working, c.job == 2, old.plots[c.plot]?.life == .swept,
                              c.isle == (w.isles.slot(b.ordinal[c.plot]!) ?? -1),
                              c.s == c.lane.length, c.air?.stations.first == b.center(c.target) else { return false }
                        let hoist = c.position(1)
                        return hoist.cityDistance(b.center(c.target)) < 0.001 && p.cityDistance(hoist) <= 3 } }
                func seededByShell() -> Bool {
                    for shell in w.blasts where shell.mossSeed > 0 && shell.r > shell.rPrev {
                        let dx = Float(p.x) - shell.o.x, dy = Float(p.y) - shell.o.y, d2 = dx * dx + dy * dy
                        guard d2 >= shell.rPrev * shell.rPrev, d2 < shell.r * shell.r, d2 < shell.bowl * shell.bowl else { continue }
                        let dose = UInt8((shell.mossSeed * (1 - Curve.ss(0, shell.bowl, sqrt(d2)))).rounded())
                        if dose > a.moss[i], b.moss[i] == dose { return true } }
                    return false }
                let tending = Int(b.plot[i]) == current, moss = Int(b.moss[i]) - Int(a.moss[i])
                if moss != 0, !(tending && abs(moss) <= 16), !(moss < 0 && (a.fire[i] > 0 || b.fire[i] > 0 && moss >= -47 || clearing())),
                   !w.motion.retirements.values.contains(where: { $0.step == w.step && ($0.kind == .absorb || $0.kind == .decay) && b.index(CGPoint(city: $0.from)) == i }),
                   !seededByShell(),
                   !w.craters.contains(where: { b.index($0.value) == i && (old.craters[$0.key] != $0.value || w.pendingImpacts[$0.key] == w.step) }) {
                    fail(.locality, "step \(w.step): unexplained moss change at \(i)") }
                if a.rubble[i] > b.rubble[i], (w.wrecks[i]?.tow ?? -1) < 0, !clearing() {
                    fail(.noPop, "step \(w.step): rubble dropped at \(i) without a clearing crew") }
                if b.rubble[i] > a.rubble[i], !deposits.contains(i), w.wrecks[i] == nil, !(a.sealed[i] >= 200 && b.sealed[i] == 0),
                   !near({ j in guard let id = b.buildings[j], w.plots[id.plotID]?.life != .impacted else { return false }
                       return (old.building(id)?.integrity ?? 0) > 0 && w.building(id)?.integrity == 0 }),
                   !changing.contains(where: { w.plots[$0]?.health == .collapsed && old.plots[$0]?.health != .collapsed
                       && b.bounds[$0]?.cityInset(-3.5 - b.cell / 2).contains(p) == true }) {
                    fail(.locality, "step \(w.step): rubble at \(i) without contact or debris") }
                // A hot pressure wave also chars wet or fuel-free ground. Require
                // both contact with this tick's shell and its exact integrated dose.
                if b.scorch[i] > a.scorch[i], !w.blasts.isEmpty {
                    var level = a.scorch[i]
                    for wave in w.blasts where wave.heat > 0 {
                        let d = SIMD2(Float(p.x) - wave.o.x, Float(p.y) - wave.o.y), r2 = simd_length_squared(d)
                        guard r2 >= wave.rPrev * wave.rPrev, r2 < wave.r * wave.r else { continue }
                        let s = Float(level) / 255, h = wave.heat * wave.pressure(sqrt(r2))
                        level = UInt8((255 * (s + (1 - s) * Curve.psi(0.35 * h))).rounded()) }
                    if Int(level) - (w.step.isMultiple(of: 12) ? 1 : 0) == Int(b.scorch[i]) { charred.insert(i) }
                }
                if b.scorch[i] > a.scorch[i], !(tending && b.scorch[i] - a.scorch[i] <= 16), Int(b.scorch[i]) > Int(b.fire[i]) * 4 / 5, !charred.contains(i),
                   !w.motion.feet.contains(where: { p.cityDistance($0) <= b.cell * 1.5 }) {
                    fail(.locality, "step \(w.step): scorch at \(i) without decay, fire, foot or parcel") }
                if local.contains(i) || near({ a.isActive($0) || b.isActive($0) }) || reconcile.contains(where: { $0.contains(p) }) { continue }
                if !other && (!infection || near({ j in a.infection[j] > 0 && spores.contains { $0.contains(b.center(j)) } })) { continue }
                fail(.locality, "step \(w.step): cell \(i) (\(p)) changed without a local source; water \(a.water[i])→\(b.water[i]), infection \(a.infection[i])→\(b.infection[i]), fire \(a.fire[i])→\(b.fire[i]), heat \(a.heat[i])→\(b.heat[i])") } }
        private func winching(_ b: Locomotion.Body, _ w: WorldSnapshot) -> Bool {
            b.winching || w.crews.indices.contains(b.slot) && w.crews[b.slot].phase == .onScene && w.crews[b.slot].air?.extracting == true }
        func checkFrame(_ frame: CityFrameState, interpolated: Bool = true) { let w = frame.directives.world
            lifecycle(w)
            var parked: [CityVehicle] = []
            frame.vehicles.forEachRoadVehicle { a in guard a.parked else { return }
                for b in parked where a.worldPosition.cityDistance(b.worldPosition) < 2.5 {
                    fail(.continuity, "parked vehicles \(min(a.id, b.id)) and \(max(a.id, b.id)) within 2.5u at step \(w.step)") }
                parked.append(a) }
            if interpolated { for b in w.motion.bodies where b.p != b.prev && b.impactTime == 0 && grounded(b, w) {
                checkSolid(b, at: b.position(w.alpha), world: w) } } }
        private func matchSolid(_ a: CityWorldBox, _ boxes: inout [CityWorldBox], exact: Bool = false) -> Bool {
            guard let i = boxes.firstIndex(of: a) ?? (exact ? nil : boxes.firstIndex { b in abs(a.maxZ - b.maxZ) <= 0.3 && abs(a.minZ - b.minZ) <= 0.3
                && max(abs(a.minX - b.minX), abs(a.maxX - b.maxX), abs(a.minY - b.minY), abs(a.maxY - b.maxY)) <= 0.25 }) else { return false }
            boxes.remove(at: i); return true }
        func buildingParity(_ frame: CityFrameState, _ renderer: CityRenderer) { var painter = renderer
            let d = frame.directives, world = d.world, combat = world.motion, f = world.field
            (painter.buildingPlans, painter.sitePoses, painter.ruinTiers, painter.power) = (frame.buildingPlans, frame.sitePoses, d.ruinTiers, d.power)
            painter.voxelFrame = .init(sample: CityPalette.sample(t: 0.5), frame: frame, time: world.beat, flash: 0, cameraScale: 1, displayScale: 1)
            for plot in renderer.scape.plots {
                guard let ord = f.ordinal[plot.id], combat.boxRange.indices.contains(Int(ord)) else {
                    fail(.continuity, "step \(world.step): missing collision plot \(plot.id)"); continue }
                let physics = combat.boxes[combat.boxRange[Int(ord)]], drawn = painter.drawnBuildingSolids(for: plot)
                guard !drawn.elementsEqual(physics) else { continue }
                var boxes = Array(physics)
                if !drawn.allSatisfy({ matchSolid($0, &boxes) }) || !boxes.isEmpty {
                    fail(.continuity, "step \(world.step): \(plot.id) drawn/collision pavilion solids differ") } } }
 } }

/// One picture of every island, each at its own live load.
@MainActor enum IslandClasses {
    /// A snapshot request never fabricates a load, lifecycle, deck pose or actor.
    static func capture(_ snapshot: ClusterSnapshot, directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let city = CityScape.build(snapshot: snapshot), sim = CityWorldSimulation(), date = snapshot.generatedAt
        let paths = CitySceneStaticPaths(scape: city), sky = CityPalette.frame(date: date, demo: false)
        sim.reconcile(scape: city, date: date, reduceMotion: false, observation: snapshot.fixtureObservation())
        let frame = sim.frame(scape: city, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sky.sample)
        let size = CGSize(width: 860, height: 505), renderer = CityRenderer(scape: city, staticPaths: paths, reduceMotion: false, densityStages: sim.stages)
        let surface = CityRenderHarness.Surface(renderer, snapshot: snapshot, size: size, scale: 2)
        for plot in city.plots where plot.isCivic {
            guard let pose = frame.sitePoses[plot.id] else { throw ArgumentError("Missing live pose: \(plot.id)") }
            let p = plot.footprint.cityCenter, target = IsoProjection.project(p.x, p.y, pose.plane.height(p) + 1)
            let camera = CityCamera.centered(on: target, scale: 2.55, in: size)
            let plate = CityGroundPlate.render(surface.request(at: camera, state: frame))
            let image = CityRenderHarness.composite(renderer, date: date, frame: frame, sample: sky.sample, camera: camera,
                band: .street, plate: plate, size: size, scale: 2)
            try CityRenderHarness.save(image, to: directory.appendingPathComponent("\(plot.civicLandform.kind.rawValue)-\(plot.node.name).png"))
        }
    }
}
@MainActor enum CityRenderBenchmark {
    static let date = captureDate

    /// Returns an exit status if the process was launched for a benchmark.
    static func runIfRequested() -> Int32? { let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--bench-city") else { return nil }
        func value(_ key: String) -> String? { args.firstIndex(of: key).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        do { guard flag + 1 < args.count else { throw ArgumentError("--bench-city requires a scenario") }
            let name = args[flag + 1]
            guard let outDir = value("--bench-out") else { throw ArgumentError("--bench-out <dir> is required") }
            let frames = value("--bench-frames").flatMap(Int.init) ?? 30
            let directory = URL(fileURLWithPath: outDir, isDirectory: true)
            if name == "gates" { return try gates(directory) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Headless captures have no foreground window or display link to keep the process interactive.
            Thread.current.qualityOfService = .userInteractive
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "City frame profiling")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            CityFrameProfiler.isEnabled = true
            let report: [String: Any]
            switch name {
            case "demo-cycle": report = demoCycle()
            case "sim-tick", "sim-tick-outbreak", "sim-tick-crowd":
                report = simTick(ticks: name == "sim-tick-crowd" ? 240 : max(frames, 120), outbreak: name == "sim-tick-outbreak", crowd: name == "sim-tick-crowd")
            default: throw ArgumentError("Unknown scenario \(name); expected gates, demo-cycle, sim-tick, sim-tick-outbreak or sim-tick-crowd") }
            let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: directory.appendingPathComponent("\(name).json"), options: .atomic)
            print(String(decoding: json, as: UTF8.self))
            return (report["violations"] as? [String])?.isEmpty == false ? 2 : 0
        } catch {
            FileHandle.standardError.write(Data("bench-city: failed — \(error.localizedDescription)\n".utf8))
            return 1 } }
    private static func gates(_ directory: URL) throws -> Int32 { var text = "", failures = 0
        for name in ["sim-tick", "sim-tick-outbreak", "demo-cycle"] {
            let url = directory.appendingPathComponent(name + ".json"), data = try Data(contentsOf: url)
            guard let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  var report = try JSONSerialization.jsonObject(with: data) as? [String: Any], report["scenario"] as? String == name,
                  let flags = report["violations"] as? [String] else { throw ArgumentError("Invalid report: \(url.path)") }
            failures += flags.count
            text += "== \(url.path) mtime=\(date.timeIntervalSince1970) violations=\(flags.count) ==\n"
            let stops = report.removeValue(forKey: "stops") as? [[String: Any]] ?? []
            for row in [[report], stops].joined() { let summary = row.filter { !["phasesPerFrameMs", "phaseP95Ms"].contains($0.key) }
                text += String(decoding: try JSONSerialization.data(withJSONObject: summary, options: .sortedKeys), as: UTF8.self) + "\n" } }
        try text.write(to: directory.appendingPathComponent("gates.txt"), atomically: true, encoding: .utf8)
        print(text, terminator: ""); return failures == 0 ? 0 : 2 }
    private static func scene(for map: CityScenario.Fixture, isolated: Bool = false, recorded: ClusterSnapshot? = nil) -> (ClusterSnapshot, CityScape, CitySceneStaticPaths, CityWorldSimulation) {
        let raw = recorded ?? CityScenario.fixture(map, date: date), snapshot = isolated ? CityScenario.healthySnapshot(raw) : raw
        let scape = CityScape.build(snapshot: snapshot), director = CityWorldSimulation(), staticPaths = CitySceneStaticPaths(scape: scape)
        director.reconcile(scape: scape, date: date.addingTimeInterval(-10), reduceMotion: false,
            identity: ClusterIdentity(localUsername: ""), telemetry: snapshot.telemetry ?? .empty,
            pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
        return (snapshot, scape, staticPaths, director) }
    fileprivate static func stats(_ samples: [Double]) -> [String: Double] { let sorted = samples.sorted(), count = sorted.count
        guard count > 0 else { return [:] }
        return ["mean": sorted.reduce(0, +) / Double(count), "p50": (sorted[(count - 1) / 2] + sorted[count / 2]) / 2,
                "p95": p95(sorted), "max": sorted[count - 1], "n": Double(count)] }
    private static func gridSize(_ frame: CityFrameState) -> String { let field = frame.directives.world.field
        return "\(field.w)×\(field.h)" }
    @MainActor final class Cycle { let director = CityWorldSimulation(), start: Date, paths: CitySceneStaticPaths
        private var timeline: Timeline, next = 0.0
        private(set) var scape: CityScape
        private(set) var worldStepMs = 0.0
        var snapshot: ClusterSnapshot { timeline.snapshot }
        init(start: Date = captureDate) {
            self.start = start; timeline = Timeline(date: start)
            scape = CityScape.build(snapshot: timeline.snapshot); paths = .init(scape: scape) }
        func frame(_ elapsed: Double, band: ZoomBand = .street) -> CityFrameState {
            worldStepMs = 0
            func sample(_ offset: Double) -> CityFrameState { let step = director.worldState?.clock.step
                let frame = CityScenePublication(director: director, scape: scape, paths: paths, date: start + offset, band: band,
                                                 reduceMotion: false, preview: .demoCycle).frame
                if CityFrameProfiler.isEnabled, let step, step != frame.directives.world.step, CityFrameProfiler.lastWorldMs > worldStepMs {
                    worldStepMs = CityFrameProfiler.lastWorldMs }
                return frame }
            while next <= elapsed {
                let t = start + next, poll = timeline.observation(at: t, world: director.worldState?.snapshot())
                scape = scape.updatingActivity(from: poll.snapshot)
                director.reconcile(scape: scape, date: t, reduceMotion: false, observation: poll)
                if next < elapsed { _ = sample(next) }
                next += timeline.pollingInterval }
            return sample(elapsed) } }
    struct Stop { let kind, id: String, focus: CGPoint }
    static func stops(_ frame: CityFrameState, _ scape: CityScape, _ paths: CitySceneStaticPaths) -> [Stop] {
        let d = frame.directives, world = d.world, ledger = d.telemetry.ledger
        var result: [Stop] = []
        func add(_ kind: String, _ id: String, _ point: CGPoint, _ z: CGFloat) {
            result.append(.init(kind: kind, id: id, focus: IsoProjection.project(point.x, point.y, z))) }
        for plot in scape.plots {
            if let point = world.craters[plot.id] { add("crater", plot.id, point, frame.sitePoses[plot.id]?.deckZ ?? CityScale.plotSlabHeight) }
            if world.plots[plot.id]?.life == .foundations { add("foundations", plot.id, plot.footprint.cityCenter, frame.sitePoses[plot.id]?.deckZ ?? CityScale.plotSlabHeight) }
            if ledger.reserved(plot.id) { add("reservation", plot.id, plot.footprint.cityCenter, CityScale.plotSlabHeight) } }
        for c in world.crews where c.air != nil && c.role.isVehicle && c.phase == .working && !c.plot.isEmpty { let deck = frame.sitePoses[c.plot]?.deckZ ?? 0
            add(c.id, c.plot, c.position(world.alpha), (deck + c.height(world.alpha)) / 2) }
        // Follow a moving flame front or advancing road closure once per street frontage.
        func street(_ p: CGPoint) -> String { let spans = paths.roadFrontages.spans
            func distance(_ i: Int) -> CGFloat { let s = spans[i].segment; return cityPointSegmentDistance(p, s.a, s.b) }
            return spans.indices.min { distance($0) < distance($1) }.map { "road-\($0)" } ?? "off-grid" }
        var burning = Set<String>()
        for fire in world.fires { let id = fire.plotID.isEmpty ? street(fire.point) : fire.plotID
            if burning.insert(id).inserted { add("fire", id, fire.point, fire.z) } }
        for boat in ledger.moorings(canyon: paths.canyon, time: world.beat, identity: frame.identity, avoidance: frame.riverAvoidance) {
            add("boat", boat.entry.job.id, boat.foot.cityFoot, boat.foot.z) }
        for crash in world.wrecks.values.sorted(by: { $0.cell < $1.cell }) { add("wreck", "\(crash.cell)", CityRenderer.wreckPose(crash, in: world).point, 0) }
        for id in world.containments.keys.sorted() {
            guard let i = world.containments[id]?.blueprint.first(where: { world.field.sealed[$0] > 0 }) else { continue }
            add("wall", id, world.field.center(i), world.field.barrierZ(i)) }
        var closed = Set<String>()
        for r in world.field.closures.footprints { let id = street(r.cityCenter)
            if closed.insert(id).inserted { add("closure", id, r.cityCenter, 0) } }
        return result }
    static func digest(_ world: WorldState) -> String { var hash: UInt64 = 0xcbf29ce484222325
        func mix<T>(_ value: T) { for byte in String(reflecting: value).utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 } }
        mix(world.sky.atmosphere); mix(world.log.events); mix(world.log.inputs.sorted { $0.key < $1.key }); mix(world.log.impacts.sorted { $0.key < $1.key })
        mix(world.crews.sorted { $0.slot < $1.slot }); mix(world.plots.sorted { $0.key < $1.key })
        mix(world.containments.sorted { $0.key < $1.key }); mix(world.motion.bodies); mix(world.motion.events)
        mix(world.wrecks.sorted { $0.key < $1.key }); mix(world.motion.feet)
        mix(world.parcels); mix(world.landed); mix(world.motion.retirements.sorted { $0.key < $1.key })
        mix(world.abyssSince); mix(world.wardSince); mix(world.spillCount); mix(world.wind); mix(world.campers)
        let f = world.field
        mix(f.snow); mix(f.plotSnow); mix(f.meltSteam)
        for i in f.rubble.indices {
            let cell = UInt64(f.rubble[i]) | UInt64(f.infection[i]) << 8 | UInt64(f.water[i]) << 16 | UInt64(f.heat[i]) << 24
            let surface = UInt64(f.sealed[i]) | UInt64(f.flags[i]) << 8 | UInt64(f.fire[i]) << 16 | UInt64(f.scorch[i]) << 24
            hash = ((hash ^ cell ^ (surface << 32)) &* 0x100000001b3 ^ UInt64(f.moss[i]) ^ UInt64(f.blight[i]) << 8) &* 0x100000001b3 }
        return String(hash, radix: 16) }
    static func demoCycle() -> [String: Any] {
        let audit = TourCheck.Audit(), lives = SiteState.Phase.allCases, phases = ContainmentPhase.allCases
        var drops: UInt32 = 0, hashes: [String] = [], intervals: [String: [[Double]]] = [:], clearAt350: [[String: Int]] = [], pauseAt = 0.0
        var outbreakClearance: [[String: Any]] = [], craterRebuilds: [[String: Any]] = []
        for run in 0..<2 { let cycle = Cycle()
            audit.resetLifecycle()
            var lastKaiju: CGPoint?, priorZones = Set<String>(), priorField: WorldField?
            var outbreaks: [String: (start: Double, arrival: Double?)] = [:], craters: [String: Double] = [:]
            func recordOutbreak(_ id: String, _ cleared: Double?) { guard let entry = outbreaks.removeValue(forKey: id) else { return }
                let delay = entry.arrival.flatMap { arrival in cleared.map { $0 - arrival } }
                if delay.map({ (0...30).contains($0) }) != true {
                    audit.fail(.cycleDeterminism, "run \(run + 1) \(id) outbreak at \(entry.start)s not cleared within 30s of military arrival") }
                outbreakClearance.append(["run": run + 1, "plot": id, "start": entry.start, "militaryArrived": jsonTime(entry.arrival),
                                          "cleared": jsonTime(cleared), "clearanceSeconds": jsonTime(delay)]) }
            func recordCrater(_ id: String, _ founded: Double?) { guard let start = craters.removeValue(forKey: id) else { return }
                let delay = founded.map { $0 - start }
                if delay.map({ (0...100).contains($0) }) != true {
                    audit.fail(.cycleDeterminism, "run \(run + 1) \(id) crater at \(start)s did not reach foundations within 100s (actual: \(String(describing: delay))s)") }
                craterRebuilds.append(["run": run + 1, "plot": id, "crater": start, "foundations": jsonTime(founded),
                                       "rebuildSeconds": jsonTime(delay)]) }
            func jsonTime(_ time: Double?) -> Any { time.map { $0 as Any } ?? NSNull() }
            for i in 0...1440 {
                let time = Double(i) * WorldClock.dt, frame = cycle.frame(time), world = frame.directives.world
                audit.checkFrame(frame, interpolated: false)
                let byPlot = world.containments.keys.reduce(into: [String: ContainmentPhase]()) { $0[$1] = world.phase($1) }
                for id in byPlot.keys where byPlot[id] != .cleared && world.containments[id]!.strength > 0 {
                    if outbreaks[id] == nil { outbreaks[id] = (time, nil) }
                    if outbreaks[id]?.arrival == nil, world.crews.contains(where: {
                        $0.role == .military && $0.plot == id && $0.deployed && $0.thermal == nil
                    }) { outbreaks[id]?.arrival = time } }
                for id in outbreaks.keys.sorted() where byPlot[id] == nil || byPlot[id] == .cleared {
                    let cleared = byPlot[id] == .cleared || world.log.events.contains { $0 == .containment(id, .cleared) }
                    recordOutbreak(id, cleared ? time : nil) }
                for id in world.craters.keys where craters[id] == nil { craters[id] = time }
                for id in craters.keys.sorted() where world.plots[id]?.life == .foundations { recordCrater(id, time) }
                if i % 120 == 0 { let hash = digest(cycle.director.worldState)
                    if run == 0 { hashes.append(hash) }
                    else if hashes[i / 120] != hash { audit.fail(.cycleDeterminism, "hash mismatch at \(time)s") } }
                if i == 1400 {
                    let remaining = ["fire": world.fires.count, "wreck": world.wrecks.count, "containment": world.containments.count,
                                     "crater": world.craters.count, "infectedCells": world.field.infection.count { $0 > 0 },
                                     "walls": world.field.sealed.count { $0 > 0 }, "loose": world.motion.bodies.count { world.motion.loose($0, world.field) },
                                     "zombies": world.motion.bodies.count { $0.kind == .zombie && $0.hp > 0 }, "corpses": world.motion.remains.count]
                    clearAt350.append(remaining)
                    if remaining.values.contains(where: { $0 != 0 }) { audit.fail(.cycleDeterminism, "run \(run + 1) not clear at 350s: \(remaining.filter { $0.value > 0 }), bodies: \(Array(world.motion.remains).map { ($0.id, $0.plot, $0.since, $0.target) })") } }
                guard run == 0 else { continue }
                func note(_ key: String) {
                    if let last = intervals[key]?.indices.last, intervals[key]![last][1] >= time - WorldClock.dt { intervals[key]![last][1] = time }
                    else { intervals[key, default: []].append([time, time]) } }
                for life in lives where world.plots.values.contains(where: { $0.life == life }) { note("\(life)") }
                for (id, phase) in byPlot { note("\(phase)")
                    if phase == .holding || phase == .lockdown { note("\(phase):\(id)") }
                    let f = world.field
                    for i in world.containments[id]!.blueprint where phase != .cleared { let prior = priorField?.sealed[i] ?? 0
                        if f.sealed[i] > prior { note("building:\(id)") }
                        if f.flags[i] & WorldField.walled != 0, f.sealed[i] < 200 { note("breach:\(id)") }
                        if prior < 200, f.sealed[i] >= 200, (priorField?.flags[i] ?? 0) & WorldField.walled != 0 { note("patched:\(id)") } } }
                priorField = world.field
                for id in priorZones where byPlot[id] == nil && world.log.events.contains(.containment(id, .cleared)) { note("cleared") }
                priorZones = Set(byPlot.keys)
                for key in audit.changes { note(key) }
                for (key, empty) in [("corpses", world.motion.remains.isEmpty), ("fire", world.fires.isEmpty),
                                     ("wreck", world.wrecks.isEmpty), ("crater", world.craters.isEmpty)] where !empty { note(key) }
                if world.plots.values.contains(where: \.repairing) { note("repairing") }
                if world.crews.contains(where: { $0.role == .golem && $0.phase != .idle }) { note("golem") }
                if world.wrecks.values.contains(where: { $0.tow >= 0 }) { note("towHaul") }
                let k = CGPoint(x: frame.kaiju.x, y: frame.kaiju.y)
                if let lastKaiju, lastKaiju != k { note("kaijuWalk") }
                lastKaiju = k
                for c in world.crews where c.deployed {
                    if let air = c.air {
                        if c.role == .fire ? world.parcels.contains(where: { $0.src == -Int16(c.slot + 1) })
                            : c.phase == .working && !air.stations.isEmpty { note(c.id) } }
                    else if c.role == .tow || c.role == .military { note(c.role.rawValue) } }
                if pauseAt == 0, !world.fires.isEmpty || !world.wrecks.isEmpty || i == 1440 {
                    pauseAt = time
                    var copy = cycle.director.worldState!, ticks = 0
                    let clock = copy.clock, before = digest(copy)
                    copy.advance(to: cycle.start + time + 10, paused: true) { _, _ in ticks += 1; return .init() }
                    if ticks != 0 || copy.clock.step != clock.step || copy.clock.beat(at: cycle.start + time + 10) != clock.beat(at: cycle.start + time)
                        || digest(copy) != before { audit.fail(.cycleDeterminism, "world changed during 10s pause at \(time)s") } } }
            drops = max(drops, cycle.director.worldState.parcelsAnalytic)
            for id in outbreaks.keys.sorted() { recordOutbreak(id, nil) }
            for id in craters.keys.sorted() { recordCrater(id, nil) } }
        for key in lives.map({ "\($0)" }) + phases.map({ "\($0)" })
            + ["fire", "wreck", "tow", "military", "fireHeli", "milHeli", "repairing", "golem", "towHaul", "kaijuWalk"] where intervals[key] == nil {
            audit.fail(.cycleDeterminism, "missing \(key)") }
        let ratio = Double(audit.counts["haul", default: 0]) / Double(max(1, audit.counts["settle", default: 0]))
        if ratio < 0.30 {
            let removals = ["settle", "haul", "absorb", "decay", "salvage"].map { "\($0)=\(audit.counts[$0, default: 0])" }
            audit.fail(.locality, "haul/settle \(ratio) below 0.30: \(removals.joined(separator: ", "))") }
        return audit.summary(dropped: drops).merging(["scenario": "demo-cycle", "haulRatio": ratio, "hashes": hashes, "hashPeriodSeconds": 30, "intervals": intervals,
                "clearAt350": clearAt350, "outbreakClearance": outbreakClearance, "craterRebuilds": craterRebuilds,
                "pauseAt": pauseAt, "pauseSeconds": 10,
                "checks": [TourCheck.containmentSealed, .cycleDeterminism, .ballistic, .noPop, .continuity, .locality].map(\.rawValue)]) { $1 } }
    /// `CityWorldSimulation.frame` alone, 120 consecutive 60 Hz ticks per map.
    private static func simTick(ticks: Int, outbreak: Bool, crowd: Bool) -> [String: Any] { pinned(0.55) {
        var report: [String: Any] = ["scenario": crowd ? "sim-tick-crowd" : outbreak ? "sim-tick-outbreak" : "sim-tick"], violations: [String] = []
        for map in (crowd ? [.demo] : [CityScenario.Fixture.colby, .demo]) { let name = map.rawValue
            let (_, scape, staticPaths, director) = scene(for: map, isolated: outbreak), sample = CityPalette.frame(date: date, demo: false).sample
            if crowd { director.agentSystem(scape: scape, staticPaths: staticPaths).crowdOverride = 1_000 }
            @MainActor func tick(_ offset: Double) -> CityFrameState {
                director.frame(scape: scape, staticPaths: staticPaths, date: date + offset, band: .province,
                    reduceMotion: false, sample: sample) }
            let cold = captureTime { gridSize(tick(0)) }, fixedTicks = crowd ? ticks : ticks / Int(60 * WorldClock.dt)
            var warm = 0.0, shots = 0, peak = 0
            if crowd { warm = 60; _ = tick(warm) }
            let cap = 256, flight = 16, syntheticSrc: Int16 = -30_000
            if outbreak {
                let state = director.worldState!, grid = state.field, seedStep = state.clock.step + 1
                guard state.containments.isEmpty, let truck = state.crews.first(where: { $0.role == .military && $0.air == nil && $0.phase == .idle }),
                      let (plot, ord) = scape.plots.cityFirst({ p -> (CityPlot, UInt16)? in
                    guard !p.isCivic, let n = grid.ordinal[p.id], !state.motion.boxRange[Int(n)].isEmpty, let i = grid.index(p.footprint.cityCenter),
                          let stop = grid.routes?.route(to: grid.center(i), role: truck.role, slot: truck.slot, crews: state.crews).last?.end,
                          stop.y >= p.footprint.maxY, stop.cityDistance(CGPoint(x: p.footprint.midX, y: p.footprint.maxY - 3)) <= 14 else { return nil }
                    return (p, n) }) else { violations.append("\(name) has no eligible outbreak plot"); continue }
                director.benchmarkInputs = { w, _ in if w.clock.step == seedStep { w.seedZone(plot.id, strength: 1) } }
                while shots == 0 && warm < 240 * WorldClock.dt {
                    warm += WorldClock.dt
                    let combat = tick(warm).directives.world.motion
                    if combat.alive(ord) > 0 { shots = combat.events.count { $0.kind == .rifle || $0.kind == .blast || $0.kind == .miss } } }
                director.benchmarkInputs = nil
                if shots == 0 { violations.append("\(name) outbreak never engaged") }
                let f = director.worldState.field, start = director.worldState.clock.step + 1
                let sites = f.cells(in: plot.footprint.cityInset(-8)).filter { let flags = f.flags[$0]
                    return flags & WorldField.walkable != 0 && flags & (WorldField.barrier | WorldField.riverWater) == 0 }
                guard !sites.isEmpty else { violations.append("\(name) has no parcel landing sites"); continue }
                // Describe the rolling cohort at the cap. Only launch missing trajectories;
                // the rest are already in flight and must not be injected or applied again.
                let packets: [[WorldState.Parcel]] = (start..<(start + fixedTicks)).map { step in
                    (0..<cap).map { k in
                        let delay = k / (cap / flight), j = k % (cap / flight) * flight + (step - start + delay) % flight
                        let i = sites[j * sites.count / cap], p = f.center(i), t = Float(flight) * Float(WorldClock.dt), land = Int32(step + delay)
                        let water = (j / flight).isMultiple(of: 2)
                        return .init(o: .init(Float(p.x) - 2, Float(p.y), Float(f.plotZ[Int(f.plot[i])]) + 14 * t * t),
                                     v: .init(2 / t, 0, 0), t0: land - Int32(flight), land: land, cell: Int32(i),
                                     mass: water ? 96 : 120, kind: water ? .water : .decon, src: syntheticSrc + Int16(j), zone: ord) } }
                director.benchmarkInputs = { state, inputs in
                    let offset = state.clock.step - start
                    guard packets.indices.contains(offset) else { return }
                    var room = cap - state.parcels.count
                    guard room > 0 else { return }
                    if room == cap { inputs.parcels = packets[offset]; return }
                    var flying = SIMD4<UInt64>.zero
                    for parcel in state.parcels {
                        let slot = Int(parcel.src) - Int(syntheticSrc)
                        if (0..<cap).contains(slot) { flying[slot >> 6] |= 1 << (slot & 63) } }
                    inputs.parcels.reserveCapacity(room)
                    // Packets are sorted by landing step. If genuine emissions occupy slots,
                    // prioritize the nearest missing arrivals and leave future ones unlaunched.
                    for parcel in packets[offset] {
                        let slot = Int(parcel.src) - Int(syntheticSrc)
                        guard flying[slot >> 6] & (1 << (slot & 63)) == 0 else { continue }
                        inputs.parcels.append(parcel); room -= 1
                        if room == 0 { break } } } }
            var samples: [Double] = [], stepped: [Double] = [], worldSteps: [Double] = []
            samples.reserveCapacity(ticks)
            var lastStep = director.worldState.clock.step
            var arrivals: [Double] = [], phases: [String: [Double]] = [:], scans: [Int] = [], landed: [Int] = [], loads: [Int] = []
            _ = CityFrameProfiler.drain()
            for i in 1...ticks { let (frame, ms) = captureTime { tick(warm + Double(i) * (crowd ? WorldClock.dt : 1 / 60)) }
                if director.worldState.motion.plans.searches > 12 { violations.append("Exceeded fixed-tick path budget") }
                let w = frame.directives.world, worldMs = CityFrameProfiler.take(.world)
                samples.append(ms)
                for phase in [CityFrameProfiler.Phase.traffic, .population, .snapshot, .director, .agents] {
                    let elapsed = CityFrameProfiler.take(phase)
                    phases[phase.label, default: []].append(elapsed)
                    if w.step != lastStep { phases[phase.label + ".stepped", default: []].append(elapsed) } }
                if w.motion.plans.searches > 12 { violations.append("Planning budget exceeded at \(w.step)") }
                if w.step != lastStep, let timing = director.worldState.combatTiming {
                    if w.step != lastStep + 1 { violations.append("\(name) skipped fixed steps after \(lastStep)") }
                    phases["combat.decisions", default: []].append(timing.decisions); phases["combat.physics", default: []].append(timing.physics)
                    arrivals.append(timing.arrival * 1_000); scans.append(timing.scanned); loads.append(timing.loaded)
                    let count = w.landed.count { Int($0.land) == w.step }
                    if timing.scanned > count + 1 { violations.append("\(name) step \(w.step) scanned \(timing.scanned) for \(count) arrivals") }
                    if outbreak { landed.append(w.landed.count { $0.src >= syntheticSrc && $0.src < syntheticSrc + Int16(cap) && Int($0.land) == w.step }) }
                    stepped.append(ms); worldSteps.append(worldMs); lastStep = w.step }
                peak = max(peak, w.motion.bodies.count) }
            director.benchmarkInputs = nil
            let spills = director.worldState.spillCount, drops = director.worldState.parcelsAnalytic
            if outbreak && spills > 0 { violations.append("\(name) single outbreak produced \(spills) spills") }
            let sampleStats = stats(samples), stepStats = stats(stepped), worldP95 = p95(worldSteps.sorted())
            let resume = crowd ? 0 : captureTime { _ = tick(1_800) }.ms
            let limit = crowd ? 1.0 : outbreak ? 0.50 : 0.60
            if !crowd && sampleStats["p95"]! >= limit { violations.append("\(name) tick p95 outside \(limit) ms budget") }
            if worldP95 > limit { violations.append("\(name) world-step p95 exceeds \(limit) ms") }
            if crowd { let times = zip(phases[CityFrameProfiler.Phase.population.label]!, phases[CityFrameProfiler.Phase.agents.label]!).map(+)
                report["populationAndAgentsMs"] = stats(times)
                report["streetHumans"] = director.worldState.motion.citizens.count { $0.kind == .civilian }
                if p95(times.sorted()) > 0.5 { violations.append("crowd update exceeds 0.5 ms") }
            } else if (stepStats["p95"] ?? 0) > 0.40 { violations.append("\(name) fixed-step frame p95 exceeds 0.40 ms") }
            let arrivalStats = stats(arrivals)
            if (arrivalStats["p95"] ?? 0) > 12 { violations.append("\(name) parcel arrival p95 exceeds 12 µs") }
            if worldSteps.count != fixedTicks { violations.append("\(name) unexpected world-step sample count \(worldSteps.count)") }
            if outbreak && (loads.contains { $0 != cap } || landed.contains { $0 != cap / flight }) {
                violations.append("\(name) missing required 256-parcel load or arrivals") }
            report[name] = ["coldTickMs": cold.ms, "ticks": sampleStats, "resumeTickMs": resume,
                "worldGrid": cold.value, "worldStepP95Ms": worldP95, "warmupSeconds": warm,
                "phasesMs": phases.mapValues(stats), "fixedStepFrames": stepStats, "fixedStepFramesMs": stepped,
                "parcelArrivalUs": arrivalStats, "parcelLoadPerStep": loads, "parcelScansPerStep": scans, "syntheticLandingsPerStep": landed,
                "openingShots": shots, "peakCombatBodies": peak, "parcelsAnalytic": drops, "spillCount": spills] }
        report["violations"] = violations
        return report } } }
enum CityFrameProfiler {
    enum WorldPhase: Int, CaseIterable { case reconcile, configure, barriers, routes, orders, resolve, burn, parcels, containments }
    struct CombatTiming: Sendable {
        private var stamp: UInt64 = 0, ms = SIMD16<Double>.zero
        private(set) var arrival = 0.0, scanned = 0
        var loaded = 0
        var decisions: Double { ms[WorldPhase.orders.rawValue] }
        var physics: Double { ms[WorldPhase.resolve.rawValue] }
        mutating func reset() { ms = .zero; begin() }
        mutating func mark(_ phase: WorldPhase) { let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            ms[phase.rawValue] += Double(now - stamp) / 1e6; stamp = now }
        mutating func arrived(_ start: UInt64, scanned: Int) {
            arrival = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6; self.scanned = scanned }
        mutating func begin() { stamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
        mutating func decided() { mark(.orders) }
        mutating func resolved() { mark(.resolve) } }
    enum Phase: Int, CaseIterable {
        case sim, backdrop, overlay, lights, staticWorld, enqueueAgents, depthSort, depthDraw, groundShadows, skyFX, labels
        case voxelBuild, voxelShade, traffic, population, world, snapshot, director, agents, hose, parcel, plume, smoke, combat
        var label: String {
            switch self {
            case .sim: "sim.frame"; case .traffic, .population, .world, .snapshot, .director, .agents: "sim.\(self)"
            case .hose, .parcel, .plume, .smoke, .combat: "depthDraw.\(self)"
            case .backdrop: "backdrop"; case .overlay: "overlay (total)"
            case .lights, .staticWorld, .enqueueAgents, .depthSort, .depthDraw, .groundShadows: "overlay.\(self)"
            case .skyFX: "overlay.weatherSkyFX"
            case .labels: "overlay.labels+ui"; case .voxelBuild: "voxel.build (miss)"
            case .voxelShade: "voxel.shade (miss)" } } }
    private final class Counters {
        var enabled = false
        var nanos = [UInt64](repeating: 0, count: Phase.allCases.count)
        var world = 0.0
    }
    private static let lane = CityRasterLocal { Counters() }
    static var isEnabled: Bool { get { lane.value.enabled } set { lane.value.enabled = newValue } }
    static var lastWorldMs: Double { lane.value.world }
    @inline(__always) static func start() -> UInt64 { isEnabled ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0 }
    @inline(__always) static func stop(_ phase: Phase, _ start: UInt64) {
        guard start != 0 else { return }
        let elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- start, state = lane.value
        state.nanos[phase.rawValue] &+= elapsed
        if phase == .world { state.world = max(state.world, Double(elapsed) / 1_000_000) }
    }
    static func beginSteps() { lane.value.world = 0 }
    @inline(__always) fileprivate static func take(_ phase: Phase) -> Double {
        let state = lane.value, i = phase.rawValue, elapsed = state.nanos[i]
        state.nanos[i] = 0
        return Double(elapsed) / 1_000_000 }
    /// Milliseconds accumulated per phase since the last drain; resets them.
    static func drain() -> [Phase: Double] { Phase.allCases.reduce(into: [:]) { $0[$1] = take($1) } } }
