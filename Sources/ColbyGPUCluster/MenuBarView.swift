import SwiftUI
import AppKit

enum AppTheme: String, CaseIterable, Identifiable {
    case system, graphite, blueprint, terminal
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    private struct Inks {
        let background, surface, elevated, primary, secondary, masonry: UInt32, divider: Double
        func palette(light: Self? = nil, mono: Bool = false) -> AppPalette {
            func color(_ key: KeyPath<Self, UInt32>, _ opacity: KeyPath<Self, Double>? = nil) -> Color {
                let alpha: Double = opacity.map { self[keyPath: $0] } ?? 1
                let lightAlpha: Double = opacity.flatMap { path in light.map { $0[keyPath: path] } } ?? 1
                guard let light else { return Color(hex: self[keyPath: key], alpha: alpha) }
                return .adaptive(light: light[keyPath: key], dark: self[keyPath: key],
                                 lightAlpha: lightAlpha, darkAlpha: alpha)
            }
            return AppPalette(background: color(\.background), surface: color(\.surface), elevated: color(\.elevated),
                              divider: color(\.primary, \.divider), primary: color(\.primary), secondary: color(\.secondary),
                              masonry: color(\.masonry), adapts: light != nil, design: mono ? .monospaced : .default)
        }
    }
    private static let paper = Inks(background: 0xF4EFE4, surface: 0xFAF7EF, elevated: 0xEAE3D3, primary: 0x23222B,
                                    secondary: 0x5F5B52, masonry: 0x5B574F, divider: 0.16)
    private static let soot = Inks(background: 0x1D1C1B, surface: 0x262523, elevated: 0x35332F, primary: 0xEFEADF,
                                   secondary: 0xB3AEA2, masonry: 0x625E57, divider: 0.14)
    private static let graphiteInk = soot.palette()
    private static let inks: [Self: AppPalette] = [.system: soot.palette(light: paper),
        .blueprint: Inks(background: 0x14263F, surface: 0x1A2F4C, elevated: 0x223A5A, primary: 0xE8EFF5,
                         secondary: 0xA9BCCF, masonry: 0x4A6788, divider: 0.16).palette(),
        .terminal: Inks(background: 0x0F130F, surface: 0x151A14, elevated: 0x1D241B, primary: 0xD3E8C4,
                        secondary: 0x99AF8D, masonry: 0x485C40, divider: 0.16).palette(mono: true)]
    var palette: AppPalette { Self.inks[self, default: Self.graphiteInk] }
}
/// Type comes in 11, 13 and 15 pt only. Colour is reserved for state and for the user's own work.
struct AppPalette {
    let background, surface, elevated, divider, primary, secondary, masonry: Color
    let adapts: Bool, design: Font.Design
    var own: Color { tint(SiteState.Code.mine.scene.pigment) }
    func text(_ size: CGFloat = 13, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: design).monospacedDigit() }
    func tint(_ pigment: SiteState.Pigment) -> Color {
        adapts ? .adaptive(light: pigment.inks.paper, dark: pigment.inks.dark) : Color(hex: pigment.inks.dark)
    }
    func status(_ status: NodeStatus) -> Color { tint(SiteState.Code.status(status).scene.pigment) }
    func body(_ title: String, _ weight: Font.Weight = .regular, _ color: Color? = nil) -> Text {
        Text(title).font(text(13, weight)).foregroundStyle(color ?? primary)
    }
    func caption(_ title: String, _ color: Color? = nil) -> Text { Text(title).font(text(11)).foregroundStyle(color ?? secondary) }
    func heading(_ title: String) -> some View {
        Text(title).font(text(13, .semibold)).foregroundStyle(primary).accessibilityAddTraits(.isHeader)
    }
}
extension Color {
    init(hex: UInt32, alpha: Double = 1) { self.init(nsColor: Self.rgb(hex, alpha: alpha)) }
    private static func rgb(_ hex: UInt32, alpha: Double) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    static func adaptive(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark, alpha: darkAlpha) : rgb(light, alpha: lightAlpha)
        })
    }
}

