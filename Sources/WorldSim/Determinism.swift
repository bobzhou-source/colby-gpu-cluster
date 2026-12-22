import Foundation
import Synchronization

// What keeps two runs equal: random numbers that depend on nothing but their key, work cut the same way
// whatever the thread count, and a hash to prove it.

/// A random draw is a pure function of who asks, when, and what for. There is no stream to fall out of step with.
struct Keyed: Sendable {
    enum Purpose: UInt64 { case spawn = 1, look, pace, side, wander, errand, linger, bite, turn, post, stumble, place }
    let seed: UInt64

    @inline(__always) static func mix(_ v: UInt64) -> UInt64 {
        var z = v &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    @inline(__always) func bits(_ row: Int, _ generation: UInt32, _ step: UInt64, _ purpose: Purpose) -> UInt64 {
        Self.mix(Self.mix(seed ^ (UInt64(UInt32(truncatingIfNeeded: row)) << 32 | UInt64(generation))) ^ (step &* 0xD6E8_FEB8_6659_FD93) ^ (purpose.rawValue << 56))
    }
    /// 0..<1
    @inline(__always) func unit(_ row: Int, _ generation: UInt32, _ step: UInt64, _ purpose: Purpose) -> Float {
        Self.unit(bits(row, generation, step, purpose))
    }
    @inline(__always) static func unit(_ bits: UInt64) -> Float { Float(bits >> 40) * (1 / 16_777_216) }
}

/// Folds a column into a hash, eight bytes at a time.
@inline(__always) func fold(_ hash: UInt64, _ p: UnsafeRawPointer, _ bytes: Int) -> UInt64 {
    var h = hash, i = 0
    while i + 8 <= bytes { h = (h ^ p.loadUnaligned(fromByteOffset: i, as: UInt64.self)) &* 0x9FB2_1C65_1E98_DF25; h ^= h >> 32; i += 8 }
    while i < bytes { h = (h ^ UInt64(p.load(fromByteOffset: i, as: UInt8.self))) &* 0x9FB2_1C65_1E98_DF25; h ^= h >> 32; i += 1 }
    return h
}

/// Standing threads that share out numbered chunks. Which thread takes a chunk is a race; what the chunk does is not,
/// as long as chunks are cut without asking `count` and write only what is theirs. Runs without allocating.
final class Workers {
    let count: Int
    private let shared = Shared()

    private final class Shared: @unchecked Sendable {
        let next = Atomic<Int>(0), start = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        // Written by the caller while every thread sleeps; the semaphores order the accesses.
        var chunks = 0, work: ((Int) -> Void)?, stopped = false
        let running = Atomic<Bool>(false)

        /// In a function of its own so the closure is let go of before the caller hears "done".
        @inline(never) func drain() {
            guard let work else { return }
            while true { let i = next.wrappingAdd(1, ordering: .relaxed).oldValue; if i >= chunks { return }; work(i) }
        }
    }

    init(count: Int) {
        self.count = max(1, count)
        for i in 1..<max(2, count) where i < count {
            let thread = Thread { [shared] in while true { shared.start.wait(); if shared.stopped { return }; shared.drain(); shared.done.signal() } }
            thread.name = "WorldSim \(i)"; thread.qualityOfService = .userInitiated; thread.start()
        }
    }
    deinit { shared.stopped = true; for _ in 1..<max(2, count) where count > 1 { shared.start.signal() } }

    func run(_ chunks: Int, _ work: (Int) -> Void) {
        // One run at a time: a chunk that shares out work itself, or a second caller, would mix up both.
        let alone = shared.running.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged
        assert(alone, "Workers.run was entered again before it had finished"); defer { if alone { shared.running.store(false, ordering: .releasing) } }
        guard count > 1, chunks > 1 else { for i in 0..<max(0, chunks) { work(i) }; return }
        let helpers = min(count, chunks) - 1
        withoutActuallyEscaping(work) { work in
            shared.work = work; shared.chunks = chunks; shared.next.store(0, ordering: .relaxed)
            for _ in 0..<helpers { shared.start.signal() }
            shared.drain()
            for _ in 0..<helpers { shared.done.wait() }
            shared.work = nil
        }
    }
}
