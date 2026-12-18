import AppKit
import Darwin
import Foundation

enum ChromiumLaunchMethod: String {
    case ipc
    case spawn
}

struct ChromiumLaunchResult {
    let method: ChromiumLaunchMethod
    let elapsedMs: Int
    let fallbackReason: String?
    let spawnError: String?
}

enum ChromiumIPC {
    static func userDataDirectory(forBrowserPath browserPath: String, homeURL: URL) -> URL? {
        let appSupport = homeURL.appendingPathComponent("Library/Application Support")
        if browserPath.contains("/Google Chrome.app/") {
            return appSupport.appendingPathComponent("Google/Chrome")
        }
        if browserPath.contains("/Google Chrome Beta.app/") {
            return appSupport.appendingPathComponent("Google/Chrome Beta")
        }
        if browserPath.contains("/Google Chrome Canary.app/") {
            return appSupport.appendingPathComponent("Google/Chrome Canary")
        }
        if browserPath.contains("/Google Chrome Dev.app/") {
            return appSupport.appendingPathComponent("Google/Chrome Dev")
        }
        if browserPath.contains("/ego lite.app/") {
            return appSupport.appendingPathComponent("Citro Labs/ego lite")
        }
        return nil
    }

    /// Sends command-line arguments directly to an already-running Chromium instance over its
    /// ProcessSingleton Unix domain socket (`SingletonSocket`), avoiding `posix_spawn` of the
    /// browser binary (which can stall for 5+ seconds on macOS Gatekeeper / syspolicyd cache misses
    /// and always pays dyld/framework load overhead).
    static func open(
        browserPath: String,
        argumentsList: [[String]],
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        onBrowserRunning: ((NSRunningApplication) -> Void)? = nil
    ) -> ChromiumLaunchResult {
        let start = DispatchTime.now().uptimeNanoseconds

        var fallbackReason: String?
        if let userDataDir = userDataDirectory(forBrowserPath: browserPath, homeURL: homeURL) {
            switch sendAllViaSingletonSocket(
                userDataDir: userDataDir,
                browserPath: browserPath,
                argumentsList: argumentsList,
                onBrowserRunning: onBrowserRunning
            ) {
            case .success:
                let ms = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                return ChromiumLaunchResult(method: .ipc, elapsedMs: ms, fallbackReason: nil, spawnError: nil)
            case .failure(let reason):
                fallbackReason = reason.message
            }
        } else {
            fallbackReason = "unsupported-browser-path"
        }

        let spawnErr = spawnBrowser(browserPath: browserPath, argumentsList: argumentsList)
        let ms = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        return ChromiumLaunchResult(method: .spawn, elapsedMs: ms, fallbackReason: fallbackReason, spawnError: spawnErr)
    }

    private struct IPCError: Error {
        let message: String
    }

    private static func sendAllViaSingletonSocket(
        userDataDir: URL,
        browserPath: String,
        argumentsList: [[String]],
        onBrowserRunning: ((NSRunningApplication) -> Void)?
    ) -> Result<Void, IPCError> {
        let fm = FileManager.default

        // 1. Verify SingletonLock points to a live browser process
        let lockPath = userDataDir.appendingPathComponent("SingletonLock").path
        guard let lockTarget = try? fm.destinationOfSymbolicLink(atPath: lockPath),
              let dashIdx = lockTarget.lastIndex(of: "-"),
              let pid = pid_t(lockTarget[lockTarget.index(after: dashIdx)...]),
              pid > 0 else {
            return .failure(IPCError(message: "no-singleton-lock"))
        }

        if kill(pid, 0) != 0 && errno != EPERM {
            return .failure(IPCError(message: "stale-lock-pid-\(pid)"))
        }

        guard let runningApp = NSRunningApplication(processIdentifier: pid),
              !runningApp.isTerminated else {
            return .failure(IPCError(message: "browser-not-running"))
        }

        // 2. Resolve SingletonSocket symlink target
        let socketLinkPath = userDataDir.appendingPathComponent("SingletonSocket").path
        guard let rawSocketTarget = try? fm.destinationOfSymbolicLink(atPath: socketLinkPath),
              !rawSocketTarget.isEmpty else {
            return .failure(IPCError(message: "no-singleton-socket"))
        }

        let socketPath: String
        if rawSocketTarget.hasPrefix("/") {
            socketPath = rawSocketTarget
        } else {
            socketPath = userDataDir.appendingPathComponent(rawSocketTarget).path
        }

        // 3. Verify SingletonCookie matches between userDataDir and socket directory (Chromium's security check)
        let cookieLinkPath = userDataDir.appendingPathComponent("SingletonCookie").path
        let socketDirCookiePath = URL(fileURLWithPath: socketPath)
            .deletingLastPathComponent()
            .appendingPathComponent("SingletonCookie").path

        guard let dirCookie = try? fm.destinationOfSymbolicLink(atPath: cookieLinkPath),
              let sockCookie = try? fm.destinationOfSymbolicLink(atPath: socketDirCookiePath),
              !dirCookie.isEmpty,
              dirCookie == sockCookie else {
            return .failure(IPCError(message: "cookie-mismatch"))
        }

        // 4. Notify caller (e.g. cooperative activation handoff) before dispatching IPC
        onBrowserRunning?(runningApp)

        // 5. Send each invocation payload over SingletonSocket
        let cwd = fm.currentDirectoryPath.isEmpty ? "/" : fm.currentDirectoryPath
        for (idx, args) in argumentsList.enumerated() {
            let result = sendSingleMessage(
                socketPath: socketPath,
                currentDir: cwd,
                browserPath: browserPath,
                arguments: args
            )
            if case .failure(let err) = result {
                // If an earlier URL already succeeded, still report failure only when nothing was sent
                if idx == 0 {
                    return .failure(err)
                }
                // Spawn remaining URLs via fallback if a subsequent IPC message fails
                spawnBrowser(browserPath: browserPath, argumentsList: Array(argumentsList[idx...]))
                return .success(())
            }
        }

        return .success(())
    }