// MARK: - Words
/// Every sentence the shell says about a machine, a job or a length of time.
enum ShellText {
    static func duration(_ seconds: Int, rough: Bool = false) -> String {
        let minutes = max(1, Int((Double(seconds) / 60).rounded())), hours = Double(minutes) / 60
        if minutes < 60 || rough && minutes < 90 { return "\(minutes) min" }
        if minutes < 36 * 60 {
            if rough { return "\(Int(hours.rounded())) h" }
            return "\(minutes / 60) h" + (minutes % 60 == 0 ? "" : " \(minutes % 60) min")
        }
        let whole = Int((hours / 24).rounded(.down)), rest = Int(hours.rounded()) - whole * 24
        if rough || rest == 0 { return counted(max(1, Int((hours / 24).rounded())), "day") }
        return "\(counted(whole, "day")) \(rest) h"
    }
    static func age(_ date: Date, at now: Date) -> String {
        let seconds = Int(DateInterval(start: min(date, now), end: now).duration)
        return seconds < 60 ? "\(seconds) s" : duration(seconds, rough: true)
    }
    static func typeName(_ profile: String, _ fallback: String) -> String {
        switch GPUTier(rawValue: profile) {
        case .rtxpro6000: "RTX Pro"
        case .mig: "MIG slice"
        case .other, nil: fallback
        case let tier?: tier.shortLabel
        }
    }
    /// The size on the box. A driver reports slightly less, which would read as a different card.
    static func memory(_ resource: GPUResource) -> Double { max(resource.vramGB, GPUHardwareProfile.lookup(resource.gpuType).vramGB).rounded() }
    static func hardware(_ resource: GPUResource) -> String {
        typeName(resource.profile, resource.gpuType) + (memory(resource) > 0 ? ", \(Int(memory(resource))) GB" : "")
    }
    static func hardware(_ node: ClusterNode) -> String {
        if node.kind == .cpu { return cpu(node.cpu?.total, node.memoryMB?.total) ?? "CPU" }
        return node.gres.lazy.filter { $0.count > 0 }.map(hardware).joined(separator: " + ").nonEmpty ?? "No GPUs reported"
    }
    static func request(gpu requests: [JobGPURequest]?, cpus: Int?, memoryMB: Int?) -> String? {
        let asked = (requests ?? []).filter { $0.count > 0 }, count = asked.reduce(0) { $0 + $1.count }
        guard count > 0 else { return cpu(cpus, memoryMB) }
        let types = Set(asked.map { ask in ask.type.map { typeName(GPUHardwareProfile.lookup($0).profile, $0) } ?? "" })
        let type = types.count == 1 ? types.first ?? "" : ""
        return type == "MIG slice" ? counted(count, type) : "\(count) \(type.isEmpty ? "" : type + " ")GPU\(count == 1 ? "" : "s")"
    }
    static func gigabytes(_ mib: Double) -> String { String(format: "%.0f", (mib / 1024).rounded()) }
    private static func cpu(_ cpus: Int?, _ memoryMB: Int?) -> String? {
        let parts = [cpus.positive.map { counted($0, "core") }, memoryMB.positive.map { "\(gigabytes(Double($0))) GB RAM" }]
        return parts.compactMap { $0 }.joined(separator: ", ").nonEmpty
    }
    /// The first GPU to come back, which is not the time the whole machine empties.
    static func firstBack(_ node: ClusterNode) -> Int? {
        node.jobs.lazy.filter { $0.holdsAllocation && (node.kind == .cpu || $0.gpuRequests == nil || $0.requestsGPU) }.compactMap(\.remainingSeconds).min()
    }
    static func state(_ node: ClusterNode, _ resource: GPUResource? = nil) -> String {
        if node.status == .unknown { return "Not reporting" }
        if node.status == .drain {
            return switch SiteFacts.outage(for: node)?.code {
            case .draining: "Draining, not taking jobs"
            case .down: "Down"
            case .failed: "Failed"
            default: node.stateLabel.lowercased().contains("reserved") ? "Reserved, not taking other jobs"
                : node.plannedMaintenance ? "In maintenance, not taking jobs" : "Out of service, not taking jobs"
            }
        }
        if node.kind == .cpu {
            guard let total = node.cpu?.total else { return "Cores not reported" }
            guard let free = node.cpu?.free else { return "Core use unknown" }
            return free == 0 ? "All \(total) cores in use" : "\(free) of \(total) cores free"
        }
        let gres = resource.map { [$0] } ?? node.gres, total = gres.reduce(0) { $0 + $1.count }
        guard total > 0 else { return "No GPUs reported" }
        let unknown = gres.reduce(0) { $0 + ($1.used == nil ? $1.count : 0) }, free = gres.reduce(0) { $0 + ($1.free ?? 0) }
        if unknown == total { return "GPU usage unknown" }
        if unknown > 0 { return "\(free) of \(total) free, \(unknown) unknown" }
        if free > 0 { return free == total ? "\(free) free" : "\(free) of \(total) free" }
        return "Full" + (firstBack(node).map { ", first GPU back in about \(duration($0, rough: true))" } ?? "")
    }
    static func reason(_ raw: String) -> String {
        let code = raw.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        switch code {
        case "Resources": return "Waiting for enough free GPUs"
        case "Priority": return "Others are ahead in line"
        case "Dependency": return "Waiting for another job to finish"
        case "DependencyNeverSatisfied": return "The job it depends on failed, so it cannot start"
        case "BeginTime": return "Waiting for its start time"
        case "Reservation": return "Waiting for a reserved time"
        case "ReqNodeNotAvail": return "The machine it needs is unavailable"
        case "PartitionDown": return "Its partition is down"
        case "PartitionConfig": return "Its partition does not allow this request"
        default: return code.contains("Limit") || code.hasPrefix("Assoc") || code.hasPrefix("QOS") ? "At a job limit" : raw
        }
    }
    static func reason(_ job: PendingJob) -> String {
        job.queueKind == .cpu && job.reason == "Resources" ? "Waiting for enough free cores" : reason(job.reason)
    }
    static func blocker(_ blocker: QueueLedger.FullNodeBlocker) -> String {
        "Needs \(counted(blocker.requested, "GPU")) on one machine. \(blocker.host) has \(blocker.free) of \(blocker.total) free"
    }
    static func list(_ names: [String]) -> String {
        names.count < 2 ? names.first ?? "" : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
}
/// A warning is one sentence. Everything behind it, including the raw error, is in the tooltip.
@MainActor struct ClusterNotice: Equatable {
    let text, help: String
    init(text: String, help: String) { (self.text, self.help) = (text, help) }
    init?(store: ClusterStore, at now: Date) {
        let stale = store.refreshState(at: now) == .stale, partial = store.snapshot.partialSnapshotRibbonText
        if store.errorMessage != nil { text = store.snapshot.nodes.isEmpty && store.snapshot.cpuNodes.isEmpty ? "Can’t reach the cluster." : "Can’t reach the cluster. This is its last known state." }
        else if store.isStatusPageFallback { text = "Showing Colby’s public page, which has no jobs or queue." }
        else if partial != nil { text = "Part of the cluster did not report, so some of this may be missing." }
        else if stale { text = "This is the last known state. Newer data has not arrived." }
        else { return nil }
        let failed = store.errorMessage.map { error in error + (store.lastErrorAt.map { "\nFailed \(ShellText.age($0, at: now)) ago" } ?? "") }
        let updated = store.lastSuccessfulAt.map { "Last updated \(ShellText.age($0, at: now)) ago" }
        help = [failed, store.statusPageFallbackMessage, partial, store.isCachedSnapshot ? "Saved from an earlier session" : nil, updated]
            .compactMap { $0 }.joined(separator: "\n")
    }
}

// MARK: - The GPU street
/// One lot per physical GPU. The mode comes from SiteFacts, as it does for the city.
struct GPULot: Equatable { let mode: SiteState.Mode, own: Bool }
struct GPUStreet: Equatable {
    struct Block: Equatable, Identifiable { let id, node, sentence: String, plotID: String?, lots: [GPULot] }
    struct Group: Equatable, Identifiable {
        let name: String, tier: GPUTier
        var blocks: [Block]
        var id: String { name }
        var free: Int { blocks.reduce(0) { $0 + $1.lots.count { $0.mode == .vacant } } }
        var lots: Int { blocks.reduce(0) { $0 + $1.lots.count } }
    }
    private(set) var groups: [Group] = []
    init(nodes: [ClusterNode], identity: ClusterIdentity) {
        let ordered = nodes.sorted(by: ClusterNode.nameOrder)
        for tier in GPUTier.allCases {
            for node in ordered {
                let lots = Self.lots(node, identity: identity), plots = CityAtlasLayout.plotIDs(for: node)
                var offset = 0
                for (resource, row) in zip(node.gres, lots) where resource.count > 0 {
                    defer { offset += resource.count }
                    guard (GPUTier(rawValue: resource.profile) ?? .other) == tier else { continue }
                    let name = ShellText.typeName(resource.profile, resource.gpuType), noun = tier == .mig ? "slice" : "GPU"
                    let state = ShellText.state(node, resource), spoken = state.hasPrefix("GPU") ? state : state.prefix(1).lowercased() + state.dropFirst()
                    let block = Block(id: "\(node.name):\(resource.gpuType)", node: node.name,
                                      sentence: "\(name) · \(node.name) · \(counted(resource.count, noun)) · \(spoken)",
                                      plotID: plots.indices.contains(offset) ? plots[offset] : nil, lots: row)
                    if let i = groups.firstIndex(where: { $0.name == name }) { groups[i].blocks.append(block) }
                    else { groups.append(Group(name: name, tier: tier, blocks: [block])) }
                }
            }
        }
    }
    static func lots(_ node: ClusterNode, identity: ClusterIdentity) -> [[GPULot]] {
        var own = [Int](repeating: 0, count: node.gres.count)
        for job in node.jobs where job.holdsAllocation && identity.isOwn(job.user) {
            for ask in job.gpuRequests ?? [] {
                var left = ask.count
                for i in node.gres.indices where ask.type.map({ GPUHardwareProfile.lookup($0).profile == node.gres[i].profile }) ?? true {
                    let taken = max(0, min(left, (node.gres[i].used ?? 0) - own[i]))
                    own[i] += taken
                    left -= taken
                }
            }
        }
        return zip(node.gres, own).map { resource, mine in
            (0..<max(0, resource.count)).map { slot in
                let mode: SiteState.Mode = node.acceptsAllocations ? SiteFacts.mode(for: node, slotUsed: resource.used.map { slot < $0 })
                    : node.status == .unknown ? .unknown : .closed
                return GPULot(mode: mode, own: slot < mine)
            }
        }
    }
    /// Widest buildings that still fit the row, so 24 GPUs stay one to one.
    struct Fit: Equatable { let width: Int, cell, gap: CGFloat }
    static let nodeGap: CGFloat = 4
    func fit(_ available: CGFloat) -> Fit {
        let options = [Fit(width: 7, cell: 2, gap: 18), Fit(width: 7, cell: 2, gap: 10), Fit(width: 5, cell: 2, gap: 12),
                       Fit(width: 5, cell: 2, gap: 8), Fit(width: 3, cell: 2, gap: 8), Fit(width: 3, cell: 1, gap: 6)]
        return options.first { option in
            groups.reduce(-option.gap) { sum, group in
                let blocks = group.blocks.reduce(-Self.nodeGap) { $0 + PixelLots.width($1.lots.count, option) + Self.nodeGap }
                return sum + max(blocks, CGFloat(group.name.count) * 6.6) + option.gap
            } <= available
        } ?? options[options.count - 1]
    }
}
/// Buildings on whole pixels: standing and lit is in use, a low ruin is free, a fence is out of service, dots are unknown.
struct PixelLots: View {
    static let rows = 10
    let lots: [GPULot], tier: GPUTier, fit: GPUStreet.Fit, palette: AppPalette
    static func width(_ count: Int, _ fit: GPUStreet.Fit) -> CGFloat { CGFloat(count * (fit.width + 1) - 1) * fit.cell }
    static func height(_ tier: GPUTier) -> Int {
        switch tier { case .h200: 10; case .rtxpro6000: 8; case .a100: 7; case .l40s: 6; case .l4: 5; case .mig, .other: 4 }
    }
    var body: some View {
        Canvas { context, _ in
            for (i, lot) in lots.enumerated() { draw(lot, at: i * (fit.width + 1), context) }
        }.frame(width: Self.width(lots.count, fit), height: CGFloat(Self.rows) * fit.cell).accessibilityHidden(true)
    }
    private func draw(_ lot: GPULot, at left: Int, _ context: GraphicsContext) {
        let w = fit.width, h = Self.height(tier), top = Self.rows - h
        func fill(_ color: Color, _ cells: (inout Path) -> Void) { context.fill(Path(cells), with: .color(color)) }
        func box(_ path: inout Path, _ x: Int, _ y: Int, _ width: Int = 1, _ height: Int = 1) {
            path.addRect(CGRect(x: CGFloat(left + x) * fit.cell, y: CGFloat(y) * fit.cell, width: CGFloat(width) * fit.cell, height: CGFloat(height) * fit.cell))
        }
        switch lot.mode {
        case .lit, .half:
            fill(palette.masonry) { box(&$0, 0, top, w, h) }
            fill((lot.own ? SiteState.Code.mine : .active).scene.pigment.color) { path in
                for y in stride(from: top + 1, to: Self.rows - 1, by: 2) { for x in stride(from: 1, to: w - 1, by: 2) { box(&path, x, y) } }
            }
        case .vacant:
            fill(palette.status(.idle)) { path in
                box(&path, 0, Self.rows - 3, 1, 2); box(&path, w - 1, Self.rows - 2); box(&path, 0, Self.rows - 1, w)
                if w > 3 { box(&path, 2, Self.rows - 2) }
            }
        case .closed:
            fill(palette.masonry.opacity(0.7)) { path in
                box(&path, 0, top, w); box(&path, 0, top + 1, 1, h - 1); box(&path, w - 1, top + 1, 1, h - 1)
            }
            fill(palette.status(.drain)) { path in
                box(&path, 0, Self.rows - 2, w)
                for x in stride(from: 0, to: w, by: 2) { box(&path, x, Self.rows - 3); box(&path, x, Self.rows - 1) }
            }
        case .unknown:
            fill(palette.status(.unknown)) { path in
                for x in stride(from: 0, to: w, by: 2) { box(&path, x, top); box(&path, x, Self.rows - 1) }
                for y in stride(from: top + 2, to: Self.rows - 1, by: 2) { box(&path, 0, y); box(&path, w - 1, y) }
            }
        }
    }
}
/// Digits only, five by seven whole pixels.
struct PixelNumeral: View {
    let value: Int, color: Color
    private static let cell: CGFloat = 3
    private static let glyphs: [[UInt8]] = [
        [14, 17, 19, 21, 25, 17, 14], [4, 12, 4, 4, 4, 4, 14], [14, 17, 1, 2, 4, 8, 31], [31, 2, 4, 2, 1, 17, 14], [2, 6, 10, 18, 31, 2, 2],
        [31, 16, 30, 1, 1, 17, 14], [6, 8, 16, 30, 17, 17, 14], [31, 1, 2, 4, 8, 8, 8], [14, 17, 17, 14, 17, 17, 14], [14, 17, 17, 15, 1, 2, 12]]
    var body: some View {
        let digits = String(max(0, value)).compactMap(\.wholeNumberValue)
        Canvas { context, _ in
            var path = Path()
            for (i, digit) in digits.enumerated() {
                for (y, row) in Self.glyphs[digit].enumerated() {
                    for x in 0..<5 where row >> (4 - x) & 1 == 1 {
                        path.addRect(CGRect(x: CGFloat(i * 6 + x) * Self.cell, y: CGFloat(y) * Self.cell, width: Self.cell, height: Self.cell))
                    }
                }
            }
            context.fill(path, with: .color(color))
        }.frame(width: CGFloat(digits.count * 6 - 1) * Self.cell, height: 7 * Self.cell)
            .alignmentGuide(.firstTextBaseline) { $0.height }.accessibilityLabel(value.formatted())
    }
}

// MARK: - Shared controls
let panelInset: CGFloat = 14
extension View {
    func shellButton(_ palette: AppPalette) -> some View { buttonStyle(ShellButtonStyle(palette: palette)) }
}
extension AppPalette {
    var rule: some View { Rectangle().fill(divider).frame(height: 1).accessibilityHidden(true) }
}
struct ShellButtonStyle: ButtonStyle {
    let palette: AppPalette
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, palette: palette) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration, palette: AppPalette
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovered = false
        var body: some View {
            configuration.label.background(enabled && (hovered || configuration.isPressed) ? palette.elevated : .clear)
                .overlay { if focused { Rectangle().strokeBorder(palette.primary, lineWidth: 2) } }
                .contentShape(Rectangle()).onHover { hovered = $0 }
        }
    }
}
struct ShellCopyButton: View {
    let title, command, accessibilityTitle: String, palette: AppPalette
    @State private var copies = 0
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            (copied, copies) = (true, copies + 1)
        } label: {
            palette.body(copied ? "Copied" : title, .medium).padding(.horizontal, 12).frame(height: 28)
                .overlay(Rectangle().strokeBorder(palette.secondary))
        }.shellButton(palette).help(command).accessibilityLabel(copied ? "Copied" : accessibilityTitle).task(id: copies) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copied = false
        }
    }
}
/// A quiet text row that opens the section below it.
struct ShellDisclosure<Detail: View>: View {
    let title: String, summary: String?, palette: AppPalette
    @Binding var open: Bool
    var inset = panelInset
    @ViewBuilder let detail: () -> Detail
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    palette.body(title, .medium).fixedSize()
                    palette.caption(open ? "Hide" : "Show").underline()
                    Spacer(minLength: 8)
                    if let summary { palette.caption(summary).lineLimit(1) }
                }.padding(.horizontal, inset).frame(height: 32)
            }.shellButton(palette).accessibilityLabel([title, summary].compactMap { $0 }.joined(separator: ", ")).accessibilityHint(open ? "Hide" : "Show")
            if open { detail() }
        }
    }
}
struct ShellTabs<Value: Hashable>: View {
    let values: [Value], palette: AppPalette, label: String
    @Binding var selection: Value
    var height: CGFloat = 28, fills = false
    let title: (Value) -> String
    var body: some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                let selected = selection == value
                Button { selection = value } label: {
                    palette.body(title(value), selected ? .semibold : .regular, selected ? palette.primary : palette.secondary)
                        .lineLimit(1).frame(height: height)
                        .overlay(alignment: .bottom) { if selected { Rectangle().fill(palette.primary).frame(height: 2).padding(.bottom, 4) } }
                        .padding(.horizontal, 8).frame(maxWidth: fills ? .infinity : nil)
                }.shellButton(palette).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

// MARK: - Menu bar item
@MainActor struct MenuBarStatusPresentation: Equatable {
    let text, accessibilityLabel: String
    private static let checkingText = "Checking GPU availability"
    static let checking = Self(text: "Checking GPUs", accessibilityLabel: checkingText)
}
extension MenuBarStatusPresentation {
    init(store: ClusterStore, now: Date = .now) {
        let hasCounts = store.hasLoaded && !store.snapshot.nodes.isEmpty, label: String
        let counts = store.snapshot.menuBarAvailabilityText
        if let error = store.errorMessage {
            text = hasCounts ? "Failed · \(counts)" : "GPU unavailable"
            label = "GPU availability \(hasCounts ? "may be outdated" : "unavailable"): \(error)"
        } else if hasCounts, store.refreshState(at: now) == .stale {
            text = "Stale · \(counts)"
            label = "Last known GPU availability: \(counts)"
        }
        else { text = hasCounts ? counts : Self.checking.text; label = hasCounts ? counts : Self.checkingText }
        accessibilityLabel = store.statusPageFallbackMessage.map { "\(label) · \($0)" } ?? label
    }
}
struct MenuBarStatusLabel: View {
    let store: ClusterStore
    var body: some View {
        let status = store.menuBarStatus
        Text(status.text).monospacedDigit().accessibilityLabel(status.accessibilityLabel)
    }
}
/// Raw values are stored preferences.
enum PanelViewMode: String, CaseIterable {
    case diorama, nodes, queue, router
    var title: String {
        switch self { case .diorama: "City"; case .nodes: "Machines"; case .queue: "Queue"; case .router: "Plan a job" }
    }
}
struct PanelClock: TimelineSchedule {
    let isRunning: Bool
    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        isRunning ? AnySequence(PeriodicTimelineSchedule(from: startDate, by: 1).entries(from: startDate, mode: mode)) : AnySequence(CollectionOfOne(startDate))
    }
}

