// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
import Foundation

// A phrase template is a short sequence of normalized acoustic features. Only
// the quantized vectors and the command key are persisted in app preferences.
struct CallPatterns: Codable {
    static let key = "localPhrasePatternsV1"
    static let pauseKey = "localPhrasePatternsOff"
    struct Entry: Codable {
        let key: String
        let vector: Data
        // Optional boundary between the call sign and action in 20 ms frames.
        // Unsegmented examples still participate in whole-utterance matching.
        var pivot: Int? = nil
        var phrase: Phrase? { Phrase(rawValue: key) }
        var valid: Bool {
            guard let phrase, Phrase.defaults.contains(phrase), vector.count >= 16 * 32,
                vector.count <= 160 * 32, vector.count % 32 == 0
            else { return false }
            if let pivot {
                return [.onMe, .start, .standDown, .byeBye, .stop].contains(phrase)
                    && pivot >= 14 && pivot <= 85 && vector.count / 32 - pivot >= 12
            }
            return true
        }
    }
    var schema = 1
    private(set) var entries: [Entry] = []
    var count: Int { Set(entries.map(\.key)).count }
    var isEmpty: Bool { entries.isEmpty }
    static func load(_ data: Data?) -> Self {
        guard let data, data.count <= 320_000, let bank = try? PropertyListDecoder().decode(Self.self, from: data),
            bank.schema == 1, bank.entries.count <= 40, bank.entries.allSatisfy(\.valid),
            Dictionary(grouping: bank.entries, by: \.key).values.allSatisfy({ $0.count <= 5 })
        else { return Self() }
        return bank
    }
    func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }
    static func vector(_ samples: [Float]) -> Data? {
        guard samples.count >= 4800 && samples.count <= 51200 else { return nil }
        var buf = [Int8](repeating: 0, count: 5120)
        let n = Int(sky_shape(samples, Int32(samples.count), &buf, 5120))
        guard n >= 16 * 32 else { return nil }
        return buf.withUnsafeBytes { Data($0.prefix(n)) }
    }
    @discardableResult mutating func add(_ phrase: Phrase, samples: [Float]) -> Bool {
        guard let v = Self.vector(samples) else { return false }
        return add(phrase, vector: v)
    }
    @discardableResult mutating func add(_ phrase: Phrase, vector: Data, pivot: Int? = nil) -> Bool {
        let e = Entry(key: phrase.rawValue, vector: vector, pivot: pivot)
        guard e.valid else { return false }
        let all = entries.indices.filter { entries[$0].key == e.key }
        // Preserve the three initial references. Rotate the latest two approved takes.
        if all.count >= 5 { entries.remove(at: all[3]) }
        entries.append(e)
        return true
    }
    struct Match {
        let phrase: Phrase
        let cost: Float
        let second: Float
        let head: Float
        let tail: Float
        let competingTail: Float
        let duration: Float
        var segmented = false
        var accepted: Bool {
            if segmented { return true }
            guard duration >= 0.74 && duration <= 1.58 && (head < 0.96 || (cost < 0.4 && head < 1.13 && tail < 0.5))
            else { return false }
            let margin = second - cost
            switch phrase {
            case .start, .stop:
                // Never guess direction from the common "Skydive st..." prefix.
                return cost < 0.77 && margin > 0.075 && tail < 0.88
                    && (competingTail - tail > 0.09 || (cost < 0.53 && margin > 0.21 && tail < competingTail))
            case .hi, .bye, .hey, .my, .bare:
                return cost < 0.75 && margin > 0.115 && tail < 0.85
            default:
                return cost < 0.88 && margin > 0.075 && tail < 0.89
            }
        }
        var waitFrames: Int {
            switch phrase {
            case .start, .stop: return 32
            case .bare: return 52
            case .hi, .bye, .hey, .my: return 13
            default: return cost < 0.54 && !segmented ? 8 : 14
            }
        }
    }
    static func distance(_ a: Data, _ b: Data, endOnly: Bool = false) -> Float {
        let n = endOnly ? max(9, a.count / 32 * 39 / 100) * 32 : a.count
        let m = endOnly ? max(9, b.count / 32 * 39 / 100) * 32 : b.count
        guard n <= a.count, m <= b.count else { return 4 }
        return a.withUnsafeBytes { x in
            b.withUnsafeBytes { y in
                sky_distance(
                    x.bindMemory(to: Int8.self).baseAddress! + (a.count - n), Int32(n),
                    y.bindMemory(to: Int8.self).baseAddress! + (b.count - m), Int32(m))
            }
        }
    }
    func closest(_ samples: [Float]) -> Match? {
        guard !isEmpty, let probe = Self.vector(samples) else { return nil }
        var best: Float = 4
        var second: Float = 4
        var bestPhrase: Phrase?
        var reference: Data?
        for entry in entries {
            guard let phrase = entry.phrase else { continue }
            let value = Self.distance(probe, entry.vector)
            if value < best {
                if phrase != bestPhrase { second = best }
                best = value
                bestPhrase = phrase
                reference = entry.vector
            } else if value < second && phrase != bestPhrase {
                second = value
            }
        }
        guard let key = bestPhrase, let ref = reference else { return nil }
        let head = Self.distance(
            Data(probe.prefix(max(9, probe.count / 32 * 39 / 100) * 32)),
            Data(ref.prefix(max(9, ref.count / 32 * 39 / 100) * 32)))
        var other: Float = 4
        let tail = Self.distance(probe, ref, endOnly: true)
        if key == .start || key == .stop {
            for entry in entries where entry.phrase != key && [.start, .stop, .standDown].contains(entry.phrase) {
                other = min(other, Self.distance(probe, entry.vector, endOnly: true))
            }
        }
        return Match(
            phrase: key, cost: best, second: second, head: head, tail: tail, competingTail: other,
            duration: Float(probe.count) / Float(ref.count))
    }
    // A short pause or a differently spoken name can dominate a whole-phrase
    // comparison. In that case require *both* the beginning and the ending
    // to match, and compare the ending against every competing action.
    func composed(_ samples: [Float]) -> Match? {
        let available = entries.filter { $0.pivot != nil }
        guard available.count >= 3, samples.count >= 9_600,
            Set(available.map(\.key)).isSuperset(of: ["start", "stop", "standDown"]),
            let query = Self.vector(samples), (32...115).contains(query.count / 32)
        else { return nil }
        let n = query.count / 32
        return query.withUnsafeBytes { input -> Match? in
            let q = input.bindMemory(to: Int8.self).baseAddress!
            func edge(_ entry: Entry, prefix: Bool) -> (Float, Int, Int) {
                let mark = entry.pivot!
                let ref = prefix ? mark : entry.vector.count / 32 - mark
                let low = max(prefix ? 13 : 11, ref * 72 / 100)
                let high = min(n - (prefix ? 10 : 12), ref * 133 / 100)
                guard low <= high else { return (4, 0, ref) }
                return entry.vector.withUnsafeBytes { raw in
                    let reference = raw.bindMemory(to: Int8.self).baseAddress! + (prefix ? 0 : mark * 32)
                    var best: Float = 4
                    var used = 0
                    for width in stride(from: low, through: high, by: 2) {
                        let at = prefix ? 0 : (n - width) * 32
                        let d = sky_distance(q + at, Int32(width * 32), reference, Int32(ref * 32))
                        if d < best {
                            best = d
                            used = width
                        }
                    }
                    return (best, used, ref)
                }
            }
            var name: Float = 4
            var nameLength = 0
            for entry in available {
                let (cost, width, _) = edge(entry, prefix: true)
                if cost < name {
                    name = cost
                    nameLength = width
                }
            }
            guard name < 0.58 else { return nil }
            var ends = [Phrase: (cost: Float, width: Int, original: Int)]()
            var sources = [Phrase: Entry]()
            for entry in available {
                guard let phrase = entry.phrase else { continue }
                let e = edge(entry, prefix: false)
                if e.0 < (ends[phrase]?.cost ?? 4) {
                    ends[phrase] = e
                    sources[phrase] = entry
                }
            }
            let sorted = ends.sorted { $0.value.cost < $1.value.cost }
            guard sorted.count >= 2 else { return nil }
            let p = sorted[0].key
            let e = sorted[0].value
            let other = sorted[1].value.cost
            let pause = n - nameLength - e.width
            guard pause >= -3, pause <= 17, other - e.cost > 0.165, e.cost < 0.65 else { return nil }
            if p == .start || p == .stop {
                guard e.cost < 0.47, e.width * 100 >= e.original * 80 else { return nil }
            }
            // A partial "stand" can sound like "stand down" up to the
            // vowel. Verify the end separately at the matched speaking rate.
            if p == .standDown {
                guard e.width * 100 >= e.original * 81, e.cost < 0.54 else { return nil }
            }
            guard let source = sources[p] else { return nil }
            let w = max(8, e.width * 41 / 100)
            let r = max(8, e.original * 41 / 100)
            let final = source.vector.withUnsafeBytes { raw in
                sky_distance(
                    q + (n - w) * 32, Int32(w * 32),
                    raw.bindMemory(to: Int8.self).baseAddress! + (source.vector.count - r * 32), Int32(r * 32))
            }
            guard final < (p == .onMe ? 0.99 : 0.84) else { return nil }
            if pause > 4 {
                // Feature 15 is signed, frame-relative energy. A gap must really
                // be quiet. Never remove a spoken word between two fragments.
                var soft = 0
                for i in nameLength..<(n - e.width) where q[i * 32 + 15] < 0 { soft += 1 }
                guard soft * 5 >= pause * 3 else { return nil }
            }
            return Match(
                phrase: p, cost: max(name, e.cost), second: other, head: name, tail: e.cost, competingTail: other,
                duration: 1, segmented: true)
        }
    }

}