    private static func sendSingleMessage(
        socketPath: String,
        currentDir: String,
        browserPath: String,
        arguments: [String]
    ) -> Result<Void, IPCError> {
        var addr = sockaddr_un()
        let maxPathBytes = MemoryLayout.size(ofValue: addr.sun_path)
        let socketPathBytes = Array(socketPath.utf8)
        guard socketPathBytes.count < maxPathBytes else {
            return .failure(IPCError(message: "socket-path-too-long"))
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .failure(IPCError(message: "socket-create-errno-\(errno)"))
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            for i in 0..<socketPathBytes.count {
                rawBuf[i] = socketPathBytes[i]
            }
            rawBuf[socketPathBytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        // Non-blocking connect with 1s timeout so a hung socket never stalls the launcher
        let origFlags = fcntl(fd, F_GETFL, 0)
        if origFlags >= 0 {
            _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)
        }

        let connectRC: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        if connectRC != 0 {
            let connectErrno = errno
            if connectErrno == EINPROGRESS {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let pollRC = poll(&pfd, 1, 1000)
                if pollRC <= 0 {
                    return .failure(IPCError(message: "connect-timeout"))
                }
                var soErr: Int32 = 0
                var soLen = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) != 0 || soErr != 0 {
                    return .failure(IPCError(message: "connect-soerr-\(soErr)"))
                }
            } else {
                return .failure(IPCError(message: "connect-errno-\(connectErrno)"))
            }
        }

        // Restore blocking mode with explicit send/recv timeouts
        if origFlags >= 0 {
            _ = fcntl(fd, F_SETFL, origFlags)
        }
        var sendTimeout = timeval(tv_sec: 1, tv_usec: 500_000)
        var recvTimeout = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &recvTimeout, socklen_t(MemoryLayout<timeval>.size))

        // Chromium ProcessSingletonPosix wire format:
        // "START\0<current_dir>\0<argv[0]>\0<argv[1]>\0...\0<argv[n]>" (no trailing NUL)
        var tokens: [String] = ["START", currentDir, browserPath]
        tokens.append(contentsOf: arguments)

        var payload = Data()
        payload.reserveCapacity(256)
        for (i, token) in tokens.enumerated() {
            if i > 0 {
                payload.append(0)
            }
            payload.append(contentsOf: token.utf8)
        }

        let writeOK = payload.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            var totalSent = 0
            while totalSent < payload.count {
                let n = Darwin.write(fd, base.advanced(by: totalSent), payload.count - totalSent)
                if n > 0 {
                    totalSent += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard writeOK else {
            return .failure(IPCError(message: "write-errno-\(errno)"))
        }

        // Signal end-of-message so Chromium's SocketReader dispatches immediately
        _ = Darwin.shutdown(fd, SHUT_WR)

        // Read ACK response ("ACK" or "ACK\0")
        var replyBuf = [UInt8](repeating: 0, count: 64)
        var replyBytes = Data()
        while replyBytes.count < 64 {
            let n = Darwin.read(fd, &replyBuf, replyBuf.count)
            if n > 0 {
                replyBytes.append(contentsOf: replyBuf[0..<n])
                if replyBytes.count >= 3 {
                    break
                }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .failure(IPCError(message: "read-errno-\(errno)"))
            }
        }

        let ackBytes: [UInt8] = [0x41, 0x43, 0x4B] // "ACK"
        if replyBytes.count >= 3 && Array(replyBytes.prefix(3)) == ackBytes {
            return .success(())
        }
        let replyText = String(data: replyBytes, encoding: .utf8) ?? "<binary>"
        return .failure(IPCError(message: "unexpected-reply-\(replyText)"))
    }

    @discardableResult
    private static func spawnBrowser(browserPath: String, argumentsList: [[String]]) -> String? {
        let executableURL = URL(fileURLWithPath: browserPath)
        let nullInput = FileHandle(forReadingAtPath: "/dev/null")
        let nullOutput = FileHandle(forWritingAtPath: "/dev/null")

        for args in argumentsList {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = args
            process.standardInput = nullInput
            process.standardOutput = nullOutput
            process.standardError = nullOutput
            do {
                try process.run()
            } catch {
                return "\(error)"
            }
        }
        return nil
    }
}
