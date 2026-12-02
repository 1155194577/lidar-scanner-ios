enum ScanSurfaceClass: UInt8, CaseIterable, Sendable {
    case none = 0, wall = 1, floor = 2, ceiling = 3, table = 4, seat = 5, window = 6, door = 7

    init(classificationByte: UInt8) {
        self = Self(rawValue: classificationByte) ?? .none
    }

    var title: String {
        switch self {
        case .none: return "Unclassified"
        case .wall: return "Wall"
        case .floor: return "Floor"
        case .ceiling: return "Ceiling"
        case .table: return "Table"
        case .seat: return "Seat"
        case .door: return "Door"
        case .window: return "Window"
        }
    }

    var rgb: SIMD3<Double> {
        switch self {
        case .none: return [0.65, 0.65, 0.65]
        case .wall: return [0.25, 0.55, 1.00]
        case .floor: return [1.00, 0.77, 0.20]
        case .ceiling: return [0.70, 0.45, 1.00]
        case .table: return [1.00, 0.42, 0.16]
        case .seat: return [1.00, 0.40, 0.66]
        case .door: return [0.30, 0.84, 0.40]
        case .window: return [0.24, 0.88, 0.93]
        }
    }
}
