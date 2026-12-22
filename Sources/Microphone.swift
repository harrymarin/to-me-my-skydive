// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
// Native input only. No audio or recognition text is written to disk.
import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

enum InputEvent {
    case pulse(Double, Float)
    case phrase(Phrase, personal: Bool)
    case example(Phrase, Result<Data, Issue>)
    case error
}

// Only an explicit selection in the calibration menu creates this capture.
// Collect at most four seconds in memory. Only an approved feature vector can
// leave testing mode. Ordinary listening and testing never enroll anything.
final class Practice {
    let phrase: Phrase
    var audio = [Float]()
    var heard = Set<Phrase>()
    static let limit = 4 * 16000
    init(_ phrase: Phrase) { self.phrase = phrase }
    func result() -> Result<Data, Issue> {
        defer { audio.removeAll(keepingCapacity: false) }
        let unclear = Issue(tr("Pause briefly and say the complete phrase again", "没有听清完整口令，请安静半秒再说一遍"))
        guard audio.count == Self.limit else { return .failure(unclear) }
        guard heard.subtracting([phrase]).isEmpty else {
            return .failure(Issue(tr("That sounded like a different phrase. Try again.", "听到不同口令，请重新选择要校准的那一句")))
        }
        let level = audio.withUnsafeBufferPointer { buf in
            stride(from: 0, to: buf.count - 159, by: 160).map { sky_level(buf.baseAddress! + $0, 160) }
        }
        let floor = level.sorted()[level.count / 6]
        guard let peak = level.max(), peak > max(-65, floor + 14), peak < -0.5 else { return .failure(unclear) }
        let gate = max(floor + 8, peak - 21)
        var active = [Int]()
        for i in 2..<(level.count - 2) where level[i] >= gate {
            if level[(i - 2)...(i + 2)].filter({ $0 >= gate }).count >= 3 { active.append(i) }
        }
        guard let first = active.first, let last = active.last, first >= 10, last < level.count - 10,
            last - first >= 38, last - first <= 265, active.count >= 26
        else { return .failure(unclear) }
        guard zip(active.dropFirst(), active).allSatisfy({ $0 - $1 < 40 }) else {
            return .failure(Issue(tr("Say the phrase once with a short pause on each side", "请只说一次口令，前后各留一点安静时间")))
        }
        let cut = Array(audio[max(0, first - 14) * 160..<min(level.count, last + 13) * 160])
        guard let data = CallPatterns.vector(cut) else { return .failure(unclear) }
        return .success(data)
    }
}

final class SamplePump {
    var practice: Practice?
    let converter: AVAudioConverter
    let format: AVAudioFormat
    let listener: Listener
    init(from source: AVAudioFormat, listener: Listener) throws {
        guard source.sampleRate > 0, source.channelCount > 0,
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: source, to: format)
        else { throw Issue(tr("No microphone input available", "没有可用的麦克风输入")) }
        self.format = format
        self.converter = converter
        self.listener = listener
        converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
    }
    func process(_ input: AVAudioPCMBuffer, time: Double, send: (InputEvent) -> Void) {
        let size = AVAudioFrameCount(ceil(Double(input.frameLength) * 16_000.0 / input.format.sampleRate)) + 128
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size) else {
            send(.error)
            return
        }
        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, state in
            if supplied {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return input
        }
        guard status != .error, conversionError == nil, let channel = output.floatChannelData?[0] else {
            send(.error)
            return
        }
        guard output.frameLength > 0 else { return }
        let data = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        let sample = practice
        if let sample {
            sample.audio.append(contentsOf: data.prefix(Practice.limit - sample.audio.count))
        }
        listener.feed(
            data, activity: { _ in },
            onPhrase: { phrase in
                if let sample {
                    sample.heard.insert(phrase)
                } else {
                    send(.phrase(phrase, personal: self.listener.lastPersonal))
                }
            })
        if let sample, sample.audio.count >= Practice.limit {
            practice = nil
            send(.example(sample.phrase, sample.result()))
            listener.reset()
        }
        let level = data.reduce(Float.zero) { max($0, abs($1)) }
        send(.pulse(time, level))
    }
}

