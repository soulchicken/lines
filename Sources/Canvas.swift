import AppKit

// A separately backed transparent view lets the compositor retain finished ink
// while only the pointer's current stroke is changing.
private final class LiveInkView: NSView {
    var stroke: InkStroke?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        stroke?.draw(in: context, dirtyRect: dirtyRect)
    }
}

final class InkCanvas: NSView, NSTextViewDelegate {
    enum Tool {
        case pen, line, rectangle, text, laser, eraser
    }

    private enum Edit {
        case addMark
        case removeMarks([Mark])
        case replaceMark(index: Int, previous: Mark)
        case restyleStroke(InkStroke, previous: InkStroke.Style)
    }

    private struct Mark {
        let ink: InkMark
        var offset = CGPoint.zero
        var bounds: CGRect { ink.bounds.offsetBy(dx: offset.x, dy: offset.y) }
        var selectionBounds: CGRect { bounds.insetBy(dx: -2, dy: -2) }

        func duplicate() -> Mark {
            Mark(ink: (ink as? InkStroke)?.duplicate() ?? ink, offset: offset)
        }

        func contains(_ point: CGPoint) -> Bool {
            if let stroke = ink as? InkStroke {
                return stroke.contains(CGPoint(x: point.x - offset.x, y: point.y - offset.y))
            }
            return bounds.contains(point)
        }

        func draw(in context: CGContext, dirtyRect: CGRect) {
            guard bounds.intersects(dirtyRect) else { return }
            context.saveGState()
            context.translateBy(x: offset.x, y: offset.y)
            ink.draw(in: context, dirtyRect: dirtyRect.offsetBy(dx: -offset.x, dy: -offset.y))
            context.restoreGState()
        }
    }

    private struct MarkDrag {
        let index: Int
        let original: Mark
        let start: CGPoint
        var lastPoint: CGPoint
    }

    private struct EraserDrag {
        var lastPoint: CGPoint
        var originalMarks: [Mark]?
    }

    private let palette: PenPalette
    private var marks: [Mark] = []
    private var selectedMarkIndex: Int?
    private static var copiedMark: Mark?
    private var history: [Edit] = []
    private let live = LiveInkView()
    private let laser = LaserPointerView()
    private var textDraft: (scroll: NSScrollView, editor: NSTextView, style: InkText.Style)?
    private var markDrag: MarkDrag?
    private var eraserDrag: EraserDrag?
    var textEditor: NSTextView? { textDraft?.editor }
    private(set) var tool: Tool = .pen
    var isLaserActive: Bool { tool == .laser }
    var onToolChange: (() -> Void)?
    let toolbar: InkToolbar

