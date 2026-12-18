import Foundation

enum BrowserTarget: String, CaseIterable {
    case chrome = "chrome"
    case egoLite = "ego-lite"

    static func resolve(identifier: String?) -> BrowserTarget? {
        guard let raw = identifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        switch raw {
        case "chrome", "google-chrome", "google_chrome":
            return .chrome
        case "ego-lite", "ego_lite", "egolite", "ego":
            return .egoLite
        default:
            return nil
        }
    }

    static func resolve(fromExecutablePath path: String) -> BrowserTarget? {
        if path.contains("/ego lite.app/") {
            return .egoLite
        }
        if path.contains("/Google Chrome.app/")
            || path.contains("/Google Chrome Beta.app/")
            || path.contains("/Google Chrome Canary.app/")
            || path.contains("/Google Chrome Dev.app/") {
            return .chrome
        }
        return nil
    }

    var displayName: String {
        switch self {
        case .chrome: return "Google Chrome"
        case .egoLite: return "ego lite"
        }
    }

    var appBaseName: String {
        switch self {
        case .chrome: return "Little Chrome"
        case .egoLite: return "Little Ego"
        }
    }

    var defaultExecutablePath: String {
        switch self {
        case .chrome: return "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        case .egoLite: return "/Applications/ego lite.app/Contents/MacOS/ego lite"
        }
    }

    var userDataRelativePath: String {
        switch self {
        case .chrome: return "Library/Application Support/Google/Chrome"
        case .egoLite: return "Library/Application Support/Citro Labs/ego lite"
        }
    }

    var supportSubdirectoryName: String {
        rawValue
    }

    func supportDirURL(homeURL: URL) -> URL {
        homeURL
            .appendingPathComponent("Library/Application Support/LittleChromium")
            .appendingPathComponent(supportSubdirectoryName)
    }

    func localStateURL(homeURL: URL, browserPath: String? = nil) -> URL {
        if let path = browserPath,
           let userDataDir = ChromiumIPC.userDataDirectory(forBrowserPath: path, homeURL: homeURL) {
            return userDataDir.appendingPathComponent("Local State")
        }
        return homeURL
            .appendingPathComponent(userDataRelativePath)
            .appendingPathComponent("Local State")
    }

    static let ignoredSourceBundlePrefixes: [String] = [
        "dev.sno0ow.little-chromium",
        "dev.sno0ow.little-chrome",
        "dev.sno0ow.little-ego",
        "com.google.Chrome",
        "com.citrolabs.ego.lite"
    ]

    /// Returns true for internal/hidden Chromium profiles that should never appear in profile lists.
    static func isExcludedProfile(directory: String, metadata: [String: Any]) -> Bool {
        if directory == "Ego Auth" || directory == "Guest Profile" || directory == "System Profile" {
            return true
        }
        if let omitted = metadata["is_omitted_from_profile_list"] as? Bool, omitted {
            return true
        }
        return false
    }
}