// MARK: - What the panel knows
/// Snapshot-derived values stay outside the ticking clock.
struct PanelData {
    struct Answer: Equatable { let count: Int?, words, detail: String }
    struct Strip: Equatable { let lead, name, tail: String, reason: String?, more: String? }
    let snapshot: ClusterSnapshot?, identity: ClusterIdentity, street: GPUStreet
    let gpu, cpu: [PendingJob], running: [ClusterJob]
    private let blockers: [String: QueueLedger.FullNodeBlocker]
    init(snapshot: ClusterSnapshot?, identity: ClusterIdentity) {
        (self.snapshot, self.identity) = (snapshot, identity)
        (gpu, cpu) = (snapshot?.gpuPending ?? [], snapshot?.allCPUPending ?? [])
        street = GPUStreet(nodes: snapshot?.nodes ?? [], identity: identity)
        blockers = if let snapshot, !gpu.isEmpty {
            Dictionary(QueueLedger.fullNodeBlockers(snapshot: snapshot, gpu: gpu).lazy.map { ($0.jobID, $0) }, uniquingKeysWith: { first, _ in first })
        } else { [:] }
        var seen = Set<String>()
        running = [snapshot?.nodes ?? [], snapshot?.cpuNodes ?? []].joined().flatMap(\.jobs)
            .filter { $0.holdsAllocation && identity.isOwn($0.user) && seen.insert($0.id).inserted }
    }
    var published: Bool { snapshot?.queuePublished == true || !gpu.isEmpty || !cpu.isEmpty }
    var empty: Bool { snapshot?.nodes.isEmpty != false && snapshot?.cpuNodes.isEmpty != false }
    var ownPending: [PendingJob] { (gpu + cpu).filter { identity.isOwn($0.user) } }
    subscript(scope: NodeComputeKind) -> [PendingJob] { (scope == .gpu ? gpu : cpu).filter { !identity.isOwn($0.user) } }
    func reason(_ job: PendingJob) -> String { blockers[job.id].map(ShellText.blocker) ?? ShellText.reason(job) }

