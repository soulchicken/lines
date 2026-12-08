import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var isCapturing = false
    private var restartAfterPermissionGrant = false
    private let laserItem = NSMenuItem()
    private let captureItem = NSMenuItem()
    private let toggleItem = NSMenuItem()
    private let warningItem = NSMenuItem(title: "전역 단축키를 설정에서 변경하세요.", action: nil, keyEquivalent: "")
    private var editItems: [ShortcutAction: NSMenuItem] = [:]
    private let palette = PenPalette()
    private var shortcuts = Shortcuts()
    private var settings: ShortcutSettings?
    private var inputMonitor: Any?
    private var statusItem: NSStatusItem!
    private(set) var panel: InkPanel?
    private var appBeforeFinishConfirmation: NSRunningApplication?
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var hotKeyID: UInt32 = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        toggleItem.target = self
        toggleItem.action = #selector(toggleInk)
        menu.addItem(toggleItem)
        menu.addItem(warningItem)
        laserItem.target = self
        laserItem.action = #selector(toggleLaser)
        menu.addItem(laserItem)
        captureItem.target = self
        captureItem.action = #selector(captureScreen)
        menu.addItem(captureItem)
        menu.addItem(.separator())
        let colors = menu.addItem(withTitle: "펜 색상", action: nil, keyEquivalent: "")
        colors.submenu = palette.makeMenu()
        palette.onChange = { [weak self] in self?.updateStatus() }
        for action in [ShortcutAction.undo, .clear, .finish] {
            editItems[action] = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "설정…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Lines 종료", action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "q").target = NSApp
        statusItem.menu = menu
        _ = registerToggle(shortcuts[.toggle])
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown { return self.handleKey(event) ? nil : event }
            guard let panel = self.panel, let sheet = panel.attachedSheet, event.window === panel else { return event }
            panel.endSheet(sheet, returnCode: .cancel)
            return nil
        }
        updateStatus()
        if CommandLine.arguments.contains("--show-settings") { openSettings() }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let window = event.window ?? NSApp.keyWindow else { return false }
        if let panel, let sheet = panel.attachedSheet, window === panel || window === sheet {
            if window === panel { return true }
            if let key = KeyBinding(event: event), key.modifiers == 0,
               key.code == UInt32(kVK_Return) || key.code == UInt32(kVK_ANSI_KeypadEnter) {
                // An AppKit destructive button does not get the default Return action.
                if !event.isARepeat { panel.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
                return true
            }
            return event.isARepeat && event.keyCode == UInt16(kVK_Escape)
        }
        let inSettings = window === settings?.window
        if inSettings, settings?.handle(event) == true { return true }
        guard inSettings || (window === panel && panel?.isPaused == false && panel?.isVisible == true),
              let key = KeyBinding(event: event) else { return false }
        if let canvas = panel?.canvas, let editor = canvas.textEditor, window.firstResponder === editor {
            // Leave typing, text editing and input method composition to AppKit.
            guard !editor.hasMarkedText() else { return false }
            if key.sameKeys(as: KeyBinding(kVK_Escape, "Esc")) {
                canvas.cancelText()
                return true
            }
            if key.modifiers == UInt32(cmdKey), key.code == UInt32(kVK_Return) || key.code == UInt32(kVK_ANSI_KeypadEnter) {
                canvas.commitText()
                return true
            }
            if key.opensSettings { openSettings(); return true }
            if key.modifiers & UInt32(cmdKey) != 0, shortcuts.action(for: key) == .capture {
                captureScreen()
                return true
            }
            return false
        }
        if key.opensSettings {
            openSettings()
            return true
        }
        if inSettings {
            if key.sameKeys(as: KeyBinding(kVK_ANSI_W, "W", cmdKey)) {
                settings?.window.close()
                return true
            }
            return false
        }
        let action = shortcuts.action(for: key)
        if action == nil, key.sameKeys(as: KeyBinding(kVK_ANSI_Grave, "`")) {
            if !event.isARepeat { toggleInk() }
            return true
        }
        guard let action, action != .toggle else { return false }
        if action == .finish {
            if !event.isARepeat, let panel { confirmFinishInk(in: panel) }
        } else if !event.isARepeat || action != .paste {
            panel?.perform(action)
        }
        return true
    }

    @objc private func openSettings() {
        guard !isCapturing, panel?.attachedSheet == nil else { return }
        panel?.canvas.commitText()
        if settings == nil {
            let controller = ShortcutSettings(binding: { [unowned self] in self.shortcuts[$0] },
                                              assign: { [unowned self] in self.assign($0, $1) })
            controller.reset = { [unowned self] in
                self.apply(Shortcuts(loadSaved: false), retryGlobal: true)
            }
            controller.onClose = { [weak self] in self?.showInkPanel() }
            controller.onPermissionGranted = { [weak self] in self?.permissionWasGranted() }
            settings = controller
        }
        panel?.orderOut(nil)
        settings?.window.level = panel == nil ? .floating : .screenSaver
        settings?.show(warning: hotKey == nil ? "전역 단축키를 등록할 수 없어요. 다른 조합을 선택하세요." : nil)
    }

    private func assign(_ action: ShortcutAction, _ key: KeyBinding) -> String? {
        if key.opensSettings { return "⌘,는 설정 열기에 사용됩니다." }
        if action == .toggle && key.modifiers & UInt32(cmdKey | optionKey | controlKey) == 0 {
            return "전역 단축키에는 ⌘, ⌥, ⌃ 중 하나를 포함하세요."
        }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && shortcuts[$0].sameKeys(as: key) }) {
            return "이미 ‘" + other.title + "’에 지정된 단축키입니다."
        }
        var updated = shortcuts
        updated[action] = key
        return apply(updated, retryGlobal: action == .toggle)
    }

    private func apply(_ updated: Shortcuts, retryGlobal: Bool) -> String? {
        if !updated[.toggle].sameKeys(as: shortcuts[.toggle]) || (retryGlobal && hotKey == nil) {
            guard registerToggle(updated[.toggle]) else {
                return "전역 단축키를 등록할 수 없어요. 다른 조합을 선택하세요."
            }
        }
        shortcuts = updated
        shortcuts.persist()
        updateStatus()
        return nil
    }

    @objc func toggleInk() {
        guard !isCapturing, panel?.attachedSheet == nil else { return }
        settings?.window.orderOut(nil)
        if let panel {
            panel.isPaused.toggle()
            if panel.isPaused { panel.orderOut(nil) }
        } else {
            let pointer = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main
            else { return }
            let overlay = InkPanel(on: screen, palette: palette)
            overlay.onFinish = { [weak self] in self?.finishInk() }
            overlay.onCapture = { [weak self] in self?.captureScreen() }
            overlay.canvas.onToolChange = { [weak self] in self?.updateStatus() }
            panel = overlay
        }
        updateStatus()
        showInkPanel()
    }

    @objc private func toggleLaser() {
        guard !isCapturing, panel?.attachedSheet == nil else { return }
        if panel == nil || panel?.isPaused == true {
            toggleInk()
        } else if panel?.isVisible == false {
            settings?.window.orderOut(nil)
            showInkPanel()
        }
        panel?.canvas.toggleLaser()
    }

    @objc private func captureScreen() {
        let screen = panel?.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard !isCapturing, panel?.attachedSheet == nil, let screen,
              let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return }
        isCapturing = true
        panel?.canvas.commitText()
        let restorePanel = panel?.isVisible == true
        Task { @MainActor in
            defer {
                isCapturing = false
                if restorePanel { showInkPanel() }
                restartIfReady()
            }
            do {
                let ink = try panel?.canvas.snapshotInk(scale: screen.backingScaleFactor)
                if restorePanel { panel?.orderOut(nil) }
                let image = try await ScreenCapture.image(displayID: display.uint32Value, ink: ink)
                if let url = ScreenCapture.chooseDestination() {
                    try await Task.detached { try ScreenCapture.writePNG(image, to: url) }.value
                }
            } catch {
                let alert = NSAlert()
                let failure = error as NSError
                if failure.domain == SCStreamErrorDomain && failure.code == SCStreamError.Code.userDeclined.rawValue {
                    alert.messageText = "화면 캡처 권한을 확인해 주세요."
                    alert.informativeText = """
                        macOS 권한 요청이 열려 있으면 그 창에서 허용하세요.

                        이미 허용했는데도 캡처가 막히면 시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 녹음에서 기존 Lines 항목을 제거하고 현재 Lines.app을 추가하세요.

                        허용한 뒤 Lines를 종료하고 다시 열어 캡처하세요.
                        """
                    // The system can still be presenting the permission prompt when this error arrives.
                    alert.window.level = .normal
                } else {
                    alert.messageText = "화면 캡처를 저장할 수 없어요."
                    alert.informativeText = error.localizedDescription
                    alert.window.level = .screenSaver
                }
                alert.runModal()
            }
        }
    }

    private func showInkPanel() {
        guard let panel else { return }
        if panel.isPaused {
            panel.orderFrontRegardless()
            return
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel.canvas)
    }

    private func confirmFinishInk(in panel: InkPanel) {
        // AppKit activates Lines for the sheet. Remember where to return when ink ends.
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        if frontmostApp != .current { appBeforeFinishConfirmation = frontmostApp }
        let alert = NSAlert()
        alert.messageText = "정말 끌까요?"
        alert.informativeText = "필기를 마치면 화면의 필기 내용이 지워집니다."
        alert.addButton(withTitle: "필기 마치기").hasDestructiveAction = true
        let keepDrawing = alert.addButton(withTitle: "계속 필기")
        keepDrawing.keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: panel) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.finishInk() }
        }
    }

    private func finishInk() {
        panel?.orderOut(nil)
        panel = nil
        if let appBeforeFinishConfirmation, NSWorkspace.shared.frontmostApplication == .current {
            NSApp.yieldActivation(to: appBeforeFinishConfirmation)
            appBeforeFinishConfirmation.activate()
        }
        appBeforeFinishConfirmation = nil
        updateStatus()
        restartIfReady()
    }

    private func permissionWasGranted() {
        restartAfterPermissionGrant = true
        if panel != nil {
            settings?.showPermissionHint("권한을 받았어요. 필기를 마치면 Lines를 다시 열어요.")
        }
        restartIfReady()
    }

    private func restartIfReady() {
        guard restartAfterPermissionGrant, panel == nil, !isCapturing else { return }
        restartAfterPermissionGrant = false
        let restart = Process()
        restart.executableURL = URL(fileURLWithPath: "/bin/sh")
        restart.arguments = ["-c", """
            while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.1; done
            exec /usr/bin/open "$2" --args --show-settings
            """, "lines-restart", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do {
            try restart.run()
            NSApp.terminate(nil)
        } catch {
            settings?.showPermissionHint("자동으로 다시 열 수 없어요. Lines를 다시 열어 주세요.")
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard let panel else { return }
        if let sheet = panel.attachedSheet { panel.endSheet(sheet, returnCode: .cancel) }
        finishInk()
    }

    private func updateStatus() {
        let active = panel?.isPaused == false
        let label = active ? "필기 일시 정지" : (panel == nil ? "필기 시작" : "필기 계속")
        toggleItem.title = hotKey == nil ? label : label + "    " + shortcuts[.toggle].label
        warningItem.isHidden = hotKey != nil
        let isLaserActive = panel?.canvas.isLaserActive == true
        laserItem.title = isLaserActive ? "펜으로 전환    " + shortcuts[.pen].label
            : "레이저 포인터" + (active ? "    " + shortcuts[.laser].label : "")
        captureItem.title = "화면 캡처…" + (active ? "    " + shortcuts[.capture].label : "")
        for (action, item) in editItems { item.title = shortcuts[action].label + "   " + action.title }
        palette.shortcutLabels = [.red: shortcuts[.red].label, .blue: shortcuts[.blue].label,
                                  .green: shortcuts[.green].label, .yellow: shortcuts[.yellow].label]
        if let canvas = panel?.canvas {
            canvas.toolbar.refresh(tool: canvas.tool, shortcuts: shortcuts)
            canvas.refreshToolbarColor()
        }
        statusItem.button?.image = Self.statusImage(active: active)
        statusItem.button?.setAccessibilityLabel("Lines · " + label)
        statusItem.button?.toolTip = "Lines · " + toggleItem.title
    }

    private static func statusImage(active: Bool) -> NSImage? {
        guard let pen = NSImage(named: "MenuPen") else {
            return NSImage(systemSymbolName: active ? "pencil.circle.fill" : "pencil.circle",
                           accessibilityDescription: nil)
        }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            pen.draw(in: rect)
            if active {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: 13, y: 1, width: 4, height: 4)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private func installHandler() -> Bool {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var received = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &received)
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            guard result == noErr, received.signature == 0x4C494E45, received.id == delegate.hotKeyID
            else { return OSStatus(eventNotHandledErr) }
            if let settings = delegate.settings, settings.window.isKeyWindow, settings.recording != nil {
                settings.record(delegate.shortcuts[.toggle])
            } else {
                delegate.toggleInk()
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }

    private func registerToggle(_ key: KeyBinding) -> Bool {
        guard handler != nil || installHandler() else { return false }
        var replacement: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x4C494E45, id: hotKeyID &+ 1)
        // Reserve the new combination before releasing the working shortcut.
        guard RegisterEventHotKey(key.code, key.modifiers, id, GetApplicationEventTarget(),
                                  OptionBits(kEventHotKeyExclusive), &replacement) == noErr else { return false }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = replacement
        hotKeyID = id.id
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}
