// SPDX-License-Identifier: Apache-2.0
// Test doubles only. This executable cannot touch a running copy of Skydive.
import Foundation

let a = Identity(pid: 101, birth: Date(timeIntervalSince1970: 100))
let b = Identity(pid: 102, birth: Date(timeIntervalSince1970: 101))
let reused = Identity(pid: 101, birth: Date(timeIntervalSince1970: 102))
let idle = Session(canStart: true, canMute: false, running: false)
let listening = Session(canStart: false, canMute: true, running: true, listening: true)

@MainActor final class Mock: Target {
    var candidates = Candidates(targets: [a])
    var status = idle
    var actions: [Control] = []
    var launches = 0, startsHot = false
    var jam = false, lost = false, recycle = false, muteOnly = false
    func select(wake: Bool) throws -> Identity? { try candidates.select(forWake: wake) }
    func inspect(_ id: Identity) throws -> Session {
        guard stillRunning(id), !lost else { throw Issue("unreadable") }
        return status
    }
    func voiceState(_ id: Identity) throws -> Session { try inspect(id) }
    func action(_ act: Control, on id: Identity) throws {
        guard try select(wake: act == .start) == id, id == a else { throw Issue("stale target") }
        actions.append(act)
        if jam { return }
        switch act {
        case .start: status = listening
        case .mute:
            status.canStart = true
            status.canMute = false
            status.listening = false
        case .stop:
            if recycle { candidates.targets = [reused] }
            status = muteOnly ? Session(canStart: false, canMute: true, running: false, listening: true) : idle
        case .quit: candidates.targets = []
        }
    }
    func launch() async throws -> Identity {
        launches += 1
        candidates.targets = [a]
        if startsHot { status = listening }
        return a
    }
    func stillRunning(_ id: Identity) -> Bool { candidates.targets.contains(id) }
    func delay(_ seconds: Double) async throws { try Task.checkCancellation() }
}

