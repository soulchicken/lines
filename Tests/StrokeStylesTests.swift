import AppKit

// xcrun swiftc -module-cache-path .build/modules $(find Sources -name '*.swift' ! -name main.swift) \
//     Tests/StrokeStylesTests.swift -o .build/lines-stroke-style-tests
// .build/lines-stroke-style-tests -penColor 1 -penWidth 4 -lineWidth 4 -rectangleWidth 4
@main
struct StrokeStylesTests {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let keys = ["penLineStyle", "lineLineStyle", "rectangleLineStyle"]
        let saved = keys.map { defaults.object(forKey: $0) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }

        let canvas = InkCanvas(palette: PenPalette())
        canvas.frame = CGRect(x: 0, y: 0, width: 200, height: 160)
        func toolbarMenu(for tool: InkCanvas.Tool) -> NSMenu {
            canvas.toolbar.makeColorMenu?(tool)?.item(withTitle: "선 스타일")?.submenu ?? NSMenu()
        }
        let penMenu = toolbarMenu(for: .pen)
        precondition(penMenu.item(withTitle: "실선")?.state == .on)
        precondition(penMenu.items.allSatisfy { $0.image != nil })
        choose("점선", in: penMenu)
        precondition(toolbarMenu(for: .line).item(withTitle: "실선")?.state == .on)
        choose("점선", in: toolbarMenu(for: .line))
        choose("색연필", in: toolbarMenu(for: .rectangle))

        canvas.mouseDown(with: mouse(.leftMouseDown, 10, 25))
        for x in 11..<180 { canvas.mouseDragged(with: mouse(.leftMouseDragged, x, 25)) }
        canvas.mouseUp(with: mouse(.leftMouseUp, 180, 25))
        canvas.selectTool(.line)
        canvas.mouseDown(with: mouse(.leftMouseDown, 10, 45))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, 180, 45))
        let preview = NSBitmapImageRep(cgImage: try canvas.snapshotInk(scale: 1)!)
        for x in 12..<178 {
            precondition(opaque(preview, x, 25) == opaque(preview, x, 45), "Dash shifts at x=\(x)")
        }
        precondition(opaque(preview, 14, 45) && !opaque(preview, 21, 45))
        canvas.mouseUp(with: mouse(.leftMouseUp, 180, 45))

        canvas.selectTool(.rectangle)
        canvas.mouseDown(with: mouse(.leftMouseDown, 10, 75))
        canvas.mouseUp(with: mouse(.leftMouseUp, 180, 130))
        let texture = NSBitmapImageRep(cgImage: try canvas.snapshotInk(scale: 2)!)
        let alphas = (30..<350).map { alpha(texture, $0, 150) }
        precondition(alphas.contains { $0 < 0.15 } && alphas.contains { $0 > 0.85 })

        let menu = canvas.menu(for: mouse(.rightMouseDown, 21, 45))?.item(withTitle: "선 스타일")?.submenu
        precondition(menu?.item(withTitle: "점선")?.state == .on)
        choose("실선", in: menu!)
        let restyled = NSBitmapImageRep(cgImage: try canvas.snapshotInk(scale: 1)!)
        precondition(opaque(restyled, 21, 45))
        canvas.undoLastEdit()
        let restored = NSBitmapImageRep(cgImage: try canvas.snapshotInk(scale: 1)!)
        precondition(!opaque(restored, 21, 45))
        precondition(toolbarMenu(for: .line).item(withTitle: "점선")?.state == .on)
    }

    private static func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    private static func choose(_ title: String, in menu: NSMenu) {
        menu.performActionForItem(at: menu.index(of: menu.item(withTitle: title)!))
    }

    private static func opaque(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> Bool {
        alpha(image, x, y) > 0.5
    }

    private static func alpha(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> CGFloat {
        image.colorAt(x: x, y: image.pixelsHigh - 1 - y)!.alphaComponent
    }
}
