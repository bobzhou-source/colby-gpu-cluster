import Foundation

/// The live sky is drawn before the simulation ticks. Both layers must read
/// the same signals, including when a showcase isolates just one legend.
struct CitySkyOmens: Equatable, Sendable {
    let abyss: CityFantasyFrame.Cthulhu.Stage?
    let carcosa: Bool

    init(frame: CityFantasyFrame) {
        abyss = frame.cthulhu?.stage
        carcosa = frame.yellowKing != nil
    }

    init(signals: CityMythicSignals, showcase: CityFantasyShowcase?) {
        if let showcase {
            abyss = showcase == .cthulhu || showcase == .eldritch ? .risen : nil
            carcosa = showcase == .yellowKing || showcase == .eldritch
            return
        }
        carcosa = !signals.faults.isEmpty
        if signals.tier == .storm || signals.load >= 0.90 || signals.pendingGPU >= 6 || signals.hot.count >= 2 {
            abyss = .risen
        } else if signals.tier == .surge || signals.pendingGPU >= 3 || !signals.hot.isEmpty {
            abyss = .stirring
        } else {
            abyss = nil
        }
    }

    static let moons = [CGPoint(x: 0.147, y: 0.114), CGPoint(x: 0.201, y: 0.079)]
    static let blackStars = [CGPoint(x: 0.064, y: 0.12), CGPoint(x: 0.102, y: 0.066),
                             CGPoint(x: 0.222, y: 0.148), CGPoint(x: 0.266, y: 0.109),
                             CGPoint(x: 0.74, y: 0.067), CGPoint(x: 0.824, y: 0.136),
                             CGPoint(x: 0.868, y: 0.099), CGPoint(x: 0.942, y: 0.182)]

    func blackStarVisibility(night: Double) -> Double {
        carcosa ? min(1, max(0, (night - 0.3) / 0.55)) : 0
    }

    static func lightning(_ time: TimeInterval) -> Double {
        let phase = time.truncatingRemainder(dividingBy: 13.7)
        return max(0, 1 - abs(phase - 0.16) * 6, 0.57 - abs(phase - 0.48) * 4)
    }
}
