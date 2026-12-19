// SPDX-License-Identifier: MIT

import AppKit
import Sparkle

/// Sparkle owns the update schedule and user preferences. Scheduled checks never steal focus.
@MainActor
final class AppUpdates: NSObject, @MainActor SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: self
    )
    private var started = false
    private var canInterrupt: () -> Bool = { false }
    private var showIndicator: (Bool) -> Void = { _ in }
    private var available = false {
        didSet { if oldValue != available { showIndicator(available) } }
    }
    private var isRelaunching = false
    private var manualCheckPending = false

    // A manual response can activate micu and take focus from an editor.
    // Background checks must keep the recording key available.
    var blocksNewRecording: Bool {
        isRelaunching || (manualCheckPending && controller.updater.sessionInProgress)
    }

    static func isConfigured(in bundle: Bundle) -> Bool {
        guard let info = bundle.infoDictionary,
              let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32,
              info["SUFeedURL"] as? String == "https://github.com/TadFuji/micu-gemini/releases/latest/download/appcast.xml"
        else { return false }
        return ["SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier"]
            .allSatisfy { info[$0] as? Bool == true }
    }

    func start(canInterrupt: @escaping () -> Bool, showIndicator: @escaping (Bool) -> Void) {
        guard !started, Self.isConfigured(in: .main) else { return }
        self.canInterrupt = canInterrupt
        self.showIndicator = showIndicator
        controller.startUpdater()
        started = true
    }

    func addMenuItems(to menu: NSMenu) {
        guard started else { return }
        let updater = controller.updater
        let checks = updater.automaticallyChecksForUpdates
        let ready = !isRelaunching && canInterrupt() && updater.canCheckForUpdates
        let check = menu.addItem(withTitle: available ? "アップデートがあります…" : "アップデートを確認…",
                                 action: ready ? #selector(checkNow) : nil, keyEquivalent: "")
        check.target = self
        check.isEnabled = ready
        check.toolTip = canInterrupt() ? "更新で再起動すると、今回の履歴と再処理用の音声は消えます。"
            : "録音や処理を終え、編集中の設定を保存してから確認してください。"

        let options = NSMenu(title: "自動アップデート")
        let automatic = options.addItem(withTitle: "新しいバージョンを自動で確認",
                                        action: #selector(toggleChecks), keyEquivalent: "")
        automatic.target = self
        automatic.state = checks ? .on : .off
        let enabled = checks && updater.allowsAutomaticUpdates
        let install = options.addItem(withTitle: "終了時に自動インストール",
                                      action: enabled ? #selector(toggleInstallation) : nil, keyEquivalent: "")
        install.target = self
        install.isEnabled = enabled
        install.state = enabled && updater.automaticallyDownloadsUpdates ? .on : .off
        install.toolTip = "新しい版をダウンロードし、micu Gemini の終了時にインストールします。"
        menu.addItem(withTitle: options.title, action: nil, keyEquivalent: "").submenu = options
        menu.addItem(.separator())
    }

    @objc private func checkNow() {
        guard canInterrupt(), !isRelaunching, controller.updater.canCheckForUpdates else { return }
        manualCheckPending = !available
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    @objc private func toggleChecks() {
        let updater = controller.updater
        if updater.automaticallyChecksForUpdates { updater.automaticallyDownloadsUpdates = false }
        updater.automaticallyChecksForUpdates.toggle()
    }

    @objc private func toggleInstallation() {
        let updater = controller.updater
        guard updater.automaticallyChecksForUpdates, updater.allowsAutomaticUpdates else { return }
        updater.automaticallyDownloadsUpdates.toggle()
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        manualCheckPending = false
        available = !handleShowingUpdate
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { available = false }
    func standardUserDriverWillFinishUpdateSession() {
        manualCheckPending = false
        available = false
    }

    // A dictation may have begun since the user first opened Sparkle's window.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { canInterrupt() }
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { isRelaunching = true }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        manualCheckPending = false
        isRelaunching = false
    }
}
