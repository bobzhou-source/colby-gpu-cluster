import SwiftUI

/// The Smart Router's ranking drawn as a race on one engraved time axis.
///
/// Each lane reads left to right: hatching while the job queues, a tick where
/// it starts, a solid block while it runs. A fast tier's block is short, so a
/// long job on H200 can queue for hours and still cross the line first, while
/// a ten-minute job is done on L4 before H200 has started.
struct RouterRacePlate: View {
    let race: RouterRace
    let palette: AppPalette
    /// The lane the pointer is on, or the pinned one.
    var focus: String?
    var pinned: String?
    var onHover: (_ lane: String, _ inside: Bool) -> Void = { _, _ in }
    var onPin: (_ lane: String) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            Canvas { context, size in
                Drawing(race: race, palette: palette, focus: focus, pinned: pinned, size: size).draw(&context)
            }
            .frame(height: RouterRaceMetrics.plotHeight(lanes: race.lanes.count))
            .accessibilityHidden(true)
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: RouterRaceMetrics.axisHeight).accessibilityHidden(true)
                    ForEach(race.lanes) { lane in
                        Button {
                            onPin(lane.id)
                        } label: {
                            Color.clear
                                .frame(height: RouterRaceMetrics.laneHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { onHover(lane.id, $0) }
                        .accessibilityLabel(Self.summary(lane, raceK: race.raceK))
                        .accessibilityAddTraits(pinned == lane.id ? .isSelected : [])
                    }
                }
            }
            if let winner = race.winner {
                RouterRaceFoot(rule: race.rule, winner: winner) {
                    Text("\(winner.name) done \(DurationText.precise(winner.finish))")
                        .font(palette.text(8.5, weight: .bold))
                        .tracking(0.3)
                        .foregroundStyle(palette.accent)
                    RouterRaceKey(race: race, palette: palette)
                }
                .lineLimit(1)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Route race, \(race.lanes.count) tiers")
    }

    static func summary(_ lane: RouterRace.Lane, raceK: Int) -> String {
        var parts = ["Rank \(lane.rank), \(RouterText.profile(lane.candidate.gpuProfile))"]
        parts.append(lane.startsNow ? "starts now" : "waits \(DurationText.precise(lane.start))")
        parts.append("runs \(DurationText.precise(lane.candidate.computeSeconds))")
        parts.append("done in \(DurationText.precise(lane.finish))")
        if lane.candidate.penaltySeconds > 0 { parts.append("penalty \(DurationText.precise(lane.candidate.penaltySeconds))") }
        if let gap = lane.gaps.first {
            parts.append("\(DurationText.precise(gap.seconds)) \(gap.sliceOnly ? "slice" : "gap")\(gap.node.map { " on \($0)" } ?? "")")
        }
        if lane.candidate.quotaThrottled { parts.append("held by quota") }
        if raceK > 1, lane.isRacer { parts.append("in the hedge race") }
        return parts.joined(separator: ", ")
    }

    /// One frame of the plate. Everything is positioned from the time rule, so
    /// the picture and the numbers cannot disagree.
    private struct Drawing {
        let race: RouterRace
        let palette: AppPalette
        let focus: String?
        let pinned: String?
        let size: CGSize

        private var x0: CGFloat { RouterRaceMetrics.gutter }
        private var x1: CGFloat { size.width - RouterRaceMetrics.trailing }
        private var lanesTop: CGFloat { RouterRaceMetrics.axisHeight }
        private var lanesBottom: CGFloat { lanesTop + CGFloat(race.lanes.count) * RouterRaceMetrics.laneHeight }

        private func x(_ seconds: Double) -> CGFloat {
            RouterRaceMetrics.x(seconds, rule: race.rule, width: size.width)
        }

        private func midY(_ index: Int) -> CGFloat {
            lanesTop + (CGFloat(index) + 0.5) * RouterRaceMetrics.laneHeight
        }

        private func line(_ context: inout GraphicsContext, _ from: CGPoint, _ to: CGPoint, _ color: Color, _ width: CGFloat, dash: [CGFloat] = []) {
            var path = Path()
            path.move(to: from)
            path.addLine(to: to)
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .butt, dash: dash))
        }

        private func label(_ text: String, size: CGFloat, weight: Font.Weight, color: Color, tracking: CGFloat = 0) -> Text {
            Text(text).font(palette.text(size, weight: weight)).tracking(tracking).foregroundStyle(color)
        }

        func draw(_ context: inout GraphicsContext) {
            guard x1 - x0 > 40 else { return }
            drawAxis(&context)
            for (index, lane) in race.lanes.enumerated() { drawLane(&context, lane, index: index) }
            drawRace(&context)
            drawFinish(&context)
        }

        // MARK: Axis

        private func drawAxis(_ context: inout GraphicsContext) {
            let base = lanesTop - 0.5
            line(&context, CGPoint(x: x0, y: base), CGPoint(x: x1, y: base), palette.secondary.opacity(0.7), 1)
            var lastTick = -CGFloat.infinity
            var lastLabelEdge = -CGFloat.infinity
            for tick in race.rule.ticks {
                let position = x(tick.seconds)
                guard let title = tick.label else {
                    guard position - lastTick >= 3 else { continue }
                    lastTick = position
                    line(&context, CGPoint(x: position, y: base - 2.5), CGPoint(x: position, y: base), palette.tertiary, 0.6)
                    continue
                }
                lastTick = position
                let isNow = tick.seconds == 0
                line(&context, CGPoint(x: position, y: base - 5), CGPoint(x: position, y: base), palette.secondary, isNow ? 1.2 : 0.8)
                // Each labelled hour is ruled through the lanes, like the grid of a timetable.
                line(
                    &context, CGPoint(x: position, y: lanesTop), CGPoint(x: position, y: lanesBottom),
                    isNow ? palette.secondary.opacity(0.75) : palette.divider.opacity(0.8), isNow ? 0.8 : 0.5
                )
                let text = context.resolve(label(
                    title, size: 8.5, weight: isNow ? .bold : .medium,
                    color: isNow ? palette.primary : palette.tertiary, tracking: 0.4
                ))
                let width = text.measure(in: CGSize(width: 80, height: 20)).width
                let left = isNow ? position - 1 : min(position - width / 2, size.width - 2 - width)
                guard left >= lastLabelEdge + 7 else { continue }
                lastLabelEdge = left + width
                context.draw(text, at: CGPoint(x: left, y: base - 7), anchor: .bottomLeading)
            }
        }

        // MARK: Lane

        private func drawLane(_ context: inout GraphicsContext, _ lane: RouterRace.Lane, index: Int) {
            let mid = midY(index)
            let top = mid - RouterRaceMetrics.laneHeight / 2
            let presence = lane.isRacer ? 1.0 : 0.58
            let candidate = lane.candidate

            if focus == lane.id {
                context.fill(
                    Path(CGRect(x: 0, y: top, width: size.width, height: RouterRaceMetrics.laneHeight)),
                    with: .color(palette.elevated)
                )
            }
            if pinned == lane.id {
                context.fill(Path(CGRect(x: 0, y: top + 4, width: 2, height: RouterRaceMetrics.laneHeight - 8)), with: .color(palette.accent))
            }
            line(
                &context, CGPoint(x: 0, y: top + RouterRaceMetrics.laneHeight - 0.25),
                CGPoint(x: size.width, y: top + RouterRaceMetrics.laneHeight - 0.25), palette.divider.opacity(0.6), 0.5
            )

            // Gutter: rank, tier, and how fast the tier runs this job.
            context.draw(
                Text("\(lane.rank)").font(palette.display(16, weight: .bold))
                    .foregroundStyle(lane.rank == 1 ? palette.accent : palette.tertiary.opacity(lane.isRacer ? 1 : 0.8)),
                at: CGPoint(x: 26, y: mid), anchor: .center
            )
            context.draw(
                label(lane.name, size: 11.5, weight: .semibold, color: palette.primary.opacity(lane.isRacer ? 1 : 0.7)),
                at: CGPoint(x: 38, y: mid - 5.5), anchor: .leading
            )
            let note: (String, Color) = if candidate.quotaThrottled {
                ("QUOTA", palette.status(.busy))
            } else {
                (lane.speed.map { "\(RouterText.speed($0)) SPEED" } ?? "", palette.tertiary)
            }
            context.draw(
                label(note.0, size: 8, weight: .semibold, color: note.1.opacity(presence), tracking: 0.5),
                at: CGPoint(x: 38, y: mid + 6.5), anchor: .leading
            )

            let start = x(lane.start)
            let finish = RouterRaceMetrics.finishX(lane, rule: race.rule, width: size.width)
            let scored = max(finish, x(lane.scoredEnd))
            let gap = lane.gaps.first
            let gapEnd = gap.map { max(x0 + 8, x($0.seconds)) }

            // Wait: architectural hatching, the drafting convention for "not yet built".
            let hatchFrom = min(start, gapEnd ?? x0)
            if start - hatchFrom > 1 {
                let band = CGRect(x: hatchFrom, y: mid - 4.5, width: start - hatchFrom, height: 9)
                let ink = (candidate.quotaThrottled ? palette.status(.busy) : palette.secondary).opacity(0.62 * presence)
                // A quota hold is not a queue that drains: cross-hatched shut.
                RouterRaceMarks.hatch(&context, in: band, step: 4, ink: ink, lineWidth: 0.7, crossed: candidate.quotaThrottled)
                for y in [band.minY, band.maxY] {
                    line(&context, CGPoint(x: band.minX, y: y), CGPoint(x: band.maxX, y: y), ink.opacity(0.7), 0.5)
                }
            } else {
                line(&context, CGPoint(x: x0, y: mid), CGPoint(x: start, y: mid), palette.divider, 0.5)
            }

            // Uncertainty: where the start tick may really land.
            if let whisker = lane.whisker {
                let y = mid + 11
                let low = x(whisker.lowerBound), high = min(finish, x(whisker.upperBound))
                let ink = palette.secondary.opacity(0.85 * presence)
                line(&context, CGPoint(x: low, y: y), CGPoint(x: high, y: y), ink, 0.7)
                // Cut at the finish, the far end stays open: the start may fall later still.
                for end in lane.whiskerIsOpen ? [low] : [low, high] {
                    line(&context, CGPoint(x: end, y: y - 1.5), CGPoint(x: end, y: y + 1.5), ink, 0.7)
                }
            }

            // Backfill: an idle gap cut out of the wait, open until a queued peer's start.
            if let gap, let gapEnd {
                let tint = palette.status(.idle)
                let frame = CGRect(x: x0 + 0.5, y: mid - 7.5, width: gapEnd - x0 - 0.5, height: 15)
                context.fill(Path(frame), with: .color(tint.opacity(0.17)))
                context.stroke(
                    Path(frame), with: .color(tint.opacity(presence)),
                    style: StrokeStyle(lineWidth: 1, dash: gap.sliceOnly ? [3, 2] : [])
                )
                // The peer whose scheduled start closes the gap.
                var marker = Path()
                marker.move(to: CGPoint(x: gapEnd, y: mid - 11.5))
                marker.addLine(to: CGPoint(x: gapEnd + 3.5, y: mid - 8))
                marker.addLine(to: CGPoint(x: gapEnd, y: mid - 4.5))
                marker.addLine(to: CGPoint(x: gapEnd - 3.5, y: mid - 8))
                marker.closeSubpath()
                context.fill(marker, with: .color(palette.surface))
                context.stroke(marker, with: .color(palette.primary.opacity(presence)), lineWidth: 0.9)
            }

            // Compute: one pigment for every tier, laid on denser the faster the tier runs.
            let density = min(1, max(0.42, 0.34 + 0.33 * (lane.speed ?? 1)))
            let block = CGRect(x: start, y: mid - 6, width: finish - start, height: 12)
            context.fill(Path(block), with: .color(palette.gpu.opacity(density * (lane.isRacer ? 1 : 0.66))))
            line(
                &context, CGPoint(x: start, y: mid - 9.5), CGPoint(x: start, y: mid + 9.5),
                palette.primary.opacity(lane.isRacer ? 1 : 0.65), 1.2
            )

            // Penalty: friction the router ranks by for fragmenting a node or delaying peers.
            // Not clock time, so it trails under the block's foot and leaves the finish where it is.
            if scored - finish >= 2 {
                let ink = palette.status(.drain).opacity(0.9 * presence)
                context.fill(Path(CGRect(x: finish, y: mid + 6.5, width: scored - finish, height: 2.5)), with: .color(ink))
                line(&context, CGPoint(x: scored, y: mid + 5.5), CGPoint(x: scored, y: mid + 10), ink, 0.8)
            }

            // The finish, labelled where the block ends; a job that runs inside its gap clears the gap first.
            let inGap = gapEnd.map { lane.startsNow && $0 > finish } ?? false
            let after = inGap ? (gapEnd ?? finish) + 3 : finish
            let total = context.resolve(label(
                DurationText.precise(lane.finish), size: 9.5, weight: lane.rank == 1 ? .bold : .semibold,
                color: lane.rank == 1 ? palette.primary : palette.secondary.opacity(lane.isRacer ? 1 : 0.8)
            ))
            let width = total.measure(in: CGSize(width: 120, height: 20)).width
            var labelEnd: CGFloat?
            if after + 5 + width <= size.width - 2 {
                context.draw(total, at: CGPoint(x: after + 5, y: mid), anchor: .leading)
                labelEnd = after + 5 + width
            } else if start - 6 - width >= (gapEnd ?? x0) + 4 {
                // No room past the block: set it on a cleared patch of the hatching.
                let patch = CGRect(x: start - 9 - width, y: mid - 6, width: width + 6, height: 12)
                context.fill(Path(patch), with: .color(focus == lane.id ? palette.elevated : palette.surface))
                context.draw(total, at: CGPoint(x: start - 6, y: mid), anchor: .trailing)
            } else {
                context.draw(total, at: CGPoint(x: size.width - 2, y: mid - 11), anchor: .trailing)
            }

            // The gap, named: inside its frame while the job queues behind it, after the finish when the job fills it.
            if let gap, let gapEnd {
                let room: (from: CGFloat, to: CGFloat)? = if inGap {
                    labelEnd.map { ($0 + 8, size.width - 2) }
                } else if lane.startsNow {
                    nil
                } else {
                    (x0 + 5, gapEnd - 5)
                }
                let node = (gap.node ?? "gap") + (lane.gaps.count > 1 ? " +\(lane.gaps.count - 1)" : "")
                let names = ["\(node) \(gap.sliceOnly ? "slice" : "idle") \(DurationText.precise(gap.seconds))", node]
                if let room {
                    for name in names {
                        let text = context.resolve(label(
                            name, size: 8.5, weight: .bold, color: palette.status(.idle).opacity(presence), tracking: 0.2
                        ))
                        guard room.from + text.measure(in: CGSize(width: 200, height: 20)).width <= room.to else { continue }
                        context.draw(text, at: CGPoint(x: room.from, y: mid), anchor: .leading)
                        break
                    }
                }
            }
        }

        // MARK: Hedge race

        private func drawRace(_ context: inout GraphicsContext) {
            guard race.raceK > 1, let gun = race.gunSeconds else { return }
            let racers = race.lanes.indices.filter { race.lanes[$0].isRacer }
            // One bracket per unbroken run of racers: a tier held by quota stands outside it.
            var runs: [ClosedRange<Int>] = []
            for index in racers {
                if let last = runs.last, last.upperBound == index - 1 {
                    runs[runs.count - 1] = last.lowerBound...index
                } else {
                    runs.append(index...index)
                }
            }
            let inset = RouterRaceMetrics.laneHeight / 2 - 5
            for (order, run) in runs.enumerated() {
                let top = midY(run.lowerBound) - inset
                let bottom = midY(run.upperBound) + inset
                var bracket = Path()
                bracket.move(to: CGPoint(x: 15, y: top))
                bracket.addLine(to: CGPoint(x: 11, y: top))
                bracket.addLine(to: CGPoint(x: 11, y: bottom))
                bracket.addLine(to: CGPoint(x: 15, y: bottom))
                context.stroke(bracket, with: .color(palette.primary), lineWidth: 1)
                guard order == 0, run.count > 1 else { continue }
                var turned = context
                turned.translateBy(x: 5, y: (top + bottom) / 2)
                turned.rotate(by: .degrees(-90))
                turned.draw(
                    label("RACE", size: 7.5, weight: .bold, color: palette.secondary, tracking: 1.2),
                    at: .zero, anchor: .center
                )
            }

            // The starting gun: the first racer to start keeps the lease, the rest are struck.
            let position = x(gun)
            if position - x0 >= 1, let last = racers.last {
                line(
                    &context, CGPoint(x: position, y: lanesTop + 2), CGPoint(x: position, y: midY(last) + inset + 3),
                    palette.primary, 0.9, dash: [2, 2]
                )
            }
            // A gun fired now would bury its strikes in the NOW rule; they stand just clear of it.
            let strikeAt = max(position, x0 + 5)
            for index in racers {
                let lane = race.lanes[index]
                let mid = midY(index)
                if lane.start <= gun {
                    var flag = Path()
                    flag.move(to: CGPoint(x: position, y: mid - 14))
                    flag.addLine(to: CGPoint(x: position + 6, y: mid - 11.5))
                    flag.addLine(to: CGPoint(x: position, y: mid - 9))
                    flag.closeSubpath()
                    context.fill(flag, with: .color(palette.primary))
                } else {
                    var strike = Path()
                    for direction in [CGFloat(1), -1] {
                        strike.move(to: CGPoint(x: strikeAt - 3, y: mid - 3 * direction))
                        strike.addLine(to: CGPoint(x: strikeAt + 3, y: mid + 3 * direction))
                    }
                    context.stroke(strike, with: .color(focus == lane.id ? palette.elevated : palette.surface), lineWidth: 3.6)
                    context.stroke(strike, with: .color(palette.primary), lineWidth: 1.3)
                }
            }
        }

        // MARK: Finish line

        private func drawFinish(_ context: inout GraphicsContext) {
            guard let winner = race.winner else { return }
            let position = RouterRaceMetrics.finishX(winner, rule: race.rule, width: size.width)
            line(&context, CGPoint(x: position, y: lanesTop - 5), CGPoint(x: position, y: size.height), palette.accent, 1)
            var pennant = Path()
            pennant.move(to: CGPoint(x: position - 3.5, y: lanesTop - 5.5))
            pennant.addLine(to: CGPoint(x: position + 3.5, y: lanesTop - 5.5))
            pennant.addLine(to: CGPoint(x: position, y: lanesTop))
            pennant.closeSubpath()
            context.fill(pennant, with: .color(palette.accent))
        }
    }
}

