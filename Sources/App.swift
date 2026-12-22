// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
import AVFoundation
import AppKit
import ApplicationServices

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let runtime = Runtime()
    private let menu = NSMenu()
    private var status: NSStatusItem!
    private lazy var panel = Dashboard()
    private var timer: Timer?
    private var sessionLocked = false, sleeping = false, switched = false
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        menu.autoenablesItems = false
        status.menu = menu
        panel.window?.delegate = self
        panel.perform = { [weak self] in self?.perform($0) }
        runtime.levelChanged = { [weak self] level in
            guard let self, self.panel.window?.isVisible == true else { return }
            self.panel.level(level)
        }
        runtime.refresh = { [weak self] in self?.refresh() }
        runtime.show = { [weak self] in self?.openPanel() }
        runtime.didFinishQuitting = { NSApp.reply(toApplicationShouldTerminate: true) }
        let timer = Timer(
            timeInterval: 0.2, target: self, selector: #selector(tick(_:)), userInfo: nil, repeats: true)
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(sleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(wake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(
            self, selector: #selector(switchOut(_:)), name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil)
        center.addObserver(
            self, selector: #selector(switchIn(_:)), name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil)
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self, selector: #selector(lock(_:)), name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(
            self, selector: #selector(unlock(_:)), name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil)
        runtime.initial()
    }
    @objc private func tick(_ timer: Timer) { runtime.tick() }
    @objc private func sleep(_ event: Notification) {
        sleeping = true
        updateLocks()
    }
    @objc private func wake(_ event: Notification) {
        sleeping = false
        updateLocks()
    }
    @objc private func lock(_ event: Notification) {
        sessionLocked = true
        updateLocks()
    }
    @objc private func unlock(_ event: Notification) {
        sessionLocked = false
        updateLocks()
    }
    @objc private func switchOut(_ event: Notification) {
        switched = true
        updateLocks()
    }
    @objc private func switchIn(_ event: Notification) {
        switched = false
        updateLocks()
    }
    private func updateLocks() {
        if sleeping || sessionLocked || switched { runtime.suspend() } else { runtime.resume() }
    }
    private func refresh() {
        let d = runtime.display
        let icon =
            d.warning
            ? "exclamationmark.triangle"
            : d.voiceActive ? "mic.fill" : d.mode == .on ? "waveform" : d.mode == .testing ? "ear" : "mic.slash"
        status.button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: "To me, my skydive")
        status.button?.imagePosition = .imageLeading
        status.button?.title = ""
        status.button?.toolTip = "To me, my skydive · " + d.message
        panel.display(d)
    }
    func openPanel() {
        runtime.access()
        refresh()
        panel.show()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPanel()
        return true
    }
    func windowWillClose(_ n: Notification) {
        runtime.closePanel()
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        runtime.finish() ? .terminateNow : .terminateLater
    }
    private func perform(_ action: Dashboard.Action) {
        switch action {
        case .personal: runtime.togglePersonal()
        case .forget: runtime.clearPersonal()
        case .practice(let key): runtime.learn(key)
        case .save: runtime.saveExample()
        case .accessibility: runtime.authorizeAX()
        case .mic: runtime.authorizeMic()
        case .option(let phrase): runtime.choose(phrase)
        case .preview: runtime.preview()
        case .effect(let id): runtime.adjust(id)
        case .volume(let amount): runtime.adjustLevel(amount)
        case .reset: runtime.choose(nil)
        case .locate: NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        case .toggle:
            if runtime.display.mode == .on { runtime.stop() } else { runtime.start(.on) }
        case .audition:
            if runtime.display.mode == .testing {
                runtime.stop()
            } else {
                openPanel()
                runtime.start(.testing)
            }
        case .wake: runtime.submit(runtime.display.voiceActive ? .mute : .wake)
        case .exit: runtime.submit(.exit)
        case .quit: NSApp.terminate(nil)
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        runtime.access()
        let d = runtime.display
        func item(_ text: String, _ tag: Int, enabled: Bool = true, key: String = "") {
            let item = NSMenuItem(title: text, action: #selector(menuClick(_:)), keyEquivalent: key)
            item.target = self
            item.tag = tag
            item.isEnabled = enabled
            menu.addItem(item)
        }
        item("To me, my skydive", 0, enabled: false)
        item(d.message, 0, enabled: false)
        menu.addItem(.separator())
        item(
            d.mode == .on ? tr("Pause local listening", "暂停本机监听") : tr("Start listening", "开始监听"), 1,
            enabled: !d.loading && d.learning == nil)
        item(
            d.voiceActive ? tr("Mute voice", "手动关麦") : d.primaryWake + tr("   ·   Wake", "   ·   唤醒"), 2,
            enabled: (d.voiceActive || d.mode == .on) && !d.busy && d.trusted)
        item(
            d.primaryExit + tr("   ·   Stop and quit", "   ·   停止并退出"), 3, enabled: d.trusted && d.mode != .testing)
        menu.addItem(.separator())
        item(tr("Phrases, effects and permissions…", "口令、声光与权限…"), 4, key: ",")
        item(tr("Preview", "声光预览"), 7, enabled: !d.voiceActive && !d.busy && d.learning == nil)
        item(
            d.mode == .testing
                ? tr("End test", "结束测试") : tr("Test phrases without controlling Skydive", "试口令，暂不控制 Skydive"), 5,
            enabled: !d.voiceActive && !d.busy && !d.loading)
        menu.addItem(.separator())
        item(tr("Quit To me, my skydive", "退出 To me, my skydive"), 6, key: "q")
    }
    @objc private func menuClick(_ sender: NSMenuItem) {
        switch sender.tag {
        case 1:
            if !runtime.display.mic || !runtime.display.trusted { openPanel() }
            perform(.toggle)
        case 2: perform(.wake)
        case 3: perform(.exit)
        case 4: openPanel()
        case 5: perform(.audition)
        case 6: perform(.quit)
        case 7: perform(.preview)
        default: break
        }
    }
}

@main struct App {
    @MainActor static func main() {
        // Read-only check for a locally built bundle. No audio input, user text, or app control.
        if CommandLine.arguments.dropFirst().first == "--check" {
            do {
                let listener = try Listener(
                    resources: Bundle.main.resourceURL!.appendingPathComponent("Models"),
                    patterns: CallPatterns())
                var quiet = true
                listener.feed(
                    Array(repeating: 0, count: 24_576), activity: { if $0 { quiet = false } },
                    onPhrase: { _ in quiet = false })
                for cue in Cue.allCases {
                    guard
                        let url = Bundle.main.url(
                            forResource: cue.rawValue, withExtension: "wav", subdirectory: "Sounds")
                    else { throw Issue("missing sound") }
                    let file = try AVAudioFile(forReading: url)
                    guard file.length > 0 && file.fileFormat.sampleRate == 48000 else {
                        throw Issue("invalid sound")
                    }
                }
                print("sounds=ok models=ok silence=\(quiet)")
                guard quiet else { exit(2) }
            } catch {
                print("Preflight failed")
                exit(1)
            }
            return
        }
        if let id = Bundle.main.bundleIdentifier,
            let existing = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: {
                $0.processIdentifier != getpid() && !$0.isTerminated && $0.bundleURL == Bundle.main.bundleURL
            })
        {
            existing.activate()
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