    func answer(stale: Bool, failed: Bool) -> Answer {
        guard let snapshot else { return Answer(count: nil, words: failed ? "Can’t reach the cluster" : "Checking the cluster", detail: "") }
        guard snapshot.totalGPUs > 0 else { return Answer(count: nil, words: "No GPUs reported", detail: "") }
        // The total is the sum of the parts beside it, so the two can never disagree.
        let open = street.groups.filter { $0.free > 0 }, free = open.reduce(0) { $0 + $1.free }
        // GPUs that do not report are not zero free GPUs.
        if free == 0, snapshot.unknownGPUs > 0 { return Answer(count: nil, words: snapshot.busyCount > 0 ? "No GPU is known to be free" : "GPU use is not reported", detail: "") }
        var detail = open.map { "\($0.free) \($0.name)" }.joined(separator: ", ")
        if free == 0, let next = snapshot.nodes.lazy.filter({ $0.acceptsAllocations && $0.totalGPUCount > 0 }).compactMap(ShellText.firstBack).min() {
            detail = "first back in about \(ShellText.duration(next, rough: true))"
        }
        return Answer(count: free, words: "GPU\(free == 1 ? "" : "s") \(stale ? free == 1 ? "was " : "were " : "")free", detail: detail)
    }
    var cpuLine: String {
        guard let snapshot else { return "" }
        let cores = snapshot.cpuCoreTotals.map { "\(($0.total - $0.allocated).formatted()) of \($0.total.formatted()) CPU cores free" } ?? "CPU cores not reported"
        return cores + (snapshot.unknownGPUs > 0 ? ". \(counted(snapshot.unknownGPUs, "GPU")) not reporting" : "")
    }
    var strip: Strip? {
        let own = ownPending
        func more(_ waiting: Int, _ running: Int) -> String? {
            [waiting > 0 ? "\(waiting) more waiting" : nil, running > 0 ? "\(running) running" : nil].compactMap { $0 }.joined(separator: ", ").nonEmpty
        }
        if let job = own.first {
            let ask = ShellText.request(gpu: job.gpuRequests, cpus: job.cpus, memoryMB: nil).map { " for \($0)" } ?? ""
            let why = job.reason == "Resources" ? nil : reason(job), waits = why?.hasPrefix("Waiting ") == true
            return Strip(lead: "Your job", name: job.name, tail: waits ? "is w" + why!.dropFirst() : "is waiting" + ask, reason: waits ? nil : why,
                         more: more(own.count - 1, running.count))
        }
        if let job = running.first {
            let left = job.remainingSeconds.map { ", up to \(ShellText.duration($0, rough: true)) left" } ?? ""
            return Strip(lead: "Your job", name: job.name, tail: "is running on \(job.nodeList)" + left, reason: nil, more: more(0, running.count - 1))
        }
        guard !gpu.isEmpty || !cpu.isEmpty else { return nil }
        func line(_ count: Int, _ what: String) -> String { "\(counted(count, "job")) waiting for \(what)" }
        let text = gpu.isEmpty ? line(cpu.count, "CPU cores") : line(gpu.count, "GPUs") + (cpu.isEmpty ? "" : ", \(cpu.count) for CPU cores")
        return Strip(lead: text, name: "", tail: "", reason: nil, more: nil)
    }
    var gpuHelp: String {
        let lines = street.groups.flatMap(\.blocks).map(\.sentence)
        return (lines + [snapshot?.topologyFingerprint.map { "Topology SHA-256: \($0)" }].compactMap { $0 }).joined(separator: "\n")
    }
    var queueHelp: String {
        let partial = snapshot?.jobsScope.map { $0 != "cluster_queue" } == true
        let visibility = published ? "\(gpu.count) GPU and \(cpu.count) CPU jobs waiting" + (partial ? " that you can see" : "") : "Queue not reported"
        guard let leases = snapshot?.leases else { return visibility }
        let states = Dictionary(grouping: leases, by: \.state).sorted { $0.key < $1.key }.map { "\($0.value.count) \($0.key)" }.joined(separator: ", ")
        return "\(visibility)\n\(counted(leases.count, "GPU reservation"))" + (states.isEmpty ? "" : ": \(states)")
    }
}

