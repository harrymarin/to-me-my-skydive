// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import AppKit
import QuartzCore

@main struct EffectsTests {
    @MainActor static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        var count = 0
        for cue in ["Acquire", "Release", "Click1", "Click2", "Click3", "Done", "Wait"] {
            let url = folder.appendingPathComponent(cue + ".wav")
            let f = try AVAudioFile(forReading: url)
            precondition(f.fileFormat.channelCount == 2 && f.fileFormat.sampleRate == 48000)
            precondition(f.length > 3200 && f.length < 48000)
            let player = try AVAudioPlayer(contentsOf: url)
            precondition(player.duration > 0.06 && !player.isPlaying)
            count += 1
        }
        for motion in [false, true] {
            for mode in [EdgePulse.acquire, .release] {
                let layer = CALayer()
                layer.frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
                EdgeArt.install(on: layer, pulse: mode, reduceMotion: motion)
                precondition((layer.sublayers?.count ?? 0) >= 12)
                for trace in EdgeArt.traces {
                    for i in 0...100 {
                        let f = EdgeArt.progress(Double(i) / 100, trace.lag, still: motion)
                        precondition(f.head >= f.tail && f.head <= 1 && f.tail >= 0)
                        precondition(f.opacity >= 0 && f.opacity <= 1)
                        if i == 0 || i == 100 { precondition(f.opacity < 0.001) }
                    }
                }
            }
        }
        print("Audio files decoded without playback: \(count). Edge sweep and reduced motion passed.")
    }
}
