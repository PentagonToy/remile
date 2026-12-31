// Render the three coastal styles offline. Run from the project root.
// cat Sources/Remile/Home/CoastalSky.swift tools/render_coast.swift | swift - others/brand/scenes
import AppKit

private enum Style: String, CaseIterable { case print, cobalt, retro }

private struct Press {
    let style: Style
    let c: CGContext
    let night: Bool
    var seed: UInt64 = 1979
    mutating func random() -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat(seed >> 40) / 16777216
    }
    var pop: Bool { style == .cobalt }
    var pixel: Bool { style == .retro }
    var ink: Int { pop ? 0x191A42 : pixel ? 0x162938 : night ? 0x1B191E : 0x2E2928 }
    var paper: Int { pop ? 0xFFF4D1 : pixel ? 0xF5E7C7 : night ? 0xF4E2C7 : 0xFFF3DD }
    var ochre: Int { pop ? 0xFFC957 : pixel ? 0xDAAB67 : night ? 0xD09579 : 0xD3A283 }
    var stripe: Int { style == .print ? (night ? 0xDA6953 : 0xB94635) : ochre }
    var sky: Int {
        if pop { return night ? 0x303F99 : 0x88CEE8 }
        if pixel { return night ? 0x16283A : 0xB6CFCC }
        return night ? 0x51434B : 0xBAA79A
    }
    var mist: Int {
        if pop { return night ? 0x866CA8 : 0xB0A4D9 }
        if pixel { return night ? 0x445C6D : 0x92ACB1 }
        return night ? 0x846667 : 0xDBC3AB
    }
    var sea: Int {
        if pop { return night ? 0x1C4F88 : 0x4FA8BE }
        if pixel { return night ? 0x294456 : 0x638991 }
        return night ? 0x625861 : 0xA6A09A
    }
    var surf: Int { pop ? 0x8AE0DB : pixel ? 0x93B2B4 : paper }
    var roof: Int { pop ? 0xF2778E : pixel ? 0x99624C : stripe }
    func wash(_ top: Int, _ bottom: Int, from: CGFloat, to: CGFloat) {
        let stops = [colour(top), colour(bottom)] as CFArray
        let paint = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops, locations: nil)!
        c.drawLinearGradient(paint, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
    }
    func colour(_ rgb: Int, _ opacity: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: opacity)
    }
    func shape(_ fill: Int, _ points: [CGFloat], _ outline: CGFloat = 0, alpha: CGFloat = 1) {
        c.beginPath()
        c.move(to: CGPoint(x: points[0], y: points[1]))
        for i in stride(from: 2, to: points.count, by: 2) {
            c.addLine(to: CGPoint(x: points[i], y: points[i+1]))
        }
        c.closePath()
        c.setFillColor(colour(fill, alpha))
        c.setStrokeColor(colour(ink))
        c.setLineWidth(outline)
        c.drawPath(using: outline > 0 ? .fillStroke : .fill)
    }
    func rect(_ fill: Int, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        c.setFillColor(colour(fill))
        c.fill(CGRect(x: x, y: y, width: w, height: h))
    }
    func disc(_ fill: Int, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
        c.setFillColor(colour(fill))
        c.fillEllipse(in: CGRect(x: x-radius, y: y-radius, width: radius*2, height: radius*2))
    }
    func star(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.scaleBy(x: r, y: r)
        shape(paper, [0,-1, 0.15,-0.16, 0.8,0, 0.14,0.12, 0,1, -0.15,0.15, -0.8,0, -0.13,-0.14])
        c.restoreGState()
    }
    // A few uneven cuts on either side of the light catch the grain of the water.
    mutating func ripple(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ colour: Int) {
        if pixel {
            rect(colour, floor(x-w), floor(y), max(2, w * 1.55), max(2, h * 0.62))
            return
        }
        let middle = y + (random()-0.5)*h
        shape(colour, [x-w,y, x-w*0.56,y-h*0.24, x-w*0.28,middle-h*0.52, x+w*0.42,y-h*0.26,
                       x+w,y+h*0.25, x+w*0.36,y+h*0.41, x+w*0.17,middle+h*0.66, x-w*0.48,y+h*0.25])
    }
    mutating func water(reflection: CGFloat) {
        rect(sea, -700, 215, 1320, 270)
        if pop || pixel {
            wash(pop ? (night ? 0x407AB5 : 0x8FD5D2) : (night ? 0x4A6879 : 0xA1BCB6), sea, from: 215, to: 309)
        }
        for i in 0..<(pop ? 470 : 900) {
            let distance = random()
            let y = 216 + distance*200
            let x = random()*880-265
            let bright = abs(x - reflection - sin(y*0.18)*10) < 18+random()*distance*150
            let shade = pop ? (i % 3 == 0 ? surf : 0x344C87) : (i % 3 == 1 ? mist : ink)
            let tint = bright ? (i % 3 == 0 ? ochre : paper) : shade
            ripple(x, y, (3+random()*20)*(0.4+distance), 0.8 + distance*random()*6, tint)
        }
        for i in 0..<43 {
            let d = random()
            ripple(reflection+(random()-0.5)*(23+d*100),218+d*76,3+random()*14,1+random()*2,i%5 == 0 ? ochre : paper)
        }
        for i in 0..<33 {
            ripple(395+(random()-0.5)*159, 266+random()*70, 5+random()*43, 2+random()*6, i%6 == 1 ? mist : ink)
        }
    }
    func boat(x: CGFloat, y: CGFloat, scale: CGFloat) {
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.scaleBy(x: scale, y: scale)
        if pixel {
            rect(ink,-31,2,67,2)
            shape(ink,[-36,-22,-13,-17,0,-34,14,-17,36,-22,21,0,-21,0])
            shape(paper,[-31,-19,0,-10,-20,-2])
            shape(ochre,[31,-19,2,-10,20,-2])
            shape(paper,[-12,-15,-1,-30,-1,-12])
            shape(mist,[1,-30,12,-15,1,-12])
            shape(paper,[0,-9,16,-2,-16,-2])
            c.restoreGState()
            return
        }
        shape(ink, [-43,3,-15,1, 3,2, 19,1, 37,4, 17,5, 9,7,-24,5])
        shape(paper, [-17,-12, 0,-34, 18,-12], 2.2)
        shape(mist, [0,-33,0,-10, 16,-12], 1.7)
        shape(paper, [-33,-22, 0,-10, 33,-22, 20,-1,-20,0], 2.2)
        shape(pop ? 0xFF8C96 : stripe, [-20,0, 0,-10, 20,-1], 1.8)
        shape(ink, [-21,0, 0,-12, 3,-11, -18,0])
        shape(ink, [20,0, 0,-9, -4,-12, 22,-2])
        shape(paper, [-27,8,-11,7, 6,9,-12,10])
        c.restoreGState()
    }
    func tower() {
        // Lantern room, keeper's cottage, gallery and the tapering masonry courses.
        shape(paper,[400,181,450,184,461,190,461,215,397,215],2.6)
        shape(ink,[398,171,444,171,465,191,401,191])
        shape(roof,[408,174,443,174,457,186,413,186])
        for i in 0..<4 {
            let y = CGFloat(176+i*3)
            shape(ink,[413,y,444+CGFloat(i)*3,y,447+CGFloat(i)*3,y+1.6,412,y+1])
        }
        rect(ink,422,198,8,17)
        rect(ink,442,197,6,9)
        let wall = CGMutablePath()
        wall.move(to: CGPoint(x:376,y:108))
        wall.addLine(to: CGPoint(x:402,y:108))
        wall.addLine(to: CGPoint(x:414,y:216))
        wall.addQuadCurve(to: CGPoint(x:364,y:216),control: CGPoint(x:389,y:210))
        wall.closeSubpath()
        c.saveGState()
        c.addPath(wall)
        c.clip()
        rect(paper,363,108,52,111)
        // The observer is below the lantern. The courses flatten towards the waterline.
        for (y,rise) in [(CGFloat(130), CGFloat(12)), (CGFloat(164), CGFloat(7))] {
            let band = CGMutablePath()
            band.move(to: CGPoint(x:366,y:y+6))
            band.addQuadCurve(to: CGPoint(x:412,y:y+6), control: CGPoint(x:389,y:y-rise+1))
            band.addLine(to: CGPoint(x:412,y:y+28))
            band.addQuadCurve(to: CGPoint(x:366,y:y+28), control: CGPoint(x:389,y:y+26-rise))
            band.closeSubpath()
            c.addPath(band)
            c.setFillColor(colour(stripe))
            c.fillPath()
        }
        shape(ink,[391,109,410,109,416,220,399,219,397,184,396,158],alpha:0.21)
        shape(ink,[398,110,408,112,416,218,407,219],alpha:0.22)
        shape(paper,[376,118,378,118,369,217,364,217],alpha:0.34)
        shape(ink,[376,112,402,112,403,119,389,116,381,117,375,122])
        c.restoreGState()
        c.addPath(wall)
        c.setStrokeColor(colour(ink))
        c.setLineWidth(3.2)
        c.strokePath()
        for y: CGFloat in [134,168,201] {
            disc(ink,389,y, y == 201 ? 5 : 3.2)
            rect(ink, y == 201 ? 384 : 385.8,y, y == 201 ? 10 : 6.4, y == 201 ? 14 : 9)
        }
        shape(ink,[366,107,382,104,397,104,411,107,408,113,400,117,388,118,376,117,369,113])
        shape(paper,[375,79,401,79,402,105,388,107,374,105],2.8)
        if night { rect(0xFFE7A0,376,82,24,21) }
        rect(ochre,386,81,6,23)
        for x: CGFloat in [380,391,397] { rect(ink,x,80,2,pixel ? 16 : 25) }
        shape(ink,[366,98,378,95,397,95,411,98,411,101,397,98,378,98,366,101])
        let rails: [CGFloat] = pixel ? [366,377,389,400,409] : [366,371,377,382,388,394,400,405,409]
        for x in rails { rect(ink,x,97,1.9,12) }
        shape(ink,[369,81,377,73,385,68,389,64,395,70,401,73,407,81])
        shape(roof, [374,79,389,68,403,79])
        shape(mist,[374,79,382,73,387,71,381,78])
        rect(ink,388,50,1.6,22)
        disc(ink,389,63,3.8)
    }
    mutating func landscape(_ scene: CoastScene) {
        let small = scene == .sidebar
        let harbour = scene == .harbour
        let bounds = scene.bounds
        c.translateBy(x: -bounds.minX, y: -bounds.minY)
        rect(sky, bounds.minX, bounds.minY, bounds.width, bounds.height)
        if pop || pixel {
            let distant = pop ? (night ? 0xB86998 : 0xFFE0AF) : (night ? 0x526B76 : 0xFFF0CB)
            wash(sky, distant, from: bounds.minY, to: 215)
        } else if small && !night {
            let fade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [colour(0xE0D3BF), colour(sky)] as CFArray, locations: nil)!
            c.drawLinearGradient(fade, start: CGPoint(x: -370, y: 0), end: CGPoint(x: 30, y: 0),
                                 options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        for _ in 0..<(pop ? 9 : 26) {
            let x = random()*855-250
            ripple(x,100+random()*83, 9+random()*42,0.8+random()*1.7,mist)
        }
        shape(mist,[-701,144,-640,141,-524,153,-463,157,-386,138,-348,141,-270,134,-232,153,-200,156,-156,169,-109,169,-50,131,18,145,35,145,66,156,93,167,119,163,148,174,191,183,233,189,268,187,309,172,349,155,375,157,411,149,451,147,497,123,559,118,630,119,630,218,-701,222])
        let ridge = pop ? (night ? 0x3A397C : 0x526AB3) : pixel ? (night ? 0x23384A : 0x516E7A) : ink
        shape(ridge,[-701,166,-603,175,-548,177,-425,193,-358,192,-315,181,-258,173,-236,180,-190,178,-150,165,-130,162,-71,164,-51,166,19,177,49,179,77,190,109,195,131,194,163,207,192,215,213,218,263,218,304,205,329,202,350,194,415,178,457,176,485,164,560,156,622,136,622,222,-701,219])
        let moon: CGFloat = small ? -15 : harbour ? 167 : 130
        water(reflection: moon)
        if night {
            let crescent = CGMutablePath()
            crescent.move(to: CGPoint(x: moon+4, y: 38))
            crescent.addCurve(to: CGPoint(x: moon+23, y: 75),
                              control1: CGPoint(x: moon-40, y: 43), control2: CGPoint(x: moon-25, y: 107))
            crescent.addCurve(to: CGPoint(x: moon+4, y: 38),
                              control1: CGPoint(x: moon+2, y: 82), control2: CGPoint(x: moon-9, y: 53))
            c.addPath(crescent)
            c.setFillColor(colour(paper))
            c.fillPath()
        } else if style == .print {
            disc(stripe, moon, 64, 23)
        } else {
            disc(pop ? ink : ochre, moon, 64, 23)
            disc(pop ? 0xFFDD65 : 0xF9D488, moon, 64, 21)
        }
        let map: CoastalSky = small ? .sidebar : harbour ? .harbour : .home
        for (index, point) in map.stars.enumerated() where night {
            let u = (CGFloat(point.0) + 0.5) / CGFloat(map.width)
            let v = (CGFloat(point.1) + 0.5) / CGFloat(map.height)
            let x = bounds.minX + u * bounds.width
            let y = bounds.minY + v * bounds.height
            let rank = map.stars.count - index
            let size: CGFloat = small ? 2.2 : 1
            if pixel && rank <= 3 {
                let r: CGFloat = rank == 1 ? 7 : 4
                rect(paper,x-r,y-1,2*r,2)
                rect(paper,x-1,y-r,2,2*r)
            } else if rank <= 3 {
                star(x, y, (rank == 1 ? 8 : 5) * size)
            } else {
                disc(paper, x, y, (index.isMultiple(of: 3) ? 1.45 : 1.0) * size)
            }
        }
        tower()
        shape(pop ? 0x303568 : ink,[257,260,271,242,300,237,318,219,339,214,353,210,397,213,428,218,466,212,493,200,556,192,622,166,622,273,555,284,474,281,443,274,424,276,394,268,375,271,351,265,321,266,299,261,274,264])
        if pop {
            shape(roof, [262,256,301,233,336,214,381,211,422,219,461,209,490,196,540,193,628,161,623,201,572,211,521,219,429,228,382,225,323,247])
        }
        shape(ochre,[260,257,274,242,300,235,320,218,360,211,395,216,371,223,352,235,333,233,302,249,280,245])
        shape(ink,[276,251,289,240,301,242,317,232,308,246,286,254])
        shape(paper,[261,256,274,242,298,237,316,220,339,215,323,222,308,238,296,241,277,244])
        shape(pop ? 0x9D6991 : ochre,[325,258,346,243,367,239,382,230,402,225,421,228,396,233,386,242,368,244,354,257])
        shape(mist,[344,266,366,259,384,252,401,255,381,258,364,265])
        shape(pop ? 0x865B89 : ochre,[397,271,415,251,432,249,457,228,472,222,511,220,537,216,521,223,490,227,462,241,440,251,427,254,417,268])
        shape(paper,[458,207,479,198,501,199,525,193,525,203,502,201,481,207])
        shape(ochre,[454,269,471,252,491,244,473,258,468,267])
        for _ in 0..<(pop ? 0 : 60) {
            let x = 278+random()*233, y = 246+random()*26
            ripple(x,y,random()*4,random()*1.4,mist)
        }
        if !harbour {
            shape(pop ? roof : ochre,[476,207,530,186,557,186,608,166,622,166,622,182,566,196,536,195])
            shape(pop ? 0x865B89 : ochre,[512,252,558,219,611,208,622,202,622,211,588,225,555,226])
            shape(mist,[573,262,594,246,622,234,622,246,599,247])
            for i in 0..<17 {
                ripple(270+random()*260, 269+random()*25, 5+random()*28, 1+random()*3, i%3 == 0 ? surf : ink)
            }
        }
        boat(x: harbour ? 188 : small ? 122 : 38, y: 267, scale: 1.12)
        if harbour { piers() }
        if small {
            for _ in 0..<92 {
                ripple(random()*426-700,224+random()*85,4+random()*20,random()*4,random()>0.6 ? surf : mist)
            }
        }
    }
}

