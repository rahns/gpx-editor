import CoreText
import UIKit

/// Draws pins, labels and numbers with the system's own text and shapes.
enum OverlayPainter {
    private final class Fonts: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [String: UIFont] = [:]

        func get(_ key: String, _ make: () -> UIFont) -> UIFont {
            lock.lock()
            defer { lock.unlock() }
            if let f = made[key] { return f }
            if made.count > 400 { made = [:] }
            let f = make()
            made[key] = f
            return f
        }
    }

    private static let fonts = Fonts()

    private final class Widths: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [String: Double] = [:]

        func get(_ key: String, _ make: () -> Double) -> Double {
            lock.lock()
            let known = made[key]
            lock.unlock()
            if let known { return known }
            let w = make()
            lock.lock()
            defer { lock.unlock() }
            if made.count > 4000 { made = [:] }
            made[key] = w
            return w
        }
    }

    private static let widths = Widths()

    static func font(_ style: VideoSettings.Font, _ size: Double, _ weight: OverlayItem.Weight) -> UIFont {
        // Whole and half sizes are enough, and keep the number of fonts down while things grow and shrink.
        let size = CGFloat(max((size * 2).rounded() / 2, 1))
        return fonts.get("\(style.rawValue) \(size) \(weight)") {
            let heavy: UIFont.Weight = weight == .heavy ? .heavy : weight == .semibold ? .semibold : .regular
            var font: UIFont
            switch style {
            case .wide: font = .systemFont(ofSize: size, weight: heavy, width: .expanded)
            case .poster: font = .systemFont(ofSize: size, weight: weight == .heavy ? .black : heavy, width: .compressed)
            case .modern, .rounded, .elegant, .typewriter: font = .systemFont(ofSize: size, weight: heavy)
            }
            var shape = font.fontDescriptor
            switch style {
            case .rounded: shape = shape.withDesign(.rounded) ?? shape
            case .elegant: shape = shape.withDesign(.serif) ?? shape
            case .typewriter: shape = shape.withDesign(.monospaced) ?? shape
            case .modern, .wide, .poster: break
            }
            // Digits of equal width, so running numbers don't jitter.
            let digits: [UIFontDescriptor.FeatureKey: Int] = [.type: kNumberSpacingType, .selector: kMonospacedNumbersSelector]
            shape = shape.addingAttributes([.featureSettings: [digits]])
            font = UIFont(descriptor: shape, size: size)
            return font
        }
    }

    static func measure(_ style: VideoSettings.Font) -> @Sendable (String, Double, OverlayItem.Weight) -> Double {
        { string, size, weight in
            // Asked for every label of every frame, at sizes that are never quite the same twice.
            let round = OverlayMesh.roundSize(size)
            return widths.get("\(style.rawValue) \(round) \(weight) \(string)") {
                Double((string as NSString).size(withAttributes: [.font: font(style, round, weight)]).width)
            } * size / round
        }
    }

    static func color(_ ink: OverlayItem.Ink) -> UIColor {
        UIColor(red: CGFloat(ink.color.red), green: CGFloat(ink.color.green), blue: CGFloat(ink.color.blue), alpha: CGFloat(clamp(ink.alpha, 0, 1)))
    }

    static func paint(_ items: [OverlayItem], font style: VideoSettings.Font, in context: CGContext, width: CGFloat, height: CGFloat) {
        // UIKit counts from the top left.
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        for item in items {
            switch item {
            case .path(let points, let closed, let fill, let stroke, let line):
                guard let first = points.first else { continue }
                let path = CGMutablePath()
                path.move(to: CGPoint(x: first.x, y: first.y))
                for p in points.dropFirst() { path.addLine(to: CGPoint(x: p.x, y: p.y)) }
                if closed { path.closeSubpath() }
                shape(path, fill, stroke, line, context)
            case .circle(let x, let y, let r, let fill, let stroke, let line):
                guard r > 0 else { continue }
                shape(CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil), fill, stroke, line, context)
            case .box(let x, let y, let w, let h, let corner, let fill):
                guard w > 0, h > 0 else { continue }
                context.setFillColor(color(fill).cgColor)
                UIBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: CGFloat(max(corner, 0))).fill()
            case .shade(let from, let to, let ink):
                let clear = color(ink.faded(0)).cgColor, full = color(ink).cgColor
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let gradient = CGGradient(colorsSpace: space, colors: [clear, full] as CFArray, locations: [0, 1]) else { continue }
                context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [.drawsAfterEndLocation])
            case .text(let t):
                text(t, style, context)
            case .logo(let x, let y, let height, let ink, let shadow):
                logo(x, y, height, ink, shadow, context)
            }
        }
    }

    private static func logo(_ x: Double, _ y: Double, _ height: Double, _ ink: OverlayItem.Ink, _ shadow: Bool, _ context: CGContext) {
        guard let image = MapsLogo.image else {
            // Until there's been a map to take it from: the same thing in Apple's own typeface, which has the apple.
            text(.init(string: "\u{F8FF} Maps", x: x, y: y, size: height * 0.86, weight: .semibold, ink: ink, align: .left, shadow: shadow), .modern, context)
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        if shadow { context.setShadow(offset: CGSize(width: 0, height: -height * 0.03), blur: CGFloat(height * 0.16), color: UIColor.black.withAlphaComponent(0.5).cgColor) }
        let size = CGSize(width: height * Double(image.size.width / image.size.height), height: height)
        image.withTintColor(color(ink)).draw(in: CGRect(origin: CGPoint(x: x, y: y - height / 2), size: size))
    }

    private static func shape(_ path: CGPath, _ fill: OverlayItem.Ink?, _ stroke: OverlayItem.Ink?, _ line: Double, _ context: CGContext) {
        if let fill {
            context.addPath(path)
            context.setFillColor(color(fill).cgColor)
            context.fillPath()
        }
        if let stroke, line > 0 {
            context.addPath(path)
            context.setStrokeColor(color(stroke).cgColor)
            context.setLineWidth(CGFloat(line))
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.strokePath()
        }
    }

    private static func text(_ t: OverlayItem.Text, _ style: VideoSettings.Font, _ context: CGContext) {
        let font = font(style, t.size, t.weight)
        let string = NSAttributedString(string: t.string, attributes: [.font: font, .foregroundColor: color(t.ink)])
        let size = string.size()
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: CGFloat(t.x), y: CGFloat(t.y))
        if t.turn != 0 { context.rotate(by: CGFloat(t.turn)) }
        if t.mirrored { context.scaleBy(x: -1, y: 1) }
        if t.shadow {
            context.setShadow(offset: CGSize(width: 0, height: -t.size * 0.03), blur: CGFloat(t.size * 0.16),
                              color: UIColor.black.withAlphaComponent(CGFloat(0.55 * clamp(t.ink.alpha, 0, 1))).cgColor)
        }
        let x: CGFloat = switch t.align {
        case .left: 0
        case .centre: -size.width / 2
        case .right: -size.width
        }
        string.draw(at: CGPoint(x: x, y: -size.height / 2))
    }
}
