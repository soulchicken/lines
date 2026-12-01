import AppKit

enum InkToolCursor {
    static let pen = make { path in
        path.addLines(between: [CGPoint(x: 5, y: 23), CGPoint(x: 7, y: 16), CGPoint(x: 18, y: 5),
                                CGPoint(x: 23, y: 10), CGPoint(x: 12, y: 21)])
        path.closeSubpath()
        path.addLines(between: [CGPoint(x: 15, y: 8), CGPoint(x: 20, y: 13)])
    }

    static let line = make { path in
        path.addLines(between: [CGPoint(x: 5, y: 23), CGPoint(x: 22, y: 6)])
    }

    static let rectangle = make { path in
        path.addRect(CGRect(x: 5, y: 8, width: 18, height: 15))
    }

    static let eraser = make { path in
        path.addLines(between: [CGPoint(x: 5, y: 23), CGPoint(x: 3, y: 18), CGPoint(x: 16, y: 5),
                                CGPoint(x: 24, y: 13), CGPoint(x: 14, y: 23)])
        path.closeSubpath()
        path.addLines(between: [CGPoint(x: 9, y: 12), CGPoint(x: 17, y: 20)])
    }

    private static func make(_ build: (CGMutablePath) -> Void) -> NSCursor {
        let arrow = NSCursor.arrow
        let arrowSize = arrow.image.size
        guard arrowSize != .zero else { return arrow }

        let path = CGMutablePath()
        build(path)
        let badgeOrigin = CGPoint(x: arrow.hotSpot.x + 11, y: arrow.hotSpot.y + 8)
        let badgeScale: CGFloat = 0.42
        let badgeSize = ceil(28 * badgeScale)
        let size = NSSize(width: max(arrowSize.width, badgeOrigin.x + badgeSize),
                          height: max(arrowSize.height, badgeOrigin.y + badgeSize))
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            arrow.image.draw(in: NSRect(origin: .zero, size: arrowSize), from: .zero,
                             operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: badgeOrigin.x, y: badgeOrigin.y)
            context.scaleBy(x: badgeScale, y: badgeScale)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(6)
            context.addPath(path)
            context.strokePath()
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(2.5)
            context.addPath(path)
            context.strokePath()
            return true
        }
        return NSCursor(image: image, hotSpot: arrow.hotSpot)
    }
}
