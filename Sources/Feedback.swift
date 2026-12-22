// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
import AVFoundation
import AppKit

enum EffectSwitch: String, CaseIterable {
    case edge, tones, clicks
}
enum Cue: String, CaseIterable {
    case acquire = "Acquire"
    case release = "Release"
    case click1 = "Click1"
    case click2 = "Click2"
    case click3 = "Click3"
    case done = "Done"
    case wait = "Wait"
    var isClick: Bool { self == .click1 || self == .click2 || self == .click3 }
}

@MainActor final class Feedback {
    let overlay = EdgeOverlay()
    var options = Set(EffectSwitch.allCases)
    var volume: Float = 0.62
    private var players = [Cue: AVAudioPlayer]()
    private var revision = 0
    private var clickNumber = 0
    private(set) var previewing = false

    func prime() {
        for cue in Cue.allCases where players[cue] == nil {
            guard let url = Bundle.main.url(forResource: cue.rawValue, withExtension: "wav", subdirectory: "Sounds")
            else { continue }
            players[cue] = try? AVAudioPlayer(contentsOf: url)
        }
    }
    func clear() {
        revision += 1
        previewing = false
        overlay.hide()
        for p in players.values where p.isPlaying { p.stop() }
    }
    private func sound(_ cue: Cue) {
        guard options.contains(cue.isClick ? .clicks : .tones) else { return }
        if players[cue] == nil { prime() }
        guard let player = players[cue] else { return }
        player.volume = volume * (cue.isClick ? 0.88 : 1)
        player.currentTime = 0
        player.play()
    }
    func accept() {
        clear()
        if options.contains(.edge) { overlay.play(.acquire) }
        sound(.acquire)
    }
    func released() {
        clear()
        if options.contains(.edge) { overlay.play(.release) }
        sound(.release)
    }
    func unavailable() {
        clear()
        sound(.wait)
    }
    func step() {
        guard !previewing else { return }
        sound([Cue.click1, .click2, .click3][clickNumber % 3])
        clickNumber = (clickNumber + 1) % 3
    }
    func done() { if !previewing && options.contains(.clicks) { sound(.done) } }
    func preview() {
        if previewing {
            clear()
            return
        }
        accept()
        let pass = revision
        previewing = true
        func schedule(_ time: Double, _ block: @escaping @MainActor (Feedback) -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + time) { [weak self] in
                guard let self, pass == self.revision else { return }
                block(self)
            }
        }
        schedule(1.155) { $0.sound(.click1) }
        schedule(1.595) { $0.sound(.click2) }
        schedule(1.995) { $0.sound(.click3) }
        schedule(2.52) { if $0.options.contains(.clicks) { $0.sound(.done) } }
        schedule(3.41) {
            if $0.options.contains(.edge) { $0.overlay.play(.release) }
            $0.sound(.release)
        }
        schedule(4.2) { $0.previewing = false }
    }
}

// The passive monitor is installed only during an active Skydive session. It reads
// the event source PID only. It never reads mouse positions, clicked content or key presses.
@MainActor final class ActionSounds {
    private let account = Account()
    private var monitor: Any?
    private var timer = 0.0
    private var bound: Identity?
    private var allowed = [pid_t: Identity]()
    private var filter = ClickFilter()
    private var active = false
    private var activityArmed = false
    private var since = 0.0
    private var mutedAt: Double?
    private var lastState: Bool?
    private weak var audio: Feedback?
    private var busyUntil = 0.0

    init(audio: Feedback) { self.audio = audio }
    func bind(_ id: Identity) {
        reset()
        bound = id
        timer = 0
    }
    func reset() {
        detach()
        bound = nil
        active = false
        activityArmed = false
        mutedAt = nil
        lastState = nil
        timer = 0
    }
    func afterMute(_ t: Double) {
        guard bound != nil else { return }
        mutedAt = t
        timer = 0
    }
    func tick(_ t: Double) {
        guard let id = bound, t >= timer else { return }
        timer = t + 0.75
        guard let audio, audio.options.contains(.clicks), account.stillRunning(id) else {
            reset()
            return
        }
        guard let state = try? account.voiceState(id) else {
            detach()
            return
        }
        if state.running {
            if !active {
                active = true
                since = t
            }
            if monitor == nil { attach(id) }
            if !state.canMute && mutedAt != nil {
                // Independent of voice-open, a task staying active after capture is real work.
                if !activityArmed && t - (mutedAt ?? t) > 0.45 {
                    activityArmed = true
                    if t - filter.last > 0.45 && t - busyUntil > 0.4 {
                        audio.step()
                        busyUntil = t
                    }
                }
            }
        } else {
            if lastState == true && active && activityArmed && t - since > 1.0 && t - filter.last > 0.24 {
                audio.done()
            }
            if (active || mutedAt != nil) && !state.canMute {
                reset()
                return
            }
            detach()
        }
        lastState = state.running
    }
    private func attach(_ id: Identity) {
        guard (try? account.checked(id)) != nil else { return }
        allowed = [id.pid: id]
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: Profile.helperID) {
            if Profile.exactHelper(app.bundleURL, app.executableURL, app.bundleIdentifier),
                SignedApp.valid(app, as: Profile.helperID), let token = Identity(app)
            {
                allowed[token.pid] = token
            }
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let value = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID),
                let pid = pid_t(exactly: value), pid > 0
            else { return }
            DispatchQueue.main.async { self?.handle(pid) }
        }
    }
    private func handle(_ pid: pid_t) {
        let t = ProcessInfo.processInfo.systemUptime
        guard let id = bound, let owner = allowed[pid], active,
            let process = NSRunningApplication(processIdentifier: pid), Identity(process) == owner,
            (try? account.checked(id)) != nil
        else { return }
        if pid != id.pid {
            guard Profile.exactHelper(process.bundleURL, process.executableURL, process.bundleIdentifier),
                SignedApp.valid(process, as: Profile.helperID)
            else { return }
        }
        if filter.accepts(source: pid, allowed: Set(allowed.keys), at: t) {
            activityArmed = true
            audio?.step()
        }
    }
    private func detach() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        allowed.removeAll()
    }
}
