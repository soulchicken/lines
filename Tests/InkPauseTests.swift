import AppKit
import Carbon.HIToolbox

// xcrun swiftc -module-cache-path .build/modules $(find Sources -name '*.swift' ! -name main.swift) \
//     Tests/InkPauseTests.swift -o .build/lines-ink-pause-tests
// .build/lines-ink-pause-tests
@main
struct InkPauseTests {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification,
                                                            object: app))

        sendBacktick(to: nil)
        precondition(delegate.panel == nil)

        delegate.toggleInk()
        let panel = delegate.panel!
        let canvas = panel.canvas
        let start = CGPoint(x: 40, y: 60)
        let end = CGPoint(x: 100, y: 70)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: start))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: end))
        let ink = try canvas.snapshotInk(scale: 1)!.dataProvider!.data! as Data

        sendBacktick(to: panel, modifiers: .shift)
        precondition(!panel.isPaused)
        sendBacktick(to: panel)
        precondition(delegate.panel === panel && panel.isVisible)
        precondition(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.isKeyWindow)
        precondition(canvas.toolbar.isHidden)
        let pausedInk = try canvas.snapshotInk(scale: 1)!.dataProvider!.data! as Data
        precondition(pausedInk == ink)
        sendBacktick(to: panel)
        precondition(panel.isPaused)

        delegate.toggleInk()
        precondition(delegate.panel === panel && panel.isVisible)
        precondition(!panel.ignoresMouseEvents && panel.canBecomeKey && !canvas.toolbar.isHidden)
        canvas.undoLastEdit()
        let undoneInk = try canvas.snapshotInk(scale: 1)
        precondition(undoneInk == nil)

        panel.perform(.finish)
        precondition(delegate.panel == nil)
    }

    @MainActor private static func sendBacktick(to window: NSWindow?, modifiers: NSEvent.ModifierFlags = []) {
        let backtick = "`"
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                     windowNumber: window?.windowNumber ?? 0, context: nil,
                                     characters: modifiers.contains(.shift) ? "~" : backtick,
                                     charactersIgnoringModifiers: backtick,
                                     isARepeat: false, keyCode: UInt16(kVK_ANSI_Grave))!
        NSApp.sendEvent(event)
    }

    private static func mouse(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
}