private extension Press {
    mutating func piers() {
        let deck = pop ? 0x74619F : pixel ? 0x687D85 : ink
        let paint = pop ? roof : pixel ? 0xB0BEC1 : ochre
        let shade = pop ? 0x333361 : ink
        shape(shade, [53,278,234,319,233,339,137,374,53,383])
        shape(deck, [53,278,234,319,213,330,128,352,53,359], 2)
        shape(paint, [53,283,133,301,218,320,209,323,152,311,53,290])
        shape(shade, [488,266,316,303,314,324,417,351,488,353])
        shape(deck, [488,266,317,303,341,315,411,327,488,331], 2)
        shape(paint, [488,271,424,283,331,305,342,308,451,284,488,279])
        for (x,y) in [(87,293), (145,306), (199,319), (356,302), (406,290), (463,278)] {
            let x = CGFloat(x), y = CGFloat(y)
            rect(shade, x-5, y-28, 11, 30)
            rect(paint, x-4, y-26, 3, 26)
            rect(ink, x-7, y-29, 15, 5)
            rect(paper, x-6, y-29, 12, 2)
        }
        for i in 0..<18 {
            let x = random() * 145
            ripple(234-x, 342+x*0.28+random()*5, 6+random()*13, 1+random()*3, i%4 == 0 ? surf : shade)
            ripple(319+x, 328+x*0.2+random()*5, 5+random()*11, 1+random()*3, i%5 == 0 ? surf : shade)
        }
    }

