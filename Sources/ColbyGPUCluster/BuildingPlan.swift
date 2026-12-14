import CoreGraphics

struct BuildingID: Hashable, Comparable, Sendable {
    let plotID: String
    let slot: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.plotID == rhs.plotID ? lhs.slot < rhs.slot : lhs.plotID < rhs.plotID
    }
}

struct RoomID: Hashable, Comparable, Sendable {
    let building: BuildingID
    let index: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.building == rhs.building ? lhs.index < rhs.index : lhs.building < rhs.building
    }
}

struct Room: Equatable, Sendable {
    let id: RoomID
    let floor: Int
    let mass: Int
    let bay: SIMD2<Int>
    /// Inline storage: a corner room has two faces, others have one.
    struct Windows: RandomAccessCollection, Equatable, Sendable {
        let firstIndex: Int
        var secondIndex: Int?
        var startIndex: Int { 0 }
        var endIndex: Int { secondIndex == nil ? 1 : 2 }
        subscript(index: Int) -> Int {
            precondition(indices.contains(index))
            return index == 0 ? firstIndex : secondIndex!
        }
    }
    var windows: Windows
}

struct WindowSocket: Equatable, Sendable {
    let room: RoomID
    let side: Bool
    /// Native model texels, at the outer surface of the glazing.
    let position: SIMD3<Int>
    let width, height: Int
    let anchor: CityWorldAnchor
}

struct EntranceSocket: Equatable, Sendable {
    let anchor: CityWorldAnchor
    let width, height: Int
}

struct RoofSocket: Equatable, Sendable {
    let anchor: CityWorldAnchor
}

/// The two axes count bays inwards from the exposed corner. A missing
/// opening (for instance at a door) never consumes a room index.
struct MasonryInventory: Sendable {
    struct Opening: Sendable {
        let mass, floor: Int
        let bay: SIMD2<Int>
        let side: Bool
        let position: SIMD3<Int>
        let width, height: Int
        let group: UInt16
    }

    private(set) var openings: [Opening] = []
    private(set) var count = 0

    mutating func add(mass: Int, floor: Int, side: Bool, distanceFromCorner: Int,
                      position: SIMD3<Int>, width: Int, height: Int) {
        let bay = side ? SIMD2(0, distanceFromCorner) : SIMD2(distanceFromCorner, 0)
        let group: UInt16
        if side, distanceFromCorner == 0, let front = openings.last(where: {
            $0.mass == mass && $0.floor == floor && !$0.side && $0.bay == .zero
        }) {
            group = front.group
        } else {
            count += 1
            group = UInt16(count)
        }
        openings.append(Opening(mass: mass, floor: floor, bay: bay, side: side, position: position,
                                width: width, height: height, group: group))
    }
}

struct BuildingPlan: Sendable {
    struct PavilionIndex: Sendable {
        let stage: Int
        let slots: [SIMD2<Double>: Int]
        private let bounds: CGRect
        private let district: CityDistrict
        private let buildings: [BuildingSpec]

        func matches(_ plot: CityPlot) -> Bool {
            bounds == CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
                && district == CityAtlasLayout.kind(for: plot.node) && buildings == plot.buildings
        }
        let eraHost, chimney: Int?

        init(plot: CityPlot, stage: Int, previous: PavilionIndex? = nil) {
            self.stage = stage
            bounds = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            district = CityAtlasLayout.kind(for: plot.node)
            buildings = plot.buildings
            var slots = previous?.slots ?? Dictionary<SIMD2<Double>, Int>(minimumCapacity: plot.buildings.count)
            var tallest: Int?, host: Int?
            for (slot, building) in plot.buildings.enumerated() {
                if previous == nil { slots[SIMD2(Double(building.ox), Double(building.oy))] = slot }
                guard CityDensity.isRevealed(building.revealStage, at: stage) else { continue }
                if tallest.map({ plot.buildings[$0].h < building.h }) ?? true { tallest = slot }
                let count = max(1, building.tiers.count)
                guard CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: count, stage: stage) >= count else { continue }
                if host.map({ plot.buildings[$0].h < building.h }) ?? true { host = slot }
            }
            self.slots = slots
            eraHost = host
            chimney = tallest == host ? host : nil
        }

