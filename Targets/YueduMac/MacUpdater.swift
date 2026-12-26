import Observation
import Sparkle
import SwiftUI

/// Keeps the app downloaded outside the App Store up to date, through Sparkle: it looks in the
/// release feed once a day (`SUFeedURL` in Info.plist), shows what a new version brings, and
/// replaces the app and opens it again. How a release gets into the feed: Technotes/MacRelease.md.
@MainActor
@Observable
final class MacUpdater {
    /// False while a check or an installation is under way.
    private(set) var canCheck = false
    private var storedChecksAutomatically = false
    private var storedInstallsAutomatically = false

    @ObservationIgnored private let controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init() {
        // Sparkle keeps the two settings, and its own update window changes them too.
        let updater = controller.updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.read() }
            },
            updater.observe(\.automaticallyChecksForUpdates) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.read() }
            },
            updater.observe(\.automaticallyDownloadsUpdates) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.read() }
            },
        ]
    }

    /// Called once the app has finished launching. A Debug build stays as it was built: a release
    /// would replace it with an app that lacks the work being tried.
    func start() {
        #if !DEBUG
        controller.startUpdater()
        #endif
    }

    /// 檢查更新…: says what it found, also when there is nothing new.
    func check() {
        controller.checkForUpdates(nil)
    }

    /// 自動檢查更新.
    var checksAutomatically: Bool {
        get { storedChecksAutomatically }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    /// 自動下載並安裝更新: a new version is put in place when the app quits, without asking.
    var installsAutomatically: Bool {
        get { storedInstallsAutomatically }
        set { controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    private func read() {
        let updater = controller.updater
        if canCheck != updater.canCheckForUpdates { canCheck = updater.canCheckForUpdates }
        if storedChecksAutomatically != updater.automaticallyChecksForUpdates {
            storedChecksAutomatically = updater.automaticallyChecksForUpdates
        }
        if storedInstallsAutomatically != updater.automaticallyDownloadsUpdates {
            storedInstallsAutomatically = updater.automaticallyDownloadsUpdates
        }
    }
}

/// 檢查更新…, under 關於 in the app's menu, where Mac apps keep it.
struct MacUpdateCommands: Commands {
    let updater: MacUpdater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(localized("Mac.CheckForUpdates")) { updater.check() }
                .disabled(!updater.canCheck)
        }
    }
}

/// The settings window's section on updates.
struct MacUpdateSettings: View {
    @Bindable var updater: MacUpdater

    var body: some View {
        Section {
            Toggle(localized("Mac.ChecksForUpdatesAutomatically"), isOn: $updater.checksAutomatically)
            Toggle(localized("Mac.InstallsUpdatesAutomatically"), isOn: $updater.installsAutomatically)
                .disabled(!updater.checksAutomatically)
        }
    }
}

#Preview {
    Form { MacUpdateSettings(updater: MacUpdater()) }
        .formStyle(.grouped)
}
