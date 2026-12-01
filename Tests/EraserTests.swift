import AppKit
import Carbon.HIToolbox

// xcrun swiftc -module-cache-path .build/modules $(find Sources -name '*.swift' ! -name main.swift) \
//     Tests/EraserTests.swift -o .build/lines-eraser-tests
// .build/lines-eraser-tests -rectangleFillColor 0 -rectangleWidth 4
@main
struct EraserTests {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { fatalError("Run in a macOS desktop session.") }
        let panel = InkPanel(on: screen, palette: PenPalette())
        panel.setContentSize(NSSize(width: 600, height: 350))
        let canvas = panel.canvas
        let shortcuts = Shortcuts(loadSaved: false)
        let eraser = shortcuts.action(for: KeyBinding(kVK_ANSI_S, "S"))!
        precondition(eraser == .eraser)
        precondition(shortcuts.action(for: KeyBinding(kVK_ANSI_S, "S", cmdKey)) == .capture)

        panel.perform(.rectangle)
        stroke(on: canvas, from: CGPoint(x: 230, y: 30), to: CGPoint(x: 330, y: 145))
        let rectangle = try pixels(on: canvas)
        precondition(rectangle != nil)

        panel.perform(.line)
        stroke(on: canvas, from: CGPoint(x: 60, y: 40), to: CGPoint(x: 200, y: 40))
        stroke(on: canvas, from: CGPoint(x: 60, y: 100), to: CGPoint(x: 200, y: 100))
        let original = try pixels(on: canvas)
        precondition(original != rectangle)

        panel.perform(eraser)
        precondition(canvas.tool == .eraser)
        let start = CGPoint(x: 100, y: 20)
        let end = CGPoint(x: 100, y: 130)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: start))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: end))
        let remaining = try pixels(on: canvas)
        precondition(remaining == rectangle, "A fast drag must erase both lines before mouse-up.")
        canvas.mouseUp(with: mouse(.leftMouseUp, at: end))

        panel.perform(.undo)
        let restored = try pixels(on: canvas)
        precondition(restored == original, "One undo must restore all marks erased in the drag.")

        let interior = CGPoint(x: 280, y: 80)
        stroke(on: canvas, from: interior, to: interior)
        let afterMiss = try pixels(on: canvas)
        precondition(afterMiss == original, "The interior of an unfilled rectangle must not erase it.")

        let edge = CGPoint(x: 230, y: 80)
        stroke(on: canvas, from: edge, to: edge)
        let afterClick = try pixels(on: canvas)
        precondition(afterClick != nil && afterClick != original, "A click on the border must erase the rectangle.")
    }

    @MainActor private static func pixels(on canvas: InkCanvas) throws -> Data? {
        guard let ink = try canvas.snapshotInk(scale: 1) else { return nil }
        return ink.dataProvider!.data! as Data
    }

    @MainActor private static func stroke(on canvas: InkCanvas, from start: CGPoint, to end: CGPoint) {
        canvas.mouseDown(with: mouse(.leftMouseDown, at: start))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: end))
    }

    private static func mouse(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
}
