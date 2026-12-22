// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
import Foundation

// Keep command labels in English. Use the preferred system language for the controls.
private let chineseUI = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
func tr(_ english: String, _ chinese: String) -> String { chineseUI ? chinese : english }

struct Issue: LocalizedError, Equatable {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

enum Profile {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let engine = home.appendingPathComponent(".codex")
    static let installations = ["ChatGPT", "Codex"].map { name in
        let bundle = URL(fileURLWithPath: "/Applications/\(name).app")
        return (bundle: bundle, executable: bundle.appendingPathComponent("Contents/MacOS/\(name)"))
    }
    static let sky = engine.appendingPathComponent("skydive/Skydive.app")
    static let helperID = "com.openai.sky.dive.agent"
    static let helper = sky.appendingPathComponent("Contents/SharedSupport/SkydiveHelper.app")
    static let helperExecutable = helper.appendingPathComponent("Contents/MacOS/SkydiveHelper")
    static func exactHelper(_ bundle: URL?, _ executable: URL?, _ id: String?) -> Bool {
        id == helperID && exactPath(bundle, helper) && exactPath(executable, helperExecutable)
    }
    static let hostID = "com.openai.codex"
    static let skyID = "com.openai.sky.dive"
    static let skyExecutable = sky.appendingPathComponent("Contents/MacOS/Skydive")
    static let deepLink = "codex://skydive"

    // Only a standard desktop-app launch is supported. Refuse custom profile arguments.
    static func exactHostCommand(_ command: String, executable: URL?) -> Bool {
        guard let executable else { return false }
        return command == executable.path && installations.contains { exactPath(executable, $0.executable) }
    }
    static func exactPath(_ url: URL?, _ expected: URL) -> Bool {
        guard let url, url.isFileURL, url.path == expected.path else { return false }
        return url.resolvingSymlinksInPath().standardizedFileURL.path == expected.path
    }
    static func exactSky(_ bundle: URL?, _ executable: URL?, _ id: String?) -> Bool {
        id == skyID && exactPath(bundle, sky) && exactPath(executable, skyExecutable)
    }
    static func exactHost(_ bundle: URL?, _ executable: URL?, _ id: String?) -> Bool {
        id == hostID
            && installations.contains { exactPath(bundle, $0.bundle) && exactPath(executable, $0.executable) }
    }
}

struct Identity: Equatable, Hashable {
    let pid: Int32
    let birth: Date
}

struct Candidates {
    var targets: [Identity] = []
    var other = 0
    func select(forWake: Bool) throws -> Identity? {
        guard targets.count <= 1 else {
            throw Issue(tr("Multiple Skydive processes detected. Control paused.", "有多个 Skydive 实例，已暂停操作"))
        }
        if forWake && other != 0 {
            throw Issue(tr("Another copy of Skydive is running. Wake canceled.", "其他位置的 Skydive 正在运行，已取消唤醒"))
        }
        return targets.first
    }
}

enum Intent: String { case wake, exit }

struct Session {
    var canStart: Bool
    var canMute: Bool
    var running: Bool
    var connecting = false
    var listening = false
    var hasDraft = false
}

@MainActor protocol Target {
    func select(wake: Bool) throws -> Identity?
    func inspect(_ id: Identity) throws -> Session
    func voiceState(_ id: Identity) throws -> Session
    func action(_ action: Control, on id: Identity) throws
    func launch() async throws -> Identity
    func stillRunning(_ id: Identity) -> Bool
    func delay(_ seconds: Double) async throws
}

enum Control { case start, mute, stop, quit }

struct ClickFilter {
    var last: Double = -1
    mutating func accepts(source: pid_t, allowed: Set<pid_t>, at t: Double) -> Bool {
        guard source > 0, allowed.contains(source), t - last >= 0.085 else { return false }
        last = t
        return true
    }
}
