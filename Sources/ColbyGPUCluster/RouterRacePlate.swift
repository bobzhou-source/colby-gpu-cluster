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
    /// The lane the detail plate describes.
    var focus: String?
    var pinned: String?
    var onHover: (_ lane: String, _ inside: Bool) -> Void = { _, _ in }
    var onPin: (_ lane: String) -> Void = { _ in }

    var body: some View {
        Canvas { context, size in
            Drawing(race: race, palette: palette, focus: focus, pinned: pinned, size: size).draw(&context)
        }
        .frame(height: RouterRaceMetrics.height(lanes: race.lanes.count))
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Route race, \(race.lanes.count) tiers")
    }

    static func summary(_ lane: RouterRace.Lane, raceK: Int) -> String {
        var parts = ["Rank \(lane.rank), \(RouterText.profile(lane.candidate.gpuProfile))"]
        parts.append(lane.startsNow ? "starts now" : "waits \(RouterText.duration(lane.start))")
        parts.append("runs \(RouterText.duration(lane.candidate.computeSeconds))")
        parts.append("done in \(RouterText.duration(lane.finish))")
        if lane.candidate.penaltySeconds > 0 { parts.append("penalty \(RouterText.duration(lane.candidate.penaltySeconds))") }
        if let gap = lane.gaps.first {
            parts.append("\(RouterText.duration(gap.seconds)) \(gap.sliceOnly ? "slice" : "gap")\(gap.node.map { " on \($0)" } ?? "")")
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
            x0 + (x1 - x0) * race.rule.position(seconds)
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
                let left = isNow ? position - 1 : min(position - width / 2, x1 + RouterRaceMetrics.trailing - 2 - width)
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
            let finish = max(start + 3, x(lane.finish))
            let scored = max(finish, x(lane.scoredEnd))
            let gap = lane.gaps.first
            let gapEnd = gap.map { max(x0 + 8, x($0.seconds)) }

            // Wait: architectural hatching, the drafting convention for "not yet built".
            let hatchFrom = min(start, gapEnd ?? x0)
            if start - hatchFrom > 1 {
                let band = CGRect(x: hatchFrom, y: mid - 4.5, width: start - hatchFrom, height: 9)
                var hatch = context
                hatch.clip(to: Path(band))
                let ink = (candidate.quotaThrottled ? palette.status(.busy) : palette.secondary).opacity(0.62 * presence)
                var strokes = Path()
                var offset = band.minX - band.height
                while offset < band.maxX {
                    strokes.move(to: CGPoint(x: offset, y: band.maxY))
                    strokes.addLine(to: CGPoint(x: offset + band.height, y: band.minY))
                    if candidate.quotaThrottled {
                        // A quota hold is not a queue that drains: cross-hatched shut.
                        strokes.move(to: CGPoint(x: offset, y: band.minY))
                        strokes.addLine(to: CGPoint(x: offset + band.height, y: band.maxY))
                    }
                    offset += 4
                }
                hatch.stroke(strokes, with: .color(ink), lineWidth: 0.7)
                for y in [band.minY, band.maxY] {
                    line(&context, CGPoint(x: band.minX, y: y), CGPoint(x: band.maxX, y: y), ink.opacity(0.7), 0.5)
                }
            } else {
                line(&context, CGPoint(x: x0, y: mid), CGPoint(x: start, y: mid), palette.divider, 0.5)
            }

            // Uncertainty: where the start tick may really land.
            if let whisker = lane.whisker {
                let y = mid + 10
                let low = x(whisker.lowerBound), high = x(whisker.upperBound)
                let ink = palette.secondary.opacity(0.85 * presence)
                line(&context, CGPoint(x: low, y: y), CGPoint(x: high, y: y), ink, 0.7)
                for end in [low, high] {
                    line(&context, CGPoint(x: end, y: y - 2), CGPoint(x: end, y: y + 2), ink, 0.7)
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

            // Penalty: friction the router adds for fragmenting a node or delaying peers. Not real time.
            if scored - finish >= 2 {
                let band = CGRect(x: finish + 1, y: mid - 3.5, width: scored - finish - 1, height: 7)
                var friction = context
                friction.clip(to: Path(band))
                var strokes = Path()
                var offset = band.minX - band.height
                while offset < band.maxX {
                    strokes.move(to: CGPoint(x: offset, y: band.maxY))
                    strokes.addLine(to: CGPoint(x: offset + band.height, y: band.minY))
                    offset += 3
                }
                let ink = palette.status(.drain).opacity(0.9 * presence)
                friction.stroke(strokes, with: .color(ink), lineWidth: 0.8)
                line(&context, CGPoint(x: scored, y: mid - 4.5), CGPoint(x: scored, y: mid + 4.5), ink, 0.8)
            }

            // The finish, labelled where the block ends; a job that runs inside its gap clears the gap first.
            let inGap = gapEnd.map { lane.startsNow && $0 > finish } ?? false
            let after = inGap ? max(scored, (gapEnd ?? scored) + 3) : scored
            let total = context.resolve(label(
                RouterText.duration(lane.finish), size: 9.5, weight: lane.rank == 1 ? .bold : .semibold,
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
                let node = (gap.node ?? "gap").uppercased() + (lane.gaps.count > 1 ? " +\(lane.gaps.count - 1)" : "")
                let kind = gap.sliceOnly ? "SLICE" : "IDLE"
                let names = ["\(node) \(kind) \(RouterText.duration(gap.seconds).uppercased())", node]
                if let room {
                    for name in names {
                        let text = context.resolve(label(
                            name, size: 8, weight: .bold, color: palette.status(.idle).opacity(presence), tracking: 0.4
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
            let top = lanesTop + 5
            let bottom = lanesTop + CGFloat(race.raceK) * RouterRaceMetrics.laneHeight - 5
            var bracket = Path()
            bracket.move(to: CGPoint(x: 15, y: top))
            bracket.addLine(to: CGPoint(x: 11, y: top))
            bracket.addLine(to: CGPoint(x: 11, y: bottom))
            bracket.addLine(to: CGPoint(x: 15, y: bottom))
            context.stroke(bracket, with: .color(palette.primary), lineWidth: 1)
            var turned = context
            turned.translateBy(x: 5, y: (top + bottom) / 2)
            turned.rotate(by: .degrees(-90))
            turned.draw(
                label("RACE", size: 7.5, weight: .bold, color: palette.secondary, tracking: 1.2),
                at: .zero, anchor: .center
            )

            // The starting gun: the first racer to start keeps the lease, the rest are struck.
            let position = x(gun)
            line(
                &context, CGPoint(x: position, y: lanesTop + 2), CGPoint(x: position, y: bottom + 3),
                palette.primary, 0.9, dash: [2, 2]
            )
            for (index, lane) in race.lanes.prefix(race.raceK).enumerated() {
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
                        strike.move(to: CGPoint(x: position - 3, y: mid - 3 * direction))
                        strike.addLine(to: CGPoint(x: position + 3, y: mid + 3 * direction))
                    }
                    context.stroke(strike, with: .color(focus == lane.id ? palette.elevated : palette.surface), lineWidth: 3.4)
                    context.stroke(strike, with: .color(palette.primary), lineWidth: 1.3)
                }
            }
        }

        // MARK: Finish line

        private func drawFinish(_ context: inout GraphicsContext) {
            let foot = lanesBottom + RouterRaceMetrics.footHeight / 2 + 1
            var keyLeading = true
            if let winner = race.winner {
                let position = max(x(winner.start) + 3, x(winner.finish))
                line(&context, CGPoint(x: position, y: lanesTop - 5), CGPoint(x: position, y: lanesBottom + 3), palette.accent, 1)
                var pennant = Path()
                pennant.move(to: CGPoint(x: position - 3.5, y: lanesTop - 5.5))
                pennant.addLine(to: CGPoint(x: position + 3.5, y: lanesTop - 5.5))
                pennant.addLine(to: CGPoint(x: position, y: lanesTop))
                pennant.closeSubpath()
                context.fill(pennant, with: .color(palette.accent))
                let text = context.resolve(label(
                    "\(winner.name) DONE \(RouterText.duration(winner.finish).uppercased())",
                    size: 8.5, weight: .bold, color: palette.accent, tracking: 0.5
                ))
                let width = text.measure(in: CGSize(width: 200, height: 20)).width
                let fitsAfter = position + 5 + width <= size.width - 2
                context.draw(
                    text, at: CGPoint(x: fitsAfter ? position + 5 : position - 5, y: foot),
                    anchor: fitsAfter ? .leading : .trailing
                )
                keyLeading = (fitsAfter ? position : position - width - 5) > (x0 + x1) / 2
            }
            drawKey(&context, y: foot, leading: keyLeading)
        }

        /// A drafting key for the marks in use, set in whichever half the finish label leaves free.
        private func drawKey(_ context: inout GraphicsContext, y: CGFloat, leading: Bool) {
            enum Swatch { case wait, run, penalty, gap }
            var entries: [(Swatch, String)] = [(.wait, "wait"), (.run, "run")]
            if race.lanes.contains(where: { $0.scoredEnd - $0.finish > 0 }) { entries.append((.penalty, "penalty")) }
            if race.lanes.contains(where: { !$0.gaps.isEmpty }) { entries.append((.gap, "idle gap")) }
            let texts = entries.map { context.resolve(label($0.1, size: 8.5, weight: .medium, color: palette.tertiary)) }
            let widths = texts.map { $0.measure(in: CGSize(width: 80, height: 20)).width }
            let total = widths.reduce(0) { $0 + $1 + 13 + 9 } - 9
            var cursor = leading ? x0 : x1 - total
            for (index, entry) in entries.enumerated() {
                let swatch = CGRect(x: cursor, y: y - 3, width: 10, height: 6)
                switch entry.0 {
                case .wait, .penalty:
                    var hatch = context
                    hatch.clip(to: Path(swatch))
                    var strokes = Path()
                    var offset = swatch.minX - swatch.height
                    while offset < swatch.maxX {
                        strokes.move(to: CGPoint(x: offset, y: swatch.maxY))
                        strokes.addLine(to: CGPoint(x: offset + swatch.height, y: swatch.minY))
                        offset += 3
                    }
                    hatch.stroke(
                        strokes, with: .color(entry.0 == .wait ? palette.secondary.opacity(0.7) : palette.status(.drain)),
                        lineWidth: 0.7
                    )
                case .run:
                    context.fill(Path(swatch), with: .color(palette.gpu.opacity(0.85)))
                case .gap:
                    context.fill(Path(swatch), with: .color(palette.status(.idle).opacity(0.17)))
                    context.stroke(Path(swatch.insetBy(dx: 0.5, dy: 0.5)), with: .color(palette.status(.idle)), lineWidth: 0.9)
                }
                context.draw(texts[index], at: CGPoint(x: cursor + 13, y: y), anchor: .leading)
                cursor += 13 + widths[index] + 9
            }
        }
    }
}

/// The plate's fixed measures, shared by the view and its drawing.
enum RouterRaceMetrics {
    static let axisHeight: CGFloat = 21
    static let laneHeight: CGFloat = 28
    static let footHeight: CGFloat = 17
    static let gutter: CGFloat = 94
    static let trailing: CGFloat = 12

    static func height(lanes: Int) -> CGFloat {
        axisHeight + CGFloat(lanes) * laneHeight + footHeight
    }
}
