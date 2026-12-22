// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
import AppKit

private final class Surface: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ rect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        rect.fill()
        super.draw(rect)
    }
}

private final class InputMeter: NSView {
    private var count = 0
    func setPeak(_ linear: Float) {
        let db = 20 * log10(max(1e-6, linear))
        let next = min(14, max(0, Int((db + 70) * 14 / 66)))
        if count != next {
            count = next
            needsDisplay = true
        }
    }
    override func draw(_ rect: NSRect) {
        for i in 0..<14 {
            let tint: NSColor = i >= 13 ? .systemOrange : (i > 8 ? .systemGreen : .systemTeal)
            (i < count ? tint : NSColor.tertiaryLabelColor.withAlphaComponent(0.20)).setFill()
            NSBezierPath(
                roundedRect: NSRect(x: CGFloat(i) * 7, y: 3, width: 4.5, height: 12), xRadius: 2, yRadius: 2
            ).fill()
        }
    }
}

enum Mode { case off, testing, on }
struct Display {
    var mode: Mode = .off
    var mic = false, trusted = false, busy = false, loading = false, warning = false
    var voiceActive = false
    var effects = Set(EffectSwitch.allCases)
    var level: Float = 0.62
    var phrases = Phrase.defaults
    var primaryWake: String {
        (Phrase.wakeRows + Phrase.extras).first { phrases.contains($0) && $0.direction == .wake }?.label
            ?? tr("Wake now", "手动唤醒")
    }
    var primaryExit: String {
        (Phrase.exitRows + Phrase.extras).first { phrases.contains($0) && $0.direction == .exit }?.label
            ?? tr("Exit now", "手动退出")
    }
    var patterns = Set<Phrase>()
    var personal = false
    var inputName = ""
    var learning: Phrase?
    var canSave = false
    var message = tr("Waiting for setup", "等待启用")
}

