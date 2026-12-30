import SwiftUI

/// Separate pixel renditions of the home banner, Harbour and editor banner.
enum RetroCoastArtwork {
    enum Frame {
        case panorama, harbour, sidebar

        var size: CGSize {
            switch self {
            case .panorama: CGSize(width: 280, height: 112)
            case .harbour: CGSize(width: 140, height: 140)
            case .sidebar: CGSize(width: 144, height: 34)
            }
        }
        var aspectRatio: CGFloat { size.width / size.height }
    }

    static let homeLantern = CGPoint(x: 208.5, y: 38.5)
    static let sidebarLantern = CGPoint(x: 120, y: 13)
    private static let daylight = Frames(dark: false)
    private static let moonlight = Frames(dark: true)
    static let light: CGImage? = {
        let width = 256, height = 68
        let colourSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for column in 0..<width {
            let distance = 1 - Double(column) / Double(width - 1)
            let spread = 5 + 28 * distance
            let falloff = pow(1 - distance, 1.15) * 0.6
            for row in 0..<height {
                let offset = Double(row) + 0.5 - Double(height) / 2
                let edge = (offset - 4 * distance) / spread
                let opacity = pow(max(0, 1 - edge * edge), 2) * falloff
                let index = 4 * (row * width + column)
                pixels[index] = UInt8(255 * opacity)
                pixels[index + 1] = UInt8((218 - 20 * distance) * opacity)
                pixels[index + 2] = UInt8((157 - 12 * distance) * opacity)
                pixels[index + 3] = UInt8(255 * opacity)
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: colourSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()

    static func image(_ frame: Frame, dark: Bool) -> CGImage? {
        let artwork = dark ? moonlight : daylight
        switch frame {
        case .panorama: return artwork.panorama
        case .harbour: return artwork.harbour
        case .sidebar: return artwork.sidebar
        }
    }

    private struct Frames {
        let panorama: CGImage?
        let harbour: CGImage?
        let sidebar: CGImage?

        init(dark: Bool) {
            panorama = RetroCoastArtwork.paint(.panorama, dark: dark)
            harbour = RetroCoastArtwork.paint(.harbour, dark: dark)
            sidebar = RetroCoastArtwork.paint(.sidebar, dark: dark)
        }
    }

    private static func paint(_ frame: Frame, dark: Bool) -> CGImage? {
        let size = frame.size
        let colourSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colourSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setAllowsAntialiasing(false)
        context.translateBy(x: 0, y: size.height * 2)
        context.scaleBy(x: 2, y: -2)

        let drawing = PixelCoastDrawing(context: context, dark: dark)
        switch frame {
        case .panorama: drawing.home()
        case .harbour: drawing.harbour()
        case .sidebar: drawing.sidebar()
        }
        return context.makeImage()
    }
}

private struct PixelCoastDrawing {
    let context: CGContext
    let dark: Bool

    private var sky: UInt32 { dark ? 0x1B2939 : 0xEDE6D5 }
    private var horizon: UInt32 { dark ? 0x243546 : 0xE2DFD1 }
    private var haze: UInt32 { dark ? 0x304554 : 0xD4DDD4 }
    private var sea: UInt32 { dark ? 0x253B4A : 0x759493 }
    private var waves: UInt32 { dark ? 0x365466 : 0x92ACAA }
    private var foam: UInt32 { dark ? 0x4C6570 : 0xBBC9B9 }
    private var shadow: UInt32 { dark ? 0x192937 : 0x485D65 }
    private var rock: UInt32 { dark ? 0x344653 : 0x71858A }
    private var stone: UInt32 { dark ? 0x607079 : 0xAAA294 }
    private var ivory: UInt32 { dark ? 0xEAD9BA : 0xF5E8CC }
    private var plaster: UInt32 { dark ? 0xADA898 : 0xCAAF92 }
    private var brass: UInt32 { dark ? 0xD6B272 : 0xCD9F62 }

    func home() {
        gradient(CGRect(x: 0, y: 0, width: 280, height: 83), from: sky,
                 to: dark ? 0x375261 : 0xF5E9CD)
        if dark {
            moon(125, 18, size: 1)
            stars([(8, 39), (16, 12), (29, 22), (37, 18), (52, 11), (68, 34), (89, 15),
                   (103, 7), (117, 13), (121, 34), (148, 23), (162, 28), (178, 13),
                   (217, 8), (227, 15), (238, 29), (252, 9), (267, 14)])
        } else {
            sun(129, 24, radius: 8)
        }

        wisps([(15, 51, 35), (62, 48, 63), (116, 56, 44), (224, 44, 48), (164, 64, 34)])
        polygon(haze, [(0, 61), (13, 59), (29, 61), (51, 66), (64, 67), (81, 72),
                       (102, 75), (130, 77), (161, 75), (198, 71), (233, 62), (253, 58),
                       (268, 55), (280, 56), (280, 88), (0, 88)])
        polygon(horizon, [(0, 65), (18, 66), (28, 69), (48, 70), (72, 76), (89, 77),
                          (109, 79), (154, 79), (176, 77), (198, 73), (225, 70), (254, 61),
                          (280, 59), (280, 85), (0, 85)])
        gradient(CGRect(x: 0, y: 81, width: 280, height: 31), from: waves, to: sea)
        waterTexture(width: 280, top: 82, bottom: 112, count: 116)
        ripples([(10, 94, 20), (35, 91, 15), (56, 99, 18), (74, 103, 24), (94, 95, 18),
                 (127, 105, 30), (164, 94, 18), (177, 108, 26), (230, 99, 33), (245, 104, 24)])
        reflection(x: 130, y: 82, rows: 28, width: dark ? 53 : 71)
        reflection(x: 214, y: 98, rows: 13, width: 25)
        paperBoat(x: 97, waterline: 91, scale: 0.8)

        // The tower sits on a ledge, with a darker cliff face above the surf.
        polygon(shadow, [(143, 92), (153, 89), (160, 85), (169, 84), (180, 80), (186, 76),
                         (195, 74), (210, 73), (228, 74), (237, 72), (252, 67), (267, 67),
                         (280, 63), (280, 88), (259, 93), (235, 95), (214, 95), (199, 98),
                         (179, 97), (170, 99), (153, 97), (146, 96)])
        polygon(rock, [(143, 92), (157, 88), (166, 84), (179, 81), (186, 76), (198, 74),
                       (216, 73), (228, 74), (240, 71), (250, 67), (269, 67), (280, 63),
                       (280, 73), (267, 74), (253, 80), (236, 82), (226, 81), (213, 84),
                       (193, 87), (183, 91), (162, 91), (153, 94)])
        polygon(stone, [(162, 89), (172, 85), (181, 84), (187, 79), (197, 76), (221, 76),
                        (215, 78), (202, 80), (194, 84), (186, 85), (180, 89)])
        polygon(stone, [(230, 77), (242, 73), (255, 70), (266, 71), (257, 74),
                        (247, 75), (240, 79)])
        polygon(rock, [(166, 91), (183, 91), (192, 87), (201, 88), (196, 94),
                       (187, 95), (178, 93), (167, 96)])
        polygon(rock, [(207, 87), (221, 84), (242, 84), (236, 88), (231, 93),
                       (218, 91), (214, 95), (204, 96)])
        polygon(rock, [(250, 84), (266, 80), (280, 78), (280, 85), (270, 88),
                       (257, 89), (248, 92), (245, 90)])
        rockTexture([(151, 92, 4), (173, 86, 5), (184, 88, 7), (192, 78, 4), (200, 81, 4),
                     (215, 75, 4), (221, 89, 5), (233, 86, 7), (241, 77, 5), (250, 85, 6), (272, 71, 5)])
        shoreGrass([(172, 87), (178, 86), (186, 81), (190, 80), (193, 81), (199, 78),
                    (215, 80), (227, 82), (237, 78), (241, 76), (244, 77), (263, 75), (267, 74)])
        ripples([(136, 94, 9), (145, 99, 11), (156, 100, 11), (173, 101, 12),
                 (191, 99, 12), (211, 97, 8), (232, 96, 12), (255, 95, 11), (270, 92, 9)])
        surf(against: [(142, 94, 8), (149, 97, 8), (165, 100, 8), (190, 99, 11),
                       (207, 97, 7), (232, 96, 7), (262, 94, 8)])
        lighthouse(at: RetroCoastArtwork.homeLantern, scale: 1)
    }

    func harbour() {
        gradient(CGRect(x: 0, y: 0, width: 140, height: 61), from: sky,
                 to: dark ? 0x375261 : 0xF5E9CD)
        if dark {
            moon(34, 26, size: 0.63)
            stars([(13, 25), (22, 36), (51, 22), (64, 31), (78, 20), (91, 27), (108, 22), (130, 28)])
            beam(x: 115, y: 43, reach: 94)
        } else {
            sun(37, 30, radius: 4)
        }
        polygon(horizon, [(0, 53), (15, 51), (40, 54), (58, 53), (76, 55),
                          (105, 53), (124, 54), (140, 52), (140, 61), (0, 61)])
        fill(0, 58, 140, 82, sea)
        waterTexture(width: 140, top: 60, bottom: 101, count: 72)
        polygon(waves, [(0, 68), (34, 66), (63, 67), (88, 65), (116, 65), (140, 63),
                        (140, 65), (117, 67), (87, 67), (64, 69), (32, 68), (0, 69)])
        polygon(waves, [(0, 80), (33, 77), (62, 78), (85, 76), (114, 76), (140, 73),
                        (140, 76), (112, 79), (84, 78), (63, 81), (33, 79), (0, 82)])
        polygon(waves, [(0, 87), (31, 85), (61, 86), (83, 84), (112, 84), (140, 80),
                        (140, 83), (115, 86), (82, 86), (60, 89), (32, 87), (0, 88)])
        ripples([(44, 71, 20), (67, 73, 16), (90, 68, 30), (6, 81, 23), (37, 83, 21),
                 (86, 85, 20), (111, 87, 26), (31, 90, 19), (61, 92, 20), (99, 94, 32)])
        reflection(x: 37, y: 62, rows: 26, width: dark ? 24 : 34)
        paperBoat(x: 62, waterline: 84, scale: 1)

        polygon(rock, [(92, 61), (103, 56), (113, 54), (120, 54), (129, 51), (140, 47),
                       (140, 61), (127, 62)])
        polygon(stone, [(94, 61), (103, 56), (121, 53), (116, 56), (107, 59)])
        polygon(shadow, [(111, 61), (123, 56), (140, 52), (140, 61), (128, 63)])
        lighthouse(at: CGPoint(x: 115, y: 43), scale: 0.38)

        polygon(shadow, [(0, 67), (24, 65), (42, 62), (52, 58), (62, 60),
                         (62, 66), (52, 70), (36, 75), (16, 78), (0, 78)])
        polygon(stone, [(0, 66), (22, 64), (39, 61), (52, 58), (62, 59),
                       (61, 62), (49, 66), (33, 69), (16, 72), (0, 73)])
        polygon(rock, [(0, 73), (16, 72), (34, 69), (49, 66), (62, 62), (62, 66),
                      (51, 70), (35, 75), (17, 78), (0, 79)])
        polygon(shadow, [(80, 77), (84, 73), (98, 69), (119, 68), (140, 66),
                         (140, 80), (123, 81), (106, 83), (84, 84), (80, 80)])
        polygon(stone, [(81, 77), (86, 73), (96, 69), (114, 68), (140, 66),
                       (140, 73), (120, 76), (103, 77), (88, 79)])
        polygon(rock, [(80, 77), (88, 79), (106, 77), (124, 75), (140, 73), (140, 79),
                      (123, 81), (105, 82), (87, 84), (81, 81)])
        for (x, y) in [(7, 73), (18, 72), (30, 70), (43, 68), (54, 65),
                       (88, 79), (100, 78), (112, 76), (124, 75), (136, 73)] {
            fill(x, y, 1, 3, shadow)
        }
        for (x, y) in [(15, 63), (45, 59), (92, 68), (117, 64)] {
            fill(x, y, 3, 7, shadow)
            fill(x - 1, y, 5, 1, foam)
            fill(x - 2, y + 7, 8, 1, rock)
        }
        rockTexture([(5, 68, 3), (15, 68, 5), (28, 65, 4), (37, 64, 3), (55, 60, 3),
                     (86, 75, 4), (99, 73, 4), (108, 72, 4), (129, 70, 5), (134, 73, 3)])

        surf(against: [(20, 79, 10), (40, 74, 12), (66, 66, 7), (78, 82, 6), (97, 85, 10), (125, 83, 12)])
        // The water below the piers carries into the bottom of the square scene.
        gradient(CGRect(x: 0, y: 100, width: 140, height: 40), from: sea,
                 to: dark ? 0x1C2C39 : 0x93ABA4)
        waterTexture(width: 140, top: 100, bottom: 140, count: 36)
    }

    func sidebar() {
        gradient(CGRect(x: 0, y: 0, width: 144, height: 34), from: sky,
                 to: dark ? 0x303F4C : 0xF5E9CD)
        if dark {
            moon(73, 3, size: 0.48)
            stars([(62, 5), (81, 4), (90, 7), (101, 10), (107, 5), (118, 9), (127, 4), (136, 7)])
            beam(x: 120, y: 13, reach: 60)
        } else {
            sun(75, 6, radius: 3)
        }
        polygon(horizon, [(0, 18), (22, 19), (45, 21), (73, 22), (101, 21),
                          (125, 18), (144, 17), (144, 23), (0, 23)])
        gradient(CGRect(x: 0, y: 21, width: 144, height: 13), from: waves, to: sea)
        waterTexture(width: 144, top: 21, bottom: 34, count: 28)
        reflection(x: 75, y: 22, rows: 11, width: 24)
        ripples([(11, 29, 13), (31, 32, 19), (52, 25, 24), (79, 27, 26), (59, 31, 37), (105, 33, 37)])
        polygon(rock, [(84, 34), (93, 32), (101, 30), (111, 29), (127, 28),
                       (136, 26), (144, 22), (144, 29), (136, 30), (126, 32), (111, 33)])
        polygon(stone, [(84, 34), (99, 31), (111, 29), (127, 28), (138, 25),
                        (144, 22), (144, 25), (135, 28), (125, 30), (110, 31), (97, 33)])
        paperBoat(x: 92, waterline: 26, scale: 0.43)
        lighthouse(at: RetroCoastArtwork.sidebarLantern, scale: 0.43)
    }

    private func paperBoat(x: Int, waterline: Int, scale: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: CGFloat(x), y: CGFloat(waterline))
        context.scaleBy(x: scale, y: scale)
        fill(-8, 0, 15, 1, shadow)
        fill(-12, 2, 8, 1, foam)
        fill(-2, 3, 5, 1, plaster)
        fill(5, 2, 5, 1, foam)
        polygon(ivory, [(-6, -2), (-1, -10), (6, -2)])
        polygon(brass, [(-1, -10), (6, -2), (0, -2)])
        polygon(plaster, [(-12, -6), (0, -3), (12, -6), (6, 0), (-6, 0)])
        polygon(ivory, [(-12, -6), (6, 0), (-6, 0)])
    }

    private func lighthouse(at lamp: CGPoint, scale: CGFloat) {
        context.saveGState()
        context.translateBy(x: lamp.x, y: lamp.y)
        context.scaleBy(x: scale, y: scale)
        // The same tower and outbuilding appear in each scene.
        if dark { glow(at: .zero, radius: 11, colour: brass, opacity: 0.53) }
        fill(6, 31, 22, 6, plaster)
        fill(8, 31, 20, 2, ivory)
        fill(7, 36, 21, 1, stone)
        polygon(shadow, [(6, 31), (8, 27), (23, 27), (28, 31)])
        polygon(rock, [(8, 29), (9, 27), (23, 27), (24, 28), (12, 28)])
        fill(13, 33, 2, 4, shadow)
        fill(20, 33, 2, 2, shadow)
        polygon(plaster, [(-5, 5), (5, 5), (9, 37), (-9, 37)])
        polygon(ivory, [(-5, 5), (0, 5), (-2, 37), (-9, 37)])
        polygon(stone, [(4, 5), (5, 5), (9, 37), (5, 37)])
        polygon(plaster, [(-5, 6), (1, 6), (1, 8), (-5, 8)])
        polygon(stone, [(-5, 7), (-4, 9), (-7, 26), (-9, 36), (-9, 37), (-7, 37)])
        rockTexture([(-5, 15, 2), (-4, 24, 2), (-7, 31, 3), (2, 34, 2)])
        fill(-2, 36, 10, 1, stone)
        fill(-8, 36, 6, 1, plaster)
        fill(-1, 13, 2, 4, shadow)
        fill(-1, 23, 2, 4, shadow)
        fill(-1, 17, 3, 1, stone)
        fill(-1, 27, 3, 1, stone)
        fill(-1, 31, 2, 1, shadow)
        fill(-2, 32, 4, 5, shadow)
        fill(-8, 4, 16, 2, shadow)
        fill(-8, 4, 16, 1, stone)
        fill(-6, -4, 13, 8, shadow)
        for pane in [-5, -2, 1, 4] {
            fill(pane, -3, 2, 7, dark ? brass : waves)
            fill(pane, -1, 2, 3, dark ? 0xFFF0BC : foam)
        }
        if scale < 0.5 {
            fill(0, -3, 1, 7, shadow)
        }
        polygon(shadow, [(-9, -4), (-6, -6), (-1, -11), (1, -11), (6, -6), (9, -4)])
        polygon(rock, [(-8, -5), (-2, -10), (0, -11), (-2, -5)])
        polygon(stone, [(-7, -5), (-4, -8), (-1, -10), (-3, -6)])
        fill(-9, -4, 18, 1, stone)
        fill(0, -12, 1, 2, shadow)
        context.restoreGState()
    }

    private func sun(_ x: Int, _ y: Int, radius: Int) {
        context.setFillColor(pixelColour(brass))
        context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
    }

    private func moon(_ x: Int, _ y: Int, size: CGFloat) {
        context.saveGState()
        context.translateBy(x: CGFloat(x) + 4 * size, y: CGFloat(y) + 6 * size)
        context.scaleBy(x: size, y: size)
        let crescent = CGMutablePath()
        let upperTip = CGPoint(x: 0.5, y: -7)
        crescent.move(to: upperTip)
        crescent.addCurve(to: CGPoint(x: -7, y: 0), control1: CGPoint(x: -4, y: -6.5),
                          control2: CGPoint(x: -7, y: -3.4))
        crescent.addCurve(to: CGPoint(x: 0, y: 7), control1: CGPoint(x: -7, y: 4.1),
                          control2: CGPoint(x: -3.7, y: 7))
        crescent.addQuadCurve(to: CGPoint(x: 6.7, y: 2.8), control: CGPoint(x: 4.8, y: 7))
        crescent.addCurve(to: upperTip, control1: CGPoint(x: 0, y: 5.2), control2: CGPoint(x: -4.5, y: -1.5))
        crescent.closeSubpath()
        context.setFillColor(pixelColour(0xC4D5D4))
        context.addPath(crescent)
        context.fillPath()
        context.restoreGState()
    }

    private func stars(_ points: [(Int, Int)]) {
        for (x, y) in points {
            patch(CGRect(x: CGFloat(x), y: CGFloat(y), width: 0.5, height: 0.5), 0x93ADB2)
        }
        guard let (x, y) = points.last else { return }
        fill(x, y - 1, 1, 3, 0x93ADB2)
        fill(x - 1, y, 3, 1, 0x93ADB2)
        fill(x, y, 1, 1, ivory)
    }

    private func ripples(_ lines: [(Int, Int, Int)]) {
        for (x, y, width) in lines {
            fill(x, y, width, 1, waves)
            patch(CGRect(x: CGFloat(x + width / 4), y: CGFloat(y), width: CGFloat(width / 2), height: 0.5), foam)
        }
    }

    private func beam(x: Int, y: Int, reach: Int) {
        guard let light = RetroCoastArtwork.light else { return }
        context.draw(light, in: CGRect(x: x - reach, y: y - 8, width: reach, height: 16))
    }

    private func wisps(_ lengths: [(Int, Int, Int)]) {
        for (x, y, length) in lengths {
            let tint: UInt32 = dark ? 0x68828A : 0xFAF2DF
            let dashes: [(start: Int, row: CGFloat, width: Int, opacity: CGFloat)] = [
                (0, 0.5, 4, 0.12), (1, 0, 6, 0.25), (2, -0.5, 4, 0.19), (3, 1, 6, 0.15), (7, 0, 3, 0.13)
            ]
            for dash in dashes {
                patch(CGRect(x: CGFloat(x + length * dash.start / 10), y: CGFloat(y) + dash.row,
                             width: CGFloat(length * dash.width / 10), height: 0.5), tint, opacity: dash.opacity)
            }
        }
    }

    private func shoreGrass(_ tufts: [(Int, Int)]) {
        let foliage: UInt32 = dark ? 0x405C57 : 0x717D64
        let tips: UInt32 = dark ? 0x6C8174 : 0x9B9F76
        for (x, y) in tufts {
            polygon(foliage, [(x - 3, y), (x - 2, y - 1), (x - 2, y - 2), (x, y - 1),
                              (x + 1, y - 3), (x + 1, y - 1), (x + 3, y - 1), (x + 2, y)])
            patch(CGRect(x: CGFloat(x) + 0.5, y: CGFloat(y) - 2.5, width: 0.5, height: 1.5), tips)
        }
    }

    private func rockTexture(_ clusters: [(Int, Int, Int)]) {
        for (x, y, length) in clusters {
            patch(CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(length), height: 0.5), foam, opacity: 0.66)
            patch(CGRect(x: CGFloat(x - 1), y: CGFloat(y) + 0.5, width: CGFloat(length - 1), height: 1), shadow, opacity: 0.45)
        }
    }

    private func waterTexture(width: Int, top: Int, bottom: Int, count: Int) {
        var seed: UInt32 = 231
        func next() -> Int {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            return Int(seed >> 16)
        }
        for index in 0..<count {
            let x = next() % width, row = next() % (bottom - top)
            let length = 2 + next() % (4 + row / 2)
            let colour = index.isMultiple(of: 5) ? foam : (index.isMultiple(of: 2) ? shadow : waves)
            patch(CGRect(x: CGFloat(x), y: CGFloat(top + row), width: CGFloat(length), height: 0.5),
                  colour, opacity: 0.68)
        }
    }

    private func surf(against breaks: [(Int, Int, Int)]) {
        for (x, y, length) in breaks {
            patch(CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(length), height: 0.5), foam, opacity: 0.50)
            patch(CGRect(x: CGFloat(x + 3), y: CGFloat(y + 1), width: CGFloat(length) / 2, height: 0.5), foam, opacity: 0.24)
        }
    }

