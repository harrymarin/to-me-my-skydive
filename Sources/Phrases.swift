// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
// Full utterances only. Each wake and exit phrase can be toggled independently.
// "Skydive" and "Skydiving" are accepted interchangeably.
import Foundation

enum Phrase: String, CaseIterable {
    case onMe, summon, start, hi, standDown, byeBye, stop, goodbye
    case bare, my, hey, bye, suitUp, roll, powerDown

    static let wakeRows: [Phrase] = [.onMe, .summon, .start, .hi]
    static let exitRows: [Phrase] = [.standDown, .byeBye, .stop, .goodbye]
    static let extras: [Phrase] = [.bare, .my, .hey, .suitUp, .roll, .powerDown, .bye]
    static let defaults = Set(wakeRows + exitRows)
    var direction: Intent {
        switch self {
        case .onMe, .summon, .start, .hi, .bare, .my, .hey, .suitUp, .roll: return .wake
        case .standDown, .byeBye, .stop, .goodbye, .bye, .powerDown: return .exit
        }
    }
    func intent(in enabled: Set<Phrase> = Phrase.defaults) -> Intent? {
        enabled.contains(self) ? direction : nil
    }
    func matches(action: Int32) -> Bool {
        (self == .start && action == 2) || (self == .stop && action == 3)
    }
    var label: String {
        switch self {
        case .onMe: return "Skydive, on me!"
        case .summon: return "To me, my Skydive!"
        case .start: return "Skydive, start!"
        case .hi: return "Hi, Skydive!"
        case .standDown: return "Skydive, stand down."
        case .byeBye: return "Skydive, bye-bye!"
        case .stop: return "Skydive, stop!"
        case .goodbye: return "Goodbye, Skydive!"
        case .bare: return "Skydive"
        case .my: return "My Skydive"
        case .hey: return "Hey, Skydive!"
        case .bye: return "Bye, Skydive!"
        case .suitUp: return "Skydive, suit up!"
        case .roll: return "Skydive, let’s roll!"
        case .powerDown: return "Skydive, power down."
        }
    }

    // Parsing a candidate is insufficient for Start / Stop. Listener checks the action stream too.
    static func parse(_ text: String) -> Phrase? {
        let compact = text.lowercased().filter { $0.isLetter || $0.isNumber }
        // Some voices split "sky dive", duplicate the opening consonant, or omit the first k.
        let names = [
            "sskydiving", "skkydiving", "skydiving", "sydiving", "skyliving",
            "sskydive", "skkydive", "skydive", "sydive", "skylive",
        ]
        for name in names where compact.hasPrefix(name) || compact.hasSuffix(name) {
            if compact == name {
                return ["skydive", "skydiving", "sydive", "sydiving", "skkydive", "skkydiving"].contains(name)
                    ? .bare : nil
            }
            if compact.hasSuffix(name) {
                switch String(compact.dropLast(name.count)) {
                case "hi", "high": return .hi
                case "hey": return .hey
                case "my": return .my
                case "tomemy", "tomaymy", "tmemy", "tmaymy": return .summon
                case "bye", "by", "buy": return .bye
                case "byebye", "bybye", "byby", "byebuy", "buybye", "byyebye": return .byeBye
                case "goodbye", "goodby", "goodbuy": return .goodbye
                default: continue
                }
            }
            let tail = String(compact.dropFirst(name.count))
            switch tail {
            case "onme", "ome", "ohme": return .onMe
            case "standdown", "standown", "standdownn", "stdown", "standdownown", "stdownown", "sstanddown":
                return .standDown
            case "byebye", "bybye", "byby", "byebuy", "buybye", "byyebye", "bebye", "byeby": return .byeBye
            case "start", "startart", "st", "star", "starred", "stars": return .start
            case "stop", "stob", "stog": return .stop
            case "suitup": return .suitUp
            case "letsroll": return .roll
            case "powerdown": return .powerDown
            default: continue
            }
        }
        return nil
    }
}