@main struct PolicyTests {
    static var checks = 0
    static func check(_ value: Bool, _ line: Int = #line) {
        if !value { fatalError("Check failed at \(line)") }
        checks += 1
    }
    @MainActor static func expectError(_ fn: () async throws -> Void) async {
        do {
            try await fn()
            fatalError("Expected an error")
        } catch { checks += 1 }
    }
    @MainActor static func main() async throws {
        let other = URL(fileURLWithPath: "/tmp/Other.app")
        for host in Profile.installations {
            let command = host.executable.path
            check(Profile.exactHostCommand(command, executable: host.executable))
            check(!Profile.exactHostCommand(command + " --user-data-dir=/tmp", executable: host.executable))
            check(!Profile.exactHostCommand(command + "0", executable: host.executable))
            check(!Profile.exactHostCommand(command, executable: nil))
            check(Profile.exactHost(host.bundle, host.executable, Profile.hostID))
            check(!Profile.exactHost(other, host.executable, Profile.hostID))
            check(!Profile.exactHost(host.bundle, host.executable, Profile.skyID))
            check(!Profile.exactSky(Profile.sky, host.executable, Profile.skyID))
        }
        check(!Profile.exactSky(other, Profile.skyExecutable, Profile.skyID))
        check(!Profile.exactSky(Profile.sky, Profile.skyExecutable, Profile.hostID))
        check(a != reused)
        for name in ["Skydive", "Skydiving", "Sky Dive", "Sky Diving"] {
            for cmd in ["\(name), on me!", "Hi, \(name)!", "To me, my \(name)!", "\(name), start!"] {
                check(Phrase.parse(cmd)?.intent() == .wake)
            }
            for cmd in [
                "\(name), stand down.", "\(name), bye-bye!", "Bye bye, \(name)", "Goodbye, \(name)",
                "\(name), stop.",
            ] {
                check(Phrase.parse(cmd)?.intent() == .exit)
            }
            check(Phrase.parse(name)?.intent() == nil)
            check(Phrase.parse("Bye " + name)?.intent() == nil)
            check(Phrase.parse("My " + name)?.intent() == nil)
            check(Phrase.parse(name)?.intent(in: [.bare]) == .wake)
        }
        for p in Phrase.allCases {
            check(Phrase.parse(p.label) == p)
            check(p.intent(in: []) == nil)
            check(p.intent(in: [p]) == p.direction)
        }
        check(Phrase.start.matches(action: 2))
        check(Phrase.stop.matches(action: 3))
        check(!Phrase.start.matches(action: 3))
        check(!Phrase.stop.matches(action: 2))
        check(!Phrase.stop.matches(action: 0))
        // The next syllable can be present in the audio before the VAD goes high again.
        let wave = (0..<512).map { Float(sin(Double($0) * 0.39)) }
        for gain: Float in [0.05, 0.25, 0.85] {
            let voiced = wave.map { $0 * gain }
            let quiet = wave.map { $0 * gain * 0.04 }
            let gate = PhraseEnd(voiced + quiet)
            check(gate.continues(voiced[...]))
            check(!gate.continues(quiet[...]))
            check(!gate.continues(Array(repeating: Float.zero, count: 512)[...]))
        }
        var f = ClickFilter()
        check(!f.accepts(source: 0, allowed: [101], at: 1))
        check(!f.accepts(source: 102, allowed: [101], at: 1))
        check(f.accepts(source: 101, allowed: [101], at: 1))
        check(!f.accepts(source: 101, allowed: [101], at: 1.06))
        check(f.accepts(source: 101, allowed: [101], at: 1.2))
        check(!Profile.exactHelper(other, Profile.helperExecutable, Profile.helperID))
        check(!Profile.exactHelper(Profile.helper, Profile.skyExecutable, Profile.helperID))
        check(!Profile.exactHelper(Profile.helper, Profile.helperExecutable, Profile.skyID))
        for str in [
            "I skydive", "Hi Skype", "Bye Skype", "Goodbye", "Please say bye Skydive", "Hi Skydive do this",
            "Skydive is open", "by the sky", "打开 Skydive", "别说 Bye Skydive", "My Sky", "Bye Skydive stop",
            "Skydive, stop the music", "Skydive, start a timer", "Skydive, stock", "Skydive, stand by",
            "I like skydiving", "Skydiving is fun", "Start", "Stop", "Bye-bye", "Stand down",
        ] {
            check(Phrase.parse(str) == nil)
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            check(try await c.wake())
            // No auto-stop after the old 1.6, 7 or 90 second thresholds.
            for _ in 0..<240 { check(!c.observeVoice()) }
            check(c.owned == a && t.actions == [.start])
            check(try await c.wake())
            t.status.connecting = true
            check(try await c.wake())
            t.lost = true
            check(!(try await c.wake()))
            check(!c.observeVoice())
            t.lost = false
            t.status = idle
            check(!c.observeVoice())
            t.status = listening
            check(!c.observeVoice())
            t.status = idle
            check(!c.observeVoice())
            check(c.observeVoice())
            check(c.owned == nil)
            for _ in 0..<4 { check(!c.observeVoice()) }
            try await c.muteOwned()
            check(t.actions == [.start])
            // Only a new wake starts another session, and a manual mute preserves the task.
            check(try await c.wake())
            try await c.muteOwned()
            try await c.muteOwned()
            check(t.actions == [.start, .start, .mute])
            check(t.status.running)
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            check(try await c.wake())
            t.candidates.targets = [reused]
            check(c.observeVoice())
            check(c.owned == nil && t.actions == [.start])
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.candidates.targets = []
            try await c.exit()
            check(t.launches == 0 && t.actions.isEmpty)
            check(try await c.wake())
            check(t.launches == 1)
            check(c.owned == a)
            try await c.muteOwned()
            check(t.actions == [.start, .mute])
            check(t.status.running)
            check(c.owned == nil)
            try await c.exit()
            check(t.actions == [.start, .mute, .stop, .quit])
            check(!t.stillRunning(a))
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.candidates = Candidates(targets: [], other: 2)
            await expectError { try await c.wake() }
            try await c.exit()
            check(t.launches == 0 && t.actions.isEmpty)
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.candidates.other = 1
            await expectError { try await c.wake() }
            try await c.exit()
            check(t.actions == [.quit])
            check(t.candidates.other == 1)
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.candidates.targets = [a, b]
            await expectError { try await c.wake() }
            await expectError { try await c.exit() }
            check(t.actions.isEmpty)
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.status = listening
            check(!(try await c.wake()))
            try await c.muteOwned()
            check(t.actions.isEmpty)
            t.muteOnly = true
            try await c.exit()
            check(t.actions == [.stop, .mute, .quit])
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.status = listening
            t.recycle = true
            await expectError { try await c.exit() }
            check(t.actions == [.stop])
            check(t.stillRunning(reused))
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.status = listening
            t.jam = true
            await expectError { try await c.exit() }
            check(t.actions == [.stop])
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.status.hasDraft = true
            await expectError { try await c.wake() }
            await expectError { try await c.exit() }
            check(t.actions.isEmpty)
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.lost = true
            await expectError { try await c.exit() }
            check(t.actions.isEmpty)
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.jam = true
            await expectError { try await c.exit() }
            check(t.actions == [.quit])
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            try await c.wake()
            t.candidates.targets = [reused]
            try await c.muteOwned()
            check(t.actions == [.start])
            check(c.owned == nil)
        }
        do {
            let t = Mock()
            let c = VoiceControl(t)
            t.candidates.targets = []
            t.startsHot = true
            check(try await c.wake())
            check(t.actions.isEmpty)
            check(c.owned == a)
            check(!c.observeVoice())
            try await c.muteOwned()
            check(t.actions == [.mute])
            check(c.owned == nil)
            check(t.status.running)
            try await c.exit()
            check(t.actions == [.mute, .stop, .quit])
        }
        print("\(checks) checks passed")
    }
}