// MARK: - Panel
struct PlayingGod: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
struct MenuBarPanel: View {
    @State private var playing = false
    @State private var expanded = false
    let store: ClusterStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable private var preferences: AppPreferences
    private struct PlotSelection { var selected: String?, focus: String? }
    @State private var plot = PlotSelection()
    @State private var resolvedSSHUser: (host: String, user: String?)?
    @State private var routerStore = RouterStore()
    @State private var cycle = RouterRefreshCycle()
    @State private var openRouter: OpenCityRouter
    @State private var visible = false
    private struct Request: Hashable { let path: String, query: RouterQuery?, observedAt: Date?, revision: Int }
    init(store: ClusterStore) {
        self.store = store
        preferences = store.preferences
        _openRouter = State(initialValue: OpenCityRouter { [preferences = store.preferences] in preferences.mode = .router })
    }
    private var p: AppPalette { preferences.appTheme.palette }
    private var source: ClusterSource { preferences.source }
    private var city: Bool { preferences.mode == .diorama }
    // The first panel draw precedes AppKit's visibility notification. A
    // matching snapshot is already valid; only timers and requests need visibility.
    private var current: Bool { store.activeSource == nil || store.activeSource == source }
    private var socket: String? { preferences.refreshConfiguration.hubSource?.hubSocketPath }
    private func request(_ query: RouterQuery? = nil) -> Request? {
        guard visible, city || preferences.mode == .router, let socket, let revision = cycle.readyRevision else { return nil }
        if query != nil, city, !preferences.dioramaShowsRoute { return nil }
        return Request(path: socket, query: query, observedAt: current ? store.lastSuccessfulAt : nil, revision: revision)
    }
    private var cityRoute: CityRoute? {
        guard visible, city, preferences.dioramaShowsRoute, let socket, routerStore.answersFrom(socket),
              let estimate = routerStore.routing?.estimate, let query = routerStore.routedQuery else { return nil }
        return CityRoute(race: RouterRace(estimate: estimate, query: query), query: query)
    }
    private func refresh() {
        guard cycle.begin() else { return }
        Task { [source] in
            await store.refresh(source: source)
            cycle.finish()
        }
    }
    private func focus(_ id: String?) {
        guard let id else { return }
        plot = .init(selected: id, focus: id)
        preferences.mode = .diorama
    }
    var body: some View {
        let host = ClusterIdentity.trimmed(preferences.sshHost), user = preferences.clusterUsername
        let lookup = visible && ClusterIdentity.trimmed(user).isEmpty ? host : "", route = request(preferences.routerQuery), ledger = request()
        let identity = ClusterIdentity(clusterUsername: user, sshHost: host, resolvedSSHUser: resolvedSSHUser?.host == host ? resolvedSSHUser?.user : nil)
        let data = PanelData(snapshot: current && store.hasLoaded && store.lastSuccessfulAt != nil ? store.snapshot : nil, identity: identity)
        let compact = city && playing
        VStack(spacing: 0) {
            if compact && !expanded {
                ticking { now in compactHeader(data, now: now) }
            } else {
                ticking { PanelHeader(data: data, store: store, current: current, updating: cycle.readyRevision == nil, now: $0,
                                      palette: p, onRefresh: refresh, onFocus: focus, collapse: compact ? { expanded = false } : nil) }
            }
            ZStack(alignment: .bottom) {
                if city, data.empty { sceneMessage(loading: data.snapshot == nil && store.errorMessage == nil) }
                CitySceneView(store: store, palette: p, isObscured: !city, selectedPlotID: $plot.selected, focusPlotID: $plot.focus,
                              identity: identity, route: cityRoute, canRoute: socket != nil, routerStore: routerStore, routerSocketPath: socket)
                    .environment(\.cityWindowVisible, visible).environment(\.openCityRouter, openRouter).id(source).allowsHitTesting(city).accessibilityHidden(!city)
                    .onPreferenceChange(PlayingGod.self) { [game = $playing, header = $expanded] active in
                        game.wrappedValue = active
                        if !active { header.wrappedValue = false }
                    }
                ZStack {
                    if !city {
                        drawer(data).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .background(p.surface).transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    }
                }.animation(.easeOut(duration: 0.18), value: city).allowsHitTesting(!city).accessibilityHidden(city)
            }.frame(minHeight: 360, maxHeight: .infinity).clipped()
            if city, !compact || expanded, let strip = data.strip { JobStripView(strip: strip, help: data.queueHelp, palette: p) { preferences.mode = .queue } }
            p.rule
            ShellTabs(values: PanelViewMode.allCases, palette: p, label: "Panel view", selection: $preferences.mode, height: 36, fills: true, title: \.title)
                .background(p.surface)
        }.frame(width: 460, height: 600).background(p.background).foregroundStyle(p.primary).background(WindowVisibilityReader(isVisible: $visible))
        .task(id: route) { if let route, let query = route.query { await routerStore.route(query, socketPath: route.path) } }
        .task(id: ledger) { if let ledger { await routerStore.refreshHarness(socketPath: ledger.path) } }
        .task(id: lookup) {
            guard !lookup.isEmpty else { return }
            let user = await ClusterSSHUserCache.shared.username(for: lookup)
            if !Task.isCancelled { resolvedSSHUser = (lookup, user) }
        }.onChange(of: source) { plot = .init() }
    }
    private func compactHeader(_ data: PanelData, now: Date) -> some View {
        let stale = current && store.refreshState(at: now) == .stale
        let answer = data.answer(stale: stale, failed: current && store.errorMessage != nil)
        return Button { expanded = true } label: {
            HStack(spacing: 6) {
                p.body((answer.count.map { "\($0) " } ?? "") + answer.words, .semibold).fixedSize()
                if let strip = data.strip {
                    p.caption("·")
                    p.caption([strip.lead, strip.tail].filter { !$0.isEmpty }.joined(separator: " ")).lineLimit(1)
                }
                Spacer(minLength: 2)
                if store.errorMessage != nil { p.caption("Offline", p.tint(.fault)).fixedSize() }
                Image(systemName: "chevron.down").font(p.text(11, .semibold))
            }.padding(.horizontal, panelInset).frame(height: 28).background(p.surface).contentShape(.rect)
        }.shellButton(p).help("Show cluster details and your jobs").accessibilityHint("Show cluster details and your jobs")
    }
    private func ticking<Content: View>(@ViewBuilder _ content: @escaping (Date) -> Content) -> some View {
        TimelineView(PanelClock(isRunning: visible)) { content($0.date) }
    }
    private func drawer(_ data: PanelData) -> some View {
        VStack(spacing: 0) {
            if current, data.snapshot != nil {
                ticking { now in
                    if let notice = ClusterNotice(store: store, at: now) {
                        p.caption(notice.text, p.tint(.wait)).lineLimit(1).padding(.horizontal, panelInset)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).background(p.elevated).help(notice.help)
                    }
                }
            }
            switch preferences.mode {
            case .diorama: EmptyView()
            case .nodes: MachinesView(data: data, palette: p, onFocus: focus)
            case .queue: QueueView(data: data, palette: p, scope: $preferences.queueScope, onFocus: focus)
            case .router: ticking {
                RouterView(store: routerStore, socketPath: socket, sourceName: source.displayName, now: $0, palette: p, preferences: preferences,
                           snapshot: data.snapshot, isStale: current && store.refreshState(at: $0) == .stale, onFocus: focus,
                           onUseHub: { preferences.dataSourceKind = .hubSocket }, onRetry: refresh)
            }
            }
        }
    }
    private func sceneMessage(loading: Bool) -> some View {
        VStack(spacing: 8) {
            if loading { ProgressView().controlSize(.small); p.caption("Loading the cluster from \(source.displayName)") }
            else {
                Text(store.errorMessage == nil ? "No machines reported" : "Can’t reach the cluster").font(p.text(15, .semibold))
                p.body(store.errorMessage ?? "\(source.displayName) did not list any machines.", .regular, p.secondary).lineLimit(3)
                Button(action: refresh) {
                    p.body(store.isRefreshing ? "Trying again" : "Try again", .medium).padding(.horizontal, 12).frame(height: 28)
                        .overlay(Rectangle().strokeBorder(p.secondary))
                }.shellButton(p).disabled(store.isRefreshing)
            }
        }.multilineTextAlignment(.center).padding(.horizontal, 24).frame(maxWidth: .infinity, maxHeight: .infinity).background(p.background)
    }
}
private struct PanelHeader: View {
    let data: PanelData, store: ClusterStore, current, updating: Bool, now: Date, palette: AppPalette
    let onRefresh: () -> Void, onFocus: (String?) -> Void
    var collapse: (() -> Void)?
    @State private var hovered: String?
    @Environment(\.openSettings) private var openSettings
    private var p: AppPalette { palette }
    var body: some View {
        let stale = current && store.refreshState(at: now) == .stale, answer = data.answer(stale: stale, failed: current && store.errorMessage != nil)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let count = answer.count { PixelNumeral(value: count, color: p.primary) }
                    Text(answer.words).font(p.text(15, .semibold)).fixedSize()
                    ViewThatFits(in: .horizontal) {
                        p.body(answer.detail, .regular, p.secondary)
                        p.caption(answer.detail).truncationMode(.tail)
                    }.lineLimit(1)
                }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader).help(data.gpuHelp)
                Spacer(minLength: 8)
                freshness(stale)
                menu
                if let collapse {
                    Button(action: collapse) { Image(systemName: "chevron.up").font(p.text(11, .semibold)).frame(width: 28, height: 28) }
                        .shellButton(p).help("Collapse cluster details").accessibilityLabel("Collapse cluster details")
                }
            }.frame(height: 26, alignment: .bottom).padding(.trailing, -6)
            street.frame(height: 34, alignment: .topLeading).padding(.top, 2)
            p.caption(hovered ?? data.cpuLine).lineLimit(1).frame(height: 13).padding(.top, 2)
        }.padding(.horizontal, panelInset).padding(.bottom, 4).frame(height: 83, alignment: .bottom).background(p.surface)
            .overlay(alignment: .bottom) { p.rule.offset(y: 1) }.padding(.bottom, 1)
    }
    private func freshness(_ stale: Bool) -> some View {
        let failed = store.errorMessage != nil, age = store.lastSuccessfulAt.map { ShellText.age($0, at: now) }
        let word = updating ? "Updating" : !current || data.snapshot == nil && !failed ? "Checking" : failed ? "Offline" : stale ? "\(age ?? "Age unknown") old" : "Live"
        let source = [store.activeTransportBadge, age.map { "updated \($0) ago" }].compactMap { $0 }.joined(separator: ", ")
        let help = ClusterNotice(store: store, at: now).map { "\($0.text)\n\($0.help)" } ?? source
        return p.caption(word, failed ? p.tint(.fault) : stale ? p.tint(.wait) : nil).fixedSize().help(help).accessibilityLabel("\(word). \(help)")
    }
    private var menu: some View {
        Menu {
            Button("Refresh now", action: onRefresh).keyboardShortcut("r").disabled(updating)
            // A menu bar app is rarely active, so bring it forward or its settings open behind other windows.
            Button("Settings…") { NSApp.activate(); openSettings() }.keyboardShortcut(",")
            Divider()
            Button("Quit Colby GPU Cluster") { NSApp.terminate(nil) }.keyboardShortcut("q")
        } label: { p.caption("More").padding(.horizontal, 6).frame(height: 22) }
            .menuStyle(.button).shellButton(p).menuIndicator(.hidden).fixedSize().help("Refresh, Settings and Quit").accessibilityLabel("More: refresh, settings and quit")
    }
    private var street: some View {
        let fit = data.street.fit(460 - 2 * panelInset)
        return HStack(alignment: .bottom, spacing: fit.gap) {
            ForEach(data.street.groups) { group in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .bottom, spacing: GPUStreet.nodeGap) {
                        ForEach(group.blocks) { block in
                            Button { onFocus(block.plotID) } label: { PixelLots(lots: block.lots, tier: group.tier, fit: fit, palette: p) }
                                .shellButton(p).help(block.sentence).accessibilityLabel(block.sentence).accessibilityHint("Shows this machine in the city")
                                .onHover { inside in
                                    if inside { hovered = block.sentence } else if hovered == block.sentence { hovered = nil }
                                }
                        }
                    }
                    Text(group.name).font(p.text(11, group.free > 0 ? .semibold : .regular)).foregroundStyle(group.free > 0 ? p.status(.idle) : p.secondary)
                        .lineLimit(1).fixedSize().frame(height: 13).accessibilityHidden(true)
                }
            }
        }
    }
}
private struct JobStripView: View {
    let strip: PanelData.Strip, help: String, palette: AppPalette, onOpen: () -> Void
    var body: some View {
        let p = palette, own = !strip.name.isEmpty
        let spoken = [strip.lead, strip.name, strip.tail].filter { !$0.isEmpty }.joined(separator: " ") + (strip.reason.map { ". \($0)" } ?? "")
        func line(_ reason: String?, _ more: String?) -> some View {
            HStack(spacing: 4) {
                p.body(strip.lead, own ? .semibold : .regular, own ? p.own : nil).fixedSize()
                if own {
                    p.body(strip.name, .medium).truncationMode(.middle)
                    p.body(strip.tail + (reason.map { ". \($0)" } ?? ""), .regular, p.secondary).fixedSize()
                }
                Spacer(minLength: 8)
                if let more { p.caption(more).fixedSize() }
            }
        }
        return Button(action: onOpen) {
            ViewThatFits(in: .horizontal) { line(strip.reason, strip.more); line(nil, strip.more); line(nil, nil) }.lineLimit(1).padding(.horizontal, panelInset)
                .frame(maxWidth: .infinity).frame(height: 29)
        }.shellButton(p).background(p.surface).padding(.top, 1).background(p.divider)
            .help([spoken, strip.more, help].compactMap { $0 }.joined(separator: "\n")).accessibilityLabel(spoken).accessibilityHint("Opens the queue")
    }
}

