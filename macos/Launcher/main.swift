import AppKit
import CoreGraphics
import Foundation

// MARK: - Models

struct ProfileEntry: Codable, Equatable {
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

struct WindowBounds: Codable {
    let left: Int
    let top: Int
    let width: Int
    let height: Int
}

// MARK: - Config, Source App Capture & Browser Launching

enum BrowserLauncher {
    static let browserTarget: BrowserTarget = {
        let info = Bundle.main.infoDictionary
        if let id = info?["LittleChromiumBrowser"] as? String,
           let resolved = BrowserTarget.resolve(identifier: id) {
            return resolved
        }
        if let path = info?["LittleChromiumBrowserPath"] as? String,
           let resolved = BrowserTarget.resolve(fromExecutablePath: path) {
            return resolved
        }
        return .chrome
    }()

    static let configuredBrowserPath: String? = {
        guard let raw = Bundle.main.infoDictionary?["LittleChromiumBrowserPath"] as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }()

    static var defaultBrowserPath: String {
        configuredBrowserPath ?? browserTarget.defaultExecutablePath
    }

    static let ignoredSourceBundlePrefixes = BrowserTarget.ignoredSourceBundlePrefixes

    static var supportDirURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let custom = Bundle.main.infoDictionary?["LittleChromiumSupportDir"] as? String {
            let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if trimmed.hasPrefix("/") {
                    return URL(fileURLWithPath: trimmed)
                }
                if trimmed.hasPrefix("~/") {
                    return home.appendingPathComponent(String(trimmed.dropFirst(2)))
                }
                return home.appendingPathComponent("Library/Application Support").appendingPathComponent(trimmed)
            }
        }
        return browserTarget.supportDirURL(homeURL: home)
    }

    static var configURL: URL {
        supportDirURL.appendingPathComponent("profiles.json")
    }

    static var lastSourceAppURL: URL {
        supportDirURL.appendingPathComponent("last-source-app.json")
    }

    static var lastBoundsURL: URL {
        supportDirURL.appendingPathComponent("last-bounds.json")
    }

    static var debugLogURL: URL {
        supportDirURL.appendingPathComponent("debug.log")
    }

    static var browserLocalStateURL: URL {
        browserTarget.localStateURL(
            homeURL: FileManager.default.homeDirectoryForCurrentUser,
            browserPath: configuredBrowserPath
        )
    }

    static func log(_ message: String) {
        try? FileManager.default.createDirectory(at: supportDirURL, withIntermediateDirectories: true)
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let ts = fmt.string(from: Date())
        let line = "[\(ts)] [launcher:\(browserTarget.rawValue)] \(message)\n"
        if let existing = try? String(contentsOf: debugLogURL, encoding: .utf8) {
            let lines = existing.split(separator: "\n", omittingEmptySubsequences: false).suffix(120)
            let updated = lines.joined(separator: "\n") + (lines.last?.isEmpty == false ? "\n" : "") + line
            try? updated.write(to: debugLogURL, atomically: true, encoding: .utf8)
        } else {
            try? line.write(to: debugLogURL, atomically: true, encoding: .utf8)
        }
    }

    static func loadConfig() -> LittleChromiumConfig {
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
        return LittleChromiumConfig(browserPath: defaultBrowserPath, profiles: loadAllBrowserProfiles())
    }

    static func loadAllBrowserProfiles() -> [ProfileEntry] {
        guard let data = try? Data(contentsOf: browserLocalStateURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = json["profile"] as? [String: Any],
              let infoCache = profile["info_cache"] as? [String: [String: Any]] else {
            return [ProfileEntry(directory: "Default", name: "Default", email: nil)]
        }

        let entries = infoCache.compactMap { (dir, meta) -> ProfileEntry? in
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

        return entries.isEmpty
            ? [ProfileEntry(directory: "Default", name: "Default", email: nil)]
            : entries
    }

    static func isIgnoredSourceBundle(_ bundleId: String) -> Bool {
        for prefix in ignoredSourceBundlePrefixes {
            if bundleId == prefix || bundleId.hasPrefix(prefix + ".") {
                return true
            }
        }
        return false
    }

    static func detectCurrentSourceApp() -> SourceAppRecord? {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.activationPolicy == .regular,
           let bid = front.bundleIdentifier,
           !isIgnoredSourceBundle(bid) {
            return SourceAppRecord(
                bundleId: bid,
                name: front.localizedName ?? bid,
                timestamp: Date().timeIntervalSince1970
            )
        }

        // Fallback: inspect visible on-screen normal windows top-to-bottom (requires no special permissions)
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        if let windowList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] {
            for info in windowList {
                let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
                guard layer == 0 else { continue }

                let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
                guard alpha > 0.01 else { continue }

                if let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                   let w = boundsDict["Width"] as? Double,
                   let h = boundsDict["Height"] as? Double,
                   (w < 100 || h < 100) {
                    continue
                }

                guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                      let runningApp = NSRunningApplication(processIdentifier: pid),
                      runningApp.activationPolicy == .regular,
                      let bid = runningApp.bundleIdentifier,
                      !isIgnoredSourceBundle(bid) else {
                    continue
                }
                return SourceAppRecord(
                    bundleId: bid,
                    name: runningApp.localizedName ?? bid,
                    timestamp: Date().timeIntervalSince1970
                )
            }
        }
        return nil
    }

    static func saveSourceApp(_ record: SourceAppRecord?) {
        guard let record else {
            log("saveSourceApp: nil (no source app detected)")
            return
        }
        let freshRecord = SourceAppRecord(
            bundleId: record.bundleId,
            name: record.name,
            timestamp: Date().timeIntervalSince1970
        )
        try? FileManager.default.createDirectory(at: supportDirURL, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(freshRecord) {
            try? data.write(to: lastSourceAppURL, options: .atomic)
            log("saveSourceApp: \(freshRecord.bundleId) (\(freshRecord.name))")
        }
    }

    static func loadLastBounds() -> WindowBounds? {
        guard let data = try? Data(contentsOf: lastBoundsURL),
              let b = try? JSONDecoder().decode(WindowBounds.self, from: data),
              b.width >= 300, b.height >= 250 else {
            return nil
        }
        return b
    }

    @MainActor
    static func open(urls: [URL], profileDirectory: String, openInNormalWindow: Bool, browserPath: String? = nil) {
        let executablePath = browserPath ?? loadConfig().browserPath ?? defaultBrowserPath
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            log("Browser binary not executable at \(executablePath)")
            return
        }

        let savedBounds = openInNormalWindow ? nil : loadLastBounds()
        let argumentsList: [[String]] = urls.map { url in
            if openInNormalWindow {
                return [
                    "--profile-directory=\(profileDirectory)",
                    url.absoluteString
                ]
            } else {
                var args = [
                    "--profile-directory=\(profileDirectory)",
                    "--app=\(url.absoluteString)"
                ]
                if let b = savedBounds {
                    args.append("--window-position=\(b.left),\(b.top)")
                    args.append("--window-size=\(b.width),\(b.height)")
                }
                return args
            }
        }

        let result = ChromiumIPC.open(
            browserPath: executablePath,
            argumentsList: argumentsList,
            onBrowserRunning: { runningBrowser in
                if #available(macOS 14.0, *) {
                    NSApp.yieldActivation(to: runningBrowser)
                }
            }
        )
        let fallbackInfo = result.fallbackReason.map { " fallback=\($0)" } ?? ""
        log("Launched browser method=\(result.method.rawValue) ms=\(result.elapsedMs)\(fallbackInfo) profile=\(profileDirectory) normal=\(openInNormalWindow) count=\(urls.count)")
    }
}