@MainActor final class Dashboard: NSWindowController {
    enum Action {
        case mic, accessibility, toggle, audition, locate, exit, wake, quit, reset
        case personal, forget, save
        case practice(Phrase)
        case option(Phrase)
        case effect(EffectSwitch)
        case preview
        case volume(Float)
    }
    var perform: (Action) -> Void = { _ in }
    private var controls: [NSButton: Action] = [:]
    private let info = NSTextField(labelWithString: "")
    private let micLabel = NSTextField(labelWithString: "")
    private let axLabel = NSTextField(labelWithString: "")
    private let micAccess = NSButton(), axAccess = NSButton(), toggle = NSButton(), audition = NSButton()
    private let permissionHelp = NSTextField(labelWithString: "")
    private let meter = InputMeter(frame: NSRect(x: 336, y: 240, width: 100, height: 18))
    private let personal = NSButton(), practice = NSButton()
    private var saved = Set<Phrase>()
    private var canSave = false
    private let reveal = NSButton(), more = NSButton()
    private var phraseButtons: [Phrase: NSButton] = [:]
    private var selected = Phrase.defaults
    private var fxButtons = [EffectSwitch: NSButton]()
    private let preview = NSButton()
    private let volume = NSSlider(value: 0.62, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let voice = NSButton(), exit = NSButton()
    private let indicator = NSImageView()
    private let canvas = Surface(frame: NSRect(x: 0, y: 0, width: 482, height: 680))
    private let blue = NSColor.systemBlue
    private let green = NSColor.systemGreen

    init() {
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 482, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        w.isReleasedWhenClosed = false
        w.title = "To me, my skydive"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.contentView = canvas
        w.center()
        super.init(window: w)
        build()
    }
    required init?(coder: NSCoder) { fatalError("No storyboard") }
    @discardableResult private func label(
        _ string: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ size: CGFloat = 13,
        _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor,
        field supplied: NSTextField? = nil, height: CGFloat = 20
    ) -> NSTextField {
        let field = supplied ?? NSTextField(labelWithString: "")
        field.stringValue = string
        field.textColor = color
        field.frame = NSRect(x: x, y: y, width: width, height: height)
        field.font = NSFont.systemFont(ofSize: size, weight: weight)
        field.lineBreakMode = .byTruncatingTail
        field.isSelectable = false
        canvas.addSubview(field)
        return field
    }
    private func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        let view = NSBox(frame: NSRect(x: x, y: y, width: width, height: height))
        view.boxType = .custom
        view.cornerRadius = 13
        view.borderWidth = 1
        view.borderColor = .separatorColor
        view.fillColor = .controlBackgroundColor
        canvas.addSubview(view)
    }
    private func setup(
        _ control: NSButton, _ name: String, _ key: Action, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
        check: Bool = false, large: Bool = false
    ) {
        control.title = name
        control.target = self
        control.action = #selector(pressed(_:))
        controls[control] = key
        if check {
            control.setButtonType(.switch)
            control.frame = NSRect(x: x, y: y, width: width, height: 24)
            control.font = .systemFont(ofSize: 13)
        } else {
            control.bezelStyle = .rounded
            control.controlSize = large ? .large : .regular
            control.frame = NSRect(x: x, y: y, width: width, height: large ? 42 : 32)
        }
        canvas.addSubview(control)
    }
    @objc private func pressed(_ sender: NSButton) { if let key = controls[sender] { perform(key) } }
    private func symbol(_ name: String, _ x: CGFloat, _ y: CGFloat, _ tint: NSColor) {
        let image = NSImageView(frame: NSRect(x: x, y: y, width: 20, height: 20))
        image.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        image.contentTintColor = tint
        canvas.addSubview(image)
    }
    private func build() {
        let icon = NSImageView(frame: NSRect(x: 24, y: 589, width: 63, height: 63))
        icon.image = NSApplication.shared.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        canvas.addSubview(icon)
        label("To me, my skydive", 96, 617, 278, 22, .bold, .labelColor, height: 30)
        label(tr("Local voice controls for Mac", "Skydive 语音开关"), 97, 593, 350, 13, .medium, .secondaryLabelColor)
        box(26, 403, 207, 171)
        box(248, 403, 208, 171)
        symbol("waveform", 40, 542, blue)
        symbol("power", 262, 542, .systemOrange)
        label(tr("Wake", "唤醒"), 66, 541, 130, 14, .semibold)
        label(tr("Stop and quit", "停止并退出"), 288, 541, 140, 14, .semibold)
        for (column, rows) in [Phrase.wakeRows, Phrase.exitRows].enumerated() {
            let x = CGFloat(column) * 222 + 40
            for (i, phrase) in rows.enumerated() {
                let b = NSButton()
                setup(b, phrase.label, .option(phrase), x, 508 - CGFloat(i) * 26, 186, check: true)
                phraseButtons[phrase] = b
            }
        }
        label(
            tr("Wait for Skydive’s own chime", "听到 Skydive 自带提示再说"), 40, 407, 184, 11.5, .regular,
            .secondaryLabelColor)
        label(tr("Keeps your host app open", "保留桌面应用和草稿"), 262, 407, 184, 11.5, .regular, .secondaryLabelColor)
        label(tr("“Skydiving” works too", "Skydive 也可以喊成 Skydiving"), 28, 364, 318, 14, .semibold)
        label(
            tr("Say one checked phrase at a time.", "每次单独说一句。勾选的口令都有效。"), 28, 340, 314, 12, .regular,
            .secondaryLabelColor)
        more.bezelStyle = .rounded
        more.title = tr("More phrases", "更多口令")
        more.target = self
        more.action = #selector(showExtra(_:))
        more.frame = NSRect(x: 337, y: 348, width: 123, height: 36)
        canvas.addSubview(more)
        setup(preview, tr("Preview", "声光预览"), .preview, 344, 598, 116)
        preview.toolTip = tr(
            "Preview wake, action, completion and exit cues without opening Skydive.",
            "播放识别、操作、完成和退出的效果，无需打开 Skydive。")
        let fx: [(EffectSwitch, String, String)] = [
            (
                .edge, tr("Edge", "边缘光"),
                tr("Show edge lighting on wake and exit without moving focus.", "唤醒和退出时显示光效，不会抢走鼠标和键盘焦点。")
            ),
            (
                .tones, tr("Chimes", "提示音"),
                tr(
                    "Play recognition and exit chimes alongside Skydive’s own sounds.",
                    "识别成功和退出时的提示音。Skydive 自己的声音保持原样。")
            ),
            (
                .clicks, tr("Clicks", "操作音"),
                tr("Only confirmed Skydive clicks and session changes trigger cues.", "只响应已核实的 Skydive 点击和会话状态变化。")
            ),
        ]
        for (i, entry) in fx.enumerated() {
            let b = NSButton()
            setup(b, entry.1, .effect(entry.0), 28 + CGFloat(i) * 90, 301, 87, check: true)
            b.toolTip = entry.2
            fxButtons[entry.0] = b
        }
        symbol("speaker.wave.2", 302, 303, .secondaryLabelColor)
        volume.frame = NSRect(x: 329, y: 302, width: 126, height: 22)
        volume.target = self
        volume.action = #selector(adjustVolume(_:))
        volume.toolTip = tr("Adjust the volume of these effects only.", "只调整本工具的音量。")
        volume.setAccessibilityLabel(tr("Effects volume", "音效音量"))
        canvas.addSubview(volume)
        box(26, 171, 430, 107)
        symbol("mic", 41, 241, blue)
        symbol("accessibility", 41, 208, blue)
        label("", 69, 239, 251, 13, .medium, .labelColor, field: micLabel)
        label("", 69, 206, 251, 13, .medium, .labelColor, field: axLabel)
        setup(micAccess, tr("Allow mic", "允许麦克风"), .mic, 324, 235, 119)
        setup(axAccess, tr("Open Settings", "打开设置"), .accessibility, 324, 201, 119)
        setup(reveal, tr("Show in Finder", "在访达中显示"), .locate, 322, 171, 125)
        label(
            tr("Allow control of Skydive in System Settings.", "点「打开设置」，允许本应用控制 Skydive。"), 42, 177, 288, 11,
            .regular, .secondaryLabelColor, field: permissionHelp
        )
        setup(personal, tr("My voice", "我的发音"), .personal, 44, 175, 268, check: true)
        personal.toolTip = tr(
            "Use saved local features for faster matching. Uncheck for the general model only.",
            "用本机保存的发音特征加快识别。取消勾选时仅使用通用模型。")
        practice.bezelStyle = .rounded
        practice.title = tr("Calibrate", "校准发音")
        practice.target = self
        practice.action = #selector(showPractice(_:))
        practice.frame = NSRect(x: 324, y: 171, width: 119, height: 32)
        canvas.addSubview(practice)
        meter.toolTip = tr("Input level. The bars should move when you speak.", "当前输入的峰值。说话时亮条应随声音变化。")
        canvas.addSubview(meter)
        indicator.frame = NSRect(x: 29, y: 137, width: 17, height: 20)
        canvas.addSubview(indicator)
        label("", 50, 136, 405, 13, .semibold, .labelColor, field: info)
        info.maximumNumberOfLines = 1
        label(
            tr(
                "Voice stays on during pauses. Mute or say an exit phrase. Usage may apply.",
                "停顿时保持语音。说退出口令或手动关麦。连接期间可能消耗额度。"), 28, 111, 434, 11.5, .regular, .secondaryLabelColor)
        setup(voice, tr("Wake now", "手动唤醒"), .wake, 21, 69, 139)
        setup(exit, tr("Quit Skydive", "退出 Skydive"), .exit, 163, 69, 159)
        setup(audition, tr("Test phrases", "试口令"), .audition, 325, 69, 135)
        setup(toggle, tr("Start listening", "开始监听"), .toggle, 21, 18, 440, large: true)
        toggle.bezelColor = blue
        toggle.keyEquivalent = "\r"
    }
    func level(_ amount: Float) { meter.setPeak(amount) }
    @objc private func showPractice(_ sender: NSButton) {
        if canSave {
            perform(.save)
            return
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = NSMenuItem(
            title: tr("Choose a phrase. Say it once in 4 seconds to test locally.", "选一句，4 秒内读一遍。只测试，不操作 Skydive。"),
            action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        for (i, key) in (Phrase.wakeRows + Phrase.exitRows).enumerated() {
            if i == 0 || i == Phrase.wakeRows.count { menu.addItem(.separator()) }
            let tag = key.direction == .wake ? tr("Wake", "唤醒") : tr("Exit", "退出")
            let item = NSMenuItem(
                title: tag + "    " + key.label, action: #selector(practicePressed(_:)), keyEquivalent: "")
            item.target = self
            item.state = saved.contains(key) ? .on : .off
            item.tag = i
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let clear = NSMenuItem(
            title: tr("Clear local voice data…", "清除本机发音特征…"), action: #selector(clearPersonal), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !saved.isEmpty
        menu.addItem(clear)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }
    @objc private func practicePressed(_ item: NSMenuItem) {
        let keys = Phrase.wakeRows + Phrase.exitRows
        guard keys.indices.contains(item.tag) else { return }
        perform(.practice(keys[item.tag]))
    }
    @objc private func clearPersonal() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = tr("Clear local pronunciation features?", "清除本机保存的发音特征？")
        alert.informativeText = tr(
            "This clears saved pronunciation features. Your phrases and effects stay the same. To pause calibration instead, uncheck My voice.",
            "会删除所有校准结果，保留口令选择和声光设置。想暂时停用，可取消勾选「我的发音」。")
        alert.addButton(withTitle: tr("Cancel", "取消"))
        let remove = alert.addButton(withTitle: tr("Clear", "清除"))
        remove.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.perform(.forget) }
        }
    }
    @objc private func showExtra(_ sender: NSButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for group in [Intent.wake, Intent.exit] {
            if group == .exit { menu.addItem(.separator()) }
            let title = NSMenuItem(
                title: group == .wake ? tr("Extra wake phrases", "额外唤醒口令") : tr("Extra exit phrases", "额外退出口令"),
                action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            for (i, p) in Phrase.extras.enumerated() where p.direction == group {
                let suffix =
                    p == .bare
                    ? tr("  ·  Easy to trigger", "  ·  容易误触")
                    : p == .bye ? tr("  ·  Sounds like Hi", "  ·  与 Hi 相近") : ""
                let item = NSMenuItem(title: p.label + suffix, action: #selector(extra(_:)), keyEquivalent: "")
                item.tag = i
                item.target = self
                item.state = selected.contains(p) ? .on : .off
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let restore = NSMenuItem(
            title: tr("Restore default phrases", "恢复默认口令"), action: #selector(resetPhrases), keyEquivalent: "")
        restore.target = self
        menu.addItem(restore)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }
    @objc private func extra(_ item: NSMenuItem) {
        guard Phrase.extras.indices.contains(item.tag) else { return }
        perform(.option(Phrase.extras[item.tag]))
    }
    @objc private func resetPhrases() { perform(.reset) }
    @objc private func adjustVolume(_ sender: NSSlider) { perform(.volume(sender.floatValue)) }
    func display(_ state: Display) {
        for (id, b) in fxButtons { b.state = state.effects.contains(id) ? .on : .off }
        if abs(volume.floatValue - state.level) > 0.001 { volume.floatValue = state.level }
        let on = state.mode == .on
        let testing = state.mode == .testing
        let ready = state.trusted && state.mic
        let practiceAvailable = ready || testing
        saved = state.patterns
        canSave = state.canSave
        personal.isHidden = !practiceAvailable
        practice.isHidden = !practiceAvailable
        permissionHelp.isHidden = practiceAvailable
        reveal.isHidden = practiceAvailable
        let learning = state.learning != nil
        personal.title =
            saved.isEmpty
            ? tr("My voice  ·  No examples", "我的发音  ·  尚未校准")
            : tr("My voice  ·  ", "我的发音  ·  ") + String(saved.count) + tr(" phrases", " 句")
        personal.isEnabled = !saved.isEmpty && !state.voiceActive && !state.busy && !state.loading && !learning
        personal.state = state.personal ? .on : .off
        practice.title =
            canSave ? tr("Save example", "保存发音") : (learning ? tr("Listening…", "正在收音…") : tr("Calibrate", "校准发音"))
        practice.isEnabled = !state.voiceActive && !state.busy && !state.loading && (!learning || canSave)
        practice.toolTip =
            canSave
            ? tr("Save acoustic features locally. End testing to discard this example.", "只在本机保存发音特征，结束测试可以放弃本次校准。")
            : tr("Choose a phrase to test. A check mark means you saved an example.", "选择一句口令，进入本地测试。已勾选的项目有个人发音。")
        more.isEnabled = !learning
        preview.isEnabled = !state.voiceActive && !state.effects.isEmpty && !state.busy && !learning
        for button in phraseButtons.values { button.isEnabled = !learning }
        meter.isHidden = state.mode == .off
        micAccess.isHidden = !meter.isHidden
        micLabel.stringValue =
            state.mic ? tr("Microphone allowed", "麦克风已允许") : tr("Mic for local recognition", "麦克风 · 本机识别口令")
        if state.mode != .off && !state.inputName.isEmpty {
            micLabel.stringValue = tr("Input  ·  ", "输入  ·  ") + state.inputName
        }
        micLabel.toolTip = micLabel.stringValue
        axLabel.stringValue =
            state.trusted ? tr("Skydive control allowed", "已允许控制 Skydive") : tr("Control Skydive", "控制 Skydive")
        micAccess.title = state.mic ? tr("Allowed", "已允许") : tr("Allow mic", "允许麦克风")
        axAccess.title = state.trusted ? tr("Allowed", "已允许") : tr("Open Settings", "打开设置")
        micAccess.isEnabled = !state.mic
        axAccess.isEnabled = !state.trusted
        selected = state.phrases
        for (p, b) in phraseButtons { b.state = selected.contains(p) ? .on : .off }
        let count = selected.intersection(Phrase.extras).count
        more.title = count == 0 ? tr("More phrases", "更多口令") : tr("More · \(count)", "更多口令 · \(count)")
        toggle.title =
            on
            ? tr("Pause listening", "暂停监听")
            : (state.loading
                ? tr("Loading local models…", "正在准备本地模型…")
                : (ready
                    ? tr("Start listening", "开始监听") : tr("Set up permissions and start listening", "设置权限并开始监听")))
        toggle.bezelColor = on ? nil : blue
        toggle.keyEquivalent = on || testing ? "" : "\r"
        toggle.isEnabled = !state.loading && !learning
        audition.title = testing ? tr("End test", "结束测试") : tr("Test phrases", "试口令")
        if learning {
            toggle.title =
                canSave
                ? tr("This test runs on your Mac", "本次测试只在本机处理")
                : tr("Calibrating locally. Skydive stays untouched.", "校准中，不会操作 Skydive")
        }
        audition.isEnabled = !state.voiceActive && !state.loading && !state.busy
        audition.toolTip = tr(
            "Check recognition locally without controlling Skydive.", "仅在本地显示识别结果，不会打开或关闭 Skydive。")
        voice.title = state.voiceActive ? tr("Mute voice", "手动关麦") : tr("Wake now", "手动唤醒")
        voice.isEnabled = !state.busy && state.trusted && (state.voiceActive || (on && ready))
        toggle.toolTip =
            on
            ? tr(
                "Pause local listening and mute the voice session started by this app.",
                "暂停本机监听，同时关闭由本工具开启的 Skydive 麦克风。") : nil
        exit.isEnabled = !testing && state.trusted
        voice.toolTip =
            state.voiceActive
            ? tr("Mute Skydive and keep the task and local listener running.", "仅关闭 Skydive 语音，保留任务和本机口令监听。")
            : tr("Voice stays on during pauses.", "唤醒后会保持语音，停顿不会关麦。")
        let glyph =
            state.warning
            ? "exclamationmark.triangle.fill" : (on ? "waveform" : testing ? "ear.fill" : "pause.circle.fill")
        indicator.image = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)
        indicator.contentTintColor =
            state.warning ? .systemOrange : on ? green : testing ? blue : .secondaryLabelColor
        info.textColor = state.warning ? .systemOrange : .labelColor
        info.stringValue = state.message
        info.toolTip = state.message
    }
    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    #if PREVIEW
        func render(_ path: String) throws {
            canvas.layoutSubtreeIfNeeded()
            canvas.displayIfNeeded()
            guard let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else {
                throw Issue("preview")
            }
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    #endif
}
