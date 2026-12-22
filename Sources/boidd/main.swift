import BoidCore
import Foundation

let helper = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("boidctl")
let build = ProcessInfo.processInfo.environment["BOID_HOST_BUILD"] ?? "dev"
do {
    try await DaemonHost().serve(paths: .default(), boidctl: helper.path, build: build)
} catch LocalSocketError.alreadyRunning {
    // Two clients started at once. The winner already owns this profile.
} catch {
    FileHandle.standardError.write(Data("boidd: \(error)\n".utf8))
    exit(1)
}
