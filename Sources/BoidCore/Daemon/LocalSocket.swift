import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum LocalSocketError: Error, Sendable, CustomStringConvertible {
    /// Only returned before connecting. Never retry a mutation after an ambiguous failure.
    case unavailable
    case alreadyRunning
    case unsafeEndpoint
    case timedOut
    case disconnected
    case oversizedFrame
    case system(Int32)

    public var description: String {
        switch self {
        case .unavailable: "The Boid service is offline."
        case .alreadyRunning: "A Boid service already owns this folder."
        case .unsafeEndpoint: "Couldn't verify the local Boid socket or its owner."
        case .timedOut: "The Boid service timed out. Check the session before trying again."
        case .disconnected: "The Boid service disconnected. Check the session before trying again."
        case .oversizedFrame: "The Boid message exceeds the 8 MiB limit."
        case .system(let code): "Boid socket error (\(code))."
        }
    }
}

/// One length-prefixed request and response per local connection. The listener
/// owns the directory lock until it unlinks its socket. Clients never unlink.
public final class LocalSocket: @unchecked Sendable {
    private let rootFD: Int32
    let path: String
    private let lock = NSLock()
    private var listener: Listener?

    public init(root: URL) throws {
        guard root.isFileURL else { throw LocalSocketError.unsafeEndpoint }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Keep sun_path short even for long home paths. The directory's identity
        // also unifies symlinks, /private/tmp aliases and case-insensitive paths.
        let dir = "/tmp/boid-\(geteuid())"
        if mkdir(dir, 0o700) != 0 && errno != EEXIST { throw LocalSocketError.system(errno) }
        var info = stat()
        guard lstat(dir, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else {
            throw LocalSocketError.unsafeEndpoint
        }
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw LocalSocketError.system(errno) }
        guard fstat(fd, &info) == 0 else {
            let code = errno
            closeFD(fd)
            throw LocalSocketError.system(code)
        }
        rootFD = fd
        path = "\(dir)/\(info.st_dev)-\(info.st_ino).sock"
    }

    deinit {
        close()
        closeFD(rootFD)
    }

    public func listen(handler: @escaping @Sendable (Data) async -> Data) throws {
        try lock.withLock {
            guard listener == nil else { throw LocalSocketError.alreadyRunning }
            guard flock(rootFD, LOCK_EX | LOCK_NB) == 0 else {
                throw errno == EWOULDBLOCK ? LocalSocketError.alreadyRunning : .system(errno)
            }
            do {
                try removeSocket()
                let fd = try streamSocket()
                do {
                    let status = try withAddress(path) { bind(fd, $0, $1) }
                    guard status == 0, chmod(path, 0o600) == 0, startListening(fd) == 0 else {
                        throw LocalSocketError.system(errno)
                    }
                } catch {
                    closeFD(fd)
                    throw error
                }
                listener = Listener(fd: fd, handler: handler)
            } catch {
                flock(rootFD, LOCK_UN)
                throw error
            }
        }
    }

    public func close() {
        lock.withLock {
            guard let listener else { return }
            listener.source.cancel()
            self.listener = nil
            try? removeSocket()
            flock(rootFD, LOCK_UN)
        }
    }

    private func removeSocket() throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw LocalSocketError.system(errno)
        }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid(), info.st_nlink == 1 else {
            throw LocalSocketError.unsafeEndpoint
        }
        if unlink(path) != 0 { throw LocalSocketError.system(errno) }
    }

    public func request(_ data: Data, timeout: TimeInterval = 10) async throws -> Data {
        guard data.count <= frameLimit else { throw LocalSocketError.oversizedFrame }
        guard timeout.isFinite, timeout > 0 else { throw LocalSocketError.timedOut }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        return try await blockingIO { [path] in
            let fd = try streamSocket()
            defer { closeFD(fd) }
            if try withAddress(path, { connect(fd, $0, $1) }) != 0 {
                var code = errno
                if code == EINPROGRESS {
                    try waitFor(fd, Int16(POLLOUT), until: deadline)
                    var size = socklen_t(MemoryLayout.size(ofValue: code))
                    guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &size) == 0 else {
                        throw LocalSocketError.system(errno)
                    }
                }
                switch code {
                case 0: break
                case ENOENT, ECONNREFUSED: throw LocalSocketError.unavailable
                default: throw LocalSocketError.system(code)
                }
            }
            try verifyPeer(fd)
            try sendFrame(data, to: fd, until: deadline)
            return try readFrame(from: fd, until: deadline)
        }
    }
}