        func slot(for building: BuildingSpec) -> Int? { slots[SIMD2(Double(building.ox), Double(building.oy))] }
    }

    private(set) var index: PavilionIndex?
    let id: BuildingID
    let rooms: [Room]
    private(set) var operational: Bool
    let apertures: [WindowSocket]
    let entrances: [EntranceSocket]
    let roofSockets: [RoofSocket]
    let physicalBounds: CityWorldBox
    private(set) var pavilion: CityVoxelBuildings.Masonry?

    mutating func update(state: CityVoxelBuildings.State, operational: Bool) {
        self.operational = operational
        pavilion?.state = state
    }
    var operationalRooms: [Room] { operational ? rooms : [] }
    var roomCapacity: Int { operational ? rooms.count : 0 }

    init(id: BuildingID, inventory: MasonryInventory, origin: CityWorldAnchor,
         operational: Bool, entrances: [EntranceSocket], roofSockets: [RoofSocket],
         physicalBounds: CityWorldBox, pavilion: CityVoxelBuildings.Masonry? = nil) {
        self.id = id
        self.operational = operational
        self.entrances = entrances
        self.roofSockets = roofSockets
        self.physicalBounds = physicalBounds
        self.pavilion = pavilion
        var rooms = [Room](), apertures = [WindowSocket]()
        rooms.reserveCapacity(inventory.count)
        apertures.reserveCapacity(inventory.openings.count)
        for opening in inventory.openings {
            let index = Int(opening.group) - 1
            let room = RoomID(building: id, index: index)
            if index == rooms.count {
                rooms.append(Room(id: room, floor: opening.floor, mass: opening.mass,
                                  bay: opening.bay, windows: .init(firstIndex: apertures.count)))
            } else {
                rooms[index].windows.secondIndex = apertures.count
            }
            apertures.append(WindowSocket(room: room, side: opening.side, position: opening.position,
                                          width: opening.width, height: opening.height,
                                          anchor: origin.offset(texels: opening.position)))
        }
        self.rooms = rooms
        self.apertures = apertures
    }

    static func completedRoomCount(for plot: CityPlot, visible: [BuildingPlan]) -> Int {
        if plot.isCivic { return CityVoxelCivic.inventory(plot.civicArchetype).count }
        var count = 0, next = 0
        for (slot, building) in plot.buildings.enumerated() {
            let current = next < visible.count && visible[next].id.slot == slot ? visible[next] : nil
            if current != nil { next += 1 }
            if let current, current.pavilion?.complete == true {
                count += current.rooms.count
            } else {
                let design = current?.pavilion?.design ?? CityVoxelBuildings.Design(plot: plot, building: building, slot: slot)
                count += CityVoxelBuildings.Masonry.completedRoomCount(design: design, building: building)
            }
        }
        return count
    }

    static func plans(for plot: CityPlot, stage: Int, ruin: RuinTier?, reusing previous: [BuildingPlan] = []) -> [BuildingPlan] {
        if plot.isCivic { return [CityVoxelCivic.plan(for: plot, ruin: ruin)] }
        let old = previous.first
        let reuse = old?.id.plotID == plot.id && old?.index?.matches(plot) == true
        let index = PavilionIndex(plot: plot, stage: stage, previous: reuse ? old?.index : nil)
        var plans: [BuildingPlan] = []
        plans.reserveCapacity(plot.buildings.count)
        var next = 0
        for (slot, building) in plot.buildings.enumerated() where CityDensity.isRevealed(building.revealStage, at: stage) {
            while reuse && next < previous.count && previous[next].id.slot < slot { next += 1 }
            let existing = reuse && next < previous.count && previous[next].id.slot == slot ? previous[next] : nil
            var plan = CityVoxelBuildings.plan(for: plot, building: building, slot: slot, stage: stage, ruin: ruin,
                                               previous: existing)
            plan.index = index
            plans.append(plan)
        }
        return plans
    }

    func appendLights(to lights: inout [CityPixelLight], emission: RoomEmissionMask) {
        guard emission.hasRooms else { return }
        for socket in apertures where emission.contains(socket.room.index + 1) {
            let p = socket.position
            lights.append(CityPixelLight(position: SIMD3(Float(p.x), Float(p.y), Float(p.z)),
                                         color: emission.material.warm, radius: 56,
                                         intensity: Float(emission.light.amount) * (emission.material.stalled ? 0.045 : 0.13)))
        }
    }
}

extension CityWorldAnchor {
    func offset(texels p: SIMD3<Int>) -> Self {
        Self(x: x + CityScale.world(p.x), y: y + CityScale.world(p.y), z: z + CityScale.world(p.z))
    }
}

