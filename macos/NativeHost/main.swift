import AppKit
import Foundation

// MARK: - Models

struct ProfileEntry: Codable {
    let directory: String
    let name: String
    let email: String?
}

struct LittleChromiumConfig: Codable {
    let browserPath: String?
    let profiles: [ProfileEntry]
}

struct SourceAppRecord: Codable {
    let bundleId: String
    let name: String
    let timestamp: TimeInterval
}

// MARK: - Paths & Logging

let browserTarget: BrowserTarget = {
    let args = Array(CommandLine.arguments.dropFirst())
    var idx = 0
    while idx < args.count {
        let arg = args[idx]
        if arg == "--browser", idx + 1 < args.count {
            if let resolved = BrowserTarget.resolve(identifier: args[idx + 1]) {
                return resolved
            }
            idx += 2
            continue
        }
        if arg.hasPrefix("--browser=") {
            let value = String(arg.dropFirst("--browser=".count))
            if let resolved = BrowserTarget.resolve(identifier: value) {
                return resolved
            }
        }
        idx += 1
    }

    if let envBrowser = ProcessInfo.processInfo.environment["LITTLE_CHROMIUM_BROWSER"],
       let resolved = BrowserTarget.resolve(identifier: envBrowser) {
        return resolved
    }

    if let argv0 = CommandLine.arguments.first, !argv0.isEmpty {
        let parentDir = URL(fileURLWithPath: argv0)
            .standardizedFileURL
            .deletingLastPathComponent()
            .lastPathComponent
        if let resolved = BrowserTarget.resolve(identifier: parentDir) {
            return resolved
        }
    }

    return .chrome
}()

let defaultBrowserPath = browserTarget.defaultExecutablePath
let homeURL: URL = {
    if let envHome = ProcessInfo.processInfo.environment["HOME"], !envHome.isEmpty {
        return URL(fileURLWithPath: envHome)
    }
    return FileManager.default.homeDirectoryForCurrentUser
}()
let supportDirURL = browserTarget.supportDirURL(homeURL: homeURL)
let configURL = supportDirURL.appendingPathComponent("profiles.json")
let lastSourceAppURL = supportDirURL.appendingPathComponent("last-source-app.json")
let lastBoundsURL = supportDirURL.appendingPathComponent("last-bounds.json")
let debugLogURL = supportDirURL.appendingPathComponent("debug.log")
let browserLocalStateURL = browserTarget.localStateURL(homeURL: homeURL)

let ignoredBundlePrefixes = BrowserTarget.ignoredSourceBundlePrefixes

func logDebug(_ message: String) {
    try? FileManager.default.createDirectory(at: supportDirURL, withIntermediateDirectories: true)
    let fmt = ISO8601DateFormatter()
    fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let ts = fmt.string(from: Date())
    let line = "[\(ts)] [host:\(browserTarget.rawValue)] \(message)\n"
    if let existing = try? String(contentsOf: debugLogURL, encoding: .utf8) {
        let lines = existing.split(separator: "\n", omittingEmptySubsequences: false).suffix(120)
        let updated = lines.joined(separator: "\n") + (lines.last?.isEmpty == false ? "\n" : "") + line
        try? updated.write(to: debugLogURL, atomically: true, encoding: .utf8)
    } else {
        try? line.write(to: debugLogURL, atomically: true, encoding: .utf8)
    }
}

// MARK: - Native Messaging Framing

func readExact(_ count: Int, from handle: FileHandle) -> Data? {
    var buffer = Data()
    buffer.reserveCapacity(count)
    while buffer.count < count {
        let chunk = handle.readData(ofLength: count - buffer.count)
        if chunk.isEmpty {
            return nil
        }
        buffer.append(chunk)
    }
    return buffer
}

func readMessage() -> [String: Any]? {
    let stdin = FileHandle.standardInput
    guard let lenData = readExact(4, from: stdin) else { return nil }
    let msgLen = lenData.withUnsafeBytes { ptr -> UInt32 in
        UInt32(littleEndian: ptr.load(as: UInt32.self))
    }
    guard msgLen > 0, msgLen <= 10 * 1024 * 1024 else { return nil }
    guard let body = readExact(Int(msgLen), from: stdin) else { return nil }
    return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
}

