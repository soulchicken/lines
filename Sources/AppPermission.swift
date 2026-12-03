import CoreGraphics

enum AppPermission: String, CaseIterable {
    case capture = "Privacy_ScreenCapture"

    static let statusArgument = "--permission-status"

    var title: String { "화면 캡처" }

    static let captureGrantedStatus: Int32 = 2

    static var currentStatus: Int32 {
        CGPreflightScreenCaptureAccess() ? captureGrantedStatus : 0
    }

    static func granted(from status: Int32) -> Set<Self> {
        status == captureGrantedStatus ? [.capture] : []
    }

    func request() {
        _ = CGRequestScreenCaptureAccess()
    }
}
