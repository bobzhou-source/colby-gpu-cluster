import Foundation

/// Observation-clock state, not a frame counter. The same sample may be
/// presented hundreds of times or revisited after an unrelated queue update.
struct CityStallEvidence: Sendable {
    private struct Run: Sendable {
        let jobID: String
        let startTime: Date?
        let first: Date
        var last: Date
        var count: Int
        var stalled: Bool
    }

    private var runs: [String: Run] = [:]
    private(set) var stalledPlotIDs = Set<String>()

    mutating func observe(scape: CityScape, mood: ClusterMood, telemetry: GPUTelemetrySnapshot, date: Date) {
        guard telemetry.freshness(at: date) == .fresh, let sample = telemetry.sampledAt else {
            runs.removeAll(keepingCapacity: true)
            stalledPlotIDs.removeAll(keepingCapacity: true)
            return
        }
        var next: [String: Run] = [:]
        stalledPlotIDs.removeAll(keepingCapacity: true)
        for plot in scape.plots where !plot.isCivic && plot.mode == .lit {
            // An inferred ordinal on a shared host is not a job-to-device join.
            guard plot.bindingConfidence == .schedulerConfirmed || plot.gpuCount == 1,
                  let job = plot.node.jobs.first, job.state == "RUNNING",
                  let slot = mood.slotTelemetry(plotID: plot.id), slot.isDeviceReading,
                  let value = slot.utilizationPercent, (0...100).contains(value) else { continue }
            var run: Run
            if let prior = runs[plot.id], prior.jobID == job.id, prior.startTime == job.startTime, sample >= prior.last,
               sample.timeIntervalSince(prior.last) <= GPUTelemetrySnapshot.freshWindow {
                run = prior
                if sample > prior.last {
                    // Enter after sustained <10%; clear only on recovery to 20%.
                    guard value < (prior.stalled ? 20 : 10) else { continue }
                    run.last = sample
                    run.count += 1
                    run.stalled = run.count >= 3 && sample.timeIntervalSince(run.first) >= 30
                }
            } else {
                guard value < 10 else { continue }
                run = Run(jobID: job.id, startTime: job.startTime, first: sample, last: sample, count: 1, stalled: false)
            }
            next[plot.id] = run
            if run.stalled { stalledPlotIDs.insert(plot.id) }
        }
        runs = next
    }
}
