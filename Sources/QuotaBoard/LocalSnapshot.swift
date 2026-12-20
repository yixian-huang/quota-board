import Darwin
import Foundation

/// This projection is the complete public schema. Provider names, raw IDs, labels and
/// diagnostics can all contain account data. Never serialize ProviderSnapshot here.
struct LocalSnapshot: Codable {
    struct Card: Codable {
        let provider: String
        let sessionID: UUID
        let stale: Bool
        let failed: Bool
        let windows: [Window]
    }

    struct Window: Codable {
        let kind: String
        let usedPercent: Double
        let remainingPercent: Double
        let resetsAt: Date?

        init(_ window: QuotaWindow) {
            kind = switch window.label {
            case "5 小时": "five_hour"
            case "每周": "weekly"
            case "每月": "monthly"
            case "Sonnet 每周": "sonnet_weekly"
            case "Opus 每周": "opus_weekly"
            case "额外用量": "extra"
            default: "other"
            }
            usedPercent = window.usedPercent
            remainingPercent = window.remainingPercent
            resetsAt = window.resetsAt
        }
    }

    let version: Int
    let asOf: Date?
    let refreshing: Bool
    let cards: [Card]

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }
}

private enum SnapshotError: Error {
    case unavailable, unsafePath, invalidData
}

/// One connection reads one immutable JSON document and EOF. There are no requests,
/// commands, filesystem reads of quota data, or calls back to the refresh machinery.
private enum SnapshotSocket {
    static let maxBytes = 256 * 1024

    static func path(in directory: URL?) throws -> String {
        let folder = directory ?? FileManager.default.temporaryDirectory
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            throw SnapshotError.unsafePath
        }
        return folder.appendingPathComponent("QuotaBoard-v1.sock").path
    }

    static func address<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw SnapshotError.unsafePath
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(address.sun_len)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) }
        }
    }

    static func make() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SnapshotError.unavailable }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            close(fd)
            throw SnapshotError.unavailable
        }
        return fd
    }

    static func sameUser(_ fd: Int32) -> Bool {
        var uid = uid_t.max
        var gid = gid_t.max
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    static func listenAt(_ path: String) throws -> (listener: Int32, lock: Int32) {
        // Hold the exclusive lock until the listener is closed. Only its owner can
        // remove a socket left by a crashed previous instance.
        let lock = open(path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw SnapshotError.unavailable }
        var listener: Int32 = -1
        do {
            var info = stat()
            if lstat(path, &info) == 0 {
                guard info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFSOCK, unlink(path) == 0 else {
                    throw SnapshotError.unsafePath
                }
            }
            listener = try make()
            guard try address(path, { bind(listener, $0, $1) }) == 0,
                  chmod(path, 0o600) == 0, listen(listener, 16) == 0 else {
                throw SnapshotError.unavailable
            }
            return (listener, lock)
        } catch {
            if listener >= 0 { close(listener) }
            close(lock)
            throw error
        }
    }

    private static func ready(_ fd: Int32, _ events: Int32, until deadline: UInt64) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        return now < deadline && poll(&descriptor, 1, Int32((deadline - now) / 1_000_000)) > 0
    }

    static func serveOne(_ listener: Int32, data: Data) {
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var flag: Int32 = 1
        guard sameUser(fd), data.count <= maxBytes,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag))) == 0 else { return }
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            // Never let a stalled reader hold up later requests indefinitely.
            let deadline = DispatchTime.now().uptimeNanoseconds + 250_000_000
            var offset = 0
            while offset < bytes.count {
                let sent = send(fd, base.advanced(by: offset), bytes.count - offset, MSG_DONTWAIT)
                if sent < 0 && errno == EWOULDBLOCK && ready(fd, POLLOUT, until: deadline) { continue }
                guard sent > 0 else { return }
                offset += sent
            }
        }
    }

    static func read(in directory: URL?) throws -> LocalSnapshot {
        let path = try path(in: directory)
        let fd = try make()
        defer { close(fd) }
        guard try address(path, { connect(fd, $0, $1) }) == 0, sameUser(fd) else {
            throw SnapshotError.unavailable
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        let deadline = DispatchTime.now().uptimeNanoseconds + 1_000_000_000
        while true {
            guard ready(fd, POLLIN, until: deadline) else {
                throw SnapshotError.unavailable
            }
            let count = recv(fd, &buffer, buffer.count, 0)
            if count == 0 { break }
            guard count > 0, data.count + count <= maxBytes else { throw SnapshotError.invalidData }
            data.append(buffer, count: count)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let result = try decoder.decode(LocalSnapshot.self, from: data)
        guard result.version == 1 else { throw SnapshotError.invalidData }
        return result
    }
}

@MainActor
final class LocalSnapshotServer {
    private var sessionIDs: [String: UUID] = [:]
    private let source: DispatchSourceRead

    init(directory: URL? = nil) throws {
        let path = try SnapshotSocket.path(in: directory)
        let (listener, lock) = try SnapshotSocket.listenAt(path)
        source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: DispatchQueue(label: "QuotaBoard.snapshot"))
        source.setCancelHandler { @Sendable in
            close(listener)
            unlink(path)
            close(lock)
        }
        publish([], asOf: nil, refreshing: true)
        source.resume()
    }

    func publish(_ snapshots: [ProviderSnapshot], asOf: Date?, refreshing: Bool) {
        let cards = snapshots.map { snapshot in
            let key = snapshot.billingIdentity
            let id = sessionIDs[key] ?? UUID()
            sessionIDs[key] = id
            let provider = Mark.kind(for: snapshot).map { String(describing: $0) } ?? "other"
            return LocalSnapshot.Card(provider: provider, sessionID: id, stale: snapshot.isStale,
                                      failed: snapshot.error != nil, windows: snapshot.windows.map(LocalSnapshot.Window.init))
        }
        let snapshot = LocalSnapshot(version: 1, asOf: asOf, refreshing: refreshing, cards: cards)
        let payload = (try? snapshot.encoded()) ?? Data()
        let fd = Int32(source.handle)
        source.setEventHandler { @Sendable in SnapshotSocket.serveOne(fd, data: payload) }
    }

    func stop() { source.cancel() }

    nonisolated static func read(directory: URL? = nil) throws -> LocalSnapshot {
        try SnapshotSocket.read(in: directory)
    }
}
