// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
// Modified from the Parachute voice state approach. Only a verified PID's Session menu
// can cause a change. No clipboard, keyboard events, process-wide quit, or forced exit.
import AppKit
import ApplicationServices

private enum AX {
    static func get<T>(_ e: AXUIElement, _ key: String) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, key as CFString, &result) == .success else { return nil }
        return result as? T
    }
    static func children(_ e: AXUIElement) -> [AXUIElement] { get(e, kAXChildrenAttribute) ?? [] }
    static func title(_ e: AXUIElement) -> String { get(e, kAXTitleAttribute) ?? "" }
    static func menu(_ root: AXUIElement) throws -> [String: AXUIElement] {
        guard let bar: AXUIElement = get(root, kAXMenuBarAttribute),
            let heading = children(bar).first(where: { ["Session", "会话"].contains(title($0)) }),
            let menu = children(heading).first
        else { throw Issue(tr("Could not read the Skydive Session menu", "无法读取 Skydive 的会话菜单")) }
        var found: [String: AXUIElement] = [:]
        for item in children(menu) {
            let name = title(item)
            guard !name.isEmpty, let enabled: Bool = get(item, kAXEnabledAttribute), enabled else { continue }
            found[name] = item
        }
        return found
    }

    struct Panel {
        var connecting = false, listening = false, hasDraft = false
        var mute: AXUIElement?
        var unmute: AXUIElement?
        var cancel: AXUIElement?
    }
    static func panel(_ root: AXUIElement, checkDraft: Bool) -> Panel {
        var info = Panel()
        var budget = 110
        func visit(_ item: AXUIElement, depth: Int) {
            guard budget > 0, depth < 14 else { return }
            budget -= 1
            let role: String = get(item, kAXRoleAttribute) ?? ""
            if [kAXTextAreaRole, kAXTextFieldRole].contains(role) {
                // Only check for an unsent draft. Never clear or retain text.
                if checkDraft, let value: String = get(item, kAXValueAttribute),
                    !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    info.hasDraft = true
                }
                return
            }
            if role == kAXButtonRole {
                let desc: String = get(item, kAXDescriptionAttribute) ?? ""
                let value: String = get(item, kAXValueAttribute) ?? ""
                let labels = Set([
                    title(item).lowercased(), desc.lowercased(),
                    (get(item, kAXHelpAttribute) as String? ?? "").lowercased(),
                ])
                if labels.contains("cancel voice connection") || value.lowercased().hasPrefix("starting voice") {
                    info.connecting = true
                    if labels.contains("cancel voice connection") { info.cancel = item }
                }
                if labels.contains("mute microphone") {
                    info.mute = item
                    info.listening = true
                }
                if labels.contains("unmute microphone") { info.unmute = item }
                if value.lowercased().hasPrefix("listening") { info.listening = true }
            }
            for c in children(item) { visit(c, depth: depth + 1) }
        }
        let windows: [AXUIElement] = get(root, kAXWindowsAttribute) ?? []
        for w in windows where ["skydive launcher", "skydive composer backdrop"].contains(title(w).lowercased()) {
            visit(w, depth: 0)
        }
        return info
    }
}

@MainActor extension Account {
    private func read(_ id: Identity, checkDraft: Bool = true) throws -> ([String: AXUIElement], AX.Panel) {
        guard Access.trusted() else {
            throw Issue(tr("Allow control of Skydive in System Settings", "请在系统设置中允许本应用控制 Skydive"))
        }
        _ = try checked(id)
        let root = AXUIElementCreateApplication(id.pid)
        AXUIElementSetMessagingTimeout(root, 0.6)
        let items = try AX.menu(root)
        return (items, AX.panel(root, checkDraft: checkDraft))
    }
    private func snapshot(_ items: [String: AXUIElement], _ panel: AX.Panel) throws -> Session {
        let start = items["Start Voice"] != nil || panel.unmute != nil
        let stop = items["Stop Voice"] != nil || panel.mute != nil || panel.cancel != nil
        let running = items["Stop Skydive"] != nil
        guard start || stop || running else { throw Issue(tr("No supported voice controls found", "未识别到可用的语音控制")) }
        return Session(
            canStart: start && !stop, canMute: stop, running: running, connecting: panel.connecting,
            listening: panel.listening || (items["Stop Voice"] != nil && !panel.connecting),
            hasDraft: panel.hasDraft)
    }
    func voiceState(_ id: Identity) throws -> Session {
        let (items, panel) = try read(id, checkDraft: false)
        return try snapshot(items, panel)
    }
    func inspect(_ id: Identity) throws -> Session {
        let (items, panel) = try read(id)
        return try snapshot(items, panel)
    }
    func action(_ action: Control, on id: Identity) throws {
        let (items, panel) = try read(id)
        let state = try snapshot(items, panel)
        guard try select(wake: action == .start) == id else {
            throw Issue(tr("Target changed. Action canceled.", "目标已更换，已取消操作"))
        }
        let button: AXUIElement?
        switch action {
        case .start:
            guard !state.hasDraft else { throw Issue(tr("Finish your unsent draft first", "有未发送的草稿，请先处理草稿")) }
            guard state.canStart && !state.canMute else {
                throw Issue(tr("Skydive voice state changed", "Skydive 语音状态已变化"))
            }
            button = panel.unmute ?? items["Start Voice"]
        case .mute:
            if !state.canMute && state.canStart { return }
            button = items["Stop Voice"] ?? panel.mute ?? panel.cancel
        case .stop:
            if !state.running { return }
            button = items["Stop Skydive"]
        case .quit:
            guard !state.running && !state.canMute && !state.connecting && !state.listening else {
                throw Issue(tr("The session is still active. Skydive was left open.", "会话尚未停止，未强制退出"))
            }
            guard !state.hasDraft else { throw Issue(tr("Voice stopped. Kept your draft open.", "语音已停，保留带有草稿的窗口")) }
            guard try checked(id).terminate() else {
                throw Issue(tr("Skydive declined the quit request", "Skydive 未接受正常退出请求"))
            }
            return
        }
        guard let button else { throw Issue(tr("Session control unavailable", "找不到对应的会话按钮")) }
        var pid: pid_t = -1
        guard AXUIElementGetPid(button, &pid) == .success, pid == id.pid,
            let enabled: Bool = AX.get(button, kAXEnabledAttribute), enabled
        else { throw Issue(tr("The requested button is unavailable", "目标按钮不可用")) }
        _ = try checked(id)
        guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            throw Issue(tr("Skydive declined the action. Check control access.", "Skydive 未接受操作，请检查控制权限"))
        }
    }
}
