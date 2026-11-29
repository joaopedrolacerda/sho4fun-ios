import AppKit
import CoreGraphics

struct PaletteColor {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let name: String

    var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    func cgColor(alpha: CGFloat = 1.0) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    var isVeryDark: Bool {
        r < 0.18 && g < 0.18 && b < 0.18
    }
}

enum ShotPalette {
    static let colors: [PaletteColor] = [
        PaletteColor(r: 1.00, g: 0.18, b: 0.33, name: "Vermelho"),
        PaletteColor(r: 1.00, g: 0.58, b: 0.00, name: "Laranja"),
        PaletteColor(r: 1.00, g: 0.84, b: 0.04, name: "Amarelo"),
        PaletteColor(r: 0.19, g: 0.82, b: 0.35, name: "Verde"),
        PaletteColor(r: 0.20, g: 0.84, b: 0.92, name: "Ciano"),
        PaletteColor(r: 0.04, g: 0.52, b: 1.00, name: "Azul"),
        PaletteColor(r: 0.64, g: 0.42, b: 1.00, name: "Roxo"),
        PaletteColor(r: 1.00, g: 0.41, b: 0.71, name: "Rosa"),
        PaletteColor(r: 1.00, g: 1.00, b: 1.00, name: "Branco"),
        PaletteColor(r: 0.11, g: 0.11, b: 0.13, name: "Preto"),
    ]

    static let strokePresets: [CGFloat] = [2.5, 4.5, 7.5, 12.0]
}

enum Tool: Equatable {
    case move
    case freehand
    case arrow
    case line
    case rect
    case highlighter
}

enum Annotation {
    case freehand(points: [CGPoint], color: PaletteColor, width: CGFloat)
    case highlighter(points: [CGPoint], color: PaletteColor, width: CGFloat)
    case arrow(start: CGPoint, end: CGPoint, color: PaletteColor, width: CGFloat)
    case line(start: CGPoint, end: CGPoint, color: PaletteColor, width: CGFloat)
    case rect(start: CGPoint, end: CGPoint, color: PaletteColor, width: CGFloat)
}

enum AnnotationRenderer {
    static func draw(_ annotation: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch annotation {
        case let .freehand(points, color, width):
            drawSmoothStroke(points: points, color: color, alpha: 1.0, width: width, in: ctx)

        case let .highlighter(points, color, width):
            let hw = max(width * 3.8, 16.0)
            drawSmoothStroke(points: points, color: color, alpha: 0.38, width: hw, in: ctx)

        case let .line(start, end, color, width):
            ctx.setStrokeColor(color.cgColor())
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()

        case let .rect(start, end, color, width):
            let rect = CGRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
            guard rect.width >= 1 || rect.height >= 1 else { return }
            let path = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)
            ctx.setStrokeColor(color.cgColor())
            ctx.setLineWidth(width)
            ctx.setLineJoin(.round)
            ctx.addPath(path)
            ctx.strokePath()

        case let .arrow(start, end, color, width):
            drawArrow(start: start, end: end, color: color, width: width, in: ctx)
        }
    }

    private static func drawSmoothStroke(
        points: [CGPoint],
        color: PaletteColor,
        alpha: CGFloat,
        width: CGFloat,
        in ctx: CGContext
    ) {
        guard let first = points.first else { return }

        if points.count == 1 {
            ctx.setFillColor(color.cgColor(alpha: alpha))
            let r = width * 0.5
            ctx.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: width, height: width))
            return
        }

        ctx.setStrokeColor(color.cgColor(alpha: alpha))
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let path = CGMutablePath()
        path.move(to: first)

        if points.count == 2 {
            path.addLine(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(
                    x: (points[i].x + points[i + 1].x) * 0.5,
                    y: (points[i].y + points[i + 1].y) * 0.5
                )
                path.addQuadCurve(to: mid, control: points[i])
            }
            if let last = points.last {
                path.addLine(to: last)
            }
        }

        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func drawArrow(
        start: CGPoint,
        end: CGPoint,
        color: PaletteColor,
        width: CGFloat,
        in ctx: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let len = hypot(dx, dy)
        guard len >= 3.0 else { return }

        let ux = dx / len
        let uy = dy / len
        let px = -uy
        let py = ux

        let headLen = min(max(width * 4.4, 15.0), 44.0, len * 0.72)
        let headHalfW = headLen * 0.42

        let shaftEnd = CGPoint(
            x: end.x - ux * (headLen * 0.68),
            y: end.y - uy * (headLen * 0.68)
        )

        let base = CGPoint(x: end.x - ux * headLen, y: end.y - uy * headLen)
        let notch = CGPoint(x: end.x - ux * (headLen * 0.76), y: end.y - uy * (headLen * 0.76))
        let leftBarb = CGPoint(x: base.x + px * headHalfW, y: base.y + py * headHalfW)
        let rightBarb = CGPoint(x: base.x - px * headHalfW, y: base.y - py * headHalfW)

        let headPath = CGMutablePath()
        headPath.move(to: end)
        headPath.addLine(to: leftBarb)
        headPath.addLine(to: notch)
        headPath.addLine(to: rightBarb)
        headPath.closeSubpath()

        // Subtle drop shadow so arrows stand out on bright backgrounds
        ctx.saveGState()
        ctx.translateBy(x: 1.0, y: 1.5)
        ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28))
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()
        ctx.addPath(headPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Crisp colored shaft + filled dart head
        ctx.setStrokeColor(color.cgColor())
        ctx.setFillColor(color.cgColor())
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()
        ctx.addPath(headPath)
        ctx.fillPath()
    }
}
