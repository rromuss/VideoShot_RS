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

/// A still picture of a whole display.
struct FrozenDisplay: @unchecked Sendable {
    let image: CGImage
    /// Pixels per point.
    let scale: CGFloat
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
        return filter(for: display, in: content)
    }

    private static func filter(for display: SCDisplay, in content: SCShareableContent) -> SCContentFilter {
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

    /// Pictures of all displays at this moment. Screenshots are cropped from them, so that
    /// a popup which disappears during the selection is still captured.
    static func freezeDisplays() async throws -> [CGDirectDisplayID: FrozenDisplay] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // All captures are started together, so that the displays show the same moment.
        let captures = content.displays.map { display in
            let filter = filter(for: display, in: content)
            let scale = CGFloat(filter.pointPixelScale)
            let area = CaptureArea(displayID: display.displayID,
                                   rect: CGRect(x: 0, y: 0, width: display.width, height: display.height))
            let config = configuration(for: area, scale: scale, evenPixels: false)
            config.showsCursor = false
            return (display.displayID, Task {
                FrozenDisplay(image: try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                                configuration: config),
                              scale: scale)
            })
        }
        var frozen: [CGDirectDisplayID: FrozenDisplay] = [:]
        for (displayID, capture) in captures { frozen[displayID] = try await capture.value }
        return frozen
    }

    static func screenshotToClipboard(_ rect: CGRect, from frozen: FrozenDisplay) throws {
        let scale = frozen.scale
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale,
                            width: rect.width * scale, height: rect.height * scale)
        guard let image = frozen.image.cropping(to: pixels) else {
            throw CaptureError(message: "Cannot crop the screenshot")
        }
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

/// Records one area into an MP4 file, compressed while recording.
@MainActor
final class Recorder: NSObject, SCStreamDelegate {
    /// Called when the recording ends without `stop()`, for example when the display is unplugged.
    /// The part recorded so far is still available from `stop()`.
    var onInterrupted: ((Error?) -> Void)?

    private var stream: SCStream?
    private var writer: VideoWriter?
    private var interruptedAt: CMTime?
    private var stopping = false

    func start(_ area: CaptureArea, withVoice: Bool) async throws {
        let filter = try await Capture.filter(for: area.displayID)
        let config = Capture.configuration(for: area, scale: CGFloat(filter.pointPixelScale), evenPixels: true)
        config.showsCursor = true
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 6
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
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
        let writer = try VideoWriter(url: VideoStore.newFileURL(), width: config.width, height: config.height,
                                     withVoice: withVoice)
        do {
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
            if withVoice { try stream.addStreamOutput(writer, type: .microphone, sampleHandlerQueue: writer.queue) }
            self.stream = stream
            self.writer = writer
            try await stream.startCapture()
        } catch {
            writer.cancel()
            throw error
        }
    }

    /// Returns only after the file is completely written.
    func stop() async throws -> URL {
        stopping = true
        guard let stream, let writer else { throw CaptureError(message: "The recording has not started") }
        let end = interruptedAt ?? CMClockGetTime(CMClockGetHostTimeClock())
        // A stream that has stopped by itself throws here, the recorded part is still saved.
        if interruptedAt == nil { try? await stream.stopCapture() }
        return try await writer.finish(at: end)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        Task { @MainActor in
            guard !self.stopping, self.interruptedAt == nil else { return }
            self.interruptedAt = time
            self.onInterrupted?(error)
        }
    }
}

/// Writes captured frames and voice into an MP4. All its state is used only on `queue`.
private final class VideoWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "pro.ivol.videoshot.writer", qos: .userInitiated)

    private static let frame = CMTime(value: 1, timescale: 60)
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audio: AVAssetWriterInput?
    private var lastBuffer: CVPixelBuffer?
    private var lastTime = CMTime.invalid
    private var finished = false

    /// Bits per second. Measured on screen recordings: 1.3 bits per pixel keeps text sharp
    /// (SSIM 0.98 and higher) and is several times smaller than the macOS default.
    private static func bitRate(width: Int, height: Int) -> Int {
        min(10_000_000, max(2_000_000, Int(Double(width * height) * 1.3)))
    }

    init(url: URL, width: Int, height: Int, withVoice: Bool) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Self.bitRate(width: width, height: height),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalDurationKey: 4,
            ] as [String: Any],
        ])
        video.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)

        if withVoice {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            audio = input
        } else {
            audio = nil
        }
        super.init()
        guard writer.startWriting() else {
            throw writer.error ?? CaptureError(message: "Cannot start writing the video")
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finished, writer.status == .writing, sample.isValid else { return }
        let time = sample.presentationTimeStamp
        switch type {
        case .screen:
            // Idle frames carry no picture: the screen has not changed.
            guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                              as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  let buffer = sample.imageBuffer else { return }
            if !lastTime.isValid { writer.startSession(atSourceTime: time) } else if time <= lastTime { return }
            // Kept even if the encoder is busy, so that the final picture is never lost.
            lastBuffer = buffer
            if video.isReadyForMoreMediaData { adaptor.append(buffer, withPresentationTime: time) }
            lastTime = time
        case .microphone:
            guard lastTime.isValid, let audio, audio.isReadyForMoreMediaData else { return }
            audio.append(sample)
        default:
            break
        }
    }

    func finish(at requestedEnd: CMTime) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            queue.async { [self] in
                finished = true
                guard writer.status == .writing, lastTime.isValid else {
                    let error = writer.error ?? CaptureError(message: "No frames were recorded")
                    discard()
                    continuation.resume(throwing: error)
                    return
                }
                // The last picture is repeated at the end, otherwise a still ending would be cut off.
                let end = CMTimeMaximum(requestedEnd, lastTime + Self.frame)
                let closing = end - Self.frame
                if closing > lastTime, let lastBuffer, video.isReadyForMoreMediaData {
                    adaptor.append(lastBuffer, withPresentationTime: closing)
                }
                lastBuffer = nil
                video.markAsFinished()
                audio?.markAsFinished()
                writer.endSession(atSourceTime: end)
                writer.finishWriting { [self] in
                    if writer.status == .completed {
                        continuation.resume(returning: writer.outputURL)
                    } else {
                        continuation.resume(throwing: writer.error ?? CaptureError(message: "Cannot save the video"))
                    }
                }
            }
        }
    }

    func cancel() {
        queue.async { [self] in
            finished = true
            discard()
        }
    }

    private func discard() {
        lastBuffer = nil
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: writer.outputURL)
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