// The neural activity detector can report a pause just as the next syllable begins.
// For short, ambiguous actions, also check the audio already buffered for confirmation.
// A loud continuation such as “the music” after “Skydive, stop” cancels the candidate.
struct PhraseEnd {
    private let ceiling: Float

    init(_ samples: [Float]) {
        let loudest = samples.withUnsafeBufferPointer { buf -> Float in
            guard let base = buf.baseAddress else { return -120 }
            var peak: Float = -120
            for i in stride(from: 0, to: buf.count - 511, by: 512) {
                peak = max(peak, sky_level(base + i, 512))
            }
            return peak
        }
        ceiling = max(-56, loudest - 12)
    }

    func continues(_ frame: ArraySlice<Float>) -> Bool {
        frame.withUnsafeBufferPointer { sky_level($0.baseAddress, Int32($0.count)) > ceiling }
    }
}

final class Listener {
    // Only called on the audio worker, never on the real-time capture callback.
    let models: OpaquePointer
    private let nameTable: String
    private let actionTable: String
    private let stopGuard: String
    private var pending: (phrase: Phrase, end: PhraseEnd)?
    private var remaining = 0
    private var tail: [Float] = []
    private var prior = [Float](repeating: 0, count: 512 * 16)
    private var recording = false
    private var utterance: [Float] = []
    private var silence = 0
    private var tooLong = false
    private var fast: PersonalListener
    private var attempted = false
    private var skipGeneric = false
    private var step = 0
    private var lastOutput = -1000
    private(set) var lastPersonal = false

    init(resources: URL, patterns: CallPatterns = CallPatterns()) throws {
        fast = PersonalListener(patterns)
        func table(_ name: String) throws -> String {
            let file = resources.appendingPathComponent(name + ".txt")
            let tokens = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").joined(separator: "/")
            guard !tokens.isEmpty else { throw Issue(tr("Cannot read local phrase tables", "无法读取本地口令表")) }
            return tokens
        }
        nameTable = try table("keywords")
        actionTable = try table("actions")
        stopGuard = try table("stop-guard")
        guard let ptr = sky_create(resources.path) else {
            throw Issue(tr("Cannot load local speech models", "无法载入本地语音模型"))
        }
        self.models = ptr
    }
    deinit { sky_destroy(models) }

    func configure(_ patterns: CallPatterns) {
        fast = PersonalListener(patterns)
        reset()
    }

