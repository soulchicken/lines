import AppKit

enum InkGrain {
    private static let tilePixels = 64
    private static let tileBounds = CGRect(x: 0, y: 0, width: 48, height: 48)
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let tiles: [PenColor: CGImage] = {
        // The same grain stays in place when the canvas is repainted or captured.
        var seed: UInt32 = 61
        let grain: [UInt8] = (0..<(tilePixels * tilePixels)).map { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let sample = UInt8(seed >> 24)
            switch sample {
            case 0..<34: return 0
            case 34..<84: return 90 + sample
            case 84..<140: return 110 + sample
            default: return 255
            }
        }
        return Dictionary(uniqueKeysWithValues: PenColor.allCases.map { color in
            let ink = color.ink
            let rgba: [UInt8] = grain.flatMap { alpha in
                let coverage = CGFloat(alpha)
                return [UInt8(ink.redComponent * coverage), UInt8(ink.greenComponent * coverage),
                        UInt8(ink.blueComponent * coverage), alpha]
            }
            let tile = CGImage(width: tilePixels, height: tilePixels, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: tilePixels * 4, space: colorSpace,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: CGDataProvider(data: Data(rgba) as CFData)!, decode: nil,
                               shouldInterpolate: false, intent: .defaultIntent)!
            return (color, tile)
        })
    }()

    static func draw(_ outline: CGPath, color: PenColor, opacity: CGFloat, in context: CGContext) {
        context.saveGState()
        context.addPath(outline)
        context.clip()
        context.setAlpha(opacity)
        context.interpolationQuality = .none
        context.draw(tiles[color]!, in: tileBounds, byTiling: true)
        context.restoreGState()
    }
}
