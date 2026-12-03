import AppKit
import Combine
import Sparkle

@MainActor
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = AppUpdater()

    @Published private(set) var automaticUpdates = false
    @Published private(set) var canCheck = false
    @Published private(set) var status: String?
    @Published private(set) var isReady = false

    private lazy var updater = SPUUpdater(
        hostBundle: .main, applicationBundle: .main,
        userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: self), delegate: self
    )
    private var subscriptions = Set<AnyCancellable>()

    func start() {
        guard !isReady else { return }
        do {
            try updater.start()
        } catch {
            status = "更新服务启动失败。\(error.localizedDescription)"
            return
        }
        isReady = true
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        // Sparkle's own update window can change this preference too.
        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                automaticUpdates = enabled
                if updater.automaticallyChecksForUpdates != enabled {
                    updater.automaticallyChecksForUpdates = enabled
                }
            }
            .store(in: &subscriptions)
    }

    func setAutomaticUpdates(_ enabled: Bool) {
        guard isReady, automaticUpdates != enabled else { return }
        updater.automaticallyDownloadsUpdates = enabled
        if enabled && !updater.sessionInProgress {
            updater.checkForUpdatesInBackground()
        }
    }

    func checkManually() {
        guard canCheck else { return }
        AppWindowBridge.shared.showUpdateWindowsAboveSettings(true)
        updater.checkForUpdates()
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        if updateCheck == .updatesInBackground && !automaticUpdates {
            throw CocoaError(.userCancelled)
        }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                   forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        status = "发现新版本 \(update.displayVersionString)"
        AppWindowBridge.shared.showUpdateWindowsAboveSettings(true)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        AppWindowBridge.shared.showUpdateWindowsAboveSettings(false)
        status = nil
    }
}
