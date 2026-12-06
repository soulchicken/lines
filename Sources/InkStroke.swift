import AppKit

protocol InkMark {
    var bounds: CGRect { get }
    func draw(in context: CGContext, dirtyRect: CGRect)
}

/// An ink mark in progress, drawn freehand or built from a drag's endpoints.
final class InkStroke: InkMark {
    enum Shape {
        case freehand, rectangle, line
    }

    enum LineStyle: String, CaseIterable {
        case solid, dashed, pencil

        var title: String {
            switch self {
            case .solid: return "실선"
            case .dashed: return "점선"
            case .pencil: return "색연필"
            }
        }
    }

    struct Fill: Equatable {
        var color: PenColor?
        var opacity = 100
    }

    struct Style: Equatable {
        var color: PenColor
        var width = 4
        var fill = Fill()
        var lineStyle: LineStyle = .solid
    }

    private struct Piece {
        let path: CGPath
        let bounds: CGRect
        let flattened: CGPath
        let distance: CGFloat
    }

    var style: Style
    let shape: Shape
    private let start: CGPoint
    private var isArrow = false
    private(set) var bounds: CGRect
    private var lastSample: CGPoint
    private var anchor: CGPoint
    private var startControl: CGPoint
    private var path = CGMutablePath()
    private var segments = 0
    private var completed: [Piece] = []
    private var completedDistance: CGFloat = 0

    private static let edgeLayers: [(spread: CGFloat, opacity: CGFloat)] = [(1.5, 0.07), (0.75, 0.18)]

    // Include the soft edge and antialiasing even after the stroke is restyled.
    private static let margin = CGFloat((InkStyleMenu.widths.last ?? 4) / 2 + 3)
    private static let dashFlatness: CGFloat = 0.1

    private var pathBounds: CGRect { path.boundingBox.insetBy(dx: -Self.margin, dy: -Self.margin) }

    init(start: CGPoint, shape: Shape, style: Style) {
        self.style = style
        self.shape = shape
        self.start = start
        bounds = CGRect(origin: start, size: .zero).insetBy(dx: -Self.margin, dy: -Self.margin)
        lastSample = start
        anchor = start
        startControl = start
        path.move(to: start)
    }

    func duplicate() -> InkStroke {
        let stroke = InkStroke(start: start, shape: shape, style: style)
        stroke.isArrow = isArrow
        stroke.bounds = bounds
        stroke.lastSample = lastSample
        stroke.anchor = anchor
        stroke.startControl = startControl
        stroke.path = path.mutableCopy()!
        stroke.segments = segments
        // Completed paths are never modified after being added to this array.
        stroke.completed = completed
        stroke.completedDistance = completedDistance
        return stroke
    }

