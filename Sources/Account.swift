// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
import AppKit
import ApplicationServices
import Security

enum Access {
    static func trusted(prompt: Bool = false) -> Bool {
        var options: [String: Any] = [:]
        if prompt { options[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String] = true }
        #if compiler(>=6.4.4)
            if #available(macOS 27.3, *) {
                options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = Profile.skyID
            }
        #endif
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}

enum SignedApp {
    static func requirement(_ identifier: String) -> SecRequirement? {
        guard identifier == Profile.skyID || identifier == Profile.hostID || identifier == Profile.helperID else {
            return nil
        }
        let rule =
            "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
        var req: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &req) == errSecSuccess else { return nil }
        return req
    }
    static func valid(_ app: NSRunningApplication, as identifier: String) -> Bool {
        guard app.processIdentifier > 0, !app.isTerminated, let req = requirement(identifier) else { return false }
        var code: SecCode?
        let attrs = [kSecGuestAttributePid as String: NSNumber(value: app.processIdentifier)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }
    static func validBundle(_ url: URL, _ identifier: String) -> Bool {
        guard let req = requirement(identifier) else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, [], req) == errSecSuccess
    }
}

extension Identity {
    init?(_ app: NSRunningApplication) {
        guard app.processIdentifier > 0, let birth = app.launchDate, !app.isTerminated else { return nil }
        self.init(pid: app.processIdentifier, birth: birth)
    }
}

enum Hosts {
    // ps without -E returns the command line only. The string is never printed or persisted.
    static func matches(_ app: NSRunningApplication) -> Bool {
        guard Profile.exactHost(app.bundleURL, app.executableURL, app.bundleIdentifier),
            SignedApp.valid(app, as: Profile.hostID)
        else { return false }
        let proc = Process()
        let output = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-ww", "-p", String(app.processIdentifier), "-o", "command="]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = output
        proc.standardError = FileHandle.nullDevice
        proc.environment = ["LC_ALL": "C"]
        do { try proc.run() } catch { return false }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, !app.isTerminated, let s = String(data: data, encoding: .utf8) else {
            return false
        }
        return Profile.exactHostCommand(s.trimmingCharacters(in: .newlines), executable: app.executableURL)
    }

    static func matching() throws -> NSRunningApplication? {
        let found = NSRunningApplication.runningApplications(withBundleIdentifier: Profile.hostID)
            .filter { !$0.isTerminated }
        guard found.count <= 1 else {
            throw Issue(tr("Multiple desktop apps detected. Control paused.", "有多个桌面应用实例，已暂停操作"))
        }
        guard let only = found.first else { return nil }
        guard matches(only) else {
            throw Issue(tr("Start the official desktop app with default settings", "请使用默认配置启动官方桌面应用"))
        }
        return only
    }

    static func sendOpenCompanion(to app: NSRunningApplication) throws {
        guard let id = Identity(app), matches(app),
            let current = NSRunningApplication(processIdentifier: id.pid), Identity(current) == id
        else {
            throw Issue(tr("The desktop app restarted. Action canceled.", "桌面应用进程发生变化，已取消操作"))
        }
        try sendURL(Profile.deepLink, pid: id.pid)
    }

    // Standard Get URL Apple event, addressed to a PID. Launch Services never chooses a handler.
    private static func sendURL(_ text: String, pid: pid_t) throws {
        let gurl: UInt32 = 0x4755_524c
        let request = NSAppleEventDescriptor(
            eventClass: gurl, eventID: gurl,
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        request.setParam(NSAppleEventDescriptor(string: text), forKeyword: AEKeyword(keyDirectObject))
        do {
            _ = try request.sendEvent(options: [.noReply, .neverInteract], timeout: 3)
        } catch {
            throw Issue(tr("Check Automation permission for the desktop app", "桌面应用未收到打开指令，请检查「自动化」权限"))
        }
    }
}

@MainActor final class Account: Target {
    func delay(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func inventory() -> Candidates {
        var result = Candidates()
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: Profile.skyID)
        where !app.isTerminated {
            if Profile.exactSky(app.bundleURL, app.executableURL, app.bundleIdentifier),
                SignedApp.valid(app, as: Profile.skyID), let id = Identity(app)
            {
                result.targets.append(id)
            } else {
                result.other += 1
            }
        }
        return result
    }
    func select(wake: Bool) throws -> Identity? { try inventory().select(forWake: wake) }

    func checked(_ id: Identity) throws -> NSRunningApplication {
        guard let app = NSRunningApplication(processIdentifier: id.pid), Identity(app) == id,
            Profile.exactSky(app.bundleURL, app.executableURL, app.bundleIdentifier),
            SignedApp.valid(app, as: Profile.skyID)
        else { throw Issue(tr("The Skydive process changed", "Skydive 进程已变化")) }
        return app
    }
    func stillRunning(_ id: Identity) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: id.pid) else { return kill(id.pid, 0) == 0 }
        return !app.isTerminated && (app.launchDate == nil || Identity(app) == id)
    }

    // Launch a signed, installed host normally. Never inject profile paths or create extra instances.
    private func startHost() async throws -> NSRunningApplication {
        let candidate = await Task.detached(priority: .userInitiated) {
            Profile.installations.first { host in
                Profile.exactHost(host.bundle, host.executable, Profile.hostID)
                    && SignedApp.validBundle(host.bundle, Profile.hostID)
            }
        }.value
        try Task.checkCancellation()
        guard let candidate else {
            throw Issue(tr("No signed desktop app found in Applications", "在应用程序中找不到签名有效的桌面应用"))
        }
        if let found = try Hosts.matching() { return found }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.addsToRecentItems = false
        let app = try await NSWorkspace.shared.openApplication(at: candidate.bundle, configuration: cfg)
        for _ in 0..<120 {
            try Task.checkCancellation()
            if app.isTerminated { break }
            if app.isFinishedLaunching && Hosts.matches(app) { return app }
            try await delay(0.15)
        }
        throw Issue(tr("Could not confirm a standard desktop launch", "未能确认桌面应用已按默认配置启动"))
    }

    func launch() async throws -> Identity {
        guard Access.trusted() else { throw Issue(tr("Allow control of Skydive first", "请先允许控制 Skydive")) }
        if let id = try select(wake: true) { return id }
        let host: NSRunningApplication
        if let existing = try Hosts.matching() { host = existing } else { host = try await startHost() }
        try Task.checkCancellation()
        if let id = try select(wake: true) { return id }
        guard let unique = try Hosts.matching(), let hid = Identity(host), Identity(unique) == hid else {
            throw Issue(tr("Could not identify a single desktop app. Wake canceled.", "无法唯一确认桌面应用，已取消唤醒"))
        }
        try Hosts.sendOpenCompanion(to: host)
        for i in 0..<136 {
            try await delay(i < 10 ? 0.06 : 0.15)
            if let id = try select(wake: true) { return id }
        }
        throw Issue(tr("Skydive did not open. Check sign-in and Automation.", "未等到 Skydive，请检查登录或自动化权限"))
    }
}