// MARK: - Machines
private struct MachinesView: View {
    let data: PanelData, palette: AppPalette, onFocus: (String?) -> Void
    @State private var showsCPU = false
    private var p: AppPalette { palette }
    private enum Place: String, CaseIterable { case free = "Free now", busy = "In use", away = "Unavailable" }
    private static func place(_ node: ClusterNode) -> Place {
        node.freeGPUCount > 0 ? .free : node.acceptsAllocations && node.unknownGPUCount < node.totalGPUCount ? .busy : .away
    }
    var body: some View {
        let nodes = (data.snapshot?.nodes ?? []).sorted {
            let lhs = GPUTier.rank(for: $0.profile), rhs = GPUTier.rank(for: $1.profile)
            return lhs == rhs ? ClusterNode.nameOrder($0, $1) : lhs < rhs
        }
        let places = Dictionary(grouping: nodes, by: Self.place), cpu = (data.snapshot?.cpuNodes ?? []).sorted(by: ClusterNode.nameOrder)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if nodes.isEmpty {
                    p.body(data.snapshot == nil ? "Waiting for the cluster to report." : "No GPU machines reported.", .regular, p.secondary).padding(panelInset)
                }
                ForEach(Place.allCases, id: \.self) { place in
                    if let rows = places[place] {
                        p.heading(place.rawValue).padding(.horizontal, panelInset).padding(.top, 12).padding(.bottom, 4)
                        ForEach(rows, content: gpuRow)
                    }
                }
                if !cpu.isEmpty {
                    p.rule.padding(.top, 8)
                    let open = cpu.count { $0.acceptsAllocations && ($0.cpu?.free ?? 0) > 0 }
                    ShellDisclosure(title: "CPU machines", summary: "\(open) of \(cpu.count) have free cores", palette: p, open: $showsCPU) { ForEach(cpu, content: cpuRow) }
                }
            }.padding(.bottom, 8)
        }
    }
    private func gpuRow(_ node: ClusterNode) -> some View {
        let lots = GPUStreet.lots(node, identity: data.identity), mine = lots.joined().count(where: \.own), wide = lots.joined().count > 5
        let fit = GPUStreet.Fit(width: wide ? 3 : 7, cell: 2, gap: 0), state = ShellText.state(node)
        return Button { onFocus(CityAtlasLayout.firstPlotID(for: node)) } label: {
            HStack(spacing: 8) {
                HStack(alignment: .bottom, spacing: GPUStreet.nodeGap) {
                    ForEach(Array(zip(node.gres, lots).enumerated()), id: \.offset) { _, pair in
                        PixelLots(lots: pair.1, tier: GPUTier(rawValue: pair.0.profile) ?? .other, fit: fit, palette: p)
                    }
                }.frame(width: 64, alignment: .leading).clipped()
                VStack(alignment: .leading, spacing: 2) { p.body(node.name, .medium).truncationMode(.middle); p.caption(ShellText.hardware(node)) }
                    .frame(width: 144, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    p.caption(state, node.freeGPUCount > 0 ? p.status(.idle) : nil)
                    if mine > 0 { p.caption(mine == 1 ? "1 is yours" : "\(mine) are yours", p.own) }
                }
                Spacer(minLength: 0)
            }.lineLimit(1).padding(.horizontal, panelInset).frame(height: 40)
        }.shellButton(p).help(help(node)).accessibilityElement(children: .combine).accessibilityHint("Shows this machine in the city")
    }
    private func cpuRow(_ node: ClusterNode) -> some View {
        let mine = node.jobs.contains { $0.holdsAllocation && data.identity.isOwn($0.user) }
        return Button { onFocus(CityAtlasLayout.firstPlotID(for: node)) } label: {
            HStack(spacing: 8) {
                p.body(node.name, .medium).frame(width: 52, alignment: .leading)
                p.caption(ShellText.hardware(node))
                if mine { p.caption("yours", p.own) }
                Spacer(minLength: 8)
                p.caption(ShellText.state(node))
            }.lineLimit(1).padding(.horizontal, panelInset).frame(height: 28)
        }.shellButton(p).help(help(node)).accessibilityElement(children: .combine).accessibilityHint("Shows this machine in the city")
    }
    private func help(_ node: ClusterNode) -> String {
        let note = ShellText.firstBack(node) != nil && node.freeGPUCount == 0 && node.kind == .gpu ? "\nTimes come from job limits. Jobs can finish sooner." : ""
        return "\(node.name), \(ShellText.hardware(node))\n\(node.stateLabel)\(note)"
    }
}

// MARK: - Queue
private struct QueueView: View {
    let data: PanelData, palette: AppPalette
    @Binding var scope: NodeComputeKind
    let onFocus: (String?) -> Void
    private var p: AppPalette { palette }
    var body: some View {
        let own = data.ownPending, peers = data[scope]
        if own.isEmpty, data.running.isEmpty, data.gpu.isEmpty, data.cpu.isEmpty {
            let empty = data.snapshot == nil ? "Waiting for the cluster to report." : data.published ? "Nobody is waiting." : "This source does not report the queue."
            p.body(empty, .regular, p.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !own.isEmpty || !data.running.isEmpty {
                        p.body("Yours", .semibold, p.own).accessibilityAddTraits(.isHeader).padding(.horizontal, panelInset).padding(.top, 12).padding(.bottom, 4)
                        ForEach(own) { waiting($0, own: true) }
                        ForEach(data.running, content: running)
                    }
                    HStack(spacing: 8) {
                        p.heading("Everyone else")
                        Spacer(minLength: 8)
                        ShellTabs(values: NodeComputeKind.allCases, palette: p, label: "Jobs waiting for", selection: $scope) {
                            "\($0.rawValue.uppercased()) \(data[$0].count)"
                        }
                    }.padding(.leading, panelInset).padding(.trailing, panelInset - 8).padding(.top, 8).padding(.bottom, 4).help(data.queueHelp)
                    if peers.isEmpty {
                        p.body(data.published ? "No other \(scope.rawValue.uppercased()) jobs are waiting." : "The queue is not reported.", .regular, p.secondary)
                            .padding(.horizontal, panelInset).frame(height: 32)
                    }
                    ForEach(peers) { waiting($0, own: false) }
                }.padding(.bottom, 8)
            }
        }
    }
    private func row(_ name: String, _ ask: String, _ detail: String, _ time: String, own: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                p.body(name, own ? .semibold : .medium).truncationMode(.middle)
                Spacer(minLength: 0)
                p.body(ask).fixedSize()
            }
            HStack(spacing: 12) { p.caption(detail).truncationMode(.tail); Spacer(minLength: 0); p.caption(time).fixedSize() }
        }.lineLimit(1).padding(.horizontal, panelInset).frame(height: 40)
            .contentShape(Rectangle()).accessibilityElement(children: .combine).accessibilityLabel([own ? "Your job \(name)" : name, ask, detail, time].joined(separator: ", "))
    }
    private func waiting(_ job: PendingJob, own: Bool) -> some View {
        let reason = data.reason(job), stuck = job.queueKind == .cpu && ["ReqNodeNotAvail", "PartitionConfig", "PartitionDown", "DependencyNeverSatisfied"].contains(job.reason)
        return row(job.name, ShellText.request(gpu: job.gpuRequests, cpus: job.cpus, memoryMB: job.memoryMB) ?? (job.gpuRequests == nil ? "" : "No GPU"), own ? reason : "\(job.user) · \(reason)",
                   job.limitSeconds.map { "up to \(ShellText.duration($0))" } ?? "no time limit", own: own)
            .help("\(job.name)\nJob \(job.id), \(job.user)\nScheduler reason: \(job.reason)" + (stuck ? "\nThis job may be stuck." : ""))
    }
    private func running(_ job: ClusterJob) -> some View {
        let node = ((data.snapshot?.nodes ?? []) + (data.snapshot?.cpuNodes ?? [])).first { $0.jobs.contains { $0.id == job.id } }
        return Button { onFocus(node.flatMap(CityAtlasLayout.firstPlotID)) } label: {
            row(job.name, ShellText.request(gpu: job.gpuRequests, cpus: job.cpus, memoryMB: job.memoryMB) ?? (job.gpuRequests == nil ? "" : "No GPU"), "Running on \(job.nodeList)",
                job.remainingSeconds.map { "up to \(ShellText.duration($0, rough: true)) left" } ?? "time left not reported", own: true)
        }.shellButton(p).help("\(job.name)\nJob \(job.id)\n\(CityHUDModel.jobTimingDetail(job))").accessibilityHint("Shows its machine in the city")
    }
}
struct QueueBlockerReadout: View {
    let blocker: QueueLedger.FullNodeBlocker, palette: AppPalette
    var body: some View {
        palette.caption(ShellText.blocker(blocker), palette.primary).fixedSize(horizontal: false, vertical: true)
            .help("\(counted(blocker.queued, "job")) waiting for \(blocker.host)")
    }
}