    mutating func impress(width: Int, height: Int, scale: Int) {
        guard let pixels = c.data?.assumingMemoryBound(to: UInt8.self) else { fatalError("Missing bitmap") }
        // Offset the two screens. The marks grow in shadow and break up at the paper edge.
        let wave = (0..<23).map { sin(Double($0) * 2 * .pi / 23) }
        for y in 0..<height {
            let fibre = Int(random()*5)-2
            for x in 0..<width {
                let i = (y*width+x)*4
                let screen = wave[(3*x+2*y)%23] + wave[(3*y+23-2*x%23)%23]
                let tone = Int(pixels[i+1])
                let amplitude = (tone > 60 && tone < 215) ? (scale == 3 ? 24.0 : 14.0) : 6.0
                let print = Int((screen > 0.9 ? -1.6 : screen < -1.1 ? 0.84 : 0.25)*amplitude)
                let offset = fibre + print + Int(random()*23)-11
                let edge = min(x,y,width-1-x,height-1-y)
                let fleck = random()
                let wear = edge < scale*2 && CGFloat(edge) < CGFloat(scale)*(random()*1.8 + 0.35*wave[x%23])
                for channel in 0..<3 {
                    let light = channel == 2 ? 214 : 237
                    let pigment = Int(pixels[i+channel])
                    var value = pigment + offset
                    if wear || fleck < 0.008 { value = (pigment + light*2)/3 }
                    if fleck > 0.997 { value = pigment/2 }
                    pixels[i+channel] = UInt8(clamping: value)
                }
            }
        }
    }
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for style in Style.allCases {
    for scene in CoastScene.allCases {
        let scale: CGFloat = style == .retro ? (scene == .harbour ? 1 : 0.5) : scene == .sidebar ? 1 : 2
        let width = Int(scene.bounds.width * scale), height = Int(scene.bounds.height * scale)
        for night in [false,true] {
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.translateBy(x:0,y:CGFloat(height))
            context.scaleBy(x:scale,y:-scale)
            context.setLineJoin(.round)
            context.setAllowsAntialiasing(style != .retro)
            var press = Press(style: style, c:context,night:night)
            press.landscape(scene)
            if style == .print { press.impress(width:width,height:height,scale:scene == .home ? 3 : Int(scale)) }
            let bitmap = NSBitmapImageRep(cgImage:context.makeImage()!)
            let data = style == .retro ? bitmap.representation(using:.png,properties:[:])!
                : bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.91])!
            let name = "remile_\(style.rawValue)-\(scene.rawValue)_\(night ? "dark" : "light").\(style == .retro ? "png" : "jpg")"
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
    }
}