    func reset() {
        fast.reset()
        step = 0
        lastOutput = -1000
        attempted = false
        skipGeneric = false
        lastPersonal = false
        sky_reset(models)
        pending = nil
        remaining = 0
        tail.removeAll()
        prior = [Float](repeating: 0, count: 512 * 16)
        recording = false
        tooLong = false
        silence = 0
        utterance.removeAll()
    }
    func feed(_ samples: [Float], activity: (Bool) -> Void, onPhrase: (Phrase) -> Void) {
        tail.append(contentsOf: samples)
        var offset = 0
        while offset + 512 <= tail.count {
            let chunk = tail[offset..<(offset + 512)]
            step += 1
            // Keep the light, low-level matcher independent of the general English VAD.
            // Both paths share the same segmentation clock and duplicate suppression.
            if let call = fast.feed(chunk) {
                pending = nil
                if step - lastOutput > 12 {
                    lastOutput = step
                    lastPersonal = true
                    if recording { skipGeneric = true }
                    onPhrase(call)
                }
            }
            let voiced = chunk.withUnsafeBufferPointer { sky_voice(models, $0.baseAddress) != 0 }
            activity(voiced || fast.recentSound)
            if let candidate = pending {
                if voiced || candidate.end.continues(chunk) {
                    pending = nil
                    remaining = 0
                } else {
                    remaining -= 1
                    if remaining <= 0 {
                        pending = nil
                        if step - lastOutput > 12 {
                            lastOutput = step
                            lastPersonal = false
                            onPhrase(candidate.phrase)
                        }
                    }
                }
            }
            if voiced {
                if !recording {
                    skipGeneric = step - lastOutput < 5
                    utterance = prior
                    recording = true
                }
                attempted = false
                silence = 0
            } else {
                silence = min(silence + 1, 1000)
            }
            if recording {
                if !tooLong { utterance.append(contentsOf: chunk) }
                if utterance.count > 16_000 * 4 {
                    tooLong = true
                    utterance.removeAll()
                }
                // A short early decode is speculative. Keep the original window
                // intact if the candidate is incomplete or the speaker continues.
                // Commands sharing an ambiguous prefix or ending require the
                // longer context and additional stop/continuation checks.
                if silence == 2 && !tooLong && !skipGeneric && step - lastOutput > 12 {
                    var padded = utterance
                    padded.append(contentsOf: repeatElement(Float.zero, count: 12 * 512))
                    if let p = recognize(padded, speculative: true),
                        [.onMe, .standDown, .byeBye, .hi, .summon, .goodbye, .hey, .suitUp, .roll, .powerDown]
                            .contains(p)
                    {
                        skipGeneric = true
                        lastOutput = step
                        lastPersonal = false
                        onPhrase(p)
                    }
                }
                if silence >= 14 {
                    if !attempted, !tooLong, !skipGeneric, step - lastOutput > 12, let phrase = recognize(utterance)
                    {
                        if phrase == .start || phrase == .stop || phrase == .bare {
                            pending = (phrase, PhraseEnd(utterance))
                            remaining = phrase == .bare ? 11 : 2
                        } else {
                            lastOutput = step
                            lastPersonal = false
                            onPhrase(phrase)
                        }
                    }
                    utterance.removeAll()
                    recording = false
                    silence = 0
                    tooLong = false
                }
            }
            prior.removeFirst(512)
            prior.append(contentsOf: chunk)
            offset += 512
        }
        if offset > 0 { tail.removeFirst(offset) }
    }
    private func recognize(_ samples: [Float], speculative: Bool = false) -> Phrase? {
        var onset: Float = -1
        guard sky_spot(models, samples, Int32(samples.count), &onset, nameTable) != 0 else {
            if speculative { attempted = true }
            #if EVALUATE
                trace?("kws-miss")
            #endif
            return nil
        }
        guard let response = sky_confirm(models, samples, Int32(samples.count)) else { return nil }
        defer { free(response) }
        let text = String(cString: response)
        #if EVALUATE
            trace?(text)
        #endif
        guard let phrase = Phrase.parse(text) else { return nil }
        if speculative { return phrase }
        if phrase == .start || phrase == .stop {
            // No one-stage guess at the action. In particular, "St." may be short for Start.
            let action = sky_spot(models, samples, Int32(samples.count), nil, actionTable)
            #if EVALUATE
                trace?("action=\(action)")
            #endif
            guard phrase.matches(action: action) else { return nil }
            if phrase == .stop {
                // Confirm the direction with an independent noise-reduced decoding.
                var clean = [Float](repeating: 0, count: samples.count)
                sky_clean(samples, Int32(samples.count), &clean, 2.1)
                guard let verified = sky_confirm(models, clean, Int32(clean.count)) else { return nil }
                defer { free(verified) }
                guard Phrase.parse(String(cString: verified)) == .stop,
                    sky_spot(models, clean, Int32(clean.count), nil, stopGuard) == 3
                else { return nil }
            }
        }
        if phrase == .bare {
            // Require silence before the name. A clipped "stop Skydive" must never reopen it.
            let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
            let t0 = samples.firstIndex { abs($0) > max(0.003, peak * 0.050) } ?? 0
            let lead = onset - Float(t0) / 16000
            guard onset >= 0, lead >= -0.1 && lead < 0.30 else { return nil }
        }
        return phrase
    }
    #if EVALUATE
        var trace: ((String) -> Void)?
        var acousticTrace: ((String) -> Void)? {
            get { fast.debug }
            set { fast.debug = newValue }
        }
    #endif
}