private final class Listener: @unchecked Sendable {
    let source: DispatchSourceRead
    private let slots = DispatchSemaphore(value: 32)

    init(fd: Int32, handler: @escaping @Sendable (Data) async -> Data) {
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        // Dispatch may still be accepting on fd when close() returns. Never
        // let the kernel recycle it until the last accept has finished.
        source.setCancelHandler { closeFD(fd) }
        source.setEventHandler { [weak self] in
            guard let self, !source.isCancelled else { return }
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            guard slots.wait(timeout: .now()) == .success else { closeFD(peer); return }
            _ = Task.detached {
                defer { closeFD(peer); self.slots.signal() }
                let request = try await blockingIO {
                    try configure(peer)
                    try verifyPeer(peer)
                    return try readFrame(from: peer, until: ProcessInfo.processInfo.systemUptime + 5)
                }
                guard !self.source.isCancelled else { return }
                let response = await handler(request)
                try await blockingIO {
                    try sendFrame(response, to: peer, until: ProcessInfo.processInfo.systemUptime + 5)
                }
            }
        }
        source.resume()
    }
}

// Keep blocking poll calls off Swift's cooperative executor.
private func blockingIO<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result { try operation() })
        }
    }
}

private func closeFD(_ fd: Int32) { _ = close(fd) }
private func startListening(_ fd: Int32) -> Int32 { listen(fd, 64) }

private func streamSocket() throws -> Int32 {
    #if canImport(Darwin)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    #else
    let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #endif
    guard fd >= 0 else { throw LocalSocketError.system(errno) }
    do { try configure(fd) } catch { closeFD(fd); throw error }
    return fd
}

private func configure(_ fd: Int32) throws {
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
        throw LocalSocketError.system(errno)
    }
}

private func verifyPeer(_ fd: Int32) throws {
    #if canImport(Darwin)
    var uid = uid_t.max
    var gid = gid_t.max
    let status = getpeereid(fd, &uid, &gid)
    #else
    var credentials: (pid_t, uid_t, gid_t) = (0, .max, .max)
    var size = socklen_t(MemoryLayout.size(ofValue: credentials))
    let status = getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &credentials, &size)
    let uid = credentials.1
    #endif
    guard status == 0, uid == geteuid() else { throw LocalSocketError.unsafeEndpoint }
}

private func withAddress(_ path: String, _ action: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
    var address = sockaddr_un()
    let size = socklen_t(MemoryLayout.size(ofValue: address))
    #if canImport(Darwin)
    address.sun_len = UInt8(size)
    #endif
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8) + [0]
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw LocalSocketError.unsafeEndpoint }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { action($0, size) }
    }
}

// An absolute deadline keeps slow trickles and interrupted syscalls bounded.
private func waitFor(_ fd: Int32, _ event: Int16, until deadline: TimeInterval) throws {
    var descriptor = pollfd(fd: fd, events: event, revents: 0)
    while true {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw LocalSocketError.timedOut }
        let ms = Int32(min(Double(Int32.max), ceil(remaining * 1000)))
        let result = poll(&descriptor, 1, ms)
        if result > 0 { return }
        if result == 0 { throw LocalSocketError.timedOut }
        if errno != EINTR { throw LocalSocketError.system(errno) }
    }
}

private let frameLimit = 8 * 1024 * 1024

private func readFrame(from fd: Int32, until deadline: TimeInterval) throws -> Data {
    func readExactly(_ length: Int) throws -> Data {
        var data = Data(count: length)
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < length {
                try waitFor(fd, Int16(POLLIN), until: deadline)
                let n = recv(fd, buffer.baseAddress!.advanced(by: offset), length - offset, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw LocalSocketError.disconnected }
                offset += n
            }
        }
        return data
    }
    let header = try readExactly(4)
    let length = header.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))) }
    guard length <= frameLimit else { throw LocalSocketError.oversizedFrame }
    return try readExactly(length)
}

private func sendFrame(_ data: Data, to fd: Int32, until deadline: TimeInterval) throws {
    guard data.count <= frameLimit else { throw LocalSocketError.oversizedFrame }
    func writeAll(_ bytes: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < bytes.count {
            try waitFor(fd, Int16(POLLOUT), until: deadline)
            let n = send(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, Int32(MSG_NOSIGNAL))
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0 else { throw LocalSocketError.disconnected }
            offset += n
        }
    }
    try withUnsafeBytes(of: UInt32(data.count).bigEndian, writeAll)
    try data.withUnsafeBytes(writeAll)
}
