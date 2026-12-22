// SPDX-License-Identifier: Apache-2.0
import AppKit

@main struct Demo {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.applicationIconImage = NSImage(contentsOfFile: CommandLine.arguments[2])
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let p = Dashboard()
        p.window?.appearance = NSAppearance(named: .aqua)
        p.display(Display(message: tr("Allow both permissions to start listening", "允许两项权限后，即可开始监听")))
        try p.render(output.appendingPathComponent("setup.png").path)
        p.window?.appearance = NSAppearance(named: .darkAqua)
        p.display(
            Display(
                mode: .on, mic: true, trusted: true, voiceActive: true, patterns: [], personal: false,
                inputName: "Built-in Microphone", message: tr("Voice is on. Take your time.", "语音已开启，停顿不会关麦")))
        p.level(0.025)
        try p.render(output.appendingPathComponent("active.png").path)
        p.window?.appearance = NSAppearance(named: .aqua)
        p.display(
            Display(
                mode: .testing, mic: true, trusted: true, patterns: [], personal: false,
                inputName: "USB Microphone", learning: .standDown, canSave: true,
                message: tr(
                    "Did you say “Skydive, stand down”? Save to confirm.", "刚才说的是「Skydive, stand down.」吗？确认后点「保存发音」"
                )))
        try p.render(output.appendingPathComponent("practice.png").path)
    }
}
