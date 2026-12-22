// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
import Foundation

@MainActor final class VoiceControl {
    let target: Target
    // A lease is acquired before pressing Start Voice, so even a late UI response has cleanup.
    private(set) var owned: Identity?
    private var idleReads = 0
    var note: (String) -> Void = { _ in }
    init(_ target: Target) { self.target = target }

    private func forget() {
        owned = nil
        idleReads = 0
    }
    private func ready(_ id: Identity) async throws -> Session {
        for i in 0..<70 {
            try Task.checkCancellation()
            if let state = try? target.inspect(id), state.canStart || state.canMute { return state }
            try await target.delay(i < 8 ? 0.05 : 0.12)
        }
        throw Issue(tr("Skydive is offline. Check sign-in and control access.", "Skydive 尚未准备好，请检查登录状态和控制权限"))
    }
    @discardableResult func wake() async throws -> Bool {
        if let owner = owned {
            if target.stillRunning(owner) {
                // A second wake must never toggle off an active or connecting microphone.
                guard let state = try? target.voiceState(owner) else {
                    note(tr("Checking voice state. Microphone unchanged.", "正在确认语音状态，未改变麦克风"))
                    return false
                }
                if state.canMute || state.listening || state.connecting {
                    idleReads = 0
                    note(tr("Voice is on. Take your time.", "语音已开启，停顿不会关麦"))
                    return true
                }
                guard state.canStart else { return false }
            }
            forget()
        }
        let id: Identity
        let cold: Bool
        if let selected = try target.select(wake: true) {
            id = selected
            cold = false
        } else {
            note(tr("Opening Skydive", "正在打开 Skydive"))
            id = try await target.launch()
            // The deep link can launch Skydive straight into voice.
            // Take responsibility for that microphone as soon as its PID has been verified.
            cold = true
            owned = id
        }
        var initial = try await ready(id)
        if cold && initial.canStart {
            try await target.delay(0.32)
            initial = try await ready(id)
        }
        try Task.checkCancellation()
        guard try target.select(wake: true) == id else { throw Issue(tr("Skydive restarted", "Skydive 进程已更换")) }
        if initial.canMute || initial.listening || initial.connecting {
            if !cold {
                // A pre-existing voice session belongs to the user.
                note(tr("Voice was already on. It stays under your control.", "Skydive 已在听，未接管手动开启的语音"))
                return false
            }
            note(tr("Connecting to voice", "正在连接语音"))
        } else {
            guard !initial.hasDraft else {
                throw Issue(tr("Voice stayed off to protect an unsent draft.", "保留未发出的草稿，暂不打开语音"))
            }
            guard initial.canStart else {
                throw Issue(tr("Skydive cannot start voice right now", "Skydive 暂时无法开始语音"))
            }
            note(tr("Connecting to voice", "正在连接语音"))
            owned = id
            try target.action(.start, on: id)
        }
        for i in 0..<105 {
            try await target.delay(i < 8 ? 0.06 : 0.12)
            if let st = try? target.inspect(id), !st.connecting, st.listening && st.canMute {
                // Require a short period for the voice menu transition. Skydive owns its chime.
                if i < 2 { continue }
                note(tr("Voice is on. Take your time.", "语音已开启，停顿不会关麦"))
                return true
            }
        }
        throw Issue(tr("Voice did not become ready in time", "未能确认语音已就绪"))
    }

    // Observe native mic controls without reading the draft or sending any actions.
    // A missing menu or a single intermediate state is not proof of a manual mute.
    @discardableResult func observeVoice() -> Bool {
        guard let id = owned else { return false }
        guard target.stillRunning(id) else {
            forget()
            note(tr("Skydive closed", "Skydive 已关闭"))
            return true
        }
        guard let s = try? target.voiceState(id), s.canStart, !s.canMute, !s.listening, !s.connecting else {
            idleReads = 0
            return false
        }
        idleReads += 1
        guard idleReads >= 2 else { return false }
        forget()
        note(tr("Skydive voice is off", "Skydive 语音已关闭"))
        return true
    }

    func muteOwned() async throws {
        guard let id = owned else { return }
        var sent = false
        var stableReads = 0
        for _ in 0..<25 {
            if !target.stillRunning(id) {
                forget()
                return
            }
            if let s = try? target.voiceState(id) {
                if s.canStart && !s.canMute && !s.listening && !s.connecting {
                    stableReads += 1
                    if stableReads >= 2 {
                        forget()
                        note(tr("Voice muted. Your task can continue.", "已关麦，任务可继续执行"))
                        return
                    }
                } else {
                    stableReads = 0
                    if s.canMute && !sent {
                        try target.action(.mute, on: id)
                        sent = true
                    }
                }
            }
            try await target.delay(0.14)
        }
        throw Issue(tr("Mute unconfirmed. Check Skydive.", "无法确认关麦，请手动检查 Skydive"))
    }

    func exit() async throws {
        // No launch or wake on a goodbye. Never transfer an in-flight command to a new PID.
        guard let id = try target.select(wake: false) else {
            if let old = owned, target.stillRunning(old) {
                throw Issue(tr("Could not identify the process. Check Skydive.", "无法确认进程归属，请检查 Skydive"))
            }
            forget()
            note(tr("Skydive quit", "Skydive 已退出"))
            return
        }
        note(tr("Stopping the Skydive session", "正在停止 Skydive 会话"))
        var sentStop = false
        var sentMute = false
        var quiet = 0
        for i in 0..<64 {
            if !target.stillRunning(id) {
                forget()
                guard try target.select(wake: false) == nil else {
                    throw Issue(tr("The original process quit. The new one was left alone.", "原进程已退出，新进程未操作"))
                }
                note(tr("Skydive quit", "Skydive 已退出"))
                return
            }
            let s = try target.inspect(id)
            if s.running {
                quiet = 0
                if !sentStop {
                    try target.action(.stop, on: id)
                    sentStop = true
                }
            } else if s.canMute || s.connecting || s.listening {
                quiet = 0
                if !sentMute && s.canMute {
                    try target.action(.mute, on: id)
                    sentMute = true
                }
            } else if s.canStart {
                quiet += 1
                if quiet >= 2 {
                    forget()
                    guard !s.hasDraft else {
                        throw Issue(tr("Session stopped. Kept your draft open.", "会话已停，保留带有草稿的窗口"))
                    }
                    try target.action(.quit, on: id)
                    for j in 0..<64 {
                        try await target.delay(j < 8 ? 0.06 : 0.12)
                        if !target.stillRunning(id) {
                            guard try target.select(wake: false) == nil else {
                                throw Issue(
                                    tr("The original process quit. The new one was left alone.", "原进程已退出，新进程未操作"))
                            }
                            note(tr("Skydive quit", "Skydive 已退出"))
                            return
                        }
                    }
                    throw Issue(
                        tr("Quit requested. Check Skydive for a confirmation.", "已请求正常退出，Skydive 仍在运行，请检查确认窗口"))
                }
            }
            try await target.delay(i < 8 ? 0.06 : 0.12)
        }
        throw Issue(tr("Session still running. Skydive was left open.", "会话仍在运行，未强制退出"))
    }
}
