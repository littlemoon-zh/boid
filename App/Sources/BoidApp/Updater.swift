#if os(macOS)
import BoidCore
import Foundation
import Observation
import Sparkle

/// Wraps Sparkle. Updates are only enabled when running as a packaged boid.app
/// (which carries SUFeedURL in its Info.plist); `swift run` skips them.
@MainActor
@Observable
final class Updater {
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    var canCheckForUpdates = false

    var isEnabled: Bool { controller != nil }

    var currentVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info["CFBundleVersion"] as? String
        return build.map { "\(version) (\($0))" } ?? version
    }

    init() {
        guard !DemoMode.isRequested(), Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil,
                                                      userDriverDelegate: nil)
        self.controller = controller
        canCheckForUpdates = controller.updater.canCheckForUpdates
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}
#endif
