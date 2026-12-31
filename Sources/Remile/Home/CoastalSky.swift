import Foundation

// The offline plates and the live light use the same drawing coordinates.
enum CoastScene: String, CaseIterable {
    case home, sidebar, harbour

    var bounds: CGRect {
        switch self {
        case .home: CGRect(x: -265, y: 0, width: 880, height: 310)
        case .sidebar: CGRect(x: -700, y: 0, width: 1314, height: 310)
        case .harbour: CGRect(x: 60, y: -16, width: 420, height: 420)
        }
    }

    var aspectRatio: CGFloat { bounds.width / bounds.height }
    var anchor: CGPoint {
        CGPoint(x: (375 - bounds.minX) / bounds.width, y: (89 - bounds.minY) / bounds.height)
    }
}

// Coordinates refer to pixel centers on the Retro grid. The last point is the brightest.
struct CoastalSky {
    let width: Int
    let height: Int
    let stars: [(Int, Int)]

    static let home = CoastalSky(width: 280, height: 112, stars: [
        (8, 39), (16, 12), (29, 22), (37, 18), (52, 11), (68, 34), (89, 15),
        (103, 7), (121, 34), (148, 23), (162, 28), (178, 13), (193, 21),
        (217, 8), (227, 15), (238, 29), (267, 14), (39, 11), (253, 10), (163, 13)
    ])
    static let sidebar = CoastalSky(width: 144, height: 34, stars: [
        (9, 3), (33, 5), (46, 2), (54, 9), (61, 4), (67, 8), (81, 3), (90, 8),
        (101, 10), (113, 3), (127, 5), (139, 10), (58, 5), (96, 4), (134, 5)
    ])
    static let harbour = CoastalSky(width: 140, height: 140, stars: [
        (9, 14), (13, 25), (22, 36), (49, 17), (64, 31), (78, 20), (91, 27),
        (102, 14), (125, 22), (134, 33), (25, 16), (129, 16), (80, 14)
    ])
}
