import CoreGraphics

enum AppPermission: String, CaseIterable {
    case scroll = "Privacy_Accessibility"
    case capture = "Privacy_ScreenCapture"

    static let statusArgument = "--permission-status"

    var title: String {
        switch self {
        case .scroll: return "스크롤"
        case .capture: return "화면 캡처"
        }
    }

    private var flag: Int32 {
        switch self {
        case .scroll: return 1
        case .capture: return 2
        }
    }

    private var isGranted: Bool {
        switch self {
        case .scroll: return CGPreflightPostEventAccess()
        case .capture: return CGPreflightScreenCaptureAccess()
        }
    }

    static var currentStatus: Int32 {
        allCases.filter(\.isGranted).reduce(0) { $0 | $1.flag }
    }

    static func granted(from status: Int32) -> Set<Self> {
        Set(allCases.filter { status & $0.flag != 0 })
    }

    func request() {
        switch self {
        case .scroll: _ = CGRequestPostEventAccess()
        case .capture: _ = CGRequestScreenCaptureAccess()
        }
    }
}
