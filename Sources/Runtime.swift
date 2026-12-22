// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
import AVFoundation
import AppKit
import ApplicationServices

@MainActor final class Runtime {
    let controller = VoiceControl(Account())
    let device = Microphone()
    let feedback = Feedback()
    lazy var activity = ActionSounds(audio: feedback)
    var refresh: () -> Void = {}
    var show: () -> Void = {}
    var didFinishQuitting: () -> Void = {}
    private(set) var display = Display()
    private var listener: Listener?
    private var profiles = CallPatterns()
    private var example: (Phrase, Data)?
    private var peak: Float = 0
    private var startingTest = false
    func closePanel() {
        if display.mode == .testing || startingTest { stop() }
    }
    var levelChanged: (Float) -> Void = { _ in }
    private var lastPulse = 0.0
    private var lastCheck = 0.0
    private var retryAfter = 0.0
    private var failedMutes = 0
    private var restarted = 0
    private var lastRestart = 0.0
    private var blocked = false
    private var resuming = false
    private var awaitingTrust = false
    private var pendingExit = false, pendingMute = false, quitting = false
    private var token = 0
    private var lastCommand = 0.0
    private let prefs = UserDefaults.standard
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init() {
        profiles = CallPatterns.load(prefs.data(forKey: CallPatterns.key))
        display.patterns = Set(profiles.entries.compactMap(\.phrase))
        display.personal = !profiles.isEmpty && !prefs.bool(forKey: CallPatterns.pauseKey)
        if let saved = prefs.stringArray(forKey: "effectsV1") {
            display.effects = Set(saved.compactMap(EffectSwitch.init(rawValue:)))
        }
        if prefs.object(forKey: "fxVolume") != nil {
            display.level = min(1, max(0, prefs.float(forKey: "fxVolume")))
        }
        feedback.options = display.effects
        feedback.volume = display.level
        if let saved = prefs.stringArray(forKey: "phraseSelectionV2") {
            display.phrases = Set(saved.compactMap(Phrase.init(rawValue:)))
        } else {
            if prefs.bool(forKey: "bare") { display.phrases.insert(.bare) }
            if prefs.bool(forKey: "my") { display.phrases.insert(.my) }
        }
        controller.note = { [weak self] message in self?.note(message) }
    }
    func note(_ text: String, warning: Bool = false) {
        display.message = text
        display.warning = warning
        refresh()
    }
    func access() {
        display.trusted = Access.trusted()
        display.mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    func initial() {
        access()
        // Preload the small cue files away from the first recognition event.
        if !display.effects.isDisjoint(with: [.tones, .clicks]) { feedback.prime() }
        if prefs.bool(forKey: "enabled") && display.mic && display.trusted {
            start(.on)
        } else {
            note(
                display.mic && display.trusted
                    ? tr("Ready. Select Start listening below.", "准备就绪，点下方按钮开始")
                    : tr("Allow both permissions to start listening", "允许两项权限后，即可开始监听"))
            show()
        }
    }
    func adjust(_ effect: EffectSwitch) {
        display.effects.formSymmetricDifference([effect])
        prefs.set(display.effects.map { $0.rawValue }.sorted(), forKey: "effectsV1")
        feedback.options = display.effects
        if !display.effects.contains(.clicks) { activity.reset() }
        if !display.effects.contains(.edge) { feedback.overlay.hide() }
        if !display.effects.contains(.tones) && !display.effects.contains(.clicks) { feedback.clear() }
        refresh()
    }
    func adjustLevel(_ value: Float) {
        display.level = value
        feedback.volume = value
        prefs.set(value, forKey: "fxVolume")
        refresh()
    }
    func preview() {
        guard !blocked, !quitting, !display.busy, controller.owned == nil, display.learning == nil else {
            note(tr("Mute Skydive before previewing effects", "请在 Skydive 关麦后预览"))
            return
        }
        feedback.preview()
    }
    func choose(_ phrase: Phrase?) {
        guard display.learning == nil else {
            refresh()
            return
        }
        if let phrase {
            display.phrases.formSymmetricDifference([phrase])
        } else {
            display.phrases = Phrase.defaults
        }
        prefs.set(display.phrases.map { $0.rawValue }.sorted(), forKey: "phraseSelectionV2")
        if display.mode == .testing {
            note(tr("Test mode. No actions will run.", "试口令中，只显示结果，不会操作 Skydive"))
        } else if display.mode == .on {
            note(tr("Listening  ·  ", "本机待命  ·  ") + display.primaryWake)
        } else {
            note(tr("Phrases saved", "口令已保存"))
        }
    }
    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
    func authorizeAX() {
        _ = Access.trusted(prompt: true)
        #if compiler(>=6.4.4)
            if #available(macOS 27.3, *) { return }
        #endif
        openPrivacy("Accessibility")
    }
    func authorizeMic(_ next: Mode = .off) {
        let before = token
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self, before == self.token else { return }
                    self.access()
                    if !allowed {
                        self.note(tr("Allow microphone access in System Settings", "请在系统设置中允许麦克风"), warning: true)
                    } else if next != .off {
                        self.start(next)
                    } else {
                        self.note(tr("Microphone allowed", "已允许麦克风"))
                    }
                }
            }
        case .authorized: if next != .off { start(next) }
        default:
            note(tr("Allow microphone access in System Settings", "请在系统设置中允许麦克风"), warning: true)
            openPrivacy("Microphone")
        }
    }

    private var canEdit: Bool {
        !blocked && !quitting && !display.busy && !display.loading && controller.owned == nil
    }
    private func reloadProfiles(saved: Phrase? = nil) {
        display.patterns = Set(profiles.entries.compactMap(\.phrase))
        display.personal = !profiles.isEmpty && !prefs.bool(forKey: CallPatterns.pauseKey)
        let current = display.mode
        if current != .off {
            start(current, saved: saved)
        } else {
            listener?.configure(CallPatterns())
            refresh()
        }
    }
    func togglePersonal() {
        guard canEdit, display.learning == nil, !profiles.isEmpty else {
            refresh()
            return
        }
        prefs.set(display.personal, forKey: CallPatterns.pauseKey)
        reloadProfiles()
    }
    func clearPersonal() {
        guard canEdit, display.learning == nil else { return }
        profiles = CallPatterns()
        prefs.removeObject(forKey: CallPatterns.key)
        prefs.removeObject(forKey: CallPatterns.pauseKey)
        reloadProfiles()
    }
    func learn(_ phrase: Phrase) {
        guard canEdit, display.learning == nil, display.mic, Phrase.defaults.contains(phrase) else {
            note(tr("Check microphone access and mute Skydive first", "请在麦克风可用且 Skydive 关麦后校准"))
            return
        }
        start(.testing, practice: phrase)
    }
    func saveExample() {
        guard canEdit, display.mode == .testing, let (phrase, sample) = example,
            display.learning == phrase, display.canSave
        else { return }
        var replacement = profiles
        guard replacement.add(phrase, vector: sample), let encoded = try? replacement.encoded() else {
            note(tr("Could not save this example. Try again.", "这次发音无法保存，请重试"), warning: true)
            return
        }
        prefs.set(encoded, forKey: CallPatterns.key)
        prefs.set(false, forKey: CallPatterns.pauseKey)
        profiles = replacement
        reloadProfiles(saved: phrase)
    }
    private func endPractice() {
        startingTest = false
        display.learning = nil
        display.canSave = false
        example = nil
        peak = 0
        levelChanged(0)
        display.inputName = ""
    }
    func start(_ mode: Mode, practice: Phrase? = nil, saved: Phrase? = nil) {
        guard mode != .on || display.learning == nil else { return }
        guard mode != .off, !quitting, !blocked, !display.loading else { return }
        if mode == .testing && (controller.owned != nil || display.busy) {
            note(tr("Mute voice before testing phrases", "请先手动关麦，再试口令"))
            return
        }
        access()
        if !display.mic {
            authorizeMic(mode)
            return
        }
        if mode == .on && !display.trusted {
            awaitingTrust = true
            note(tr("Allow control of Skydive to start listening", "允许本应用控制 Skydive 后将开始监听"))
            authorizeAX()
            return
        }
        token += 1
        let version = token
        awaitingTrust = false
        activity.reset()
        feedback.clear()
        device.stop()
        endPractice()
        display.mode = .off
        display.loading = true
        startingTest = mode == .testing
        display.learning = practice
        note(tr("Loading local models…", "正在准备本地模型…"))
        Task { @MainActor [self] in
            do {
                if listener == nil {
                    guard let models = Bundle.main.resourceURL?.appendingPathComponent("Models") else {
                        throw Issue(tr("Speech models missing", "找不到模型"))
                    }
                    let loaded = try await Task.detached(priority: .userInitiated) {
                        try Listener(resources: models)
                    }.value
                    guard version == token else { return }
                    listener = loaded
                }
                guard version == token, let listener else { return }
                listener.configure(display.personal ? profiles : CallPatterns())
                try device.begin(listener, practice: mode == .testing ? practice : nil) { [weak self] event in
                    self?.input(event)
                }
                display.inputName = device.inputName
                lastPulse = now
                display.loading = false
                startingTest = false
                display.mode = mode
                if mode == .on, let owner = controller.owned, display.effects.contains(.clicks) {
                    activity.bind(owner)
                }
                prefs.set(mode == .on, forKey: "enabled")
                if let practice {
                    note(tr("Say once in 4s  ·  ", "请在 4 秒内说一次  ·  ") + practice.label)
                } else if controller.owned != nil {
                    note(tr("Voice is on. Take your time.", "语音已开启，停顿不会关麦"))
                } else if let saved {
                    note(tr("Saved  ·  ", "已保存  ·  ") + saved.label + tr("  ·  Try it again", "  可再说一遍测试"))
                } else {
                    note(
                        mode == .testing
                            ? tr("Test mode. No actions will run.", "试口令中，只显示结果，不会操作 Skydive")
                            : tr("Listening  ·  ", "本机待命  ·  ") + display.primaryWake)
                }
            } catch {
                guard version == token else { return }
                display.loading = false
                stop(persist: true, releaseVoice: controller.owned == nil)
                note(error.localizedDescription, warning: true)
                show()
            }
        }
    }
    func stop(persist: Bool = true, releaseVoice: Bool = true) {
        awaitingTrust = false
        token += 1
        activity.reset()
        feedback.clear()
        device.stop()
        endPractice()
        display.mode = .off
        display.loading = false
        if persist { prefs.set(false, forKey: "enabled") }
        if releaseVoice && (controller.owned != nil || display.busy) { submit(.mute) }
        if !display.busy { note(tr("Local listening paused", "本机监听已暂停")) }
        refresh()
    }
    func suspend() {
        guard !blocked else { return }
        blocked = true
        resuming = display.mode == .on || prefs.bool(forKey: "enabled")
        stop(persist: false)
    }
    func resume() {
        guard blocked else { return }
        blocked = false
        if resuming { start(.on) }
        resuming = false
    }
    private func lostInput() {
        let old = display.mode
        guard old != .off else { return }
        // Input hardware may switch while Skydive is speaking. Reopen only the local recognizer.
        stop(persist: false, releaseVoice: false)
        guard !blocked && !quitting else { return }
        if now - lastRestart > 30 { restarted = 0 }
        restarted += 1
        lastRestart = now
        let version = token
        if restarted > 3 {
            note(tr("Microphone stalled. Select an input again.", "麦克风未响应，请重新选择输入设备"), warning: true)
            show()
            return
        }
        note(tr("Input changed. Reconnecting…", "输入设备已变化，正在重新连接"))
        Task { @MainActor [self] in
            try? await Task.sleep(nanoseconds: 950_000_000)
            if token == version { start(old) }
        }
    }
    private func input(_ event: InputEvent) {
        switch event {
        case .pulse(let at, let level):
            peak = max(peak, level)
            lastPulse = at
        case .error: lostInput()
        case .example(let key, let result):
            guard display.mode == .testing, display.learning == key else { return }
            switch result {
            case .success(let sample):
                display.canSave = true
                example = (key, sample)
                note(tr("Did you say “", "刚才说的是「") + key.label + tr("”? Save to confirm.", "」吗？确认后点「保存发音」"))
            case .failure(let issue):
                display.learning = nil
                note(issue.text, warning: true)
            }
        case .phrase(let p, let personal):
            guard display.learning == nil else { return }
            guard !feedback.previewing else { return }
            let intent = p.intent(in: display.phrases)
            if display.mode == .testing {
                if intent == .wake { feedback.accept() } else if intent == .exit { feedback.released() }
                note(
                    (personal ? tr("Personal", "个人") : tr("General", "通用")) + "  ·  \(p.label)  ·  "
                        + (intent == .wake
                            ? tr("Wake", "会唤醒") : intent == .exit ? tr("Exit", "会退出") : tr("Disabled", "此口令未启用")))
                return
            }
            guard display.mode == .on, !quitting, !blocked, let intent else { return }
            if intent == .wake && now - lastCommand < 1.3 { return }
            lastCommand = now
            submit(intent == .exit ? .exit : .wake)
        }
    }
    func tick() {
        if display.mode != .off {
            levelChanged(peak)
            peak = 0
        }
        if display.mode == .on && !display.busy && !blocked && !quitting { activity.tick(now) }
        if display.mode != .off, !display.loading, now - lastPulse > 3.5 { lostInput() }
        if now - lastCheck >= 1.0 {
            lastCheck = now
            let prior = (display.trusted, display.mic)
            access()
            let priorName = display.inputName
            if display.mode != .off { display.inputName = device.inputName }
            if prior != (display.trusted, display.mic) || priorName != display.inputName { refresh() }
            if !display.busy, controller.observeVoice() {
                failedMutes = 0
                display.voiceActive = false
                activity.afterMute(now)
                refresh()
            }
            if awaitingTrust && display.trusted { start(.on) }
            if display.mode != .off && (!display.mic || (display.mode == .on && !display.trusted)) {
                stop()
                note(
                    tr("Permissions changed. Check microphone and control access.", "权限已变化，请检查麦克风和控制权限"),
                    warning: true)
                show()
            }
        }
        // Retry only a mute that was already requested and failed. Silence is never a request.
        if !display.busy, controller.owned != nil, failedMutes > 0, failedMutes < 3, now >= retryAfter {
            submit(.mute)
        }
    }
    enum Request { case wake, mute, exit }
    func submit(_ request: Request) {
        if request == .wake && (quitting || blocked || display.mode != .on || !device.running) { return }
        if request == .exit && display.mode == .testing { return }
        if display.busy {
            if request == .exit { pendingExit = true }
            if request == .mute { pendingMute = true }
            return
        }
        display.busy = true
        refresh()
        Task { @MainActor [self] in
            do {
                switch request {
                case .wake:
                    failedMutes = 0
                    // The first note belongs to recognition. Skydive supplies its own readiness cue.
                    feedback.accept()
                    await Task.yield()
                    if display.mode == .on && !blocked && !quitting && !pendingExit && !pendingMute {
                        if try await controller.wake(), let owner = controller.owned,
                            display.effects.contains(.clicks)
                        {
                            activity.bind(owner)
                        }
                    }
                case .mute:
                    try await controller.muteOwned()
                    activity.afterMute(now)
                    failedMutes = 0
                    if display.mode == .off {
                        note(tr("Local listening paused. Skydive muted.", "本机监听已暂停，Skydive 已关麦"))
                    }
                case .exit:
                    activity.reset()
                    try await controller.exit()
                    failedMutes = 0
                    if !blocked { feedback.released() }
                }
            } catch {
                let message = error.localizedDescription
                if controller.owned != nil {
                    if request == .mute {
                        failedMutes += 1
                        retryAfter = now + 1.2
                    } else {
                        pendingMute = true
                    }
                }
                note(message, warning: true)
                if failedMutes >= 3 || request == .exit { show() }
                if request != .mute && !blocked { feedback.unavailable() }
            }
            display.voiceActive = controller.owned != nil
            display.busy = false
            if pendingExit {
                pendingExit = false
                pendingMute = false
                submit(.exit)
            } else if pendingMute {
                pendingMute = false
                if controller.owned != nil { submit(.mute) }
            }
            if quitting && !display.busy { didFinishQuitting() }
            refresh()
        }
    }
    func finish() -> Bool {
        quitting = true
        stop(persist: false)
        return !display.busy
    }
}