// MARK: - Picker Row View

@MainActor
final class ProfileRowView: NSView {
    let index: Int
    let profile: ProfileEntry
    var onSelect: ((Int, Bool) -> Void)?
    var onHover: ((Int) -> Void)?

    private let highlightLayerView = NSView()
    private let keycapView = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private var trackingAreaRef: NSTrackingArea?

    var isSelected: Bool = false {
        didSet { updateAppearance() }
    }

    init(index: Int, profile: ProfileEntry) {
        self.index = index
        self.profile = profile
        super.init(frame: .zero)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    private func setupUI() {
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        highlightLayerView.wantsLayer = true
        highlightLayerView.layer?.cornerRadius = 10
        highlightLayerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(highlightLayerView)

        let avatar = makeAvatarView(name: profile.name, index: index)

        let nameLabel = NSTextField(labelWithString: profile.name)
        nameLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        let subText = profile.email ?? profile.directory
        let subLabel = NSTextField(labelWithString: subText)
        subLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [nameLabel, subLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1.5
        textStack.translatesAutoresizingMaskIntoConstraints = false

        keycapView.wantsLayer = true
        keycapView.layer?.cornerRadius = 6
        keycapView.layer?.borderWidth = 0.75
        keycapView.isHidden = index >= 9
        keycapView.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.stringValue = index < 9 ? "\(index + 1)" : ""
        badgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        badgeLabel.textColor = .secondaryLabelColor
        badgeLabel.alignment = .center
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        keycapView.addSubview(badgeLabel)

        addSubview(avatar)
        addSubview(textStack)
        addSubview(keycapView)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 48),

            highlightLayerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            highlightLayerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            highlightLayerView.topAnchor.constraint(equalTo: topAnchor),
            highlightLayerView.bottomAnchor.constraint(equalTo: bottomAnchor),

            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            avatar.widthAnchor.constraint(equalToConstant: 30),
            avatar.heightAnchor.constraint(equalToConstant: 30),

            textStack.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 11),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: keycapView.leadingAnchor, constant: -10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            keycapView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            keycapView.centerYAnchor.constraint(equalTo: centerYAnchor),
            keycapView.widthAnchor.constraint(equalToConstant: 22),
            keycapView.heightAnchor.constraint(equalToConstant: 22),

            badgeLabel.centerXAnchor.constraint(equalTo: keycapView.centerXAnchor),
            badgeLabel.centerYAnchor.constraint(equalTo: keycapView.centerYAnchor)
        ])

        updateAppearance()
    }

    private func makeAvatarView(name: String, index: Int) -> NSView {
        let palette: [NSColor] = [
            NSColor(srgbRed: 0.24, green: 0.52, blue: 0.97, alpha: 1.0),
            NSColor(srgbRed: 0.14, green: 0.72, blue: 0.52, alpha: 1.0),
            NSColor(srgbRed: 0.96, green: 0.54, blue: 0.19, alpha: 1.0),
            NSColor(srgbRed: 0.64, green: 0.36, blue: 0.93, alpha: 1.0),
            NSColor(srgbRed: 0.91, green: 0.31, blue: 0.45, alpha: 1.0)
        ]

        let circle = NSView()
        circle.wantsLayer = true
        circle.layer?.cornerRadius = 15
        circle.layer?.backgroundColor = palette[index % palette.count].cgColor
        circle.layer?.borderWidth = 0.75
        circle.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        circle.translatesAutoresizingMaskIntoConstraints = false

        let initial = String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
        let letter = NSTextField(labelWithString: initial.isEmpty ? "?" : initial)
        letter.font = NSFont.systemFont(ofSize: 13.5, weight: .bold)
        letter.textColor = .white
        letter.alignment = .center
        letter.translatesAutoresizingMaskIntoConstraints = false

        circle.addSubview(letter)
        NSLayoutConstraint.activate([
            letter.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
            letter.centerYAnchor.constraint(equalTo: circle.centerYAnchor)
        ])
        return circle
    }

    private func updateAppearance() {
        if isSelected {
            highlightLayerView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
            highlightLayerView.layer?.borderWidth = 0.75
            highlightLayerView.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor
            keycapView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            keycapView.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.32).cgColor
            badgeLabel.textColor = .controlAccentColor
        } else {
            highlightLayerView.layer?.backgroundColor = NSColor.clear.cgColor
            highlightLayerView.layer?.borderWidth = 0
            highlightLayerView.layer?.borderColor = NSColor.clear.cgColor
            keycapView.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            keycapView.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.11).cgColor
            badgeLabel.textColor = .secondaryLabelColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(index)
    }

    override func mouseDown(with event: NSEvent) {
        // Trigger on mouseDown so first-click immediately works even without prior activation
        let openNormal = event.modifierFlags.contains(.command)
        onSelect?(index, openNormal)
    }
}