    init(palette: PenPalette) {
        self.palette = palette
        toolbar = InkToolbar()
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        laser.isHidden = true
        for overlay in [live as NSView, laser] {
            overlay.frame = bounds
            overlay.autoresizingMask = [.width, .height]
            overlay.wantsLayer = true
            overlay.layerContentsRedrawPolicy = .onSetNeedsDisplay
            addSubview(overlay)
        }
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.onSelectTool = { [weak self] in self?.selectTool($0) }
        toolbar.makeColorMenu = { [weak self] in self?.toolColorMenu(for: $0) }
        laser.onCursorChange = { [weak self] in
            guard let self, self.isLaserActive else { return }
            self.updateCanvasCursor()
        }
        addSubview(toolbar)
        NSLayoutConstraint.activate([
            toolbar.centerXAnchor.constraint(equalTo: centerXAnchor),
            toolbar.topAnchor.constraint(equalTo: topAnchor, constant: 52)
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
        menu = palette.makeMenu()
        refreshToolbarColor()
    }

    required init?(coder: NSCoder) { nil }

    func toggleLaser() {
        selectTool(isLaserActive ? .pen : .laser)
    }

    func selectTool(_ tool: Tool) {
        guard self.tool != tool else { return }
        finishCurrentEdit()
        self.tool = tool
        laser.clear()
        laser.isHidden = !isLaserActive
        updateCanvasCursor()
        onToolChange?()
    }

    func finishCurrentEdit() {
        commitText()
        finishMarkDrag()
        finishLiveInk()
        finishErasing()
        selectMark(nil)
    }

    func clearLaserTrail() { laser.clear() }

    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var drawingCursor: NSCursor {
        switch tool {
        case .pen: return InkToolCursor.pen
        case .line: return InkToolCursor.line
        case .rectangle: return InkToolCursor.rectangle
        case .eraser: return InkToolCursor.eraser
        case .laser: return laser.pointerCursor
        case .text: return .iBeam
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let cursor = canvasCursor(at: point, modifiers: NSEvent.modifierFlags) {
            cursor.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    func canvasCursor(at point: CGPoint, modifiers: NSEvent.ModifierFlags) -> NSCursor? {
        guard bounds.contains(point) else { return nil }
        if markDrag != nil { return .closedHand }
        if toolbar.frame.contains(point) { return .arrow }
        if let draft = textDraft {
            return draft.scroll.frame.contains(point) ? nil : .iBeam
        }
        if !isLaserActive, tool != .eraser, live.stroke == nil,
           modifiers.contains(.command), markIndex(at: point) != nil { return .openHand }
        return drawingCursor
    }

    func updateCanvasCursor(at location: CGPoint? = nil, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard let window, window.isKeyWindow, !window.ignoresMouseEvents else { return }
        let point = convert(location ?? window.mouseLocationOutsideOfEventStream, from: nil)
        if let cursor = canvasCursor(at: point, modifiers: modifiers), cursor !== NSCursor.current {
            cursor.set()
        }
    }

    private func strokePreferencePrefix(for shape: InkStroke.Shape) -> String {
        switch shape {
        case .freehand: return "pen"
        case .line: return "line"
        case .rectangle: return "rectangle"
        }
    }

    private var rectangleFill: InkStroke.Fill {
        get {
            let defaults = UserDefaults.standard
            let color = PenColor(rawValue: defaults.integer(forKey: "rectangleFillColor"))
            let opacity = defaults.integer(forKey: "rectangleFillOpacity")
            return InkStroke.Fill(color: color, opacity: InkStyleMenu.fillOpacities.contains(opacity) ? opacity : 100)
        }
        set {
            let defaults = UserDefaults.standard
            defaults.set(newValue.color?.rawValue ?? 0, forKey: "rectangleFillColor")
            defaults.set(newValue.opacity, forKey: "rectangleFillOpacity")
        }
    }

    private func strokeShape(for tool: Tool) -> InkStroke.Shape {
        switch tool {
        case .line: return .line
        case .rectangle: return .rectangle
        default: return .freehand
        }
    }

    private func defaultStrokeStyle(for shape: InkStroke.Shape) -> InkStroke.Style {
        let key = strokePreferencePrefix(for: shape)
        let defaults = UserDefaults.standard
        let width = defaults.integer(forKey: key + "Width")
        let lineStyle = defaults.string(forKey: key + "LineStyle").flatMap(InkStroke.LineStyle.init(rawValue:))
        return InkStroke.Style(color: palette.selected, width: InkStyleMenu.widths.contains(width) ? width : 4,
                               fill: shape == .rectangle ? rectangleFill : InkStroke.Fill(),
                               lineStyle: lineStyle ?? .solid)
    }

    private var defaultTextStyle: InkText.Style {
        let defaults = UserDefaults.standard
        let size = defaults.integer(forKey: "annotationTextSize")
        let weight = defaults.string(forKey: "annotationTextWeight").flatMap(InkText.Style.Weight.init(rawValue:))
        return InkText.Style(color: palette.selected, size: InkStyleMenu.fontSizes.contains(size) ? size : 22,
                             weight: weight ?? .semibold, italic: defaults.bool(forKey: "annotationTextItalic"))
    }

    private func markIndex(at point: CGPoint) -> Int? {
        marks.indices.reversed().first { marks[$0].contains(point) }
    }

    private func selectMark(_ index: Int?) {
        guard index != selectedMarkIndex else { return }
        for changed in [selectedMarkIndex, index].compactMap({ $0 }) {
            setNeedsDisplay(marks[changed].selectionBounds.insetBy(dx: -2, dy: -2))
        }
        selectedMarkIndex = index
    }

    func copySelectedMark() {
        guard let index = selectedMarkIndex else { return }
        Self.copiedMark = marks[index].duplicate()
    }

    func pasteMark() {
        guard var mark = Self.copiedMark?.duplicate() else { return }
        finishCurrentEdit()
        let original = mark.bounds
        let step: CGFloat = 16
        let dx = original.maxX + step <= bounds.maxX ? step : -step
        let dy = original.minY - step >= bounds.minY ? -step : step
        let x = max(bounds.minX, min(original.minX + dx, bounds.maxX - original.width))
        let y = max(bounds.minY, min(original.minY + dy, bounds.maxY - original.height))
        mark.offset.x += x - original.minX
        mark.offset.y += y - original.minY
        Self.copiedMark?.offset = mark.offset
        record(mark)
        selectMark(marks.count - 1)
        updateCanvasCursor()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        finishErasing()
        let menu = annotationMenu(at: convert(event.locationInWindow, from: nil))
        guard isLaserActive else { return menu }
        let laserMenu = menu ?? NSMenu()
        if !laserMenu.items.isEmpty { laserMenu.addItem(.separator()) }
        InkStyleMenu.addLaserDuration(to: laserMenu, selected: laser.duration) { [weak self] duration in
            self?.laser.duration = duration
        }
        return laserMenu
    }

    private func annotationMenu(at point: CGPoint) -> NSMenu? {
        if let index = markIndex(at: point) {
            if let text = marks[index].ink as? InkText {
                return InkStyleMenu.text(text.style) { [weak self] style in
                    self?.restyleText(at: index, to: style)
                }
            }
            if let stroke = marks[index].ink as? InkStroke {
                return InkStyleMenu.stroke(stroke.style, shape: stroke.shape) { [weak self, weak stroke] style in
                    if let stroke { self?.restyleStroke(stroke, to: style) }
                }
            }
        }
        if tool == .text {
            return InkStyleMenu.text(defaultTextStyle) { [weak self] style in
                self?.storeTextStyle(style)
            }
        }
        if tool == .laser || tool == .eraser { return nil }
        let shape = strokeShape(for: tool)
        let key = strokePreferencePrefix(for: shape)
        return InkStyleMenu.stroke(defaultStrokeStyle(for: shape), shape: shape) { [weak self] style in
            UserDefaults.standard.set(style.width, forKey: key + "Width")
            UserDefaults.standard.set(style.lineStyle.rawValue, forKey: key + "LineStyle")
            if shape == .rectangle { self?.rectangleFill = style.fill }
            self?.palette.select(style.color)
        }
    }

    private func toolColorMenu(for tool: Tool) -> NSMenu? {
        switch tool {
        case .pen, .line, .rectangle:
            let shape = strokeShape(for: tool)
            let style = defaultStrokeStyle(for: shape)
            let key = strokePreferencePrefix(for: shape) + "LineStyle"
            let menu = palette.makeMenu()
            menu.addItem(.separator())
            InkStyleMenu.addLineStyle(to: menu, selected: style.lineStyle, color: style.color) { lineStyle in
                UserDefaults.standard.set(lineStyle.rawValue, forKey: key)
            }
            if shape == .rectangle {
                InkStyleMenu.addFill(to: menu, selected: style.fill) { [weak self] fill in
                    self?.rectangleFill = fill
                }
            }
            return menu
        case .text:
            return InkStyleMenu.colors(selected: textDraft?.style.color ?? palette.selected) { [weak self] color in
                guard let self else { return }
                if let draft = self.textDraft {
                    var style = draft.style
                    style.color = color
                    self.textDraft?.style = style
                    self.applyTextStyle(style, to: draft.editor)
                }
                self.palette.select(color)
            }
        case .laser:
            return InkStyleMenu.colors(selected: laser.color) { [weak self] color in
                guard let self else { return }
                self.laser.color = color
                self.refreshToolbarColor()
            }
        case .eraser:
            return nil
        }
    }

    func refreshToolbarColor() {
        let color = isLaserActive ? laser.color : textDraft?.style.color ?? palette.selected
        toolbar.showColor(color, isLaser: isLaserActive)
    }

    private func restyleStroke(_ stroke: InkStroke, to style: InkStroke.Style) {
        guard stroke.style != style,
              let mark = marks.first(where: { ($0.ink as? InkStroke) === stroke }) else { return }
        finishMarkDrag()
        finishLiveInk()
        history.append(.restyleStroke(stroke, previous: stroke.style))
        stroke.style = style
        setNeedsDisplay(mark.bounds)
        updateCanvasCursor()
    }

    private func restyleText(at index: Int, to style: InkText.Style) {
        guard marks.indices.contains(index) else { return }
        let original = marks[index]
        guard let text = original.ink as? InkText, text.style != style,
              let updated = text.restyled(style, at: original.bounds.origin, within: bounds) else { return }
        finishMarkDrag()
        history.append(.replaceMark(index: index, previous: original))
        marks[index] = Mark(ink: updated)
        setNeedsDisplay(original.selectionBounds.union(marks[index].selectionBounds).insetBy(dx: -2, dy: -2))
        updateCanvasCursor()
    }

    private func storeTextStyle(_ style: InkText.Style) {
        let defaults = UserDefaults.standard
        defaults.set(style.size, forKey: "annotationTextSize")
        defaults.set(style.weight.rawValue, forKey: "annotationTextWeight")
        defaults.set(style.italic, forKey: "annotationTextItalic")
        palette.select(style.color)
    }

    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        guard let draft = textDraft, draft.editor === view else { return menu }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        return InkStyleMenu.text(draft.style, in: menu) { [weak self, weak view] style in
            guard let self, let view, self.textDraft?.editor === view else { return }
            self.textDraft?.style = style
            self.applyTextStyle(style, to: view)
            self.refreshToolbarColor()
        }
    }

    private func applyTextStyle(_ style: InkText.Style, to editor: NSTextView) {
        editor.unmarkText()
        let attributes = style.attributes
        if let storage = editor.textStorage, storage.length > 0 {
            storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        editor.typingAttributes = attributes
        editor.insertionPointColor = style.color.ink
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isLaserActive {
            selectMark(nil)
            laser.press(at: point)
            return
        }
        if tool == .eraser {
            selectMark(nil)
            finishErasing()
            eraserDrag = EraserDrag(lastPoint: point)
            erase(to: point)
            return
        }
        finishMarkDrag()
        let selectsMark = event.modifierFlags.contains(.command)
        if textDraft != nil {
            commitText()
            if !selectsMark { return }
        }
        if selectsMark {
            finishLiveInk()
            let index = markIndex(at: point)
            selectMark(index)
            if let index { markDrag = MarkDrag(index: index, original: marks[index], start: point, lastPoint: point) }
            return
        }
        selectMark(nil)
        if tool == .text {
            if !marks.contains(where: { $0.ink is InkText && $0.bounds.contains(point) }) {
                beginText(at: point)
            }
            return
        }
        let shape = strokeShape(for: tool)
        let stroke = InkStroke(start: point, shape: shape, style: defaultStrokeStyle(for: shape))
        if shape == .freehand { record(Mark(ink: stroke)) }
        live.stroke = stroke
        live.setNeedsDisplay(stroke.tipBounds)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isLaserActive {
            laser.drag(to: point)
            return
        }
        if tool == .eraser {
            erase(to: point)
            return
        }
        if updateMarkDrag(to: point, modifiers: event.modifierFlags) { return }
        if let dirty = live.stroke?.append(point, arrow: event.modifierFlags.contains(.option)) {
            live.setNeedsDisplay(dirty)
        }
    }

    private func updateMarkDrag(to point: CGPoint?, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let drag = markDrag else { return false }
        let point = point ?? drag.lastPoint
        markDrag?.lastPoint = point
        var dx = point.x - drag.start.x
        var dy = point.y - drag.start.y
        if modifiers.contains(.shift) {
            if abs(dx) >= abs(dy) { dy = 0 } else { dx = 0 }
        }
        let originalBounds = drag.original.bounds
        // Existing ink can touch the canvas edge. A grab alone should leave it in place.
        dx = min(max(dx, min(0, bounds.minX - originalBounds.minX)), max(0, bounds.maxX - originalBounds.maxX))
        dy = min(max(dy, min(0, bounds.minY - originalBounds.minY)), max(0, bounds.maxY - originalBounds.maxY))
        let offset = CGPoint(x: drag.original.offset.x + dx, y: drag.original.offset.y + dy)
        if marks[drag.index].offset != offset {
            let previous = marks[drag.index].selectionBounds
            marks[drag.index].offset = offset
            setNeedsDisplay(previous.union(marks[drag.index].selectionBounds).insetBy(dx: -2, dy: -2))
        }
        return true
    }

    func updateModifierPreview(_ modifiers: NSEvent.ModifierFlags) {
        if updateMarkDrag(to: nil, modifiers: modifiers) { return }
        if let dirty = live.stroke?.updateArrow(modifiers.contains(.option)) { live.setNeedsDisplay(dirty) }
    }

    override func mouseUp(with event: NSEvent) {
        if isLaserActive {
            laser.release(at: convert(event.locationInWindow, from: nil))
            return
        }
        mouseDragged(with: event)
        finishMarkDrag()
        finishLiveInk()
        finishErasing()
    }

    private func erase(to point: CGPoint) {
        guard var drag = eraserDrag else { return }
        let start = drag.lastPoint
        drag.lastPoint = point
        let dx = point.x - start.x
        let dy = point.y - start.y
        // Mouse events can skip over narrow marks. Check the path between samples.
        let steps = max(1, Int(ceil(hypot(dx, dy) / 2)))
        let sweptBounds = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                                 width: abs(dx), height: abs(dy)).insetBy(dx: -4, dy: -4)
        for index in marks.indices.reversed() {
            let mark = marks[index]
            guard mark.bounds.intersects(sweptBounds), (0...steps).contains(where: { step in
                let fraction = CGFloat(step) / CGFloat(steps)
                return mark.contains(CGPoint(x: start.x + fraction * dx, y: start.y + fraction * dy))
            }) else { continue }
            if drag.originalMarks == nil { drag.originalMarks = marks }
            marks.remove(at: index)
            setNeedsDisplay(mark.bounds)
        }
        eraserDrag = drag
    }

    func finishErasing() {
        if let original = eraserDrag?.originalMarks { history.append(.removeMarks(original)) }
        eraserDrag = nil
    }

    private func finishMarkDrag() {
        guard let drag = markDrag else { return }
        markDrag = nil
        if marks[drag.index].offset != drag.original.offset {
            history.append(.replaceMark(index: drag.index, previous: drag.original))
        }
    }

    private func record(_ mark: Mark) {
        marks.append(mark)
        history.append(.addMark)
    }

    private func beginText(at point: CGPoint) {
        let size = CGSize(width: min(340, bounds.width - 16), height: min(104, bounds.height - 16))
        guard size.width > 20, size.height > 20 else { return }
        let frame = CGRect(x: min(max(point.x, bounds.minX + 8), bounds.maxX - size.width - 8),
                           y: min(max(point.y - size.height, bounds.minY + 8), bounds.maxY - size.height - 8),
                           width: size.width, height: size.height)
        let scroll = NSTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return }
        scroll.frame = frame
        scroll.borderType = .lineBorder
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.delegate = self
        let style = defaultTextStyle
        applyTextStyle(style, to: editor)
        editor.textContainerInset = InkText.padding
        editor.textContainer?.lineFragmentPadding = 0
        editor.setAccessibilityLabel("화면에 넣을 텍스트")
        addSubview(scroll, positioned: .below, relativeTo: toolbar)
        textDraft = (scroll, editor, style)
        window?.makeFirstResponder(editor)
    }

    func commitText() {
        guard let draft = textDraft else { return }
        draft.editor.unmarkText()
        if let mark = InkText(text: draft.editor.string, style: draft.style,
                              frame: draft.scroll.frame, canvasBounds: bounds) {
            record(Mark(ink: mark))
            setNeedsDisplay(mark.bounds.insetBy(dx: -1, dy: -1))
        }
        cancelText()
    }

    func cancelText() {
        guard let draft = textDraft else { return }
        textDraft = nil
        refreshToolbarColor()
        window?.makeFirstResponder(self)
        draft.scroll.removeFromSuperview()
        updateCanvasCursor()
    }

    private func finishLiveInk() {
        guard let stroke = live.stroke else { return }
        if stroke.shape != .freehand && stroke.hasInk { record(Mark(ink: stroke)) }
        setNeedsDisplay(stroke.bounds)
        discardLiveInk()
    }

    private func discardLiveInk() {
        if let dirty = live.stroke?.bounds { live.setNeedsDisplay(dirty) }
        live.stroke = nil
    }

    func snapshotInk(scale: CGFloat) throws -> CGImage? {
        let shape = live.stroke?.shape == .freehand ? nil : live.stroke
        guard !marks.isEmpty || shape?.hasInk == true else { return nil }
        let width = Int((bounds.width * scale).rounded())
        let height = Int((bounds.height * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CaptureError.imageUnavailable }
        context.scaleBy(x: scale, y: scale)
        for mark in marks { mark.draw(in: context, dirtyRect: bounds) }
        shape?.draw(in: context, dirtyRect: bounds)
        guard let ink = context.makeImage() else { throw CaptureError.imageUnavailable }
        return ink
    }

    func undoLastEdit() {
        if textDraft != nil { cancelText(); return }
        finishErasing()
        finishMarkDrag()
        if let shape = live.stroke, shape.shape != .freehand {
            discardLiveInk()
            if shape.hasInk { return }
        }
        guard let edit = history.popLast() else { return }
        selectMark(nil)
        discardLiveInk()
        switch edit {
        case .addMark: marks.removeLast()
        case .removeMarks(let previous): marks = previous
        case .replaceMark(let index, let previous): marks[index] = previous
        case .restyleStroke(let stroke, let previous): stroke.style = previous
        }
        needsDisplay = true
        updateCanvasCursor()
    }

    func clear() {
        cancelText()
        finishErasing()
        finishMarkDrag()
        discardLiveInk()
        selectMark(nil)
        guard !marks.isEmpty else { return }
        history.append(.removeMarks(marks))
        marks.removeAll()
        needsDisplay = true
        updateCanvasCursor()
    }

    override func draw(_ dirtyRect: NSRect) {
        // A fully transparent area of a macOS window can pass clicks through.
        let background = window?.ignoresMouseEvents == true ? NSColor.clear : NSColor.black.withAlphaComponent(0.01)
        background.setFill()
        dirtyRect.fill(using: .copy)
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            for mark in marks {
                if let stroke = mark.ink as? InkStroke, stroke === live.stroke { continue }
                mark.draw(in: context, dirtyRect: dirtyRect)
            }
            if let index = selectedMarkIndex {
                context.setStrokeColor(NSColor.controlAccentColor.cgColor)
                context.setLineWidth(1.5)
                context.setLineDash(phase: 0, lengths: [4, 3])
                context.stroke(marks[index].selectionBounds)
            }
            context.restoreGState()
        }
    }
}

final class InkPanel: NSPanel {
    let canvas: InkCanvas
    private let palette: PenPalette
    var onCapture: (() -> Void)?
    var onFinish: (() -> Void)?
    var isPaused = false {
        didSet {
            if isPaused { canvas.finishCurrentEdit() }
            ignoresMouseEvents = isPaused
            canvas.toolbar.isHidden = isPaused
            canvas.needsDisplay = true
        }
    }
    override var canBecomeKey: Bool { !isPaused }
    override var canBecomeMain: Bool { false }

    init(on screen: NSScreen, palette: PenPalette) {
        self.palette = palette
        canvas = InkCanvas(palette: palette)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        acceptsMouseMovedEvents = true
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        contentView = canvas
        canvas.toolbar.onAction = { [weak self] in self?.perform($0) }
        isReleasedWhenClosed = false
    }

    private var previousCoalescing: Bool?

    override func becomeKey() {
        super.becomeKey()
        canvas.updateCanvasCursor()
        if previousCoalescing == nil {
            previousCoalescing = NSEvent.isMouseCoalescingEnabled
            NSEvent.isMouseCoalescingEnabled = false
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged {
            canvas.updateModifierPreview(event.modifierFlags)
        }
        super.sendEvent(event)
        switch event.type {
        case .flagsChanged:
            canvas.updateCanvasCursor(modifiers: event.modifierFlags)
        case .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            canvas.updateCanvasCursor(at: event.locationInWindow, modifiers: event.modifierFlags)
        default:
            break
        }
    }

    override func resignKey() {
        canvas.clearLaserTrail()
        canvas.finishErasing()
        if let previousCoalescing {
            NSEvent.isMouseCoalescingEnabled = previousCoalescing
            self.previousCoalescing = nil
        }
        super.resignKey()
    }

    func perform(_ action: ShortcutAction) {
        switch action {
        case .toggle: break
        case .finish: onFinish?()
        case .capture: onCapture?()
        case .pen: canvas.selectTool(.pen)
        case .line: canvas.selectTool(.line)
        case .rectangle: canvas.selectTool(.rectangle)
        case .text: canvas.selectTool(.text)
        case .laser: canvas.selectTool(.laser)
        case .eraser: canvas.selectTool(.eraser)
        case .copy: canvas.copySelectedMark()
        case .paste: canvas.pasteMark()
        case .undo: canvas.undoLastEdit()
        case .clear: canvas.clear()
        case .red: palette.select(.red)
        case .blue: palette.select(.blue)
        case .green: palette.select(.green)
        case .yellow: palette.select(.yellow)
        }
    }
}