func sendMessage(_ payload: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else { return }
    var length = UInt32(data.count).littleEndian
    let header = Data(bytes: &length, count: 4)
    let stdout = FileHandle.standardOutput
    stdout.write(header)
    stdout.write(data)
}

// MARK: - Helpers

func loadBrowserLocalStateProfiles(browserPath: String? = nil) -> [ProfileEntry] {
    let localStateURL = browserTarget.localStateURL(homeURL: homeURL, browserPath: browserPath)
    guard let data = try? Data(contentsOf: localStateURL),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let profile = json["profile"] as? [String: Any],
          let infoCache = profile["info_cache"] as? [String: [String: Any]] else {
        return []
    }
    return infoCache.compactMap { (dir, meta) -> ProfileEntry? in
        if BrowserTarget.isExcludedProfile(directory: dir, metadata: meta) {
            return nil
        }
        let name = (meta["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = (meta["user_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProfileEntry(
            directory: dir,
            name: (name?.isEmpty == false ? name! : dir),
            email: (email?.isEmpty == false ? email : nil)
        )
    }.sorted { lhs, rhs in
        if lhs.directory == "Default" { return true }
        if rhs.directory == "Default" { return false }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }
}

func loadConfig() -> LittleChromiumConfig {
    if let data = try? Data(contentsOf: configURL),
       let cfg = try? JSONDecoder().decode(LittleChromiumConfig.self, from: data) {
        let filtered = cfg.profiles.filter {
            !BrowserTarget.isExcludedProfile(directory: $0.directory, metadata: [:])
        }
        if !filtered.isEmpty {
            return LittleChromiumConfig(
                browserPath: cfg.browserPath ?? defaultBrowserPath,
                profiles: filtered
            )
        }
    }
    return LittleChromiumConfig(browserPath: defaultBrowserPath, profiles: loadBrowserLocalStateProfiles())
}

func isValidHttpURL(_ urlString: String) -> Bool {
    let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return lower.hasPrefix("http://") || lower.hasPrefix("https://")
}

func isAllowedSourceBundle(_ bundleId: String) -> Bool {
    guard bundleId.count >= 2 && bundleId.count <= 180 else { return false }
    let allowedChars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
    guard bundleId.unicodeScalars.allSatisfy({ allowedChars.contains($0) }) else { return false }
    for prefix in ignoredBundlePrefixes {
        if bundleId == prefix || bundleId.hasPrefix(prefix + ".") {
            return false
        }
    }
    return true
}

func readLastSourceApp(maxAge: TimeInterval) -> SourceAppRecord? {
    guard let data = try? Data(contentsOf: lastSourceAppURL),
          let rec = try? JSONDecoder().decode(SourceAppRecord.self, from: data),
          isAllowedSourceBundle(rec.bundleId) else {
        return nil
    }
    if maxAge > 0 && (Date().timeIntervalSince1970 - rec.timestamp) > maxAge {
        return nil
    }
    return rec
}

func activateAppFast(bundleId: String) -> String {
    let workspace = NSWorkspace.shared
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
    guard !running.isEmpty else {
        return ""
    }

    let appURL = running.first?.bundleURL ?? workspace.urlForApplication(withBundleIdentifier: bundleId)

    let attemptActivation = {
        if let appURL {
            let conf = NSWorkspace.OpenConfiguration()
            conf.activates = true
            conf.createsNewApplicationInstance = false
            let sem = DispatchSemaphore(value: 0)
            workspace.openApplication(at: appURL, configuration: conf) { _, _ in
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 1.5)
        } else {
            running.first?.activate(options: [.activateAllWindows])
        }
    }

    let retryDelays: [TimeInterval] = [0.0, 0.14, 0.30]
    var front = ""
    for (idx, delay) in retryDelays.enumerated() {
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        attemptActivation()
        Thread.sleep(forTimeInterval: 0.03)
        front = workspace.frontmostApplication?.bundleIdentifier ?? ""
        logDebug("restoreSourceApp attempt\(idx + 1) \(bundleId) front=\(front)")
        if front == bundleId {
            break
        }
    }
    return front
}

// MARK: - Message Dispatch

func handleMessage(_ msg: [String: Any]) -> [String: Any] {
    let action = (msg["action"] as? String) ?? ""

    switch action {
    case "ping":
        return ["ok": true, "version": "2.2.0-swift", "browser": browserTarget.rawValue]

    case "saveLastBounds":
        if let bounds = msg["bounds"] as? [String: Any],
           let left = bounds["left"] as? NSNumber,
           let top = bounds["top"] as? NSNumber,
           let width = bounds["width"] as? NSNumber,
           let height = bounds["height"] as? NSNumber {
            let payload: [String: Int] = [
                "left": left.intValue,
                "top": top.intValue,
                "width": width.intValue,
                "height": height.intValue
            ]
            try? FileManager.default.createDirectory(at: supportDirURL, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: []) {
                try? data.write(to: lastBoundsURL, options: .atomic)
            }
        } else {
            try? FileManager.default.removeItem(at: lastBoundsURL)
        }
        return ["ok": true]

    case "listProfiles":
        let cfg = loadConfig()
        let arr: [[String: Any]] = cfg.profiles.map { p in
            var dict: [String: Any] = ["directory": p.directory, "name": p.name]
            if let email = p.email { dict["email"] = email }
            return dict
        }
        return ["ok": true, "profiles": arr]

    case "getLastSourceApp":
        if let rec = readLastSourceApp(maxAge: 30.0) {
            logDebug("getLastSourceApp -> \(rec.bundleId)")
            return [
                "ok": true,
                "sourceApp": [
                    "bundleId": rec.bundleId,
                    "name": rec.name,
                    "timestamp": rec.timestamp
                ]
            ]
        }
        logDebug("getLastSourceApp -> nil")
        return ["ok": true, "sourceApp": NSNull()]

    case "restoreSourceApp":
        var bundleId = ((msg["bundleId"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if bundleId.isEmpty, let rec = readLastSourceApp(maxAge: 1800.0) {
            bundleId = rec.bundleId
        }
        guard isAllowedSourceBundle(bundleId) else {
            logDebug("restoreSourceApp rejected bundleId=\(bundleId)")
            return ["ok": false, "error": "Invalid or ignored bundleId"]
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        guard !running.isEmpty else {
            logDebug("restoreSourceApp skipped (not running): \(bundleId)")
            return ["ok": true, "restored": false, "reason": "not-running"]
        }
        let front = activateAppFast(bundleId: bundleId)
        return ["ok": true, "restored": true, "bundleId": bundleId, "frontmost": front]

    case "openInProfile":
        let url = ((msg["url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let profileDir = ((msg["profileDirectory"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = (msg["mode"] as? String) ?? "popup"

        guard isValidHttpURL(url) else {
            return ["ok": false, "error": "Only http/https URLs are supported."]
        }
        guard !profileDir.isEmpty else {
            return ["ok": false, "error": "Missing profileDirectory."]
        }

        let cfg = loadConfig()
        let allowedDirs = Set(cfg.profiles.map { $0.directory } + loadBrowserLocalStateProfiles(browserPath: cfg.browserPath).map { $0.directory })
        if !allowedDirs.isEmpty && !allowedDirs.contains(profileDir) {
            return ["ok": false, "error": "Unknown browser profile: \(profileDir)"]
        }

        let browserPath = cfg.browserPath ?? defaultBrowserPath
        guard FileManager.default.isExecutableFile(atPath: browserPath) else {
            return ["ok": false, "error": "Browser binary not found at \(browserPath)"]
        }

        let args: [String] = (mode == "normal")
            ? ["--profile-directory=\(profileDir)", url]
            : ["--profile-directory=\(profileDir)", "--app=\(url)"]

        let result = ChromiumIPC.open(
            browserPath: browserPath,
            argumentsList: [args],
            homeURL: homeURL
        )
        if let err = result.spawnError {
            return ["ok": false, "error": err]
        }
        let fallbackInfo = result.fallbackReason.map { " fallback=\($0)" } ?? ""
        logDebug("openInProfile method=\(result.method.rawValue) ms=\(result.elapsedMs)\(fallbackInfo) profile=\(profileDir) mode=\(mode)")
        return ["ok": true]

    default:
        return ["ok": false, "error": "Unknown action: \(action)"]
    }
}

// MARK: - Main Loop

// Pre-warm NSWorkspace while waiting on stdin so restoreSourceApp executes in <2ms
_ = NSWorkspace.shared

while let msg = readMessage() {
    let resp = handleMessage(msg)
    sendMessage(resp)
}