// MARK: - First-Click Button

@MainActor
final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }
}

// MARK: - Floating Picker Window (NSWindow avoids NSPanel hidesOnDeactivate pitfall)

@MainActor
final class PickerWindow: NSWindow {
    var onKeyAction: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if let handler = onKeyAction, handler(event) {
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
final class ProfilePickerController: NSObject {
    private let urls: [URL]
    private let config: LittleChromiumConfig
    let sourceApp: SourceAppRecord?
    private let onComplete: (Bool) -> Void

    private var displayedProfiles: [ProfileEntry] = []
    private var extraProfiles: [ProfileEntry] = []
    private var showingAllProfiles = false

    private var window: PickerWindow?
    private var rowViews: [ProfileRowView] = []
    private var selectedIndex: Int = 0
    private var completed = false
    private var shownAt: Date = .distantPast
    private var anchoredOrigin: NSPoint?
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?

    init(urls: [URL], config: LittleChromiumConfig, sourceApp: SourceAppRecord?, onComplete: @escaping (Bool) -> Void) {
        self.urls = urls
        self.config = config
        self.sourceApp = sourceApp
        self.onComplete = onComplete
        super.init()

        let configuredDirs = Set(config.profiles.map { $0.directory })
        let allProfiles = BrowserLauncher.loadAllBrowserProfiles()
        self.displayedProfiles = config.profiles
        self.extraProfiles = allProfiles.filter { !configuredDirs.contains($0.directory) }
    }

    func show() {
        shownAt = Date()
        rebuildWindow()
        installEventMonitors()
    }

    func dismissWithoutTerminating() {
        completed = true
        removeEventMonitors()
        window?.orderOut(nil)
        window = nil
    }

    private func installEventMonitors() {
        removeEventMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.completed, let win = self.window else { return }
                // Ignore clicks within 0.4s of opening so the originating link click cannot dismiss the picker
                if Date().timeIntervalSince(self.shownAt) < 0.4 {
                    return
                }
                let clickLoc = NSEvent.mouseLocation
                if !win.frame.contains(clickLoc) {
                    self.finish(didLaunchBrowser: false)
                }
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, !self.completed else { return event }
            if self.handleKeyDown(event) {
                return nil
            }
            return event
        }
    }

    private func removeEventMonitors() {
        if let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
    }

    private func rebuildWindow() {
        let profiles = showingAllProfiles ? (displayedProfiles + extraProfiles) : displayedProfiles
        let hasExtraButton = !showingAllProfiles && !extraProfiles.isEmpty

        let width: CGFloat = 304
        let headerHeight: CGFloat = 38
        let extraButtonHeight: CGFloat = hasExtraButton ? 30 : 0
        let rowHeight: CGFloat = 48
        let rowSpacing: CGFloat = 4
        let listHeight = CGFloat(profiles.count) * rowHeight + CGFloat(max(0, profiles.count - 1)) * rowSpacing
        let totalHeight = headerHeight + 1 + 8 + listHeight + extraButtonHeight + 10

        let isInitialShow = (window == nil)
        let origin: NSPoint
        if let prevOrigin = anchoredOrigin, let prevWin = window {
            let prevTop = prevOrigin.y + prevWin.frame.height
            origin = NSPoint(x: prevOrigin.x, y: max(16, prevTop - totalHeight))
        } else {
            origin = computeOrigin(panelSize: NSSize(width: width, height: totalHeight))
            anchoredOrigin = origin
        }

        let oldWin = window

        let newWin = PickerWindow(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: totalHeight)),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        newWin.level = .floating
        newWin.hidesOnDeactivate = false
        newWin.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        newWin.isOpaque = false
        newWin.backgroundColor = .clear
        newWin.hasShadow = true
        newWin.isReleasedWhenClosed = false

        let visualEffect = NSVisualEffectView(frame: NSRect(origin: .zero, size: NSSize(width: width, height: totalHeight)))
        visualEffect.material = .popover
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 16
        visualEffect.layer?.masksToBounds = true
        visualEffect.layer?.borderWidth = 0.75
        visualEffect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.32).cgColor

