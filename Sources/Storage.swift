import Foundation
import Darwin

private func ioError() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

private struct Identity: Codable, Equatable {
    let device: dev_t
    let inode: ino_t
    let birthSeconds, birthNanos: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        birthSeconds = info.st_birthtimespec.tv_sec
        birthNanos = info.st_birthtimespec.tv_nsec
    }
}

private struct Fingerprint: Codable, Equatable {
    let id: Identity
    let size: off_t
    let seconds, nanos: Int

    init?(_ s: stat) {
        guard s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1 else { return nil }
        id = Identity(s)
        size = s.st_size
        seconds = s.st_mtimespec.tv_sec
        nanos = s.st_mtimespec.tv_nsec
    }
}

private final class Directory {
    let url: URL
    let fd: Int32
    let id: Identity

    init(_ url: URL) throws {
        guard url.isFileURL, !url.path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        let handle = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard handle >= 0 else { throw ioError() }
        var info = stat()
        guard fstat(handle, &info) == 0 else {
            let error = ioError()
            close(handle)
            throw error
        }
        self.url = url
        fd = handle
        id = Identity(info)
    }

    deinit { close(fd) }

    func file(_ name: String) throws -> Fingerprint? {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw ioError() }
        return Fingerprint(info)
    }

    func move(_ name: String, to destination: Directory, as newName: String) throws {
        guard renameatx_np(fd, name, destination.fd, newName, UInt32(RENAME_EXCL)) == 0 else {
            throw ioError()
        }
    }

    func scratch() throws -> Directory {
        let name = ".VideoShot_RS-" + UUID().uuidString
        guard mkdirat(fd, name, 0o700) == 0 else { throw ioError() }
        let child = try Directory(url.appendingPathComponent(name))
        guard try Directory(url).id == id else { throw POSIXError(.ESTALE) }
        return child
    }

    func removeEmpty(_ child: Directory) {
        let name = child.url.lastPathComponent
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, Identity(info) == child.id {
            _ = unlinkat(fd, name, AT_REMOVEDIR)
        }
    }
}

// The writer works in a new private directory on the destination volume.
// Only complete files become visible. Never replace an existing destination.
final class Output {
    fileprivate let parent: Directory
    private let staging: Directory
    fileprivate let token = UUID()
    fileprivate let kind: Storage.Kind
    private var original: Identity?
    var url: URL { staging.url.appendingPathComponent(name) }
    fileprivate var name: String { Storage.name(token, kind) }

    fileprivate init(parent: Directory, kind: Storage.Kind) throws {
        self.parent = parent
        self.kind = kind
        staging = try parent.scratch()
    }

    func pin() throws {
        guard let file = try staging.file(name) else { throw POSIXError(.EINVAL) }
        original = file.id
    }

    fileprivate func publish() throws -> Fingerprint {
        guard try Directory(parent.url).id == parent.id,
              let file = try staging.file(name), file.id == original else { throw POSIXError(.ESTALE) }
        try staging.move(name, to: parent, as: name)
        original = nil
        guard try parent.file(name) == file else { throw POSIXError(.ESTALE) }
        return file
    }

    deinit {
        if let original, let file = try? staging.file(name), file.id == original {
            _ = unlinkat(staging.fd, name, 0)
        }
        parent.removeEmpty(staging)
    }
}

final class Storage {
    enum Kind: String, Codable { case png, mp4 }
    private struct Record: Codable {
        let path: String
        let directory: Identity
        let token: UUID
        let kind: Kind
        let file: Fingerprint
        let saved: Date
    }
    private let defaults: UserDefaults
    private let downloads: URL
    static let intervals = [1, 6, 12, 24, 48, 72, 168]
    var hours: Int {
        get {
            let value = defaults.integer(forKey: "hours")
            return Self.intervals.contains(value) ? value : 24
        }
        set { if Self.intervals.contains(newValue) { defaults.set(newValue, forKey: "hours") } }
    }
    var folder: URL {
        if let path = defaults.string(forKey: "folder") { return URL(fileURLWithPath: path) }
        return downloads.appendingPathComponent("VideoShot_RS", isDirectory: true)
    }

    init(defaults: UserDefaults = .standard,
         downloads: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) {
        self.defaults = defaults
        self.downloads = downloads
    }

    func select(_ url: URL) throws {
        let directory = try Directory(url)
        let probe = try directory.scratch()
        directory.removeEmpty(probe)
        defaults.set(url.path, forKey: "folder")
    }

    func begin(_ kind: Kind) throws -> Output {
        if defaults.string(forKey: "folder") == nil {
            let base = try Directory(downloads)
            if mkdirat(base.fd, "VideoShot_RS", 0o700) != 0 && errno != EEXIST { throw ioError() }
        }
        return try Output(parent: Directory(folder), kind: kind)
    }

    fileprivate static func name(_ id: UUID, _ kind: Kind) -> String {
        "VideoShot_RS-\(id.uuidString).\(kind.rawValue)"
    }

    private func records() throws -> [Record] {
        guard let data = defaults.data(forKey: "captures") else { return [] }
        return try JSONDecoder().decode([Record].self, from: data)
    }

    func savePNG(_ data: Data, now: Date = Date()) throws -> URL {
        let output = try begin(.png)
        try data.write(to: output.url, options: .withoutOverwriting)
        try output.pin()
        return try finish(output, now: now)
    }

    func finish(_ output: Output, now: Date = Date()) throws -> URL {
        var list = try records()
        let fingerprint = try output.publish()
        list.append(Record(path: output.parent.url.path, directory: output.parent.id, token: output.token,
                           kind: output.kind, file: fingerprint, saved: now))
        defaults.set(try JSONEncoder().encode(list), forKey: "captures")
        return output.parent.url.appendingPathComponent(output.name)
    }

    // Never enumerate the user's folder. Recheck the candidate inside an
    // exclusive temporary directory before unlinking, including after a race.
    private func expire(_ record: Record) throws {
        let dir = try Directory(URL(fileURLWithPath: record.path))
        guard dir.id == record.directory else { throw POSIXError(.ESTALE) }
        let name = Self.name(record.token, record.kind)
        do {
            guard try dir.file(name) == record.file else { return }
        } catch let error as POSIXError where error.code == .ENOENT { return }
        let temp = try dir.scratch()
        defer { dir.removeEmpty(temp) }
        try dir.move(name, to: temp, as: name)
        do {
            guard try temp.file(name) == record.file else { throw POSIXError(.ESTALE) }
            guard unlinkat(temp.fd, name, 0) == 0 else { throw ioError() }
        } catch {
            try temp.move(name, to: dir, as: name)
            throw error
        }
    }

    // Keep inaccessible locations for the next run, including previous folders.
    func clean(now: Date = Date()) throws -> Int {
        let all = try records()
        let cutoff = now.addingTimeInterval(-Double(hours * 3600))
        var failures = 0
        let remaining = all.filter { record in
            guard record.saved <= cutoff else { return true }
            do { try expire(record); return false }
            catch { failures += 1; return true }
        }
        if remaining.count != all.count {
            defaults.set(try JSONEncoder().encode(remaining), forKey: "captures")
        }
        return failures
    }
}
