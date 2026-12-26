import AppKit
import AVFoundation
import CoreAudio
import ScreenCaptureKit

struct CaptureError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A selected area: display plus a rectangle in points, origin at the display's top left corner.
struct CaptureArea {
    let displayID: CGDirectDisplayID
    let rect: CGRect
}

@MainActor
enum Capture {
    /// Apps that dim the monitor with an overlay window, which would darken every capture.
    private static let dimmerBundleIDs: Set<String> = ["app.monitorcontrol.MonitorControl"]

    /// Window IDs change, so the excluded windows are looked up for every capture.
    /// VideoShot's own windows must already be on screen when this is called.
    static func filter(for displayID: CGDirectDisplayID) async throws -> SCContentFilter {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError(message: "Display \(displayID) is not available for capture")
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excluded = content.windows.filter { window in
            guard let app = window.owningApplication else { return false }
            return app.processID == ownPID || dimmerBundleIDs.contains(app.bundleIdentifier)
        }
        return SCContentFilter(display: display, excludingWindows: excluded)
    }

    /// `evenPixels` is required for H.264.
    static func configuration(for area: CaptureArea, scale: CGFloat, evenPixels: Bool) -> SCStreamConfiguration {
        let step: CGFloat = evenPixels ? 2 : 1
        let width = max(step, (area.rect.width * scale / step).rounded(.down) * step)
        let height = max(step, (area.rect.height * scale / step).rounded(.down) * step)

        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: area.rect.minX, y: area.rect.minY,
                                   width: width / scale, height: height / scale)
        config.width = Int(width)
        config.height = Int(height)
        config.colorSpaceName = CGColorSpace.sRGB
        config.captureResolution = .best
        return config
    }

    static func screenshotToClipboard(_ area: CaptureArea) async throws {
        let filter = try await filter(for: area.displayID)
        let scale = CGFloat(filter.pointPixelScale)
        let config = configuration(for: area, scale: scale, evenPixels: false)
        config.showsCursor = false

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let bitmap = NSBitmapImageRep(cgImage: image)
        bitmap.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CaptureError(message: "Cannot encode the screenshot as PNG")
        }

        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = bitmap.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.writeObjects([item]) else {
            throw CaptureError(message: "Cannot write the screenshot to the clipboard")
        }
    }

    /// Only the Mac's own microphone, never the system default input.
    static func builtInMicrophone() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
            .devices
            .first { UInt32(bitPattern: $0.transportType) == kAudioDeviceTransportTypeBuiltIn }
    }
}

/// Records one area into an MP4 file.
@MainActor
final class Recorder: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    /// Called when the recording ends without `stop()`, for example when the display is unplugged.
    var onInterrupted: ((Error?) -> Void)?

    private let url = VideoStore.newFileURL()
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var result: Result<URL, Error>?
    private var waiter: CheckedContinuation<URL, Error>?
    private var stopping = false

    func start(_ area: CaptureArea, withVoice: Bool) async throws {
        let filter = try await Capture.filter(for: area.displayID)
        let config = Capture.configuration(for: area, scale: CGFloat(filter.pointPixelScale), evenPixels: true)
        config.showsCursor = true
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.capturesAudio = false

        if withVoice {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw CaptureError(message: "No microphone permission")
            }
            guard let microphone = Capture.builtInMicrophone() else {
                throw CaptureError(message: "The built-in microphone is not available")
            }
            config.captureMicrophone = true
            config.microphoneCaptureDeviceID = microphone.uniqueID
        }

        try VideoStore.prepareDirectory()
        let outputConfig = SCRecordingOutputConfiguration()
        outputConfig.outputURL = url
        outputConfig.outputFileType = .mp4
        outputConfig.videoCodecType = .h264

        let output = SCRecordingOutput(configuration: outputConfig, delegate: self)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addRecordingOutput(output)
        self.output = output
        self.stream = stream
        try await stream.startCapture()
    }

    /// Returns only after the file is completely written.
    func stop() async throws -> URL {
        stopping = true
        if result == nil, let stream {
            do { try await stream.stopCapture() } catch { finish(.failure(error)) }
        }
        if let result { return try result.get() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    private func finish(_ newResult: Result<URL, Error>) {
        guard result == nil else { return }
        result = newResult
        if let waiter {
            self.waiter = nil
            waiter.resume(with: newResult)
        } else if !stopping {
            if case .failure(let error) = newResult { onInterrupted?(error) } else { onInterrupted?(nil) }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.finish(.success(self.url)) }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(error)) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.finish(.failure(error)) }
    }
}

/// Temporary storage: videos are deleted 24 hours after recording.
enum VideoStore {
    private static let prefix = "VideoShot-"
    private static let lifetime: TimeInterval = 24 * 60 * 60

    static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("VideoShot", isDirectory: true)

    static func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func newFileURL() -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HH-mm-ss-SSS"
        return directory.appendingPathComponent("\(prefix)\(formatter.string(from: Date())).mp4")
    }

    static func copyToClipboard(_ url: URL) throws {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.writeObjects([url as NSURL]) else {
            throw CaptureError(message: "Cannot write the video to the clipboard")
        }
    }

    /// Touches only files created by VideoShot.
    static func deleteExpired() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix(prefix) && file.pathExtension == "mp4" {
            guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  Date().timeIntervalSince(date) > lifetime else { continue }
            do { try FileManager.default.removeItem(at: file) } catch {
                NSLog("VideoShot: cannot delete %@: %@", file.path, error.localizedDescription)
            }
        }
    }
}
