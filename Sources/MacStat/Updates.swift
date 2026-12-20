import AppKit
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
final class Updates: NSObject {
    static let shared = Updates()
    #if canImport(Sparkle)
    private lazy var controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    func start() { _ = controller }

    func addItems(to menu: NSMenu) {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        let check = menu.addItem(withTitle:"检查更新…  v" + version, action:#selector(checkNow), keyEquivalent:"")
        check.target = self
        let auto = menu.addItem(withTitle:"自动检查更新",action:#selector(toggleChecks),keyEquivalent:"")
        auto.target = self
        auto.state = controller.updater.automaticallyChecksForUpdates ? .on : .off
    }

    @objc private func toggleChecks() {
        controller.updater.automaticallyChecksForUpdates.toggle()
    }

    @objc private func checkNow() {
        NSApp.activate()
        controller.checkForUpdates(nil)
    }
    #else
    // Plain swift builds and unit-test hosts do not embed a release framework.
    func start() {}
    func addItems(to menu:NSMenu) {}
    #endif
}
