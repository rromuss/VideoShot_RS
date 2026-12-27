import AppKit

/// Updates VideoShot by itself from GitHub Releases, without any windows.
/// Checks shortly after launch and then once a day. A newer release is downloaded, its signature
/// is verified, and a detached script swaps the app and opens it again while the Mac is not in use.
@MainActor
final class Updater {
    private struct Release {
        let version: String
        let assetURL: URL
    }

    nonisolated private static let repo = "oiv-an/VideoShot"
    nonisolated private static let assetSuffix = "-macOS-arm64.zip"
    /// Only builds signed by this Developer ID team update themselves, and only to the same signature.
    nonisolated private static let requirement =
        "-R=anchor apple generic and certificate leaf[subject.OU] = \"DS7F734RRM\""

    private static let day: TimeInterval = 24 * 60 * 60
    /// Seconds without mouse and keyboard before the app may restart.
    private static let quietTime: TimeInterval = 60
    private static let lastCheckKey = "updaterLastCheck"
    private static let attemptVersionKey = "updaterAttemptVersion"
    private static let attemptDateKey = "updaterAttemptDate"

    /// Returns true during a selection or a recording.
    private let isBusy: () -> Bool
    private var timer: Timer?
    private var working = false

    init(isBusy: @escaping () -> Bool) { self.isBusy = isBusy }

    nonisolated private static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start() {
        let app = Bundle.main.bundleURL
        guard app.path.hasPrefix("/Applications/") else { return }
        Task { [weak self] in
            // A build made from source must not be replaced by the official one.
            do { try await Self.verifySignature(of: app) } catch {
                log.notice("Updates are off: not an official build")
                return
            }
            self?.timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
                Task { @MainActor in
                    guard Self.elapsed(since: Self.lastCheckKey) >= Self.day else { return }
                    await self?.update()
                }
            }
            try? await Task.sleep(for: .seconds(15))
            await self?.update()
        }
    }

    private static func elapsed(since key: String) -> TimeInterval {
        Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: key)
    }

    private func update() async {
        guard !working else { return }
        working = true
        defer { working = false }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoShotUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            let release = try await Self.fetchLatest()
            let defaults = UserDefaults.standard
            defaults.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
            guard Self.isNewer(release.version, than: Self.currentVersion) else {
                log.notice("Up to date: \(Self.currentVersion, privacy: .public)")
                return
            }
            // If a swap fails, the old version starts again: do not try the same one in a loop.
            if defaults.string(forKey: Self.attemptVersionKey) == release.version,
               Self.elapsed(since: Self.attemptDateKey) < Self.day { return }

            let target = Bundle.main.bundleURL
            guard FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
                throw CaptureError(message: "No write access to the Applications folder")
            }
            let newApp = try await Self.download(release, to: work)
            log.notice("Update \(release.version, privacy: .public) is ready, waiting for a quiet moment")
            while isBusy() || Self.secondsSinceInput() < Self.quietTime {
                try await Task.sleep(for: .seconds(10))
            }

            defaults.set(release.version, forKey: Self.attemptVersionKey)
            defaults.set(Date().timeIntervalSince1970, forKey: Self.attemptDateKey)
            log.notice("Installing \(release.version, privacy: .public)")
            try Self.launchSwapScript(newApp: newApp, target: target, work: work)
            // From here on the script owns the working folder.
            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: work)
            log.error("Update failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func secondsSinceInput() -> TimeInterval {
        // All bits set is kCGAnyInputEventType, which has no Swift name.
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }

    // MARK: Download

    /// Uses the web link, which redirects to the tag of the latest release. The GitHub API allows only
    /// 60 requests an hour per IP address, shared by all apps and people behind it.
    nonisolated private static func fetchLatest() async throws -> Release {
        let releases = "https://github.com/\(repo)/releases"
        var request = URLRequest(url: URL(string: "\(releases)/latest")!)
        request.httpMethod = "HEAD"
        request.setValue("VideoShot/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        let (_, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw CaptureError(message: "GitHub returned status \(code)") }
        guard let page = response.url, page.path.hasPrefix("/\(repo)/releases/tag/v") else {
            throw CaptureError(message: "Cannot find the latest release")
        }
        let version = String(page.lastPathComponent.dropFirst())
        guard version.range(of: "^[0-9]+(\\.[0-9]+)*$", options: .regularExpression) != nil,
              let url = URL(string: "\(releases)/download/v\(version)/VideoShot-\(version)\(assetSuffix)") else {
            throw CaptureError(message: "Unexpected release version")
        }
        return Release(version: version, assetURL: url)
    }

    /// Returns the unpacked and verified app.
    nonisolated private static func download(_ release: Release, to work: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let (file, response) = try await URLSession.shared.download(from: release.assetURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CaptureError(message: "Cannot download the update")
        }
        let zip = work.appendingPathComponent("update.zip")
        try FileManager.default.moveItem(at: file, to: zip)
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])

        let app = unpacked.appendingPathComponent("VideoShot.app", isDirectory: true)
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == release.version else {
            throw CaptureError(message: "The update archive has a wrong identifier or version")
        }
        try await verifySignature(of: app)
        return app
    }

    nonisolated private static func verifySignature(of app: URL) async throws {
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", requirement, app.path])
    }

    nonisolated private static func isNewer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }

    // MARK: Install

    private static func launchSwapScript(newApp: URL, target: URL, work: URL) throws {
        let script = """
            #!/bin/sh
            PID=\(ProcessInfo.processInfo.processIdentifier)
            NEW=\(quoted(newApp.path))
            DEST=\(quoted(target.path))
            WORK=\(quoted(work.path))
            i=0
            while kill -0 "$PID" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.2; i=$((i+1)); done
            kill -9 "$PID" 2>/dev/null
            rm -rf "$DEST.old"
            if mv "$DEST" "$DEST.old"; then
              if /usr/bin/ditto "$NEW" "$DEST"; then
                rm -rf "$DEST.old"
              else
                rm -rf "$DEST"; mv "$DEST.old" "$DEST"
              fi
            fi
            /usr/bin/open "$DEST"
            rm -rf "$WORK"
            """
        let url = work.appendingPathComponent("swap.sh")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try run("/bin/sh", ["-c", "nohup /bin/sh \(quoted(url.path)) >/dev/null 2>&1 &"])
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CaptureError(message: "\(tool) exited with status \(process.terminationStatus)")
        }
    }
}
