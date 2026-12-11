import Foundation

/// The environment CLIs are launched with.
///
/// Apps started from Finder or the Dock do not inherit the user's shell PATH, so
/// `claude`, `codex` and `agy` (often in ~/.local/bin, /opt/homebrew/bin or an
/// nvm folder) would not be found. On macOS we ask the user's login shell for its
/// environment once and use that as the base for every run.
public enum ShellEnvironment {
    private static let marker = "__BOID_ENV_BEGIN__"
    private static let cached: [String: String] = load()

    /// The process environment merged with the login shell's (shell wins).
    public static var current: [String: String] { cached }

    static func load() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        #if os(macOS)
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        if let fromShell = capture(shell: shell) {
            environment.merge(fromShell) { _, shellValue in shellValue }
        }
        #endif
        return environment
    }

    /// Runs `<shell> -ilc 'printf marker; env -0'` and parses what follows the marker.
    /// Interactive + login so that PATH set in .zshrc / .zprofile / .bash_profile is seen.
    static func capture(shell: String, timeout: TimeInterval = 5) -> [String: String]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "printf '\(marker)'; env -0"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        let box = ProcessBox(process)
        let deadline = DispatchWorkItem { if box.process.isRunning { box.process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return parse(data)
    }

    /// Parses NUL-separated KEY=VALUE pairs that follow the marker.
    static func parse(_ data: Data) -> [String: String]? {
        let text = String(decoding: data, as: UTF8.self)
        guard let range = text.range(of: marker) else { return nil }
        var result: [String: String] = [:]
        for entry in text[range.upperBound...].split(separator: "\0", omittingEmptySubsequences: true) {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[..<equals])
            guard !key.isEmpty, !key.contains("\n") else { continue }
            result[key] = String(entry[entry.index(after: equals)...])
        }
        // Shell-internal values that should not leak into child processes.
        for key in ["_", "SHLVL", "PWD", "OLDPWD"] { result.removeValue(forKey: key) }
        return result.isEmpty ? nil : result
    }
}

private final class ProcessBox: @unchecked Sendable {
    let process: Process
    init(_ process: Process) { self.process = process }
}
