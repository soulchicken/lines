import AppKit
import Carbon.HIToolbox
import ServiceManagement

final class ShortcutSettings: NSObject, NSWindowDelegate {
    private final class SettingsStack: NSStackView {
        override var isFlipped: Bool { true }
    }

    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 696),
                         styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let loginItem = SMAppService.mainApp
    private let loginSwitch = NSSwitch()
    private let loginHint = NSTextField(labelWithString: "")
    private let loginSettings = NSButton(title: "로그인 항목 열기…", target: nil, action: nil)
    private let permissionHint = NSTextField(labelWithString: "")
    private var permissionNotice: String?
    private var permissionControls: [AppPermission: (status: NSStackView, action: NSButton)] = [:]
    private var grantedPermissions = AppPermission.granted(from: AppPermission.currentStatus)
    private var requestedPermissions: Set<AppPermission> = []
    private var permissionProbe: Process?
    private var permissionTimer: Timer?
    private var pendingPermissions: Set<AppPermission> = []
    private var levelBeforeSystemAction: NSWindow.Level?
    private var buttons: [ShortcutAction: NSButton] = [:]
    private(set) var recording: ShortcutAction?
    private let binding: (ShortcutAction) -> KeyBinding
    private let assign: (ShortcutAction, KeyBinding) -> String?
    var onClose: (() -> Void)?
    var onPermissionGranted: (() -> Void)?

    init(binding: @escaping (ShortcutAction) -> KeyBinding,
         assign: @escaping (ShortcutAction, KeyBinding) -> String?) {
        self.binding = binding
        self.assign = assign
        super.init()
        window.title = "Lines 설정"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self

        let stack = SettingsStack()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = stack
        content.addSubview(scroll)
        addLoginControls(to: stack)
        addPermissionControls(to: stack)
        for action in ShortcutAction.allCases {
            if action == .toggle || action == .pen {
                let heading = NSTextField(labelWithString: action == .toggle ? "모든 앱에서" : "필기 중")
                heading.font = .boldSystemFont(ofSize: 13)
                stack.addArrangedSubview(heading)
            }
            let title = NSTextField(labelWithString: action.title)
            let button = NSButton(title: "", target: self, action: #selector(startRecording(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            button.setAccessibilityLabel(action.title + " 단축키 변경")
            buttons[action] = button
            let row = NSStackView(views: [title, NSView(), button])
            row.orientation = .horizontal
            row.alignment = .centerY
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            button.widthAnchor.constraint(equalToConstant: 132).isActive = true
            if action == .toggle { stack.setCustomSpacing(16, after: row) }
        }
        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        stack.setCustomSpacing(14, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(message)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        let reset = NSButton(title: "기본 단축키로 복원", target: self, action: #selector(restoreDefaults))
        reset.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(reset)
        NSLayoutConstraint.activate([
            reset.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            reset.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            scroll.trailingAnchor.constraint(equalTo: reset.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            scroll.bottomAnchor.constraint(equalTo: reset.topAnchor, constant: -8)
        ])
        window.center()
    }

    var reset: (() -> String?)?

    func show(warning: String? = nil) {
        levelBeforeSystemAction = nil
        refreshLoginItem()
        refreshPermissions()
        refresh(warning)
        window.makeKeyAndOrderFront(nil)
        checkPermissions()
    }

    private func addLoginControls(to stack: NSStackView) {
        let heading = NSTextField(labelWithString: "일반")
        heading.font = .boldSystemFont(ofSize: 13)
        stack.addArrangedSubview(heading)

        let title = NSTextField(labelWithString: "로그인 시 실행")
        loginSwitch.target = self
        loginSwitch.action = #selector(changeLoginItem)
        loginSwitch.setAccessibilityLabel(title.stringValue)
        loginSettings.target = self
        loginSettings.action = #selector(openLoginSettings)
        let row = NSStackView(views: [title, NSView(), loginSettings, loginSwitch])
        row.alignment = .centerY
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        loginHint.font = .systemFont(ofSize: 12)
        loginHint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(loginHint)
        stack.setCustomSpacing(16, after: row)
        stack.setCustomSpacing(16, after: loginHint)
    }

    private func refreshLoginItem(error: String? = nil) {
        let status = loginItem.status
        let needsApproval = status == .requiresApproval
        loginSwitch.state = status == .enabled || needsApproval ? .on : .off
        loginSettings.isHidden = !needsApproval
        loginHint.stringValue = error ?? (needsApproval ? "시스템 설정에서 Lines를 허용하면 로그인 시 실행돼요." : "")
        loginHint.isHidden = loginHint.stringValue.isEmpty
    }

    @objc private func changeLoginItem() {
        do {
            if loginSwitch.state == .on {
                try loginItem.register()
            } else {
                try loginItem.unregister()
            }
            refreshLoginItem()
        } catch {
            NSLog("Could not change the Lines login item: %@", error.localizedDescription)
            let notice = loginItem.status == .requiresApproval && loginSwitch.state == .on
                ? nil : "로그인 시 실행 설정을 변경할 수 없어요."
            refreshLoginItem(error: notice)
        }
    }

    @objc private func openLoginSettings() {
        prepareForSystemAction()
        SMAppService.openSystemSettingsLoginItems()
    }

    private func addPermissionControls(to stack: NSStackView) {
        let heading = NSTextField(labelWithString: "권한")
        heading.font = .boldSystemFont(ofSize: 13)
        stack.addArrangedSubview(heading)
        for permission in AppPermission.allCases {
            let title = NSTextField(labelWithString: permission.title)
            let check = NSImageView()
            check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
            check.contentTintColor = .systemGreen
            let statusLabel = NSTextField(labelWithString: "캡처 가능")
            statusLabel.textColor = .secondaryLabelColor
            let status = NSStackView(views: [check, statusLabel])
            status.alignment = .centerY
            status.spacing = 5
            let action = NSButton(title: "허용하기…", target: self, action: #selector(allowPermission(_:)))
            action.identifier = NSUserInterfaceItemIdentifier(permission.rawValue)
            permissionControls[permission] = (status, action)
            let row = NSStackView(views: [title, NSView(), status, action])
            row.alignment = .centerY
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
            stack.setCustomSpacing(16, after: row)
        }
        permissionHint.font = .systemFont(ofSize: 12)
        permissionHint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(permissionHint)
        stack.setCustomSpacing(16, after: permissionHint)
    }

    private func refreshPermissions() {
        for (permission, controls) in permissionControls {
            let isGranted = grantedPermissions.contains(permission)
            let didRequest = requestedPermissions.contains(permission)
            controls.status.isHidden = !isGranted
            controls.action.isHidden = isGranted
            controls.action.title = didRequest ? "시스템 설정 열기…" : "허용하기…"
            controls.action.setAccessibilityLabel(permission.title + " · " + controls.action.title)
        }
        permissionHint.stringValue = permissionNotice ?? (requestedPermissions.contains(.capture)
            ? "승인 창이 보이지 않으면 시스템 설정에서 Lines를 허용하세요."
            : "화면을 이미지로 저장하려면 권한이 필요해요.")
        permissionHint.isHidden = permissionNotice == nil && grantedPermissions.contains(.capture)
    }

    func showPermissionHint(_ text: String) {
        permissionNotice = text
        refreshPermissions()
    }

    private func watchPermission(_ permission: AppPermission) {
        if !grantedPermissions.contains(permission) { pendingPermissions.insert(permission) }
        if permissionTimer == nil, !pendingPermissions.isEmpty {
            permissionTimer = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(checkPermissions),
                                                   userInfo: nil, repeats: true)
        }
        checkPermissions()
    }

    private func stopWatchingPermissions() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        pendingPermissions.removeAll()
    }

    @objc private func checkPermissions() {
        guard window.isVisible else { stopWatchingPermissions(); return }
        guard permissionProbe == nil, let executable = Bundle.main.executableURL else { return }
        // Quartz can keep the running app's permission results cached until it exits.
        let probe = Process()
        probe.executableURL = executable
        probe.arguments = [AppPermission.statusArgument]
        probe.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            let exited = finished.terminationReason == .exit
            DispatchQueue.main.async {
                guard let self else { return }
                self.permissionProbe = nil
                guard exited, status == 0 || status == AppPermission.captureGrantedStatus else {
                    self.stopWatchingPermissions()
                    self.showPermissionHint("권한 상태를 확인할 수 없어요. Lines를 다시 열어 주세요.")
                    return
                }
                let granted = AppPermission.granted(from: status)
                let newlyGranted = granted.subtracting(self.grantedPermissions)
                self.grantedPermissions = granted
                self.requestedPermissions.subtract(granted)
                self.pendingPermissions.subtract(granted)
                if self.pendingPermissions.isEmpty { self.stopWatchingPermissions() }
                self.refreshPermissions()
                if !newlyGranted.isEmpty { self.onPermissionGranted?() }
            }
        }
        do {
            try probe.run()
            permissionProbe = probe
        } catch {
            stopWatchingPermissions()
            showPermissionHint("권한 상태를 확인할 수 없어요. Lines를 다시 열어 주세요.")
        }
    }

    private func prepareForSystemAction() {
        recording = nil
        refresh()
        // The settings panel can sit above full-screen presentations and system windows.
        if levelBeforeSystemAction == nil { levelBeforeSystemAction = window.level }
        window.level = .normal
    }

    @objc private func allowPermission(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let permission = AppPermission(rawValue: id) else { return }
        permissionNotice = nil
        prepareForSystemAction()
        if requestedPermissions.insert(permission).inserted {
            permission.request()
            refreshPermissions()
            watchPermission(permission)
        } else {
            openPermissionSettings(permission)
        }
    }

    private func openPermissionSettings(_ permission: AppPermission) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + permission.rawValue)
        else { return }
        if NSWorkspace.shared.open(url) {
            refreshPermissions()
            watchPermission(permission)
        } else {
            showPermissionHint("시스템 설정에서 개인정보 보호 및 보안을 여세요.")
        }
    }

    private func refresh(_ notice: String? = nil) {
        for (action, button) in buttons {
            button.title = recording == action ? "키를 누르세요…" : binding(action).label
        }
        message.stringValue = notice ?? (recording == nil
            ? "바꿀 단축키를 클릭한 뒤 새 키를 누르세요."
            : "새 단축키를 누르세요. Esc를 누르면 취소합니다.")
    }

    @objc private func startRecording(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let action = ShortcutAction(rawValue: id) else { return }
        recording = recording == action ? nil : action
        refresh()
    }

    func record(_ key: KeyBinding) {
        guard let recording else { return }
        if let error = assign(recording, key) {
            refresh(error)
        } else {
            self.recording = nil
            refresh()
        }
    }

    func handle(_ event: NSEvent) -> Bool {
        guard recording != nil else { return false }
        if event.isARepeat { return true }
        if let key = KeyBinding(event: event) {
            if key.code == UInt32(kVK_Escape) && key.modifiers == 0 {
                recording = nil
                refresh()
            } else {
                record(key)
            }
        }
        return true
    }

    @objc private func restoreDefaults() {
        recording = nil
        refresh(reset?())
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let levelBeforeSystemAction {
            window.level = levelBeforeSystemAction
            self.levelBeforeSystemAction = nil
        }
        refreshLoginItem()
        checkPermissions()
    }

    func windowDidResignKey(_ notification: Notification) {
        recording = nil
        refresh()
    }

    func windowWillClose(_ notification: Notification) {
        recording = nil
        stopWatchingPermissions()
        onClose?()
    }
}