    private func rectangle(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func extent(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        rectangle(from: a, to: b).insetBy(dx: -Self.margin, dy: -Self.margin)
    }

    var hasInk: Bool {
        switch shape {
        case .freehand: return true
        case .rectangle: return !rectangle(from: start, to: lastSample).isEmpty
        case .line: return start != lastSample
        }
    }

    var tipBounds: CGRect { extent(anchor, lastSample).union(extent(anchor, startControl)) }

    func append(_ point: CGPoint, arrow: Bool = false) -> CGRect? {
        if shape != .freehand {
            return updateShape(to: point, arrow: arrow)
        }
        let dx = point.x - lastSample.x
        let dy = point.y - lastSample.y
        let distance = hypot(dx, dy)
        guard distance > 0 else { return nil }
        var dirty = tipBounds.union(extent(lastSample, point))
        let previousLength = hypot(lastSample.x - anchor.x, lastSample.y - anchor.y)
        var nextControl = lastSample
        if previousLength > 0 {
            let px = (lastSample.x - anchor.x) / previousLength
            let py = (lastSample.y - anchor.y) / previousLength
            let nx = dx / distance
            let ny = dy / distance
            // Interpolate through the sample. Ease bends, but stop rounding
            // at sharp turns or reversals. Limit handles on uneven input.
            let strength = max(0, px * nx + py * ny)
            let handle = min(previousLength, distance) * strength / 3
            let length = hypot(px + nx, py + ny)
            let tx = length > 0 ? (px + nx) * handle / length : 0
            let ty = length > 0 ? (py + ny) * handle / length : 0
            let endControl = CGPoint(x: lastSample.x - tx, y: lastSample.y - ty)
            nextControl = CGPoint(x: lastSample.x + tx, y: lastSample.y + ty)
            path.addCurve(to: lastSample, control1: startControl, control2: endControl)
            dirty = dirty.union(extent(endControl, nextControl))
            segments += 1
        } else {
            nextControl = CGPoint(x: lastSample.x + dx / 3, y: lastSample.y + dy / 3)
        }
        bounds = bounds.union(dirty)
        anchor = lastSample
        startControl = nextControl
        lastSample = point

        // Cache bounds for finished pieces so dragging a long stroke only
        // replays pieces that intersect the area being repainted.
        if segments == 64 {
            let flattened = path.flattened(threshold: Self.dashFlatness)
            completed.append(Piece(path: path, bounds: pathBounds, flattened: flattened, distance: completedDistance))
            var previous = CGPoint.zero
            flattened.applyWithBlock { element in
                let type = element.pointee.type
                guard type == .moveToPoint || type == .addLineToPoint else { return }
                let point = element.pointee.points[0]
                if type == .addLineToPoint {
                    completedDistance += hypot(point.x - previous.x, point.y - previous.y)
                }
                previous = point
            }
            path = CGMutablePath()
            path.move(to: anchor)
            segments = 0
        }
        return dirty
    }

    func updateArrow(_ arrow: Bool) -> CGRect? {
        guard shape == .line else { return nil }
        return updateShape(to: lastSample, arrow: arrow)
    }

    private func updateShape(to point: CGPoint, arrow: Bool) -> CGRect? {
        let showArrow = shape == .line && arrow
        guard point != lastSample || showArrow != isArrow else { return nil }
        let oldBounds = bounds
        lastSample = point
        isArrow = showArrow
        bounds = showArrow && hasInk
            ? linePath().boundingBox.insetBy(dx: -Self.margin, dy: -Self.margin)
            : extent(start, point)
        return oldBounds.union(bounds)
    }

    private func linePath(includeShaft: Bool = true, includeArrow: Bool = true) -> CGPath {
        let path = CGMutablePath()
        let dx = lastSample.x - start.x
        let dy = lastSample.y - start.y
        let length = hypot(dx, dy)
        guard length > 0 else { return path }
        if includeShaft {
            path.move(to: start)
            path.addLine(to: lastSample)
        }
        if isArrow && includeArrow {
            let back = min(18, length * 0.45)
            let halfWidth = back * 0.54
            let ux = dx / length
            let uy = dy / length
            let base = CGPoint(x: lastSample.x - ux * back, y: lastSample.y - uy * back)
            path.move(to: CGPoint(x: base.x - uy * halfWidth, y: base.y + ux * halfWidth))
            path.addLine(to: lastSample)
            path.addLine(to: CGPoint(x: base.x + uy * halfWidth, y: base.y - ux * halfWidth))
        }
        return path
    }

    private var isDot: Bool { shape == .freehand && anchor == lastSample && completed.isEmpty && segments == 0 }

    func contains(_ point: CGPoint) -> Bool {
        let width = CGFloat(style.width) + 8
        let hitArea = CGRect(origin: point, size: .zero).insetBy(dx: -width / 2, dy: -width / 2)
        guard bounds.intersects(hitArea) else { return false }
        if isDot { return hypot(point.x - lastSample.x, point.y - lastSample.y) <= width / 2 }
        let path = visiblePath(in: hitArea)
        if shape == .rectangle, style.fill.color != nil, path.contains(point) { return true }
        let outline = path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        return outline.contains(point)
    }

    private func visiblePath(in dirtyRect: CGRect) -> CGPath {
        switch shape {
        case .line:
            return linePath()
        case .rectangle:
            let rect = rectangle(from: start, to: lastSample)
            return rect.isEmpty ? CGMutablePath() : CGPath(rect: rect, transform: nil)
        case .freehand:
            break
        }
        let visible = CGMutablePath()
        for piece in completed where piece.bounds.intersects(dirtyRect) {
            visible.addPath(piece.path)
        }
        if segments > 0 && pathBounds.intersects(dirtyRect) {
            visible.addPath(path)
        }
        if tipBounds.intersects(dirtyRect) {
            visible.move(to: anchor)
            visible.addQuadCurve(to: lastSample, control: startControl)
        }
        return visible
    }

    private func dashedPath(in dirtyRect: CGRect) -> CGPath {
        let width = CGFloat(style.width)
        let lengths = [max(5, width * 1.75), max(6, width * 2)]
        let period = lengths[0] + lengths[1]
        let dashed = CGMutablePath()
        switch shape {
        case .line:
            dashed.addPath(linePath(includeArrow: false).copy(dashingWithPhase: 0, lengths: lengths))
            if isArrow { dashed.addPath(linePath(includeShaft: false)) }
        case .rectangle:
            dashed.addPath(visiblePath(in: dirtyRect).copy(dashingWithPhase: 0, lengths: lengths))
        case .freehand:
            // Continue the dash sequence across cached pieces and the moving tip.
            for piece in completed where piece.bounds.intersects(dirtyRect) {
                let phase = piece.distance.truncatingRemainder(dividingBy: period)
                dashed.addPath(piece.flattened.copy(dashingWithPhase: phase, lengths: lengths))
            }
            if tipBounds.intersects(dirtyRect) || (segments > 0 && pathBounds.intersects(dirtyRect)) {
                let tail = path.mutableCopy()!
                tail.addQuadCurve(to: lastSample, control: startControl)
                let phase = completedDistance.truncatingRemainder(dividingBy: period)
                let flattened = tail.flattened(threshold: Self.dashFlatness)
                dashed.addPath(flattened.copy(dashingWithPhase: phase, lengths: lengths))
            }
        }
        return dashed
    }

    func draw(in context: CGContext, dirtyRect: CGRect) {
        guard bounds.intersects(dirtyRect) else { return }
        if isDot {
            let center = CGRect(origin: lastSample, size: .zero)
            let radius = CGFloat(style.width) / 2
            if style.lineStyle == .pencil {
                drawPencil(in: context) { spread in
                    let extent = radius + spread
                    return CGPath(ellipseIn: center.insetBy(dx: -extent, dy: -extent), transform: nil)
                }
                return
            }
            for layer in Self.edgeLayers {
                let edgeRadius = radius + layer.spread
                context.setFillColor(NSColor(white: 1, alpha: layer.opacity).cgColor)
                context.fillEllipse(in: center.insetBy(dx: -edgeRadius, dy: -edgeRadius))
            }
            context.setFillColor(style.color.ink.cgColor)
            context.fillEllipse(in: center.insetBy(dx: -radius, dy: -radius))
            return
        }
        if shape == .rectangle, let fillColor = style.fill.color {
            let opacity = CGFloat(style.fill.opacity) / 100
            context.setFillColor(fillColor.ink.withAlphaComponent(opacity).cgColor)
            context.addPath(visiblePath(in: dirtyRect))
            context.fillPath()
        }
        let path = style.lineStyle == .dashed ? dashedPath(in: dirtyRect) : visiblePath(in: dirtyRect)
        guard !path.isEmpty else { return }
        if style.lineStyle == .pencil {
            drawPencil(in: context) { spread in
                path.copy(strokingWithWidth: CGFloat(style.width) + 2 * spread,
                          lineCap: .round, lineJoin: .round, miterLimit: 1)
            }
        } else {
            stroke(path, in: context)
        }
    }

    private func drawPencil(in context: CGContext, outline: (CGFloat) -> CGPath) {
        InkGrain.draw(outline(1.25), color: style.color, opacity: 0.42, in: context)
        InkGrain.draw(outline(0), color: style.color, opacity: 1, in: context)
    }

    private func stroke(_ path: CGPath, in context: CGContext) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let width = CGFloat(style.width)
        for layer in Self.edgeLayers {
            context.setLineWidth(width + 2 * layer.spread)
            context.setStrokeColor(NSColor(white: 1, alpha: layer.opacity).cgColor)
            context.addPath(path)
            context.strokePath()
        }
        context.setLineWidth(width)
        context.setStrokeColor(style.color.ink.cgColor)
        context.addPath(path)
        context.strokePath()
    }
}