/// Group zero is unmodified. Positive groups are one-based room indices;
/// fixed hardware occupies the other end of the UInt16 range.
struct RoomEmissionMask: Hashable, Sendable {
    struct Material: Hashable, Sendable {
        var heat = 0
        var stalled = false
        var owner = false
        var running = false
        var warning = 0
        var memory = 0
        var warm: UInt32 {
            if stalled { return 0xa3bac4 }
            return CityWindowLight(darkness: Double(heat) / 4).color(reflective: 0xffcf8a, warm: 0xffa851)
        }
    }
    static let lantern = UInt16.max
    static let ownerLamp = lantern - 1
    static let indicator = lantern - 2
    static let fins = lantern - 3
    static let door = lantern - 4
    static let beacon = lantern - 5
    static let transom = lantern - 6
    static let gauge = lantern - 10
    private static let gaugeColors: [UInt32] = [0x5fe3e0, 0x7ee3b0, 0xffc65a, 0xff9e3d]
    static let empty = Self(plan: nil, occupied: [], powered: false, light: .init(darkness: 0))

    let light: CityWindowLight
    private(set) var material: Material
    private let words: [UInt64]
    var hasRooms: Bool { !words.isEmpty }
    var roomCount: Int { words.reduce(0) { $0 + $1.nonzeroBitCount } }
    var hardwareOnly: Self { Self(plan: nil, occupied: [], powered: true, light: light, material: material) }

    /// Wall stamps contain glazing only. Changing a rooftop beacon or an
    /// empty plot's telemetry must not invalidate the much larger facade.
    var glazingOnly: Self {
        guard hasRooms else { return .empty }
        var mask = self
        mask.material = Material(heat: material.heat, stalled: material.stalled)
        return mask
    }

    init(plan: BuildingPlan?, occupied: Set<RoomID>, powered: Bool, light: CityWindowLight,
         material: Material = Material()) {
        self.light = powered ? light : .init(darkness: 0)
        self.material = powered ? material : Material()
        guard powered, light.isOn, let plan, plan.operational, !occupied.isEmpty else { words = []; return }
        var bits: [UInt64] = []
        for room in plan.rooms where occupied.contains(room.id) {
            let index = room.id.index
            if bits.isEmpty { bits = Array(repeating: 0, count: (plan.rooms.count + 63) / 64) }
            bits[index >> 6] |= 1 << (index & 63)
        }
        words = bits
    }

    func contains(_ group: Int) -> Bool {
        let i = group - 1
        return i >= 0 && i >> 6 < words.count && words[i >> 6] & (1 << (i & 63)) != 0
    }

    func color(_ group: Int, reflective: UInt32) -> UInt32 {
        switch UInt16(group) {
        case Self.gauge..<Self.transom:
            guard group - Int(Self.gauge) < material.memory else { return reflective }
            return Self.gaugeColors[material.memory - 1]
        case Self.fins: return CityWindowLight(darkness: Double(material.heat) / 4).color(reflective: reflective, warm: 0xdd864b)
        case Self.indicator: return material.running && !material.stalled ? 0x7bc7a7 : reflective
        case Self.door: return material.running ? 0x944f3c : reflective
        case Self.ownerLamp: return material.owner ? light.color(reflective: reflective, warm: 0xffb43b) : reflective
        case Self.lantern: return light.color(reflective: reflective, warm: material.stalled ? 0x91aab8 : 0xffbe63)
        case Self.beacon: return light.color(reflective: reflective, warm: material.stalled ? 0x91aab8 : 0xffd27a)
        case Self.transom: return material.running ? light.color(reflective: reflective, warm: 0xe4aa46) : reflective
        default: return contains(group) ? light.color(reflective: reflective, warm: material.warm) : reflective
        }
    }

    func emission(_ group: Int, maximum: UInt8) -> UInt8 {
        let intensity: Int
        switch UInt16(group) {
        case 0: return maximum
        case Self.gauge..<Self.transom: intensity = group - Int(Self.gauge) < material.memory ? Int(maximum) : 0
        case Self.fins, Self.door: return 0
        case Self.indicator: return material.running && !material.stalled ? maximum : 0
        case Self.ownerLamp: intensity = material.owner ? Int(maximum) : 0
        case Self.transom: intensity = material.running ? Int(maximum) : 0
        case Self.beacon, Self.lantern: intensity = material.stalled ? 35 : Int(maximum)
        default:
            guard contains(group) else { return 0 }
            intensity = material.stalled ? 45 : min(255, Int(maximum) + material.heat * 12)
        }
        return light.emission(material.warning > 0 ? intensity * material.warning / 8 : intensity)
    }
}
