import Foundation
import XCTest
@testable import BoidCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class LocalSocketTests: XCTestCase, @unchecked Sendable {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    func testOneOwnerPerFolderAndReconnectThroughAlias() async throws {
        let base = folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent(String(repeating: "dir", count: 45))
        let server = try LocalSocket(root: root)
        defer { server.close() }
        let alias = base.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        let other = try LocalSocket(root: alias)
        defer { other.close() }
        XCTAssertEqual(server.path, other.path)
        await assertUnavailable(other)
        try server.listen { $0 }
        var info = stat()
        XCTAssertEqual(lstat(server.path, &info), 0)
        XCTAssertEqual(info.st_uid, geteuid())
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        for competing in [server, other] {
            XCTAssertThrowsError(try competing.listen { _ in Data() }) { error in
                guard case LocalSocketError.alreadyRunning = error else { return XCTFail("\(error)") }
            }
        }
        let first = try await other.request(Data("hello".utf8))
        XCTAssertEqual(first, Data("hello".utf8))
        server.close()
        await assertUnavailable(other)
        try other.listen { _ in Data("replacement".utf8) }
        server.close()
        let result = try await server.request(Data())
        XCTAssertEqual(result, Data("replacement".utf8))
    }

    func testParallelBinaryRequestsAndLargeFrames() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try LocalSocket(root: root)
        defer { server.close() }
        try server.listen { $0 }
        let client = try LocalSocket(root: root)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<12 {
                group.addTask {
                    let data = Data(repeating: UInt8(index), count: index * 64_000)
                    let result = try await client.request(data)
                    XCTAssertEqual(result, data)
                }
            }
            try await group.waitForAll()
        }
        let largest = Data(repeating: 255, count: 8 * 1024 * 1024)
        let echoed = try await client.request(largest)
        XCTAssertEqual(echoed, largest)
        do {
            _ = try await client.request(largest + Data([1]))
            XCTFail("Oversized request reached server")
        } catch LocalSocketError.oversizedFrame {}
    }

    func testTimeoutAfterConnectDoesNotAuthorizeReplay() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try LocalSocket(root: root)
        defer { server.close() }
        try server.listen { request in
            if request.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            return request
        }
        do {
            _ = try await server.request(Data(), timeout: 0.05)
            XCTFail("Expected a timeout")
        } catch LocalSocketError.timedOut {}
        // The late reply to the closed connection must not cause SIGPIPE.
        try await Task.sleep(for: .milliseconds(350))
        let next = try await server.request(Data([1]))
        XCTAssertEqual(next, Data([1]))
    }

    func testOnlyRemovesStaleSocketNodes() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try LocalSocket(root: root)
        defer { server.close() }
        let endpoint = URL(fileURLWithPath: server.path)
        defer { try? FileManager.default.removeItem(at: endpoint) }
        let marker = Data("do not erase".utf8)
        try marker.write(to: endpoint, options: .withoutOverwriting)
        XCTAssertThrowsError(try server.listen { $0 })
        XCTAssertEqual(try Data(contentsOf: endpoint), marker)
        try FileManager.default.removeItem(at: endpoint)
        let target = root.appendingPathComponent("marker")
        try marker.write(to: target)
        try FileManager.default.createSymbolicLink(at: endpoint, withDestinationURL: target)
        XCTAssertThrowsError(try server.listen { $0 })
        XCTAssertEqual(try Data(contentsOf: endpoint), marker)
        try FileManager.default.removeItem(at: endpoint)
        // Leave a socket node as a crashed service would.
        let fd = try socketAtPath(server.path, bindOnly: true)
        _ = close(fd)
        await assertUnavailable(server)
        try server.listen { $0 }
        let reply = try await server.request(marker)
        XCTAssertEqual(reply, marker)
    }

    func testRejectsOversizedWireHeaderAndOtherClientsCanContinue() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try LocalSocket(root: root)
        defer { server.close() }
        try server.listen { $0 }
        let stalled = try socketAtPath(server.path)
        defer { _ = close(stalled) }
        let invalid = try socketAtPath(server.path)
        defer { _ = close(invalid) }
        var size = UInt32.max
        XCTAssertEqual(send(invalid, &size, 4, Int32(MSG_NOSIGNAL)), 4)
        var poller = pollfd(fd: invalid, events: Int16(POLLIN), revents: 0)
        guard poll(&poller, 1, 2000) == 1 else { return XCTFail("Invalid header wasn't rejected") }
        XCTAssertEqual(recv(invalid, &size, 4, 0), 0)
        let result = try await server.request(Data([1, 0, 2]), timeout: 2)
        XCTAssertEqual(result, Data([1, 0, 2]))
    }

    private func assertUnavailable(_ client: LocalSocket) async {
        do {
            _ = try await client.request(Data())
            XCTFail("Unexpected listener")
        } catch LocalSocketError.unavailable {
        } catch { XCTFail("\(error)") }
    }
}

private func socketAtPath(_ path: String, bindOnly: Bool = false) throws -> Int32 {
    #if canImport(Darwin)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    #else
    let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #endif
    guard fd >= 0 else { throw LocalSocketError.system(errno) }
    var address = sockaddr_un()
    let size = socklen_t(MemoryLayout.size(ofValue: address))
    #if canImport(Darwin)
    address.sun_len = UInt8(size)
    #endif
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
    let result = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bindOnly ? bind(fd, $0, size) : connect(fd, $0, size)
        }
    }
    if result != 0 {
        let code = errno
        _ = close(fd)
        throw LocalSocketError.system(code)
    }
    return fd
}
