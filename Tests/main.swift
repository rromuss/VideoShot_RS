import AppKit
import Carbon.HIToolbox
import AVFoundation

// Never touch application preferences or real capture folders.
final class Preferences: UserDefaults {
    private var values: [String: Any] = [:]
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Int, forKey key: String) { values[key] = value }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    override func string(forKey key: String) -> String? { values[key] as? String }
}

enum Failure: Error { case assertion(Int) }
var checks = 0
func check(_ condition: Bool, _ line: Int = #line) throws {
    guard condition else { throw Failure.assertion(line) }
    checks += 1
}
func fails(_ line: Int = #line, _ run: () throws -> Void) throws {
    do { try run() } catch { checks += 1; return }
    throw Failure.assertion(line)
}

func shortcuts() throws {
    let x = Shortcut.initial
    try check(x.valid && x.title == "⇧⌘X" && x.code == kVK_ANSI_X)
    try check(x.reserved(in: [[kHISymbolicHotKeyEnabled as String:true,
                              kHISymbolicHotKeyModifiers as String:x.modifiers,
                              kHISymbolicHotKeyCode as String:x.code]]))
    var current: Int? = 1
    var released = [Int]()
    for (code, bits) in [(x.code,0),(x.code,shiftKey),(127,cmdKey),(-1,cmdKey),(kVK_Command,cmdKey),
                        (kVK_Escape,cmdKey),(x.code,Int.max)] {
        let bad = Shortcut(code: code, modifiers: bits, label: "key")
        try check(!bad.install(reserved: false, current: &current, register: { 2 }, release: { released.append($0) }))
    }
    try check(!x.install(reserved: true, current: &current, register: { 2 }, release: { released.append($0) }))
    try check(!x.install(reserved: false, current: &current, register: { nil }, release: { released.append($0) }))
    try check(current == 1 && released.isEmpty)
    try check(x.install(reserved: false, current: &current, register: { 2 }, release: { released.append($0) }))
    try check(current == 2 && released == [1])
    try check(try JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(x)) == x)
    try check(Shortcut(code: kVK_F13, modifiers: 0, label: "F13").valid)
    var trigger = Trigger()
    try check(trigger.press() && !trigger.press())
    try check(trigger.mode(secondPress: false) == .voice)
    trigger.release()
    try check(trigger.mode(secondPress: false) == .snapshot)
    try check(trigger.press() && trigger.mode(secondPress: true) == .silent)
    trigger.release()
    try check(trigger.mode(secondPress: true) == .silent)
}

@MainActor
func crop() throws -> Data {
    let ctx = CGContext(data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 400,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
    let frozen = FrozenDisplay(image: ctx.makeImage()!, scale: 2)
    ctx.clear(CGRect(x: 0, y: 0, width: 100, height: 60))
    let result = try Capture.screenshot(CGRect(x: 2, y: 4, width: 20, height: 10), from: frozen)
    let decoded = NSBitmapImageRep(data: result.png)!
    try check(decoded.pixelsWide == 40 && decoded.pixelsHigh == 20)
    try check(decoded.colorAt(x: 0, y: 0)?.alphaComponent == 1 && result.tiff != nil)
    return result.png
}

func files() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let prefs = Preferences()
    let store = Storage(defaults: prefs, downloads: root)
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let deadline = start.addingTimeInterval(86400)
    try MainActor.assumeIsolated { try markupChecks(store: store, now: start) }
    let data = try MainActor.assumeIsolated { try crop() }
    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    func save() throws -> URL { try store.savePNG(data, now: start) }
    try check(store.hours == 24 && store.folder.lastPathComponent == "VideoShot_RS")
    let first = try save()
    try check(try Data(contentsOf: first) == data)
    let other = store.folder.appendingPathComponent("VideoShot_RS-\(UUID()).png")
    try data.write(to: other)
    let changed = try save()
    try Data("edited".utf8).write(to: changed)
    let replaced = try save()
    try data.write(to: replaced, options: .atomic)
    let link = try save()
    try fm.removeItem(at: link)
    try fm.createSymbolicLink(at: link, withDestinationURL: other)
    let directory = try save()
    try fm.removeItem(at: directory)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let inside = directory.appendingPathComponent("nested")
    try data.write(to: inside)
    let hard = try save()
    try fm.linkItem(at: hard, to: root.appendingPathComponent("second"))
    let old = store.folder
    try fails { try store.select(root.appendingPathComponent("missing")) }
    try fails { try store.select(other) }
    try check(store.folder.path == old.path)
    let alias = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: old)
    try fails { try store.select(alias) }
    try fails { try store.select(alias.appendingPathComponent(directory.lastPathComponent)) }
    try store.select(root)
    let restarted = Storage(defaults: prefs, downloads: root)
    try check(restarted.folder.path == root.path)
    let video = try restarted.begin(.mp4)
    try data.write(to: video.url)
    try video.pin()
    let movie = try restarted.finish(video, now: start)
    let fresh = try restarted.savePNG(data, now: start.addingTimeInterval(1))
    try check(try restarted.clean(now: deadline.addingTimeInterval(-0.01)) == 0)
    try check(exists(first) && exists(movie))
    try check(try restarted.clean(now: deadline) == 0)
    try check(!exists(first) && !exists(movie) && exists(fresh))
    for item in [changed, replaced, link, other, inside, hard] { try check(exists(item)) }
    try check(try Data(contentsOf: other) == data)
    try check(try fm.destinationOfSymbolicLink(atPath: link.path) == other.path)
    restarted.hours = 0
    try check(restarted.hours == 24)
    restarted.hours = 1
    try check(store.hours == 1)
    try check(try restarted.clean(now: deadline) == 0 && !exists(fresh))
    try store.select(old)
    let retry = try save()
    let moved = root.appendingPathComponent("moved")
    try fm.moveItem(at: old, to: moved)
    try fails { _ = try save() }
    try fm.createSymbolicLink(at: old, withDestinationURL: moved)
    try fails { _ = try save() }
    try check(try store.clean(now: deadline) == 1 && exists(retry))
    try fm.removeItem(at: old)
    try fm.moveItem(at: moved, to: old)
    try check(try store.clean(now: deadline) == 0 && !exists(retry))
    try check(try store.clean(now: deadline) == 0)
    let pending = try store.begin(.mp4)
    try data.write(to: pending.url)
    try pending.pin()
    try data.write(to: pending.url, options: .atomic)
    try fails { _ = try store.finish(pending) }
    try check(exists(pending.url))
    guard CommandLine.arguments.contains("--encoder") else { return }
    let av = try store.begin(.mp4)
    let writer = try AVAssetWriter(outputURL: av.url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
    writer.shouldOptimizeForNetworkUse = true
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    if !writer.startWriting() { throw writer.error ?? Failure.assertion(#line) }
    try av.pin()
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    try check(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
    guard let buffer else { throw Failure.assertion(#line) }
    CVPixelBufferLockBaseAddress(buffer, [])
    memset(CVPixelBufferGetBaseAddress(buffer)!, 0, CVPixelBufferGetDataSize(buffer))
    CVPixelBufferUnlockBaseAddress(buffer, [])
    try check(adaptor.append(buffer, withPresentationTime: .zero))
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    try check(done.wait(timeout: .now() + 10) == .success && writer.status == .completed)
    let mp4 = try store.finish(av, now: start)
    try check(try Data(contentsOf: mp4).count > 0)
    try check(try store.clean(now: deadline) == 0 && !exists(mp4))
}

do {
    try shortcuts()
    try files()
    print("Passed \(checks) checks")
} catch {
    print("Test failure: \(error)")
    exit(1)
}
