import Foundation
import Combine
import Sparkle

/// Manages application updates via Sparkle 2 framework.
@MainActor
final class UpdateManager: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = UpdateManager()

    @Published private(set) var canCheckForUpdates: Bool = false
    @Published var automaticallyChecksForUpdates: Bool = true {
        didSet {
            updaterController?.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            if !automaticallyChecksForUpdates {
                automaticallyDownloadsUpdates = false
            }
        }
    }
    @Published var automaticallyDownloadsUpdates: Bool = true {
        didSet {
            updaterController?.updater.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
        }
    }

    private(set) var updaterController: SPUStandardUpdaterController?
    private var cancellables = Set<AnyCancellable>()

    override init() {
        super.init()
        setupUpdater()
    }

    private func setupUpdater() {
        // Avoid starting Sparkle's XPC updater or network checks inside the XCTest host.
        guard NSClassFromString("XCTestCase") == nil else { return }

        // Only start updater in real app runtime with valid feed configuration
        guard Bundle.main.bundleIdentifier == "com.dopishi.app" ||
              Bundle.main.infoDictionary?["SUFeedURL"] != nil else {
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        self.updaterController = controller
        self.canCheckForUpdates = controller.updater.canCheckForUpdates
        self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        self.automaticallyDownloadsUpdates = controller.updater.automaticallyDownloadsUpdates

        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] canCheck in
                self?.canCheckForUpdates = canCheck
            }
            .store(in: &cancellables)
    }

    /// Refreshes current updater settings from Sparkle
    func refreshStatus() {
        guard let controller = updaterController else { return }
        self.canCheckForUpdates = controller.updater.canCheckForUpdates
        self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        self.automaticallyDownloadsUpdates = controller.updater.automaticallyDownloadsUpdates
    }

    /// Triggers an interactive update check with user-facing dialogs
    func checkForUpdates() {
        guard let controller = updaterController, controller.updater.canCheckForUpdates else {
            return
        }
        controller.checkForUpdates(nil)
    }
}
