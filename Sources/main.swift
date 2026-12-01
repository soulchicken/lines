import AppKit

if CommandLine.arguments.dropFirst().first == AppPermission.statusArgument {
    exit(AppPermission.currentStatus)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
