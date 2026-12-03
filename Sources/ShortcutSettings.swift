import AppKit
import Carbon.HIToolbox

final class ShortcutSettings: NSObject, NSWindowDelegate {
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 696),
                         styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let permissionHint = NSTextField(labelWithString: "")
    private var permissionNotice: String?
    private var permissionControls: [AppPermission: (status: NSTextField, request: NSButton)] = [:]
    private var grantedPermissions = AppPermission.granted(from: AppPermission.currentStatus)
    private var permissionProbe: Process?
    private var permissionTimer: Timer?
    private var pendingPermissions: Set<AppPermission> = []
    private var levelBeforePermissionAction: NSWindow.Level?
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

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(stack)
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
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        let reset = NSButton(title: "기본 단축키로 복원", target: self, action: #selector(restoreDefaults))
        reset.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(reset)
        NSLayoutConstraint.activate([
            reset.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            reset.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18)
        ])
        window.center()
    }

    var reset: (() -> String?)?

    func show(warning: String? = nil) {
        levelBeforePermissionAction = nil
        refreshPermissions()
        refresh(warning)
        window.makeKeyAndOrderFront(nil)
        checkPermissions()
    }

    private func addPermissionControls(to stack: NSStackView) {
        let heading = NSTextField(labelWithString: "권한")
        heading.font = .boldSystemFont(ofSize: 13)
        stack.addArrangedSubview(heading)
        for permission in AppPermission.allCases {
            let title = NSTextField(labelWithString: permission.title)
            let status = NSTextField(labelWithString: "")
            status.textColor = .secondaryLabelColor
            let request = NSButton(title: "권한 요청", target: self, action: #selector(requestPermission(_:)))
            let open = NSButton(title: "설정 열기…", target: self, action: #selector(openPermissionSettings(_:)))
            let identifier = NSUserInterfaceItemIdentifier(permission.rawValue)
            request.identifier = identifier
            open.identifier = identifier
            request.setAccessibilityLabel(permission.title + " 권한 요청")
            open.setAccessibilityLabel(permission.title + " 시스템 설정 열기")
            permissionControls[permission] = (status, request)
            let row = NSStackView(views: [title, NSView(), status, request, open])
            row.orientation = .horizontal
            row.alignment = .centerY
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        permissionHint.font = .systemFont(ofSize: 12)
        permissionHint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(permissionHint)
        stack.setCustomSpacing(16, after: permissionHint)
    }

    private func refreshPermissions() {
        for (permission, controls) in permissionControls {
            let isGranted = grantedPermissions.contains(permission)
            controls.status.stringValue = isGranted ? "허용됨" : "허용 필요"
            controls.request.isEnabled = !isGranted
        }
        permissionHint.stringValue = permissionNotice ?? "권한을 허용하면 Lines가 자동으로 다시 열려요."
        permissionHint.isHidden = permissionNotice == nil && permissionControls.values.allSatisfy { !$0.request.isEnabled }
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

    private func prepareForPermissionAction() {
        recording = nil
        refresh()
        // The settings panel can sit above full-screen presentations and system windows.
        if levelBeforePermissionAction == nil { levelBeforePermissionAction = window.level }
        window.level = .normal
    }

    @objc private func requestPermission(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let permission = AppPermission(rawValue: id) else { return }
        prepareForPermissionAction()
        permission.request()
        watchPermission(permission)
    }

    @objc private func openPermissionSettings(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let permission = AppPermission(rawValue: id),
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + permission.rawValue)
        else { return }
        prepareForPermissionAction()
        if NSWorkspace.shared.open(url) {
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
        if let levelBeforePermissionAction {
            window.level = levelBeforePermissionAction
            self.levelBeforePermissionAction = nil
        }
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