    private func reflection(x: Int, y: Int, rows: Int, width: Int) {
        for row in 0..<rows {
            let span = 5 + width * row / rows
            let left = x - span / 2 + (row * 13) % 17 - 8
            let colour = row.isMultiple(of: 4) ? ivory : brass
            patch(CGRect(x: CGFloat(left), y: CGFloat(y + row), width: CGFloat(span / 2), height: 0.5),
                  colour, opacity: 0.42 - Double(row) / Double(rows) * 0.22)
            patch(CGRect(x: CGFloat(left + span * 2 / 3), y: CGFloat(y + row),
                         width: CGFloat(max(2, span / 5)), height: 0.5), brass, opacity: 0.23)
        }
    }

    private func patch(_ rect: CGRect, _ colour: UInt32, opacity: CGFloat = 1) {
        context.setFillColor(pixelColour(colour).copy(alpha: opacity) ?? pixelColour(colour))
        context.fill(rect)
    }

    private func gradient(_ rect: CGRect, from: UInt32, to: UInt32) {
        guard let gradient = CGGradient(colorsSpace: nil, colors: [pixelColour(from), pixelColour(to)] as CFArray,
                                        locations: [0, 1]) else { return }
        context.saveGState()
        context.clip(to: rect)
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY),
                                   end: CGPoint(x: 0, y: rect.maxY), options: [])
        context.restoreGState()
    }

    private func glow(at point: CGPoint, radius: CGFloat, colour: UInt32, opacity: CGFloat) {
        let light = pixelColour(colour)
        guard let start = light.copy(alpha: opacity), let end = light.copy(alpha: 0),
              let gradient = CGGradient(colorsSpace: nil, colors: [start, end] as CFArray,
                                        locations: [0, 1]) else { return }
        context.drawRadialGradient(gradient, startCenter: point, startRadius: 0,
                                   endCenter: point, endRadius: radius, options: [])
    }

    private func fill(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ colour: UInt32) {
        context.setFillColor(pixelColour(colour))
        context.fill(CGRect(x: x, y: y, width: width, height: height))
    }

    private func polygon(_ colour: UInt32, _ points: [(Int, Int)]) {
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        path.closeSubpath()
        context.setFillColor(pixelColour(colour))
        context.addPath(path)
        context.fillPath()
    }

    private func pixelColour(_ rgb: UInt32) -> CGColor {
        CGColor(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
                blue: Double(rgb & 255) / 255, alpha: 1)
    }
}

struct RetroCoastPicture: View {
    let frame: RetroCoastArtwork.Frame
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let artwork = RetroCoastArtwork.image(frame, dark: scheme == .dark) {
            Image(decorative: artwork, scale: 1)
                .resizable().interpolation(.none).accessibilityHidden(true)
        }
    }
}

/// A pre-rendered pool of lantern light turns over the stationary artwork.
struct RetroCoastBeam: View {
    var body: some View {
        if let light = RetroCoastArtwork.light {
            DecorativeTimeline { date in
                Image(decorative: light, scale: 1)
                    .resizable().interpolation(.medium)
                    .rotationEffect(.degrees(3 * sin(date.timeIntervalSinceReferenceDate * .pi / 4.8)),
                                    anchor: .trailing)
            }
            .accessibilityHidden(true)
        }
    }
}