        let globeImageView = NSImageView()
        if let globeImg = NSImage(systemSymbolName: "globe", accessibilityDescription: nil) {
            globeImageView.image = globeImg
            globeImageView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            globeImageView.contentTintColor = .secondaryLabelColor
        }
        globeImageView.translatesAutoresizingMaskIntoConstraints = false

        let previewText = formatURLPreview(urls.first)
        let urlLabel = NSTextField(labelWithString: previewText)
        urlLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        urlLabel.textColor = .secondaryLabelColor
        urlLabel.lineBreakMode = .byTruncatingMiddle
        urlLabel.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = FirstClickButton(title: "", target: self, action: #selector(handleCloseClicked))
        if let xImg = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close") {
            closeBtn.image = xImg
            closeBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            closeBtn.contentTintColor = .tertiaryLabelColor
        } else {
            closeBtn.title = "✕"
        }
        closeBtn.isBordered = false
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.24).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = rowSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false

        selectedIndex = min(selectedIndex, max(0, profiles.count - 1))
        rowViews = profiles.enumerated().map { idx, prof in
            let row = ProfileRowView(index: idx, profile: prof)
            row.isSelected = (idx == selectedIndex)
            row.onHover = { [weak self] hoveredIndex in
                self?.updateSelection(hoveredIndex)
            }
            row.onSelect = { [weak self] chosenIndex, openNormal in
                self?.choose(index: chosenIndex, openInNormalWindow: openNormal)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return row
        }

        visualEffect.addSubview(globeImageView)
        visualEffect.addSubview(urlLabel)
        visualEffect.addSubview(closeBtn)
        visualEffect.addSubview(divider)
        visualEffect.addSubview(stack)

        NSLayoutConstraint.activate([
            globeImageView.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 14),
            globeImageView.centerYAnchor.constraint(equalTo: visualEffect.topAnchor, constant: headerHeight / 2),
            globeImageView.widthAnchor.constraint(equalToConstant: 14),
            globeImageView.heightAnchor.constraint(equalToConstant: 14),

            urlLabel.leadingAnchor.constraint(equalTo: globeImageView.trailingAnchor, constant: 7),
            urlLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeBtn.leadingAnchor, constant: -8),
            urlLabel.centerYAnchor.constraint(equalTo: globeImageView.centerYAnchor),

            closeBtn.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -10),
            closeBtn.centerYAnchor.constraint(equalTo: globeImageView.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 22),
            closeBtn.heightAnchor.constraint(equalToConstant: 22),

            divider.topAnchor.constraint(equalTo: visualEffect.topAnchor, constant: headerHeight),
            divider.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 12),
            divider.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -12),
            divider.heightAnchor.constraint(equalToConstant: 1),

            stack.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -8)
        ])

        if hasExtraButton {
            let showMoreBtn = FirstClickButton(title: "Show other profiles (+\(extraProfiles.count))", target: self, action: #selector(handleShowAllProfiles))
            showMoreBtn.isBordered = false
            showMoreBtn.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            showMoreBtn.contentTintColor = .secondaryLabelColor
            showMoreBtn.translatesAutoresizingMaskIntoConstraints = false
            visualEffect.addSubview(showMoreBtn)

            NSLayoutConstraint.activate([
                showMoreBtn.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 6),
                showMoreBtn.centerXAnchor.constraint(equalTo: visualEffect.centerXAnchor),
                showMoreBtn.heightAnchor.constraint(equalToConstant: 24)
            ])
        }

        newWin.contentView = visualEffect
        newWin.onKeyAction = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }

        self.window = newWin
        oldWin?.orderOut(nil)

        if isInitialShow {
            newWin.alphaValue = 0.0
        }

        // Force activation even when launched from another foreground app (e.g. Slack)
        // so both first-click and immediate keyboard shortcuts (1, 2, Enter, Esc) work right away.
        NSApp.activate(ignoringOtherApps: true)
        newWin.orderFrontRegardless()
        newWin.makeKeyAndOrderFront(nil)

        if isInitialShow {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.11
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                newWin.animator().alphaValue = 1.0
            }
        }
    }

    @objc private func handleCloseClicked() {
        finish(didLaunchBrowser: false)
    }

    @objc private func handleShowAllProfiles() {
        showingAllProfiles = true
        shownAt = Date()
        rebuildWindow()
    }

    private func computeOrigin(panelSize: NSSize) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var x = mouse.x - panelSize.width / 2
        var y = mouse.y - panelSize.height + 24

        let margin: CGFloat = 16
        x = max(visible.minX + margin, min(x, visible.maxX - panelSize.width - margin))
        y = max(visible.minY + margin, min(y, visible.maxY - panelSize.height - margin))
        return NSPoint(x: x, y: y)
    }

    private func formatURLPreview(_ url: URL?) -> String {
        guard let url else { return "URL" }
        let host = url.host ?? url.absoluteString
        let path = url.path == "/" ? "" : url.path
        let extra = urls.count > 1 ? " (+\(urls.count - 1))" : ""
        return "\(host)\(path)\(extra)"
    }

    private func updateSelection(_ index: Int) {
        guard index >= 0 && index < rowViews.count else { return }
        selectedIndex = index
        for (i, row) in rowViews.enumerated() {
            row.isSelected = (i == selectedIndex)
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let openNormal = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 53: // Esc
            finish(didLaunchBrowser: false)
            return true
        case 126: // Up arrow
            let next = (selectedIndex - 1 + rowViews.count) % rowViews.count
            updateSelection(next)
            return true
        case 125: // Down arrow
            let next = (selectedIndex + 1) % rowViews.count
            updateSelection(next)
            return true
        case 48: // Tab
            let delta = event.modifierFlags.contains(.shift) ? -1 : 1
            let next = (selectedIndex + delta + rowViews.count) % rowViews.count
            updateSelection(next)
            return true
        case 36, 76: // Return / Enter
            choose(index: selectedIndex, openInNormalWindow: openNormal)
            return true
        default:
            if let chars = event.charactersIgnoringModifiers,
               chars.count == 1,
               let digit = Int(chars),
               digit >= 1 && digit <= rowViews.count {
                choose(index: digit - 1, openInNormalWindow: openNormal)
                return true
            }
            return false
        }
    }

    private func choose(index: Int, openInNormalWindow: Bool) {
        let profiles = showingAllProfiles ? (displayedProfiles + extraProfiles) : displayedProfiles
        guard index >= 0 && index < profiles.count else { return }
        let profile = profiles[index]
        removeEventMonitors()
        window?.orderOut(nil)
        if !openInNormalWindow {
            BrowserLauncher.saveSourceApp(sourceApp)
        }
        BrowserLauncher.open(
            urls: urls,
            profileDirectory: profile.directory,
            openInNormalWindow: openInNormalWindow,
            browserPath: config.browserPath
        )
        finish(didLaunchBrowser: true)
    }

    private func finish(didLaunchBrowser: Bool) {
        guard !completed else { return }
        completed = true
        removeEventMonitors()
        window?.orderOut(nil)
        window = nil
        if !didLaunchBrowser {
            NSApp.hide(nil)
        }
        onComplete(didLaunchBrowser)
    }
}

