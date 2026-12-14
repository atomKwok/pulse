import Foundation

enum ApplicationLocationHealth: Equatable, Sendable {
    case applications(URL)
    case userApplications(URL)
    case other(URL)
    case unbundled(URL)
    case translocated(URL)

    var bundleURL: URL {
        switch self {
        case .applications(let url),
             .userApplications(let url),
             .other(let url),
             .unbundled(let url),
             .translocated(let url):
            return url
        }
    }
}

enum LaunchAtLoginHealth: Equatable, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
    case unavailable(String)
}

enum SetupHealthClassifier {
    static func applicationLocation(
        bundleURL: URL,
        homeDirectory: URL
    ) -> ApplicationLocationHealth {
        let bundle = bundleURL.standardizedFileURL
        if bundle.pathComponents.contains("AppTranslocation") {
            return .translocated(bundle)
        }
        guard bundle.pathExtension.lowercased() == "app" else {
            return .unbundled(bundle)
        }

        let systemApplications = URL(fileURLWithPath: "/Applications", isDirectory: true)
            .standardizedFileURL.path
        let userApplications = homeDirectory
            .appendingPathComponent("Applications", isDirectory: true)
            .standardizedFileURL.path
        if bundle.path.hasPrefix(systemApplications + "/") {
            return .applications(bundle)
        }
        if bundle.path.hasPrefix(userApplications + "/") {
            return .userApplications(bundle)
        }
        return .other(bundle)
    }
}
