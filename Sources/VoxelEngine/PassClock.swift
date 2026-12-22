import Foundation
import Metal

/// GPU time of every pass, by name. Off unless someone asks, because it gives each pass over the picture an encoder of its own.
public final class PassClock: @unchecked Sendable { // `gate` guards everything that changes
    nonisolated(unsafe) public static var shared: PassClock?
    private static let count = 2048
    private let samples: MTLCounterSampleBuffer, gate = NSLock()
    private var next = 0, open: [ObjectIdentifier: [(name: String, at: Int)]] = [:], sums: [String: Double] = [:], frames = 0
    public init?(_ device: MTLDevice) {
        guard device.supportsCounterSampling(.atStageBoundary), let set = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) else { return nil }
        let d = MTLCounterSampleBufferDescriptor(); d.counterSet = set; d.storageMode = .shared; d.sampleCount = Self.count
        guard let made = try? device.makeCounterSampleBuffer(descriptor: d) else { return nil }
        samples = made }
    /// Milliseconds a frame spent in each pass on average since the last call, longest first.
    public func take() -> [(name: String, ms: Double)] { gate.withLock { defer { sums = [:]; frames = 0 }
        return sums.map { ($0.key, $0.value / Double(max(1, frames))) }.sorted { $0.1 > $1.1 } } }
    fileprivate func slot(_ commands: MTLCommandBuffer, _ name: String) -> Int {
        let key = ObjectIdentifier(commands)
        let (at, first) = gate.withLock { () -> (Int, Bool) in
            let at = next, first = open[key] == nil
            next = (next + 2) % Self.count
            open[key, default: []].append((name, at))
            return (at, first) }
        if first { commands.addCompletedHandler { [self] _ in gate.withLock { frames += 1
            for (name, at) in open.removeValue(forKey: key) ?? [] {
                guard let data = try? samples.resolveCounterRange(at..<at + 2) else { continue }
                let t = data.withUnsafeBytes { Array($0.bindMemory(to: MTLCounterResultTimestamp.self)) }
                if t.count == 2, t[0].timestamp != MTLCounterErrorValue, t[1].timestamp != MTLCounterErrorValue, t[1].timestamp > t[0].timestamp { sums[name, default: 0] += Double(t[1].timestamp - t[0].timestamp) / 1e6 } } } } }
        return at }
}
extension MTLCommandBuffer {
    func compute(_ name: String) -> MTLComputeCommandEncoder? {
        guard let clock = PassClock.shared else { let e = makeComputeCommandEncoder(); e?.label = name; return e }
        let d = MTLComputePassDescriptor(), s = d.sampleBufferAttachments[0]!, at = clock.slot(self, name)
        clock.attach(s, at)
        let e = makeComputeCommandEncoder(descriptor: d); e?.label = name; return e }
    func render(_ name: String, _ d: MTLRenderPassDescriptor) -> MTLRenderCommandEncoder? {
        if let clock = PassClock.shared { clock.attach(d.sampleBufferAttachments[0]!, clock.slot(self, name)) }
        let e = makeRenderCommandEncoder(descriptor: d); e?.label = name; return e }
}
private extension PassClock {
    func attach(_ s: MTLComputePassSampleBufferAttachmentDescriptor, _ at: Int) { (s.sampleBuffer, s.startOfEncoderSampleIndex, s.endOfEncoderSampleIndex) = (samples, at, at + 1) }
    func attach(_ s: MTLRenderPassSampleBufferAttachmentDescriptor, _ at: Int) {
        (s.sampleBuffer, s.startOfVertexSampleIndex, s.endOfVertexSampleIndex) = (samples, MTLCounterDontSample, MTLCounterDontSample)
        (s.startOfFragmentSampleIndex, s.endOfFragmentSampleIndex) = (at, at + 1) }
}