// MARK: - Inspector
struct CityHUDModel {
    struct Meter: Identifiable {
        enum Kind: String { case gpu = "GPUs", vram = "GPU memory", cpu = "CPU cores", hostRAM = "RAM" }
        let kind: Kind, fraction: Double?, value: String
        var id: Kind { kind }
        var label: String { kind.rawValue }
        init(_ kind: Kind, allocated: Double?, total: Double?) {
            self.kind = kind
            if let allocated, let total, total > 0 {
                fraction = allocated / total
                value = kind == .vram || kind == .hostRAM ? "\(ShellText.gigabytes(allocated)) / \(ShellText.gigabytes(total)) GB"
                    : String(format: "%.0f / %.0f", allocated, total)
            } else { (fraction, value) = (nil, "—") }
        }
        init(_ kind: Kind, allocation: SchedulerAllocation?) { self.init(kind, allocated: allocation?.allocated.map(Double.init), total: allocation?.total.map(Double.init)) }
    }
    struct JobRow: Identifiable {
        let id, user, name: String, requestText: String?, remainingText: String?, timingDetail: String, progress: Double?
    }
    private static let uses: [SiteState.Mode: String] = [.vacant: "Free", .closed: "Unavailable", .unknown: "Usage unknown"]
    let nodeName, hardwareText, statusText, stateLabel, command: String
    let plotContext: (caption: String, detail: String)?, partitionText: String?, unavailabilityReason: String?, statusKey: NodeStatus
    let meters: [Meter], ownJobs: [JobRow], otherJobs: [JobRow]
    init(plot: CityPlot, sshHost: String, identity: ClusterIdentity, telemetry: GPUNodeTelemetry?) {
        let node = plot.node, gpu = node.kind == .gpu, unknown = gpu ? node.unknownGPUCount : 0
        (nodeName, hardwareText, statusText, stateLabel) = (node.name, ShellText.hardware(node), ShellText.state(node), node.stateLabel)
        partitionText = !gpu && !node.partitions.isEmpty ? "Partition \(node.partitions.joined(separator: ", "))" : nil
        statusKey = node.acceptsAllocations && unknown > 0 ? (unknown == node.totalGPUCount ? .unknown : .partial) : node.status
        if gpu, let resource = plot.gres {
            let use = Self.uses[plot.mode, default: "Allocated"]
            let position = plot.gpuCount > 1 ? "Plot \(plot.gpuIndex)/\(plot.gpuCount)" : "Plot"
            let detail = switch plot.bindingConfidence {
            case .schedulerConfirmed: "Scheduler device index \(plot.gpuIndex - 1)."
            case .deterministicEstimate: "The scheduler reports a host assignment, not a physical GPU for this job."
            case .hostOnly: "Host capacity only. No job is bound to this device."
            }
            plotContext = ("\(position) · \(use) · \(plot.bindingConfidence.label)", "\(resource.gpuType) · \(use)\n\(detail)")
        } else { plotContext = nil }
        var usage: [Meter] = [], own: [JobRow] = [], peers: [JobRow] = []
        if gpu {
            let count: Int? = node.status == .unknown ? nil : node.gres.reduce(0 as Int?) { sum, item in sum.flatMap { total in item.used.map { total + $0 } } }
            usage.append(Meter(.gpu, allocated: count.map(Double.init), total: Double(node.totalGPUCount)))
            if let slot = telemetry?.reading(for: plot) { usage.append(Meter(.vram, allocated: slot.memoryUsedMiB, total: slot.memoryTotalMiB)) }
        }
        usage.append(Meter(.cpu, allocation: node.cpu))
        usage.append(Meter(.hostRAM, allocation: node.memoryMB))
        for job in node.jobs {
            let row = JobRow(id: job.id, user: job.user, name: job.name,
                             requestText: ShellText.request(gpu: gpu ? job.gpuRequests : nil, cpus: job.cpus, memoryMB: job.memoryMB),
                             remainingText: job.remainingSeconds.map { ShellText.duration($0, rough: true) },
                             timingDetail: Self.jobTimingDetail(job, includesGPURequests: gpu), progress: job.progress)
            if identity.isOwn(job.user) { own.append(row) } else { peers.append(row) }
        }
        (meters, ownJobs, otherJobs) = (usage, own, peers)
        func quote(_ value: String) -> String { "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'" }
        let safeNode = node.name.wholeMatch(of: #/[a-zA-Z0-9._-]+/#) != nil ? node.name : quote(node.name)
        let remote = gpu ? "sinfo -p gpu -N -h" : "sinfo -p normal -n \(safeNode) -N -h"
        command = "ssh \(quote(sshHost)) \(quote(remote))"
        unavailabilityReason = switch node.status {
        case .drain: node.stateLabel
        case .unknown: node.state.isEmpty ? "Scheduler did not report a state" : "Unrecognized scheduler state: \(node.stateLabel)"
        default: nil
        }
    }
    static func jobTimingDetail(_ job: ClusterJob, includesGPURequests: Bool = true) -> String {
        let limit = job.limitSeconds.positive.map { "time limit \(ShellText.duration($0))" }
        let timing = "\(job.elapsedSeconds.map { ShellText.duration($0) } ?? "Unknown time") elapsed · \(limit ?? "no time limit reported")"
        guard includesGPURequests, let count = job.requestedGPUCount.positive else { return timing }
        return "\(timing) · requests \(counted(count, "GPU"))"
    }
}
enum TelemetryText {
    static func tint(_ freshness: GPUTelemetryFreshness, palette: AppPalette, hasReadError: Bool = false) -> Color {
        palette.status(hasReadError || freshness == .unavailable ? .unknown : freshness == .fresh ? .idle : .partial)
    }
    static func status(freshness: GPUTelemetryFreshness, sampledAt: Date?, now: Date) -> String {
        guard let sampledAt else { return "No sample time reported, so the reading’s age is unknown" }
        let ahead = sampledAt > now, age = ahead ? ShellText.age(now, at: sampledAt) : ShellText.age(sampledAt, at: now)
        return "\(freshness == .fresh ? "Current" : freshness == .stale ? "Last known" : "Not current"), measured \(age)" + (ahead ? " ahead of this Mac’s clock" : " ago")
    }
    static func rows(_ slot: SlotTelemetry?, node: GPUNodeTelemetry?) -> [(label: String, value: String)] {
        guard let slot else { return [] }
        var rows: [(String, String)] = []
        if let load = slot.utilizationPercent { rows.append(("GPU load", String(format: "%.0f%%", load))) }
        if let watts = slot.powerDrawWatts { rows.append(("Power", String(format: "%.0f W", watts))) }
        if !slot.isDeviceReading, let node {
            if slot.powerDrawWatts == nil, let power = node.reportedPower { rows.append(("Power", String(format: "%.0f W (%d of %d GPUs)", power.watts, power.count, node.deviceCount))) }
            if node.isPartial { rows.append(("Load reported by", "\(node.reportingDeviceCount) of \(node.deviceCount) GPUs")) }
            if let m = node.reportedMemory, m.count < node.deviceCount {
                rows.append(("Memory reported", String(format: "%.0f%% (%d of %d GPUs)", 100 * m.used / m.total, m.count, node.deviceCount)))
            }
        }
        if let temp = slot.temperatureCelsius { rows.append((slot.isDeviceReading ? "Temperature" : "Hottest GPU", String(format: "%.0f °C", temp))) }
        return rows
    }
}
struct CityHUDView: View {
    static let cardWidth: CGFloat = 272
    let plot: CityPlot, isStale: Bool
    var lastSuccessfulAt: Date?
    let sshHost: String, palette: AppPalette, identity: ClusterIdentity, availableHeight: CGFloat
    var gpuTelemetry: GPUTelemetrySnapshot = .empty, showsSSHCommand = true, showsTelemetry = true, now = Date.now
    var activity: String?
    var blocker: QueueLedger.FullNodeBlocker?
    var scheduler: ClusterSnapshot?
    let onDismiss: () -> Void
    @State private var allJobs = false
    @State private var details = false
    private var p: AppPalette { palette }
    var body: some View {
        let measured = showsTelemetry && plot.node.kind == .gpu, freshness = gpuTelemetry.freshness(at: now)
        let node = measured && freshness == .fresh ? gpuTelemetry.nodes[plot.node.name] : nil
        let model = CityHUDModel(plot: plot, sshHost: sshHost, identity: identity, telemetry: node)
        ViewThatFits(in: .vertical) {
            card(model, node, measured, freshness).fixedSize(horizontal: false, vertical: true)
            ScrollView { card(model, node, measured, freshness) }
        }.frame(width: Self.cardWidth).frame(maxHeight: max(0, availableHeight - 24)).fixedSize(horizontal: false, vertical: true)
            .background(p.surface).overlay(Rectangle().strokeBorder(p.divider)).foregroundStyle(p.primary)
            .accessibilityElement(children: .contain).accessibilityLabel("\(model.nodeName) details").onChange(of: plot.id) { (allJobs, details) = (false, false) }
    }
    private func card(_ model: CityHUDModel, _ node: GPUNodeTelemetry?, _ measured: Bool, _ freshness: GPUTelemetryFreshness) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(model.nodeName).font(p.text(15, .semibold)).fixedSize().accessibilityAddTraits(.isHeader)
                    p.body(model.hardwareText, .regular, p.secondary).lineLimit(1).help(model.hardwareText)
                    Spacer(minLength: 4)
                    Button(action: onDismiss) { p.caption("Close").padding(.horizontal, 4).frame(height: 20) }.shellButton(p).padding(.trailing, -4)
                }
                p.body(model.statusText + ".").fixedSize(horizontal: false, vertical: true).help(model.unavailabilityReason ?? model.stateLabel)
                if isStale {
                    p.caption(lastSuccessfulAt.map { "Last known state, \(ShellText.age($0, at: now)) old" } ?? "Last known state, age unknown", p.tint(.wait))
                }
                if let blocker { QueueBlockerReadout(blocker: blocker, palette: p) }
            }
            people(model)
            p.rule
            table(model, node)
            p.rule
            ShellDisclosure(title: "Details", summary: nil, palette: p, open: $details, inset: 0) { more(model, measured, freshness) }.padding(.vertical, -6)
        }.padding(12)
    }
    @ViewBuilder private func people(_ model: CityHUDModel) -> some View {
        let hidden = model.otherJobs.count - 3
        if !model.ownJobs.isEmpty || !model.otherJobs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.ownJobs) { job($0, own: true) }
                ForEach(model.otherJobs.prefix(allJobs ? model.otherJobs.count : 3)) { job($0, own: false) }
                if hidden > 0 {
                    Button { allJobs.toggle() } label: { p.caption(allJobs ? "Show fewer" : "Show \(hidden) more").frame(height: 20) }.shellButton(p)
                }
            }
        }
    }
    private func job(_ job: CityHUDModel.JobRow, own: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                p.body(own ? "You" : job.user, .medium, own ? p.own : nil).truncationMode(.middle)
                Spacer(minLength: 0)
                p.caption(job.remainingText.map { "up to \($0) left" } ?? "time left not reported").fixedSize()
            }
            HStack(spacing: 8) {
                p.caption(job.name).truncationMode(.middle)
                Spacer(minLength: 0)
                if let request = job.requestText { p.caption(request).layoutPriority(1) }
            }
        }.lineLimit(1).accessibilityElement(children: .combine)
            .help("\(job.user), \(job.name)\n\(job.timingDetail)" + (job.progress.map { String(format: " · %.0f%% of its limit", $0 * 100) } ?? ""))
    }
    /// The sentence above already gives the free GPUs, or the free cores of a CPU machine.
    private func table(_ model: CityHUDModel, _ node: GPUNodeTelemetry?) -> some View {
        let said: CityHUDModel.Meter.Kind = plot.node.kind == .gpu ? .gpu : .cpu
        let rows = model.meters.filter { $0.kind != said }.map { ($0.label, $0.value) } + TelemetryText.rows(node?.reading(for: plot), node: node).map { ($0.label, $0.value) }
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            ForEach(rows.indices, id: \.self) { i in
                GridRow {
                    p.caption(rows[i].0)
                    p.caption(rows[i].1, p.primary).frame(maxWidth: .infinity, alignment: .trailing)
                }.accessibilityElement(children: .combine)
            }
        }
    }
    private func more(_ model: CityHUDModel, _ measured: Bool, _ freshness: GPUTelemetryFreshness) -> some View {
        var lines = [model.partitionText, model.plotContext.map { "\($0.caption)\n\($0.detail.split(separator: "\n").last ?? "")" }, activity].compactMap { $0 }
        if measured {
            let reading = gpuTelemetry.nodes[plot.node.name]?.reading(for: plot), scope = reading?.isDeviceReading == true ? "GPU \(plot.gpuIndex - 1)" : "Whole machine"
            lines.append(reading == nil ? "No measurements for this GPU" : "\(scope): " + TelemetryText.status(freshness: freshness, sampledAt: gpuTelemetry.sampledAt, now: now))
            if let error = gpuTelemetry.readError { lines.append("Measurements could not be read: \(error)") }
        }
        lines += deepRows()
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(lines.indices, id: \.self) { p.caption(lines[$0]).fixedSize(horizontal: false, vertical: true) }
            if showsSSHCommand {
                Text(model.command).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                ShellCopyButton(title: "Copy command", command: model.command, accessibilityTitle: "Copy status command", palette: p).id(plot.id)
            }
        }.padding(.bottom, 6)
    }
    private func deepRows() -> [String] {
        var lines = [String]()
        func row(_ title: String, _ pieces: String?...) {
            let values = pieces.compactMap { $0 }
            if !values.isEmpty { lines.append(title + "  " + values.joined(separator: " · ")) }
        }
        if let host = plot.facts.hostTelemetry { lines.append(host.summary) }
        if showsTelemetry, gpuTelemetry.freshness(at: now) == .fresh,
           let slot = gpuTelemetry.nodes[plot.node.name]?.reading(for: plot) {
            row(slot.isDeviceReading ? "Board" : "Mean per GPU",
                slot.powerWattsPerDevice.map { String(format: "%.1f W draw", $0) },
                slot.limitWattsPerDevice.map { String(format: "%.1f W limit", $0) })
            lines.append(slot.memoryThermometer)
        }
        if showsTelemetry, gpuTelemetry.freshness(at: now) == .fresh,
           let host = gpuTelemetry.nodes[plot.node.name], host.reading(for: plot)?.isDeviceReading == true,
           let d = host.device(at: plot.gpuIndex - 1) {
            func bandwidth(_ tx: Double?, _ rx: Double?, _ label: String) -> String? {
                guard tx != nil || rx != nil else { return nil }
                return String(format: "%.1f GB/s ", ((tx ?? 0) + (rx ?? 0)) / 1e9) + label
            }
            let i = plot.gpuIndex - 1, peers = host.peers?.count { $0.a == i || $0.b == i }
            row("Interconnect", bandwidth(d.nvlinkTxBps, d.nvlinkRxBps, "NVLink"), bandwidth(host.fabricTxBps, host.fabricRxBps, "fabric"),
                peers.map { counted($0, "peer") })
            let mask = d.throttleMask ?? 0
            row("Clock", d.clockMHz.map { Int($0).formatted() + (d.clockMaxMHz.map { " / " + Int($0).formatted() } ?? "") + " MHz" },
                mask & 0x60 != 0 ? "thermal" : nil, mask & 4 != 0 ? "power cap" : nil, mask & 0x88 != 0 ? "hardware slowdown" : nil)
            if let ecc = d.eccUncorrected, ecc > 0 { row("ECC", "\(Int(ecc)) uncorrected") }
            if let type = d.archetype ?? d.apps?.max(by: { ($0.usedMiB ?? 0) < ($1.usedMiB ?? 0) })?.archetype {
                let name = switch type { case .serve: "serving"; case .train: "training"; case .eval: "evaluating"; case .other: "other" }
                row("Workload", name)
            }
        }
        for job in plot.node.jobs where job.holdsAllocation {
            if let e = job.efficiency {
                if let rss = e.rssMB, let request = e.reqMemMB { row("Memory", String(format: "%.1f of %.1f GB requested", rss / 1024, request / 1024)) }
                row("CPU", e.cpuEfficiency.map { String(format: "%.0f %% efficient", $0 * 100) })
                row("Disk", e.diskWriteBps.map { String(format: "%.1f MB/s write", $0 / 1e6) },
                    e.diskReadBps.map { String(format: "%.1f MB/s read", $0 / 1e6) })
                row("Restarts", e.restarts.map(String.init))
            }
            let lease = scheduler?.leases?.first { $0.jobID == job.id }
            if let lease {
                row("Stage", lease.lastExitCode ?? 0 != 0 && lease.stage == "failed" ? nil : lease.stage, lease.lastExitCode.map { $0 == 0 ? "passed" : "failed (exit \($0))" }
                    ?? lease.stageProgress.map { String(format: "%.0f %%", $0 * 100) })
            }
            if let edge = scheduler?.pending.lazy.flatMap({ DependencyEdge.parse($0.dependency) }).first(where: { $0.jobID == job.id }) {
                row("Successor", "queued (\(edge.kind.rawValue))")
            } else if lease?.successorJobID != nil { row("Successor", "queued") }
        }
        return lines
    }
}
