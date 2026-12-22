#if os(macOS)
import BoidCore
import CryptoKit
import Darwin
import Foundation
import Security

/// On demand, scoped to this GUI login. The client checks the socket for
/// readiness and always tries an existing owner before reaching this code.
enum DaemonLauncher {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func launch(paths: BoidPaths) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try bootstrap(paths) })
            }
        }
    }

    private static func bootstrap(_ paths: BoidPaths) throws {
        if !FileManager.default.fileExists(atPath: paths.root.path) {
            try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let root = paths.root.resolvingSymlinksInPath().standardizedFileURL
        let host = root.appendingPathComponent("daemon-host.noindex", isDirectory: true)
        // Set the private mode at creation, even if multiple apps start together.
        if mkdir(host.path, 0o700) != 0, errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: host.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              attrs[.ownerAccountID] as? UInt32 == getuid(),
              let mode = attrs[.posixPermissions] as? Int, mode & 0o077 == 0 else {
            throw Failure("Boid needs a private daemon folder owned by the current user.")
        }

        let executable = try stage(in: host)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
        let memory = paths.memoryDir.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(paths.memoryDir.lastPathComponent).standardizedFileURL.path
        let env = ["BOID_HOME": root.path, "BOID_MEMORY_DIR": memory, "BOID_HOST_BUILD": version]
        let domain = "gui/\(getuid())"
        // Different host builds never need to unload or kill each other. The
        // per-profile socket lock still admits exactly one daemon at a time.
        let identity = [executable.path, version, memory].joined(separator: "\0")
        let label = "io.github.littlemoon-zh.boid.runtime." + digest(Data(identity.utf8))
        var job: [String: Any] = [
            "Label": label, "ProgramArguments": [executable.path],
            "EnvironmentVariables": env, "RunAtLoad": true, "ThrottleInterval": 1
        ]
        if let identifier = Bundle.main.bundleIdentifier { job["AssociatedBundleIdentifiers"] = [identifier] }

        // Only these three values go on disk. boidd resolves the login shell
        // environment itself. No job is installed into ~/Library/LaunchAgents.
        let plist = host.appendingPathComponent("\(UUID().uuidString).plist")
        let data = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
        try data.write(to: plist, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: plist) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plist.path)
        let status = try launchctl(["bootstrap", domain, plist.path])
        if status != 0 {
            // A transient job can outlive its process. kickstart without -k
            // reuses a running instance, including during simultaneous opens.
            let restart = try launchctl(["kickstart", "\(domain)/\(label)"])
            guard restart == 0 else {
                throw Failure("Could not start Boid's background service (launchctl \(status), \(restart)).")
            }
        }
    }

    private static func launchctl(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + 5) == .success else {
            if process.isRunning { process.terminate() }
            throw Failure("Timed out while contacting launchd.")
        }
        return process.terminationStatus
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Keep the daemon and the exact boidctl it invokes outside the Sparkle
    /// replacement path. Never edit an installed copy under a live process.
    private static func stage(in host: URL) throws -> URL {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Boid Agents.app")
        let bundled = FileManager.default.fileExists(atPath: helper.path)
        let relative = bundled ? "Boid Agents.app/Contents/MacOS" : "."
        let source = bundled ? helper.appendingPathComponent("Contents/MacOS") : try toolDirectory()
        let tools = ["boidd", "boidctl"]
        func fingerprint(_ directory: URL) throws -> String {
            try tools.map { tool in
                let url = directory.appendingPathComponent(tool)
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      FileManager.default.isExecutableFile(atPath: url.path) else {
                    throw Failure("Invalid Boid background executable \(tool).")
                }
                return digest(try Data(contentsOf: url, options: .mappedIfSafe))
            }.joined()
        }
        let expected = try fingerprint(source)
        let destination = host.appendingPathComponent(digest(Data(expected.utf8)), isDirectory: true)
        if !FileManager.default.fileExists(atPath: destination.path) {
            let temp = host.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: temp) }
            if bundled {
                try FileManager.default.copyItem(at: helper, to: temp.appendingPathComponent("Boid Agents.app"))
            } else {
                for tool in tools {
                    try FileManager.default.copyItem(at: source.appendingPathComponent(tool),
                                                     to: temp.appendingPathComponent(tool))
                }
            }
            // Publish the pair atomically. Another launcher may have won.
            if renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) != 0, errno != EEXIST {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        let directory = destination.appendingPathComponent(relative).standardizedFileURL
        guard directory.resolvingSymlinksInPath().path == directory.path,
              try fingerprint(directory) == expected else {
            throw Failure("The installed Boid background executables do not match this build.")
        }
        if bundled { try verifyIdentity(destination.appendingPathComponent("Boid Agents.app")) }
        return directory.appendingPathComponent("boidd")
    }

    // Developer ID builds sign the helper bundle with the same designated
    // requirement as the app. An ad hoc build cannot share that identity.
    private static func verifyIdentity(_ helper: URL) throws {
        let flags = SecCSFlags()
        var app: SecCode?
        var appCode: SecStaticCode?
        var requirement: SecRequirement?
        var code: SecStaticCode?
        guard SecCodeCopySelf(flags, &app) == errSecSuccess, let app,
              SecCodeCopyStaticCode(app, flags, &appCode) == errSecSuccess, let appCode,
              SecCodeCopyDesignatedRequirement(appCode, flags, &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(helper as CFURL, flags, &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else {
            throw Failure("Boid's background helper does not match the app's signing identity.")
        }
    }

    private static func toolDirectory() throws -> URL {
        guard let executable = Bundle.main.executableURL else { throw Failure("Cannot locate Boid.") }
        var candidates = [executable.deletingLastPathComponent()]
        if Bundle.main.bundleURL.pathExtension != "app",
           let prefix = executable.path.range(of: "/App/.build/", options: .backwards) {
            // swift run --package-path App builds just the GUI.
            let root = URL(fileURLWithPath: String(executable.path[..<prefix.lowerBound]))
            #if DEBUG
            candidates.append(root.appendingPathComponent(".build/debug"))
            #else
            candidates.append(root.appendingPathComponent(".build/release"))
            #endif
        }
        for directory in candidates where ["boidd", "boidctl"].allSatisfy({
            FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent($0).path)
        }) { return directory }
        throw Failure("Missing boidd or boidctl. Reinstall Boid or run swift build in the repository root.")
    }
}
#endif
