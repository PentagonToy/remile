import AppKit
@testable import Remile

/// Measures the visible icon and text together against the rendered selection plate.
struct NavigationOptics: Encodable {
    static let horizontalTolerance = 2.5
    static let verticalTolerance = 2.0
    static let labelledClearance = 4.0
    static let iconClearance = 2.0

    struct Ink: Encodable {
        let bounds: CGRect
        let horizontalOffset: CGFloat
        let verticalOffset: CGFloat
        let clearance: CGFloat

        init(bounds: CGRect, plate: CGRect) {
            self.bounds = bounds
            horizontalOffset = bounds.midX - plate.midX
            verticalOffset = bounds.midY - plate.midY
            clearance = min(bounds.minX - plate.minX, plate.maxX - bounds.maxX,
                            bounds.minY - plate.minY, plate.maxY - bounds.maxY)
        }
    }

    let plate: CGRect
    let selected: Ink
    let idle: Ink
    let minimumClearance: CGFloat
    let issues: [String]

    private init(plate: CGRect, selectedInk: CGRect, idleInk: CGRect) {
        self.plate = plate
        let selected = Ink(bounds: selectedInk, plate: plate)
        let idle = Ink(bounds: idleInk, plate: plate)
        self.selected = selected
        self.idle = idle
        let clearance = plate.width < RemileControl.toolHit ? Self.iconClearance : Self.labelledClearance
        minimumClearance = clearance
        issues = [("selected", selected), ("idle", idle)].flatMap { state, ink -> [String] in
            var problems: [String] = []
            if abs(ink.horizontalOffset) > Self.horizontalTolerance || abs(ink.verticalOffset) > Self.verticalTolerance {
                problems.append(String(format: "%@ ink centre is off by (%.2f, %.2f) pt", state, ink.horizontalOffset, ink.verticalOffset))
            }
            if ink.clearance < clearance {
                problems.append(String(format: "%@ ink has %.2f pt clearance", state, ink.clearance))
            }
            return problems
        }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Pixel: Equatable {
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat

        func difference(from other: Self) -> CGFloat {
            max(abs(red - other.red), abs(green - other.green), abs(blue - other.blue))
        }
    }

    static func measure(selected: NSBitmapImageRep, idle: NSBitmapImageRep, width: CGFloat,
                        barHeight: CGFloat, inset: CGFloat) throws -> Self {
        guard selected.pixelsWide == idle.pixelsWide, selected.pixelsHigh == idle.pixelsHigh, width > 0 else {
            throw Failure(message: "Selected and idle captures have different dimensions.")
        }
        let scale = CGFloat(selected.pixelsWide) / width
        let scanY = Int((inset + 4) * scale)
        let rowCount = Int(barHeight * scale)
        guard rowCount <= selected.pixelsHigh, (0..<rowCount).contains(scanY) else {
            throw Failure(message: "Navigation bar is outside the capture.")
        }
        let background = colour(selected, x: 0, y: scanY)
        let minSpan = Int(20 * scale)
        var fillSpans: [(range: Range<Int>, fill: Pixel)] = []
        var start = 0
        var fill = background
        for x in 0...selected.pixelsWide {
            let next = x < selected.pixelsWide ? colour(selected, x: x, y: scanY) : background
            guard next != fill else { continue }
            if x - start >= minSpan && fill.difference(from: background) > 8.0 / 255 {
                fillSpans.append((start..<x, fill))
            }
            start = x
            fill = next
        }
        guard fillSpans.count == 1, let span = fillSpans.first else {
            throw Failure(message: "Expected one selection plate. Found \(fillSpans.count).")
        }

        // Scan through the unoccupied edge inside the plate to exclude its outline and shadow.
        let sampleX = span.range.lowerBound + Int(3 * scale)
        let plateRows = (0..<rowCount).filter { colour(selected, x: sampleX, y: $0) == span.fill }
        guard let top = plateRows.first, let bottom = plateRows.last, bottom > top else {
            throw Failure(message: "Could not locate the vertical edges of the selection plate.")
        }
        let plate = CGRect(x: CGFloat(span.range.lowerBound) / scale, y: CGFloat(top) / scale,
                           width: CGFloat(span.range.count) / scale, height: CGFloat(bottom - top + 1) / scale)
        let inner = CGRect(x: span.range.lowerBound, y: top, width: span.range.count, height: bottom - top + 1)
            .insetBy(dx: 1.5 * scale, dy: 3 * scale).integral
        let selectedInk = try ink(in: selected, crop: inner, fill: span.fill, threshold: 75.0 / 255, scale: scale)
        let idleInk = try ink(in: idle, crop: inner, fill: background, threshold: 45.0 / 255, scale: scale)
        return Self(plate: plate, selectedInk: selectedInk, idleInk: idleInk)
    }

    private static func colour(_ bitmap: NSBitmapImageRep, x: Int, y: Int) -> Pixel {
        guard let rgb = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
            return Pixel(red: 0, green: 0, blue: 0)
        }
        return Pixel(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
    }

    private static func ink(in bitmap: NSBitmapImageRep, crop: CGRect, fill: Pixel,
                            threshold: CGFloat, scale: CGFloat) throws -> CGRect {
        var minX = Int(crop.maxX), maxX = Int(crop.minX) - 1
        var minY = Int(crop.maxY), maxY = Int(crop.minY) - 1
        for y in Int(crop.minY)..<Int(crop.maxY) {
            for x in Int(crop.minX)..<Int(crop.maxX) where colour(bitmap, x: x, y: y).difference(from: fill) > threshold {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { throw Failure(message: "No visible icon or text inside the selection plate.") }
        return CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                      width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
    }
}