// Only short-lived PCM copies enter the bounded worker queue. A dropped frame resets the
// detector instead of joining speech from opposite sides of a gap into an accidental command.
private final class Worker {
    let queue = DispatchQueue(label: "org.tomemyskydive.inference", qos: .userInitiated)
    let slots = DispatchSemaphore(value: 20)
    let pump: SamplePump
    let send: (InputEvent) -> Void
    // A jump in the sample clock indicates dropped input even with short taps.
    var expected: AVAudioFramePosition?
    var lastTime: Double?
    init(_ pump: SamplePump, send: @escaping (InputEvent) -> Void) {
        self.pump = pump
        self.send = send
    }
    private func discardGap() {
        pump.listener.reset()
        pump.converter.reset()
        if let sample = pump.practice {
            pump.practice = nil
            send(.example(sample.phrase, .failure(Issue(tr("Input interrupted. Calibrate again.", "输入中断，请重新校准")))))
        }
    }
    func ingest(_ input: AVAudioPCMBuffer, at stamp: AVAudioTime) {
        let sampleTime = stamp.isSampleTimeValid ? stamp.sampleTime : nil
        let time = ProcessInfo.processInfo.systemUptime
        guard input.frameLength > 0, slots.wait(timeout: .now()) == .success else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength) else {
            slots.signal()
            return
        }
        buffer.frameLength = input.frameLength
        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input.audioBufferList))
        let dst = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard src.count == dst.count else {
            slots.signal()
            return
        }
        for i in 0..<src.count {
            guard let s = src[i].mData, let d = dst[i].mData, src[i].mDataByteSize <= dst[i].mDataByteSize else {
                slots.signal()
                return
            }
            memcpy(d, s, Int(src[i].mDataByteSize))
        }
        queue.async { [self] in
            defer { slots.signal() }
            autoreleasepool {
                let jumped = expected != nil && sampleTime != nil && expected != sampleTime
                expected = sampleTime.map { $0 + Int64(buffer.frameLength) }
                if jumped || (lastTime.map { time - $0 > 0.32 } ?? false) {
                    discardGap()
                }
                lastTime = time
                guard ProcessInfo.processInfo.systemUptime - time < 0.7 else {
                    discardGap()
                    return
                }
                pump.process(buffer, time: time, send: send)
            }
        }
    }
}

@MainActor final class Microphone {
    private var engine: AVAudioEngine?
    private var worker: Worker?
    private var generation: Int = 0
    private var observer: NSObjectProtocol?
    var running: Bool { engine?.isRunning == true }

    // AVAudioEngine can expose an internal aggregate device. Ask Core Audio for
    // this process's actual input, without changing the default device.
    var inputName: String {
        guard running else { return "" }
        var pid = getpid()
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var process = AudioObjectID(0)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process) == noErr, process != 0
        else { return "" }
        address.mSelector = kAudioProcessPropertyDevices
        address.mScope = kAudioObjectPropertyScopeInput
        guard AudioObjectGetPropertyDataSize(process, &address, 0, nil, &size) == noErr,
            size > 0, size <= 4096, Int(size) % MemoryLayout<AudioDeviceID>.stride == 0
        else { return "" }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        let result = devices.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(process, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard result == noErr else { return "" }
        return devices.prefix(Int(size) / MemoryLayout<AudioDeviceID>.stride)
            .compactMap { deviceName($0) }.joined(separator: "、")
    }
    private func deviceName(_ id: AudioDeviceID) -> String? {
        var a = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var text: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<CFString>.size)
        guard id != 0, AudioObjectGetPropertyData(id, &a, 0, nil, &size, &text) == noErr, let text else {
            return nil
        }
        return text.takeRetainedValue() as String
    }
    func begin(_ listener: Listener, practice: Phrase? = nil, onEvent: @escaping (InputEvent) -> Void) throws {
        stop()
        let token = generation
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        let pump = try SamplePump(from: source, listener: listener)
        pump.practice = practice.map(Practice.init)
        let worker = Worker(pump) { [weak self] event in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                onEvent(event)
            }
        }
        self.worker = worker
        let bufferSize = AVAudioFrameCount(max(160, source.sampleRate * 0.020))
        let tap: AVAudioNodeTapBlock = { [weak worker] b, time in worker?.ingest(b, at: time) }
        #if compiler(>=6.4.4)
            if #available(macOS 27.0, *) {
                do {
                    try input.__installTap(onBus: 0, bufferSize: bufferSize, format: nil, error: (), block: tap)
                } catch {
                    self.worker = nil
                    throw Issue(tr("Cannot connect to the input device", "无法连接输入设备"))
                }
            } else {
                input.installTap(onBus: 0, bufferSize: bufferSize, format: nil, block: tap)
            }
        #else
            input.installTap(onBus: 0, bufferSize: bufferSize, format: nil, block: tap)
        #endif
        self.engine = engine
        do {
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw Issue(tr("Check the microphone and selected input", "麦克风启动失败，请检查输入设备"))
        }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                onEvent(.error)
            }
        }
    }
    func stop() {
        generation += 1
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        if let worker { worker.queue.sync { worker.pump.listener.reset() } }
        worker = nil
    }
}
