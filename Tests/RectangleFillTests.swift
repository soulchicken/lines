import AppKit

// xcrun swiftc -module-cache-path .build/modules $(find Sources -name '*.swift' ! -name main.swift) \
//     Tests/RectangleFillTests.swift -o .build/lines-rectangle-tests
// .build/lines-rectangle-tests -penColor 1 -rectangleWidth 4
@main
struct RectangleFillTests {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let keys = ["rectangleFillColor", "rectangleFillOpacity"]
        let saved = keys.map { defaults.object(forKey: $0) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }

        let canvas = InkCanvas(palette: PenPalette())
        canvas.frame = CGRect(x: 0, y: 0, width: 160, height: 120)
        canvas.selectTool(.rectangle)

        let fillColor = "채우기 색상"
        let fillOpacity = "채우기 불투명도"
        func toolbarSubmenu(_ title: String) -> NSMenu? {
            canvas.toolbar.makeColorMenu?(.rectangle)?.item(withTitle: title)?.submenu
        }
        func contextualSubmenu(_ title: String, atX x: Int, y: Int) -> NSMenu? {
            canvas.menu(for: mouse(.rightMouseDown, x, y))?.item(withTitle: title)?.submenu
        }
        func pixel(_ x: Int, _ y: Int) throws -> NSColor {
            let bitmap = NSBitmapImageRep(cgImage: try canvas.snapshotInk(scale: 1)!)
            return bitmap.colorAt(x: x, y: bitmap.pixelsHigh - 1 - y)!.usingColorSpace(.sRGB)!
        }

        precondition(toolbarSubmenu(fillColor)?.item(withTitle: "채우기 없음")?.state == .on)
        precondition(toolbarSubmenu(fillOpacity) == nil)
        choose("파랑", in: toolbarSubmenu(fillColor)!)
        precondition(toolbarSubmenu(fillColor)?.item(withTitle: "파랑")?.state == .on)
        precondition(toolbarSubmenu(fillOpacity)?.item(withTitle: "100%")?.state == .on)
        choose("50%", in: toolbarSubmenu(fillOpacity)!)
        precondition(toolbarSubmenu(fillOpacity)?.item(withTitle: "50%")?.state == .on)

        canvas.mouseDown(with: mouse(.leftMouseDown, 130, 95))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, 20, 20))
        let preview = try pixel(50, 45)
        precondition(abs(preview.alphaComponent - 0.5) < 0.01 && preview.blueComponent > 0.9)
        canvas.mouseDragged(with: mouse(.leftMouseDragged, 80, 70))
        let outsidePreview = try pixel(50, 45)
        precondition(outsidePreview.alphaComponent == 0)
        canvas.mouseUp(with: mouse(.leftMouseUp, 20, 20))

        let border = try pixel(20, 45)
        precondition(border.alphaComponent == 1 && border.redComponent > 0.9 && border.blueComponent < 0.3)
        canvas.selectTool(.pen)
        precondition(contextualSubmenu(fillColor, atX: 110, y: 10) == nil)
        choose("25%", in: contextualSubmenu(fillOpacity, atX: 50, y: 45)!)
        let translucent = try pixel(50, 45)
        let unchangedBorder = try pixel(20, 45)
        precondition(abs(translucent.alphaComponent - 0.25) < 0.01)
        precondition(unchangedBorder == border)
        canvas.undoLastEdit()
        let restoredOpacity = try pixel(50, 45)
        precondition(restoredOpacity == preview)

        choose("채우기 없음", in: contextualSubmenu(fillColor, atX: 50, y: 45)!)
        let hollow = try pixel(50, 45)
        precondition(hollow.alphaComponent == 0)
        precondition(contextualSubmenu(fillColor, atX: 50, y: 45) == nil)

        canvas.undoLastEdit()
        let restored = try pixel(50, 45)
        precondition(restored == preview)
        choose("초록", in: contextualSubmenu(fillColor, atX: 20, y: 45)!)
        let restyled = try pixel(50, 45)
        precondition(abs(restyled.alphaComponent - 0.5) < 0.01 &&
                     restyled.greenComponent > max(restyled.redComponent, restyled.blueComponent) + 0.2,
                     "Expected green, got \(restyled)")
        precondition(toolbarSubmenu(fillColor)?.item(withTitle: "파랑")?.state == .on)
        precondition(toolbarSubmenu(fillOpacity)?.item(withTitle: "50%")?.state == .on)
    }

    private static func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    private static func choose(_ title: String, in menu: NSMenu) {
        menu.performActionForItem(at: menu.index(of: menu.item(withTitle: title)!))
    }
}
