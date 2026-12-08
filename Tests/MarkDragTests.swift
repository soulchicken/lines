import AppKit

// xcrun swiftc -module-cache-path .build/modules $(find Sources -name '*.swift' ! -name main.swift) \
//     Tests/MarkDragTests.swift -o .build/lines-mark-drag-tests
// .build/lines-mark-drag-tests -rectangleFillColor 0 -rectangleWidth 4
@main
struct MarkDragTests {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let canvas = InkCanvas(palette: PenPalette())
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 280)
        checkToolCursors(on: canvas)
        canvas.selectTool(.text)
        let text = CGPoint(x: 22, y: 172)
        let movedText = CGPoint(x: 170, y: 198)
        let empty = CGPoint(x: 380, y: 220)

        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 15, y: 180)))
        canvas.textEditor!.string = "Text drag check"
        canvas.mouseDown(with: mouse(.leftMouseDown, empty))

        precondition(canvas.canvasCursor(at: text, modifiers: []) === NSCursor.iBeam)
        precondition(canvas.canvasCursor(at: empty, modifiers: .command) === NSCursor.iBeam)
        canvas.mouseDown(with: mouse(.leftMouseDown, text))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, movedText, .command))
        canvas.mouseUp(with: mouse(.leftMouseUp, movedText, .command))
        try checkMove(on: canvas, from: text, to: movedText)

        canvas.selectTool(.line)
        stroke(on: canvas, from: CGPoint(x: 25, y: 40), to: CGPoint(x: 120, y: 40), modifiers: .option)
        try checkMove(on: canvas, from: CGPoint(x: 80, y: 40), to: CGPoint(x: 180, y: 115))

        canvas.selectTool(.rectangle)
        stroke(on: canvas, from: CGPoint(x: 210, y: 30), to: CGPoint(x: 270, y: 100))
        precondition(canvas.canvasCursor(at: CGPoint(x: 240, y: 65), modifiers: .command) === canvas.drawingCursor)
        try checkMove(on: canvas, from: CGPoint(x: 210, y: 65), to: CGPoint(x: 300, y: 155))

        canvas.selectTool(.pen)
        let edge = CGPoint(x: 1, y: 90)
        stroke(on: canvas, from: edge, to: edge)
        let edgeInk = try pixels(on: canvas)
        stroke(on: canvas, from: edge, to: edge, modifiers: .command)
        let afterGrab = try pixels(on: canvas)
        precondition(afterGrab == edgeInk, "Clicking to grab an edge dot must leave it in place.")
        try checkMove(on: canvas, from: edge, to: CGPoint(x: 135, y: 110))

        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 35, y: 255)))
        for x in 36...120 {
            canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: x, y: 255)))
        }
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 120, y: 255)))
        canvas.selectTool(.line)
        try checkMove(on: canvas, from: CGPoint(x: 80, y: 255), to: CGPoint(x: 215, y: 220))

        try checkConstrainedMove()
        try checkCopyPaste()
    }

    @MainActor private static func checkConstrainedMove() throws {
        let canvas = InkCanvas(palette: PenPalette())
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 280)
        let start = CGPoint(x: 60, y: 60)
        stroke(on: canvas, from: start, to: start)
        let original = try pixels(on: canvas)
        let constrained: NSEvent.ModifierFlags = [.command, .shift]
        let moves = [(CGPoint(x: 130, y: 85), CGPoint(x: 130, y: 60)),
                     (CGPoint(x: 85, y: 130), CGPoint(x: 60, y: 130))]
        for (pointer, projected) in moves {
            canvas.mouseDown(with: mouse(.leftMouseDown, start, constrained))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, pointer, constrained))
            let snapped = try pixels(on: canvas)
            precondition(snapped != original)
            canvas.updateModifierPreview(.command)
            let free = try pixels(on: canvas)
            precondition(free != snapped, "Releasing Shift should restore diagonal movement at the current pointer.")
            canvas.updateModifierPreview(constrained)
            let resnapped = try pixels(on: canvas)
            precondition(resnapped == snapped, "Pressing Shift should constrain the current drag immediately.")
            canvas.mouseUp(with: mouse(.leftMouseUp, pointer, constrained))
            precondition(canvas.canvasCursor(at: projected, modifiers: .command) === NSCursor.openHand)
            precondition(canvas.canvasCursor(at: pointer, modifiers: .command) === canvas.drawingCursor)
            canvas.undoLastEdit()
            let restored = try pixels(on: canvas)
            precondition(restored == original, "One undo should restore the initial position.")
        }
    }

    @MainActor private static func checkCopyPaste() throws {
        let canvas = InkCanvas(palette: PenPalette())
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 280)
        canvas.selectTool(.line)
        let start = CGPoint(x: 30, y: 100)
        let end = CGPoint(x: 120, y: 100)
        let firstPaste = CGPoint(x: 46, y: 84)
        stroke(on: canvas, from: start, to: end, modifiers: .option)
        let original = try pixels(on: canvas)
        stroke(on: canvas, from: start, to: start, modifiers: .command)
        let selected = try pixels(on: canvas)
        precondition(selected == original, "Selection should not appear in a capture.")
        canvas.copySelectedMark()
        canvas.pasteMark()
        let pasted = try pixels(on: canvas)
        precondition(pasted != original)
        precondition(canvas.canvasCursor(at: firstPaste, modifiers: .command) === NSCursor.openHand)

        func colors(at point: CGPoint) -> NSMenu {
            canvas.menu(for: mouse(.rightMouseDown, point))!.item(withTitle: "색상")!.submenu!
        }
        let firstColors = colors(at: firstPaste)
        let originalColor = firstColors.items.first { $0.state == .on }!.title
        let otherColor = firstColors.items.first { $0.state != .on }!
        firstColors.performActionForItem(at: firstColors.index(of: otherColor))
        precondition(colors(at: start).item(withTitle: originalColor)?.state == .on)
        canvas.pasteMark()
        let repeated = try pixels(on: canvas)
        precondition(repeated != pasted)
        precondition(colors(at: CGPoint(x: 62, y: 68)).item(withTitle: originalColor)?.state == .on)
        canvas.undoLastEdit()
        canvas.undoLastEdit()
        let restored = try pixels(on: canvas)
        precondition(restored == pasted, "Undo should restore the pasted mark's previous style.")
        canvas.undoLastEdit()
        let undone = try pixels(on: canvas)
        precondition(undone == original, "One undo should remove the pasted mark.")

        canvas.selectTool(.pen)
        let empty = CGPoint(x: 200, y: 200)
        stroke(on: canvas, from: start, to: start, modifiers: .command)
        stroke(on: canvas, from: empty, to: empty, modifiers: .command)
        let deselected = try pixels(on: canvas)
        precondition(deselected == original, "Command-clicking blank canvas should not add ink.")
    }

    @MainActor private static func checkToolCursors(on canvas: InkCanvas) {
        let arrow = NSCursor.arrow
        guard arrow.image.size != .zero else { return }
        let point = CGPoint(x: 50, y: 50)
        var cursorImages: Set<Data> = []
        for tool in [InkCanvas.Tool.pen, .line, .rectangle, .eraser] {
            canvas.selectTool(tool)
            let cursor = canvas.drawingCursor
            precondition(canvas.canvasCursor(at: point, modifiers: []) === cursor)
            precondition(cursor.hotSpot == arrow.hotSpot, "Keep the system arrow's click location.")
            let data = cursor.image.tiffRepresentation!
            precondition(cursorImages.insert(data).inserted, "Each tool needs a distinct cursor image.")
            let bitmap = NSBitmapImageRep(data: data)!
            let x = Int(cursor.hotSpot.x * CGFloat(bitmap.pixelsWide) / cursor.image.size.width)
            let y = Int(cursor.hotSpot.y * CGFloat(bitmap.pixelsHigh) / cursor.image.size.height)
            precondition(bitmap.colorAt(x: x, y: y)!.alphaComponent > 0.9, "The cursor must mark its hotspot.")
        }
        canvas.selectTool(.laser)
        precondition(canvas.canvasCursor(at: point, modifiers: []) === canvas.drawingCursor)
        canvas.selectTool(.pen)
    }

    @MainActor private static func checkMove(on canvas: InkCanvas, from start: CGPoint, to end: CGPoint) throws {
        let original = try pixels(on: canvas)
        precondition(canvas.canvasCursor(at: start, modifiers: .command) === NSCursor.openHand)
        canvas.mouseDown(with: mouse(.leftMouseDown, start, .command))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, end, .command))
        precondition(canvas.canvasCursor(at: end, modifiers: .command) === NSCursor.closedHand)
        canvas.mouseUp(with: mouse(.leftMouseUp, end, .command))
        precondition(canvas.canvasCursor(at: start, modifiers: .command) === canvas.drawingCursor)
        precondition(canvas.canvasCursor(at: end, modifiers: .command) === NSCursor.openHand)
        let moved = try pixels(on: canvas)
        precondition(moved != original)

        canvas.clear()
        canvas.undoLastEdit()
        let restored = try pixels(on: canvas)
        precondition(restored == moved)

        canvas.undoLastEdit()
        let unmoved = try pixels(on: canvas)
        precondition(unmoved == original)
    }

    @MainActor private static func pixels(on canvas: InkCanvas) throws -> Data {
        try canvas.snapshotInk(scale: 1)!.dataProvider!.data! as Data
    }

    @MainActor private static func stroke(on canvas: InkCanvas, from start: CGPoint, to end: CGPoint,
                                          modifiers: NSEvent.ModifierFlags = []) {
        canvas.mouseDown(with: mouse(.leftMouseDown, start, modifiers))
        canvas.mouseUp(with: mouse(.leftMouseUp, end, modifiers))
    }

    private static func mouse(_ type: NSEvent.EventType, _ point: CGPoint,
                              _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
}