// MARK: - App Delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var handledAnyURL = false
    private var exitTimer: Timer?
    private var pickerController: ProfilePickerController?
    private var initialSourceApp: SourceAppRecord?

    private var mode: String {
        (Bundle.main.infoDictionary?["LittleChromiumMode"] as? String) ?? "picker"
    }

    private var fixedProfileDirectory: String? {
        let dir = Bundle.main.infoDictionary?["LittleChromiumProfileDirectory"] as? String
        return (dir?.isEmpty == false) ? dir : nil
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        initialSourceApp = BrowserLauncher.detectCurrentSourceApp()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if initialSourceApp == nil {
            initialSourceApp = BrowserLauncher.detectCurrentSourceApp()
        }

        let cliURLs = CommandLine.arguments.dropFirst().compactMap { arg -> URL? in
            if arg.hasPrefix("-") { return nil }
            guard let url = URL(string: arg),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" || scheme == "file" else {
                return nil
            }
            return url
        }

        if !cliURLs.isEmpty {
            handleURLs(cliURLs)
            return
        }

        scheduleExitIfIdle(delay: 0.6)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let webURLs = urls.filter {
            guard let scheme = $0.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https" || scheme == "file"
        }
        guard !webURLs.isEmpty else { return }
        handleURLs(webURLs)
    }

    private func handleURLs(_ urls: [URL]) {
        handledAnyURL = true
        exitTimer?.invalidate()
        exitTimer = nil

        // Prefer fresh source app detection; fall back to previous/initial if our own picker was active
        let freshSource = BrowserLauncher.detectCurrentSourceApp()
        let sourceApp = freshSource ?? pickerController?.sourceApp ?? initialSourceApp
        initialSourceApp = nil

        if mode == "direct", let profileDir = fixedProfileDirectory {
            BrowserLauncher.saveSourceApp(sourceApp)
            BrowserLauncher.open(urls: urls, profileDirectory: profileDir, openInNormalWindow: false)
            scheduleTerminate(delay: 0.25)
            return
        }

        // Replace any existing picker cleanly (never spawn duplicate pickers)
        pickerController?.dismissWithoutTerminating()
        pickerController = nil

        let config = BrowserLauncher.loadConfig()
        pickerController = ProfilePickerController(urls: urls, config: config, sourceApp: sourceApp) { [weak self] didLaunchBrowser in
            self?.pickerController = nil
            if didLaunchBrowser {
                // Wait until the browser finishes creating & focusing the --app window before exiting
                self?.scheduleTerminate(delay: 0.65)
            } else {
                // Cancelled via Esc / close button / outside click: exit immediately so source app regains focus with 0ms delay
                NSApp.terminate(nil)
            }
        }
        pickerController?.show()
    }

    private func scheduleExitIfIdle(delay: TimeInterval) {
        exitTimer?.invalidate()
        exitTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.handledAnyURL else { return }
                NSApp.terminate(nil)
            }
        }
    }

    private func scheduleTerminate(delay: TimeInterval) {
        exitTimer?.invalidate()
        exitTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pickerController == nil else { return }
                NSApp.terminate(nil)
            }
        }
    }
}

// MARK: - Entrypoint

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
