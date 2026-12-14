import CoreGraphics

/// World-unit ruler shared by the models, atlas, depth sorting and placement.
enum CityScale {
    static let groundTexelsPerWorldUnit: CGFloat = 36

    static func world(_ texels: Int) -> CGFloat { CGFloat(texels) / groundTexelsPerWorldUnit }
    static func texels(_ world: CGFloat) -> Int { Int((world * groundTexelsPerWorldUnit).rounded()) }

    static let plotSlabHeightTexels = 6
    static var plotSlabHeight: CGFloat { world(plotSlabHeightTexels) }

    struct Extent {
        let lengthTexels: Int
        let widthTexels: Int
        let heightTexels: Int

        init(_ lengthTexels: Int, _ widthTexels: Int, _ heightTexels: Int) {
            self.lengthTexels = lengthTexels
            self.widthTexels = widthTexels
            self.heightTexels = heightTexels
        }

        var length: CGFloat { CityScale.world(lengthTexels) }
        var width: CGFloat { CityScale.world(widthTexels) }
        var height: CGFloat { CityScale.world(heightTexels) }
    }

    static let humanHeightTexels = 24
    static let humanShoulderTexels = 10
    static let umbrellaHeightTexels = 30
    static let humanSittingHeightTexels = 21
    static let corgiHeightTexels = 7
    static let corgiLengthTexels = 17
    static let corgiWidthTexels = 6
    static let corgiSittingHeightTexels = 7
    static var humanHeight: CGFloat { world(humanHeightTexels) }
    static var humanShoulder: CGFloat { world(humanShoulderTexels) }
    static var umbrellaHeight: CGFloat { world(umbrellaHeightTexels) }
    static var humanSittingHeight: CGFloat { world(humanSittingHeightTexels) }
    static var corgiHeight: CGFloat { world(corgiHeightTexels) }
    static var corgiLength: CGFloat { world(corgiLengthTexels) }
    static var corgiWidth: CGFloat { world(corgiWidthTexels) }
    static var corgiSittingHeight: CGFloat { world(corgiSittingHeightTexels) }

    enum Vehicle: String, CaseIterable {
        case sedan, taxi, van, serviceTruck

        /// The 24-texel pedestrian represents 1.8 m. On that ruler these
        /// bodies read 1.3× the length of a 4.4–4.9 m road vehicle.
        private var extent: Extent {
            switch self {
            case .sedan: Extent(76, 32, 24)
            case .taxi: Extent(76, 32, 28)
            case .van: Extent(82, 34, 31)
            case .serviceTruck: Extent(84, 34, 31)
            }
        }

        /// Largest reach from the pivot at any heading, including turns.
        static let maximumTurningRadius = hypot(serviceTruck.length, serviceTruck.width) / 2

        var lengthTexels: Int { extent.lengthTexels }
        var widthTexels: Int { extent.widthTexels }
        var heightTexels: Int { extent.heightTexels }
        var wheelDiameterTexels: Int { self == .serviceTruck ? 12 : 10 }
        var length: CGFloat { extent.length }
        var width: CGFloat { extent.width }
        var height: CGFloat { extent.height }
        var wheelDiameter: CGFloat { CityScale.world(wheelDiameterTexels) }
    }

    enum Watercraft {
        static let ferry = Extent(120, 40, 60)
        static let rowboat = Extent(60, 28, 14)
        static let duck = Extent(10, 4, 5)
    }

    enum Prop {
        static let hydrant = Extent(10, 10, 10)
        static let mailbox = Extent(14, 10, 18)
        static let bench = Extent(28, 10, 15)
        static let planter = Extent(16, 16, 15)
        static let streetLamp = Extent(16, 16, 94)
        static let serverRack = Extent(20, 20, 32)
        static let loadingPallet = Extent(28, 24, 20)
        static let campTent = Extent(34, 28, 20)
        static let campBackpack = Extent(6, 4, 7)
        static let campThermos = Extent(2, 2, 4)
        static let campLogBench = Extent(22, 8, CityScale.campLogBenchSeatHeightTexels)
        static let campMug = Extent(3, 2, 2)
        static let campBedroll = Extent(14, 10, 3)
        static let campfire = Extent(16, 14, 13)
        static let fountain = Extent(96, 96, 30)
        static let cart = Extent(46, 46, 56)
        static let picnicBlanket = Extent(50, 40, 2)
        static let picnicBasket = Extent(10, 8, 8)
        static let kite = Extent(12, 2, 12)
        static let playBall = Extent(6, 6, 6)
        static let gardenBed = Extent(28, 16, 8)
        static let wateringCan = Extent(8, 6, 6)
        static let bistroTable = Extent(16, 16, 11)
        static let bistroChair = Extent(8, 8, 12)
    }

    static let benchSeatHeightTexels = 7
    static let campLogBenchSeatHeightTexels = benchSeatHeightTexels
    static let bistroChairSeatHeightTexels = benchSeatHeightTexels
    static var benchSeatHeight: CGFloat { world(benchSeatHeightTexels) }
    static var campLogBenchSeatHeight: CGFloat { world(campLogBenchSeatHeightTexels) }
    static let sidewalkWidth: CGFloat = 1

    static let minBuildingDoorHeightTexels = 31
    static let minBuildingDoorWidthTexels = 17
    static var minBuildingDoorHeight: CGFloat { world(minBuildingDoorHeightTexels) }
    static var minBuildingDoorWidth: CGFloat { world(minBuildingDoorWidthTexels) }

    static let plotTreeHeightTexels = 123...165
    static let woodlandTreeHeightTexels = 166...223
    static var minPlotTreeHeight: CGFloat { world(plotTreeHeightTexels.lowerBound) }
    static let giantTreeHeightTexels = 166
    static let giantTreeTrunkRadiusTexels = 13
    static let giantTreeScale: CGFloat = 4
    static var giantTreeHeight: CGFloat { world(giantTreeHeightTexels) * giantTreeScale }
    static var giantTreeTrunkRadius: CGFloat { world(giantTreeTrunkRadiusTexels) * giantTreeScale }
    static let campgroundScale: CGFloat = 1
    static let islandScale: CGFloat = 3
    static let titanScale = 34 * groundTexelsPerWorldUnit / 216
    static let kaijuScale: CGFloat = 6
}