// A low-energy utterance can fail a speech detector altogether. The personal
// path has independent, relative-energy endpoints. It consumes the same PCM
// as the generic model and only compares isolated, complete phrases.
final class PersonalListener {
    private let bank: CallPatterns
    private var pcm = [Float]()
    private var levels = [Float]()
    private var position = 0
    private(set) var recentSound = false
    private var lastStop = -1000
    private var lastTried = -1000
    private var floor: Float = -76
    private var waiting: (CallPatterns.Match, Int, Float)?
    private var burst = 0
    private var frames = 0
    private var lastEvaluation = -10
    init(_ bank: CallPatterns) { self.bank = bank }
    func reset() {
        pcm.removeAll(keepingCapacity: true)
        levels.removeAll(keepingCapacity: true)
        recentSound = false
        position = 0
        lastStop = -1000
        lastTried = -1000
        floor = -76
        waiting = nil
        burst = 0
        frames = 0
        lastEvaluation = -10
    }
    #if EVALUATE
        var debug: ((String) -> Void)?
    #endif
    private func readFrame(_ db: Float) -> Phrase? {
        let end = levels.count
        guard end > 24 else { return nil }
        if frames % 10 == 0 {
            let sorted = levels[max(0, end - 300)..<end].sorted()
            floor = min(-30, max(-84, sorted[sorted.count / 10]))
        }
        // Only used to delay the task mic timeout for soft speech. It never
        // dispatches a command. Sustained noise raises the rolling baseline.
        if frames % 3 == 0 {
            let quietThreshold = max(-65, floor + 12)
            let window = levels[(end - 16)..<end]
            recentSound = db > quietThreshold && window.reduce(0, { $0 + ($1 > quietThreshold ? 1 : 0) }) >= 7
        }
        if let (pending, boundary, threshold) = waiting {
            burst = db > threshold + 1 ? burst + 1 : 0
            if burst >= 3 || db > threshold + 6 {
                waiting = nil
            } else if burst == 0 && frames - boundary >= pending.waitFrames {
                waiting = nil
                lastStop = boundary
                return pending.phrase
            } else {
                return nil
            }
        }
        guard frames - lastEvaluation >= 4, frames - lastStop >= 31 else { return nil }
        let recent = levels[max(0, end - 41)..<end]
        guard let peak = recent.max(), peak >= max(floor + 9, -65) else { return nil }
        let overall = levels[max(0, end - 125)..<end].max() ?? peak
        let gate = max(floor + 5.0, max(-73, min(peak - 7, overall - 18.0)))
        guard db < gate else { return nil }
        var tail = end
        while tail > 0 && levels[tail - 1] < gate { tail -= 1 }
        let gap = end - tail
        let boundary = frames - gap
        guard gap >= 7, gap <= 32, boundary > lastTried + 3, tail >= 24 else { return nil }
        // Reject a fading syllable in the middle of speech unless there was
        // a distinct attack preceded by a real pause.
        var start = tail
        var quiet = 0
        let lower = max(0, end - (frames - lastStop))
        for i in stride(from: tail - 1, through: lower, by: -1) {
            if levels[i] >= gate {
                start = i
                quiet = 0
            } else {
                quiet += 1
            }
            if quiet >= 28 { break }
        }
        guard tail - start <= 252 else { return nil }
        let from = max(lower, start - 14)
        let until = min(end, tail + 7)
        guard until - from >= 34 else { return nil }
        lastEvaluation = frames
        lastTried = boundary
        let sample = Array(pcm[(from * 160)..<(until * 160)])
        var first = bank.closest(sample)
        if first?.accepted != true {
            if let compound = bank.composed(sample) {
                first = compound
            } else if start - lower >= 44 && tail - start <= 98 {
                // Also allow a deliberate comma when the first pass isolated
                // just the action. Do not cross a previously emitted command.
                var begin = start
                var gap = 0
                for i in stride(from: start - 1, through: lower, by: -1) {
                    if levels[i] >= gate {
                        begin = i
                        gap = 0
                    } else {
                        gap += 1
                    }
                    if gap >= 46 { break }
                }
                if start - begin >= 23, tail - begin < 210 {
                    let expanded = Array(pcm[(max(lower, begin - 14) * 160)..<(until * 160)])
                    if let compound = bank.composed(expanded) { first = compound }
                }
            }
        }
        guard var match = first else { return nil }
        // Recover a soft opening masked by steady noise. Only extend
        // into pre-roll, and only keep an unambiguous match to the same phrase.
        if !match.accepted && match.duration < 0.96 && match.head > 0.82 && match.cost < 0.96
            && match.second - match.cost > 0.23 && from - lower > 9
        {
            let begin = max(lower, from - min(20, Int(Float(until - from) * (1 / match.duration - 1))))
            if let earlier = bank.closest(Array(pcm[(begin * 160)..<(until * 160)])),
                earlier.phrase == match.phrase, earlier.cost < match.cost, earlier.accepted
            {
                match = earlier
            }
        }
        // An isolated breath or a touch of AGC noise in front of a command
        // can lengthen a segment. Only try to discard a weak leading edge;
        // never trim a trailing sound into a different command.
        if !match.accepted && match.cost < 1.04 && match.duration > 1.09 && match.head > 0.8 {
            let extra = min(30, Int(Float(until - from) * (1 - 1 / match.duration)))
            if extra > 6, (levels[from..<(from + extra)].max() ?? 0) < peak - 8,
                let adjusted = bank.closest(Array(pcm[((from + extra) * 160)..<(until * 160)])),
                adjusted.phrase == match.phrase, adjusted.cost + 0.06 < match.cost
            {
                match = adjusted
            }
        }
        #if EVALUATE
            if let debug {
                debug(
                    String(
                        format:
                            "shape %.2f..%.2f d=%.3f next=%.3f head=%.3f tail=%.3f comp=%.3f len=%.2f gate=%.1f %@",
                        Double(frames - end + from) * 0.01, Double(boundary) * 0.01, match.cost, match.second,
                        match.head, match.tail, match.competingTail, match.duration, gate,
                        match.phrase.rawValue + (match.segmented ? "/parts" : "")))
            }
        #endif
        guard match.accepted else { return nil }
        if gap >= match.waitFrames {
            lastStop = boundary
            return match.phrase
        }
        burst = 0
        waiting = (match, boundary, gate)
        return nil
    }
    func feed(_ buf: ArraySlice<Float>) -> Phrase? {
        guard !bank.isEmpty else { return nil }
        pcm.append(contentsOf: buf)
        var found: Phrase?
        while position + 160 <= pcm.count {
            let level = pcm.withUnsafeBufferPointer { sky_level($0.baseAddress! + position, 160) }
            position += 160
            levels.append(level)
            frames += 1
            if let p = readFrame(level) { found = p }
        }
        if levels.count > 415 {
            levels.removeFirst(100)
            pcm.removeFirst(16_000)
            position -= 16_000
        }
        return found
    }
}
