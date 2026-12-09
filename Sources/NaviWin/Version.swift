import Foundation
import WinSDK
import NaviCore

/// Which Navi this is: its version (the Mac's, so testers can compare), and how it was
/// installed: the MSIX, a portable folder (the beta zip), or a development build.
enum AppVersion {
    static let number = "0.6.0"
    static let stage = "beta"
    /// The build, as the Mac's CFBundleVersion; raised for each beta handed out.
    static let build = 7

    enum Kind { case installed, portable, development }
    static var kind: Kind {
        if LoginItem.isPackaged { return .installed }
        return CommandLine.arguments[0].lowercased().contains(#"\.build\"#) ? .development : .portable
    }

    /// "installed", "portable" or "development build".
    static var kindName: String {
        switch kind {
        case .installed: return "installed"
        case .portable: return "portable"
        case .development: return "development build"
        }
    }

    /// "0.4.0 beta (5) · portable", for the log.
    static var label: String { "\(number) \(stage) (\(build)) · \(kindName)" }
}

/// "Report a problem…": a new GitHub issue with the version, Windows and the kind of
/// connection filled in, and nothing else. Nothing is sent until they press Submit there.
enum ReportProblem {
    static let repo = "https://github.com/remodivito/navi"

    static func body() -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let connection = Settings.shared.backend == .cli ? "Claude Code" : "API key"
        return """
        **What happened**


        **What you expected**


        **How to make it happen again (if you know)**


        ---
        Navi \(AppVersion.label) · Windows \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · \(connection)
        """
    }

    static var url: URL? {
        var c = URLComponents(string: repo + "/issues/new")!
        c.queryItems = [URLQueryItem(name: "labels", value: "bug"), URLQueryItem(name: "body", value: body())]
        return c.url
    }

    static func open() {
        guard let url else { return }
        _ = ShellExecuteW(nil, Array("open".utf16) + [0], Array(url.absoluteString.utf16) + [0], nil, nil, SW_SHOWNORMAL)
        trace("Report a problem: opened a new issue page.")
    }
}
