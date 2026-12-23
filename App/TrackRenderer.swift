import MapKit

final class TrackOverlay: NSObject, MKOverlay {
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let boundingMapRect = MKMapRect.world
}

/// Draws every line and dot as one map layer. MapKit calls `draw` for each visible tile on background threads,
/// so it works from a snapshot behind a lock.
final class TrackRenderer: MKOverlayRenderer {
    private let lock = NSLock()
    private var geometry: [ListGeometry] = []
    private var selected: [Int: [Int]] = [:]

    private static let colors: [CGColor] = [
        CGColor(red: 0.11, green: 0.37, blue: 0.86, alpha: 1),
        CGColor(red: 0.72, green: 0.16, blue: 0.56, alpha: 1),
        CGColor(red: 0.00, green: 0.50, blue: 0.42, alpha: 1),
        CGColor(red: 0.50, green: 0.30, blue: 0.10, alpha: 1),
    ]
    private static let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
    private static let highlight = CGColor(red: 0.90, green: 0.25, blue: 0.10, alpha: 1)

    func show(_ geometry: [ListGeometry], selected: [Int: [Int]]) {
        lock.lock()
        self.geometry = geometry
        self.selected = selected
        lock.unlock()
        setNeedsDisplay()
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        lock.lock()
        let geometry = geometry, selected = selected
        lock.unlock()

        let unit = 1 / Double(zoomScale)  // map points per screen point
        let area = Box(minX: mapRect.minX, minY: mapRect.minY, maxX: mapRect.maxX, maxY: mapRect.maxY).outset(12 * unit)
        let zero = point(for: MKMapPoint(x: 0, y: 0))
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x + zero.x, y: y + zero.y) }
        func dot(_ path: CGMutablePath, _ x: Double, _ y: Double, _ r: Double) {
            let c = at(x, y)
            path.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for (l, g) in geometry.enumerated() {
            let color = Self.colors[l % Self.colors.count]
            let line = CGMutablePath()
            g.walkLine(in: area, spacing: unit, move: { line.move(to: at($0, $1)) }, line: { line.addLine(to: at($0, $1)) })
            for (stroke, width) in [(Self.white, 5.0), (color, 3.0)] where !line.isEmpty {
                ctx.addPath(line)
                ctx.setStrokeColor(stroke)
                ctx.setLineWidth(width * unit)
                ctx.strokePath()
            }
            let dots = CGMutablePath()
            g.walkPoints(in: area, spacing: 4 * unit, minStep: 9 * unit) { _, x, y in dot(dots, x, y, 4 * unit) }
            if !dots.isEmpty {
                ctx.addPath(dots)
                ctx.setFillColor(Self.white)
                ctx.setStrokeColor(color)
                ctx.setLineWidth(2.5 * unit)
                ctx.drawPath(using: .fillStroke)
            }
            if let chosen = selected[l] {
                let marks = CGMutablePath()
                var lastX = -Double.infinity, lastY = -Double.infinity
                for i in chosen where i < g.count {
                    let x = g.xs[i], y = g.ys[i]
                    guard area.contains(x, y), abs(x - lastX) > 2 * unit || abs(y - lastY) > 2 * unit else { continue }
                    dot(marks, x, y, 5 * unit)
                    lastX = x; lastY = y
                }
                if !marks.isEmpty {
                    ctx.addPath(marks)
                    ctx.setFillColor(Self.highlight)
                    ctx.setStrokeColor(Self.white)
                    ctx.setLineWidth(1.5 * unit)
                    ctx.drawPath(using: .fillStroke)
                }
            }
        }
    }
}
