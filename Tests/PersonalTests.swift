// SPDX-License-Identifier: Apache-2.0
import AVFoundation
import Foundation

// Offline tests. Inputs are generated here. Never read preferences, start a
// microphone, use a personal sample, or control any other application.
@main struct PersonalTests {
    static var checks = 0
    static func check(_ value: Bool, _ id: String = #function, _ line: Int = #line) {
        if !value { fatalError("Failed \(id) at \(line)") }
        checks += 1
    }
    static func synthetic(_ f: [Float]) -> [Float] {
        var result = [Float]()
        for hz in f {
            let n = 2880
            for i in 0..<n {
                let t = Float(i) / 16000
                let envelope = sin(Float.pi * Float(i) / Float(n))
                let phase = Float.pi * 2 * (hz + 250 * t) * t
                let v = sin(phase) + 0.55 * sin(2.1 * phase) + 0.29 * sin(3.07 * phase)
                result.append(v * envelope * 0.019)
            }
            result += Array(repeating: 0, count: 320)
        }
        return result
    }
    static func stream(_ worker: PersonalListener, _ samples: [Float], _ chunk: Int = 512) -> [Phrase] {
        worker.reset()
        var result = [Phrase]()
        for offset in stride(from: 0, to: samples.count, by: chunk) {
            if let p = worker.feed(samples[offset..<min(samples.count, offset + chunk)]) { result.append(p) }
        }
        return result
    }
    static func main() throws {
        let silence = Array(repeating: Float.zero, count: 16000)
        let a = synthetic([490, 910, 1320, 1760, 2160])
        let b = synthetic([2750, 2170, 1320, 910, 490, 640])
        let x = synthetic([930, 1260, 1520, 680, 350, 1250])
        var ref = CallPatterns()
        check(CallPatterns.load(nil).isEmpty)
        check(CallPatterns.load(Data([2, 3])).isEmpty)
        check(CallPatterns.load(Data(repeating: 0, count: 320_001)).isEmpty)
        check(!ref.add(.hi, samples: silence))
        check(!ref.add(.hi, samples: Array(a.prefix(3000))))
        check(!ref.add(.hi, samples: Array(repeating: 1, count: 55000)))
        check(!ref.add(.bare, samples: a))
        check(!ref.add(.hi, vector: Data(repeating: 1, count: 513)))
        check(!ref.add(.start, vector: Data(repeating: 8, count: 1280), pivot: 65))
        check(ref.isEmpty)
        check(ref.add(.onMe, samples: a))
        check(ref.add(.standDown, samples: b))
        check(ref.add(.hi, samples: x))
        check(ref.count == 3)
        let encoded = try ref.encoded()
        let copy = CallPatterns.load(encoded)
        check(copy.count == ref.count)
        check(copy.entries.map(\.vector) == ref.entries.map(\.vector))
        var corrupt = ref
        corrupt.schema = 999
        check(CallPatterns.load(try corrupt.encoded()).isEmpty)
        let listener = PersonalListener(copy)
        check(stream(listener, silence + silence + silence + silence + silence).isEmpty)
        for size in [147, 320, 512, 1024, 1650] {
            let soft = a.map { $0 * 0.16 }
            let stream1 = silence + soft + silence + b + silence
            check(stream(listener, stream1, size) == [.onMe, .standDown])
            check(stream(listener, silence + x + silence, size) == [.hi])
        }
        check(stream(PersonalListener(CallPatterns()), silence + a + silence).isEmpty)
        var ambiguity = copy
        check(ambiguity.add(.goodbye, samples: x))
        check(ambiguity.closest(x)?.accepted == false)
        for _ in 0..<6 { check(ref.add(.onMe, samples: a)) }
        check(ref.entries.filter { $0.phrase == .onMe }.count == 5)
        check(ref.entries.first?.vector == copy.entries.first?.vector)
        let label = Practice(.hi)
        label.audio = silence + x + silence
        label.audio.append(contentsOf: repeatElement(0, count: Practice.limit - label.audio.count))
        let v = try label.result().get()
        check(!v.isEmpty && label.audio.isEmpty)
        let noisy = Practice(.hi)
        noisy.audio = Array(repeating: 0, count: Practice.limit)
        check((try? noisy.result().get()) == nil)
        let multi = Practice(.onMe)
        multi.audio = silence + a + silence + a
        check((try? multi.result().get()) == nil)
        let wrong = Practice(.hi)
        wrong.audio = silence + a + silence + a
        wrong.heard.insert(.goodbye)
        check((try? wrong.result().get()) == nil && wrong.audio.isEmpty)
        var split = CallPatterns()
        for (p, data) in [(Phrase.start, a), (.stop, b), (.standDown, x)] {
            let f = CallPatterns.vector(data)!
            check(split.add(p, vector: f, pivot: f.count / 64))
        }
        let restored = CallPatterns.load(try split.encoded())
        check(restored.entries.allSatisfy { $0.pivot != nil } && restored.entries.count == 3)
        check(restored.composed(a)?.phrase == .start)
        check(restored.composed(b)?.phrase == .stop)
        check(restored.composed(x)?.phrase == .standDown)
        check(restored.composed(silence) == nil)
        print("Personal matching and calibration checks passed: \(checks)")
    }
}
