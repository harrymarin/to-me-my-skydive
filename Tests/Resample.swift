// SPDX-License-Identifier: Apache-2.0
// Pass a continuous stream of synthetic calls through the same AVAudioConverter path as the microphone.
import AVFoundation
import Foundation

@main struct InputChecks {
    static func samples(_ path: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        precondition(file.processingFormat.channelCount == 1 && file.processingFormat.sampleRate == 16000)
        let buffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
    static func main() throws {
        let args = CommandLine.arguments
        let processor = try Listener(resources: URL(fileURLWithPath: args[1]))
        let quiet = Array(repeating: Float(0), count: 16000)
        var source = quiet
        for file in args.dropFirst(2) {
            source += try samples(file)
            source += quiet
        }
        let expected: [Phrase] = [.onMe, .standDown, .byeBye]
        var passes = 0
        var total = 0
        for rate in [8000, 16000, 24000, 44100, 48000, 96000] {
            for channels in [1, 2] {
                processor.reset()
                let format = AVAudioFormat(
                    standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(channels))!
                let pump = try SamplePump(from: format, listener: processor)
                var events = [Phrase]()
                var errors = 0
                var pulses = 0
                // Generate the test device signal with a real anti-aliasing converter.
                let original = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
                let signal = AVAudioPCMBuffer(pcmFormat: original, frameCapacity: AVAudioFrameCount(source.count))!
                signal.frameLength = signal.frameCapacity
                signal.floatChannelData![0].update(from: source, count: source.count)
                let inputRate = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
                let simulated = AVAudioPCMBuffer(
                    pcmFormat: inputRate, frameCapacity: AVAudioFrameCount(source.count * rate / 16000 + 256))!
                let maker = AVAudioConverter(from: original, to: inputRate)!
                maker.sampleRateConverterQuality = AVAudioQuality.max.rawValue
                var sent = false
                var error: NSError?
                let status = maker.convert(to: simulated, error: &error) { _, state in
                    if sent {
                        state.pointee = .endOfStream
                        return nil
                    }
                    sent = true
                    state.pointee = .haveData
                    return signal
                }
                precondition(error == nil && status != .error)
                let length = Int(simulated.frameLength)
                let chunk = rate / 10
                for start in stride(from: 0, to: length, by: chunk) {
                    let n = min(chunk, length - start)
                    let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
                    block.frameLength = block.frameCapacity
                    for i in 0..<n {
                        let y = simulated.floatChannelData![0][start + i]
                        for ch in 0..<channels { block.floatChannelData![ch][i] = y }
                    }
                    pump.process(block, time: Double(start) / Double(rate)) { event in
                        switch event {
                        case .error: errors += 1
                        case .pulse: pulses += 1
                        case .phrase(let p, _): events.append(p)
                        case .example: errors += 1
                        }
                    }
                }
                total += 1
                if events == expected && errors == 0 && pulses > 20 { passes += 1 }
                print(rate, channels, events.map { $0.rawValue }, errors, pulses)
            }
        }
        print("Passed \(passes)/\(total)")
        if passes != total { exit(1) }
    }
}