/// The plate's foot. The finish label rides the finish line; the key takes
/// whichever end of the line the label leaves clear, or a line of its own.
private struct RouterRaceFoot: Layout {
    let rule: RouterTimeRule
    let winner: RouterRace.Lane

    private static let line: CGFloat = 14
    /// Air kept between the label and the key.
    private static let clearance: CGFloat = 8

    private struct Arrangement {
        let label: CGFloat
        let key: CGFloat
        var keyDrops = false
    }

    private func arrange(width: CGFloat, label: CGFloat, key: CGFloat) -> Arrangement {
        let finish = RouterRaceMetrics.finishX(winner, rule: rule, width: width)
        let after = finish + 5, before = finish - 5 - label
        // The label reads after the line where it fits, before it otherwise.
        let sides = [after + label <= width - 2 ? after : nil, before >= 2 ? before : nil].compactMap { $0 }
        let ends = [width - RouterRaceMetrics.trailing - key, RouterRaceMetrics.gutter]
            .filter { $0 >= 2 && $0 + key <= width - 2 }
        for side in sides {
            let taken = (side - Self.clearance)...(side + label + Self.clearance)
            if let end = ends.first(where: { !taken.overlaps($0...($0 + key)) }) {
                return Arrangement(label: side, key: end)
            }
        }
        return Arrangement(
            label: sides.first ?? max(2, min(after, width - 2 - label)),
            key: max(2, width - RouterRaceMetrics.trailing - key), keyDrops: true
        )
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> Arrangement? {
        guard subviews.count == 2, width.isFinite, width > 0 else { return nil }
        return arrange(
            width: width, label: subviews[0].sizeThatFits(.unspecified).width, key: subviews[1].sizeThatFits(.unspecified).width
        )
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let drops = arrange(width: width, subviews: subviews)?.keyDrops ?? false
        return CGSize(width: width, height: drops ? Self.line * 2 - 1 : Self.line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let plan = arrange(width: bounds.width, subviews: subviews) else { return }
        let first = bounds.minY + Self.line / 2 + 1
        subviews[0].place(at: CGPoint(x: bounds.minX + plan.label, y: first), anchor: .leading, proposal: .unspecified)
        subviews[1].place(
            at: CGPoint(x: bounds.minX + plan.key, y: plan.keyDrops ? first + Self.line - 1 : first),
            anchor: .leading, proposal: .unspecified
        )
    }
}

/// A drafting key for the marks in use on the plate.
private struct RouterRaceKey: View {
    let marks: [RouterRaceMarks.Mark]
    let palette: AppPalette

    init(race: RouterRace, palette: AppPalette) {
        var marks: [RouterRaceMarks.Mark] = [.wait, .run]
        if race.lanes.contains(where: { $0.scoredEnd - $0.finish > 0 }) { marks.append(.penalty) }
        // Only a lane's leading gap is drawn, so only it is keyed.
        if race.lanes.contains(where: { $0.gaps.first?.sliceOnly == false }) { marks.append(.gap) }
        if race.lanes.contains(where: { $0.gaps.first?.sliceOnly == true }) { marks.append(.slice) }
        self.marks = marks
        self.palette = palette
    }

    var body: some View {
        HStack(spacing: 9) {
            ForEach(marks, id: \.self) { mark in
                HStack(spacing: 3) {
                    Canvas { context, size in
                        RouterRaceMarks.swatch(mark, &context, in: CGRect(origin: .zero, size: size), palette: palette)
                    }
                    .frame(width: 10, height: 6)
                    Text(mark.rawValue)
                        .font(palette.text(8.5, weight: .medium))
                        .foregroundStyle(palette.tertiary)
                }
            }
        }
        .fixedSize()
    }
}

/// The plate's marks, shared by the lanes and the key that names them.
private enum RouterRaceMarks {
    enum Mark: String {
        case wait, run, penalty
        case gap = "idle gap"
        case slice
    }

    static func hatch(
        _ context: inout GraphicsContext, in band: CGRect, step: CGFloat, ink: Color, lineWidth: CGFloat, crossed: Bool = false
    ) {
        var clipped = context
        clipped.clip(to: Path(band))
        var strokes = Path()
        var offset = band.minX - band.height
        while offset < band.maxX {
            strokes.move(to: CGPoint(x: offset, y: band.maxY))
            strokes.addLine(to: CGPoint(x: offset + band.height, y: band.minY))
            if crossed {
                strokes.move(to: CGPoint(x: offset, y: band.minY))
                strokes.addLine(to: CGPoint(x: offset + band.height, y: band.maxY))
            }
            offset += step
        }
        clipped.stroke(strokes, with: .color(ink), lineWidth: lineWidth)
    }

    static func swatch(_ mark: Mark, _ context: inout GraphicsContext, in rect: CGRect, palette: AppPalette) {
        switch mark {
        case .wait:
            hatch(&context, in: rect, step: 3, ink: palette.secondary.opacity(0.7), lineWidth: 0.7)
        case .run:
            context.fill(Path(rect), with: .color(palette.gpu.opacity(0.85)))
        case .penalty:
            let ink = palette.status(.drain)
            context.fill(Path(CGRect(x: rect.minX, y: rect.midY - 1.25, width: rect.width - 0.4, height: 2.5)), with: .color(ink))
            context.fill(Path(CGRect(x: rect.maxX - 0.8, y: rect.minY, width: 0.8, height: rect.height)), with: .color(ink))
        case .gap, .slice:
            context.fill(Path(rect), with: .color(palette.status(.idle).opacity(0.17)))
            context.stroke(
                Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(palette.status(.idle)),
                style: StrokeStyle(lineWidth: 0.9, dash: mark == .slice ? [2.5, 1.5] : [])
            )
        }
    }
}

/// The plate's fixed measures, shared by the drawing and the foot beneath it.
enum RouterRaceMetrics {
    static let axisHeight: CGFloat = 21
    static let laneHeight: CGFloat = 28
    /// The finish line's tail below the last lane.
    static let tail: CGFloat = 3
    static let gutter: CGFloat = 94
    /// Clears the last axis label, which centres on the horizon.
    static let trailing: CGFloat = 16

    static func plotHeight(lanes: Int) -> CGFloat {
        axisHeight + CGFloat(lanes) * laneHeight + tail
    }

    /// Where a moment falls across a plate `width` wide.
    static func x(_ seconds: Double, rule: RouterTimeRule, width: CGFloat) -> CGFloat {
        gutter + (width - trailing - gutter) * rule.position(seconds)
    }

    /// Where a lane's block ends; the briefest run still shows a sliver.
    static func finishX(_ lane: RouterRace.Lane, rule: RouterTimeRule, width: CGFloat) -> CGFloat {
        max(x(lane.start, rule: rule, width: width) + 3, x(lane.finish, rule: rule, width: width))
    }
}
