// SPDX-License-Identifier: Apache-2.0
import AVFoundation
// Offline regression only. No access to the microphone or any application's controls.
import Foundation

func wave(_ path: String) throws -> [Float] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    precondition(file.processingFormat.channelCount == 1 && file.processingFormat.sampleRate == 16000)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}
@main struct Bench {
    static func main() throws {
        let args = CommandLine.arguments
        let listener = try Listener(resources: URL(fileURLWithPath: args[1]))
        let data = try JSONDecoder().decode([[String]].self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let pad = [Float](repeating: 0, count: 16000)
        var random: UInt64 = 3
        let noise = Float(args.count > 3 ? args[3] : "0")!
        for sample in data {
            listener.reset()
            var augmented = pad + (try wave(sample[0])) + pad
            if noise > 0 {
                for i in augmented.indices {
                    random = random &* 6_364_136_223_846_793_005 &+ 1
                    augmented[i] = augmented[i] * 0.75 + noise * (Float(random >> 40) / 8_388_608 - 1)
                }
            }
            var events = [String]()
            var trace = [String]()
            #if EVALUATE
                listener.trace = { trace.append($0) }
            #endif
            for base in stride(from: 0, to: augmented.count, by: 1600) {
                let end = min(base + 1600, augmented.count)
                listener.feed(
                    Array(augmented[base..<end]), activity: { _ in }, onPhrase: { events.append($0.rawValue) })
            }
            print(
                ([
                    URL(fileURLWithPath: sample[0]).lastPathComponent, sample[3], events.joined(separator: "|"),
                    trace.joined(separator: "|"),
                ]).joined(
                    separator: "\t"))
        }
    }
}
