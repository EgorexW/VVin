import Foundation
import whisper

final class Transcriber {
    private let context: OpaquePointer
    private let vad: OpaquePointer
    private let vadModelPath: String

    init(modelPath: String, vadModelPath: String) {
        var contextParams = whisper_context_default_params()
        contextParams.use_gpu = true
        contextParams.flash_attn = true
        guard let context = whisper_init_from_file_with_params(modelPath, contextParams) else {
            fatalError("Could not load the speech model at \(modelPath)")
        }
        self.context = context
        var vadParams = whisper_vad_default_context_params()
        vadParams.use_gpu = false
        guard let vad = whisper_vad_init_from_file_with_params(vadModelPath, vadParams) else {
            fatalError("Could not load the voice detection model at \(vadModelPath)")
        }
        self.vad = vad
        self.vadModelPath = vadModelPath
    }

    struct Transcription {
        let text: String
        let raw: String
        let language: String
        let languageScores: [String: Float]
        let engineStatus: Int32
        // Whisper's own probability for each word piece it wrote: the average, and the pieces it was least sure of.
        let confidence: Float?
        let unsureWords: [String]
        // Written out again as Polish after a switch to Polish partway.
        let switchedLanguage: Bool
    }

    // Words from Dictionary.txt, one per line, given to Whisper as a hint so it prefers them over common words
    // that sound alike. Tested on his dictations: "court" stopped coming out as "code", nothing else changed but
    // punctuation. English only: the same words in the Polish prompt garbled Polish dictations. Read on every
    // dictation, so an edit counts straight away.
    private static func dictionaryHint() -> String {
        guard let text = try? String(contentsOf: Paths.dictionary, encoding: .utf8) else { return "" }
        let words = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard !words.isEmpty else { return "" }
        // Whisper keeps only the last 224 tokens of a prompt, so a long list would push out the spoken example.
        return " " + words.prefix(40).joined(separator: ", ") + "."
    }

    // `recentLanguage` is the language of a dictation from the last few minutes, used when this one is too short
    // to tell.
    func transcribe(_ recorded: [Float], recentLanguage: String? = nil, forcing forced: String? = nil) -> Transcription {
        let samples = Self.louder(recorded)
        // Whisper refuses clips under a second, so short taps like "Yes." get trailing silence.
        let minimumSamples = 16_000 + 1_600
        let padded = samples.count < minimumSamples ? samples + [Float](repeating: 0, count: minimumSamples - samples.count) : samples

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.print_realtime = false
        params.print_progress = false
        params.print_timestamps = false
        params.print_special = false
        params.translate = false
        params.no_context = true
        params.single_segment = false
        params.temperature = 0.2

        params.vad_params = Self.vadParams
        params.vad = true

        // Without a punctuated example, Whisper can drop all capitals and punctuation for the rest of a long
        // dictation. Carrying the prompt into every 30-second window keeps each one punctuated. The prompts are
        // spoken-style, repetitions included, so Whisper keeps his repetitions and word order instead of
        // tidying them like subtitles.
        let (chosen, scores) = forced.map { ($0, [:]) } ?? language(of: samples, padded: padded, recentLanguage: recentLanguage, threads: params.n_threads)
        let prompt = Self.prompts[chosen]! + (chosen == "en" ? Self.dictionaryHint() : "")
        params.carry_initial_prompt = true
        func run(prompt: String) -> (Int32, String) {
            let status: Int32 = chosen.withCString { language in
                vadModelPath.withCString { vadPath in
                    prompt.withCString { prompt in
                        params.language = language
                        params.vad_model_path = vadPath
                        params.initial_prompt = prompt
                        return padded.withUnsafeBufferPointer { whisper_full(context, params, $0.baseAddress, Int32($0.count)) }
                    }
                }
            }
            let raw = status == 0 ? (0..<whisper_full_n_segments(context)).map { String(cString: whisper_full_get_segment_text(context, $0)) }.joined() : ""
            return (status, raw)
        }
        var (status, raw) = run(prompt: prompt)
        // When Whisper can't make out the speech it sometimes writes the example prompt back instead, over and
        // over: a Polish clip read in a German accent came out as "We'll do it like this." four times, and
        // heavy noise did the same in 4 of 360 tests. Output made only of the prompt's own sentences is
        // written out again without one.
        if status == 0, Self.onlyEchoes(raw, of: prompt) {
            (status, raw) = run(prompt: "")
        }
        let (confidence, unsure) = status == 0 ? tokenConfidence() : (nil, [])
        return Transcription(
            text: TextCleanup.clean(raw), raw: raw, language: chosen, languageScores: scores, engineStatus: status,
            confidence: confidence, unsureWords: unsure, switchedLanguage: forced != nil
        )
    }

    static func onlyEchoes(_ text: String, of prompt: String) -> Bool {
        func sentences(_ text: String) -> [String] {
            text.lowercased().split(whereSeparator: { ".?!".contains($0) })
                .map { $0.filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        let said = sentences(text)
        let given = sentences(prompt)
        return !said.isEmpty && said.allSatisfy { sentence in given.contains { $0.hasSuffix(sentence) || sentence.hasSuffix($0) && $0.count > 8 } }
    }

    private func tokenConfidence() -> (Float?, [String]) {
        let endOfText = whisper_token_eot(context)
        var probabilities: [Float] = []
        var unsure: [String] = []
        for segment in 0..<whisper_full_n_segments(context) {
            for token in 0..<whisper_full_n_tokens(context, segment) where whisper_full_get_token_id(context, segment, token) < endOfText {
                let p = whisper_full_get_token_p(context, segment, token)
                probabilities.append(p)
                let text = String(cString: whisper_full_get_token_text(context, segment, token)).trimmingCharacters(in: .whitespaces)
                if p < 0.5, unsure.count < 10, text.contains(where: \.isLetter) { unsure.append(text) }
            }
        }
        guard !probabilities.isEmpty else { return (nil, []) }
        return (probabilities.reduce(0, +) / Float(probabilities.count), unsure)
    }

    // Free auto-detection sometimes hears a third language; scoring all of them and keeping
    // only the best of these never transcribes into anything else.
    private static let spokenLanguages = ["en", "pl"]

    private static let prompts = [
        "en": "So, so listen. I think, I think we'll do it like this.",
        "pl": "No i, no i słuchaj. Ja myślę, że, że zrobimy to tak.",
    ]

    // Whisper misheard quiet speech: a dictation 10 dB under his usual level came out garbled, and the same audio
    // raised 20 dB came out right. The voice (its loudest tenth of 20 ms frames) is brought up to a steady level,
    // never turned down, by at most 30 dB, and never so far that the peaks clip.
    private static let speechTargetDB = -22.0

    static func louder(_ samples: [Float]) -> [Float] {
        guard let levels = AudioLevels(samples) else { return samples }
        let peak = samples.reduce(0) { max($0, abs($1)) }
        guard peak > 0 else { return samples }
        let wanted = min(speechTargetDB - levels.speechDB, 30)
        let gain = Float(min(pow(10, wanted / 20), 0.95 / Double(peak)))
        return gain > 1 ? samples.map { $0 * gain } : samples
    }

    private static let vadParams: whisper_vad_params = {
        var params = whisper_vad_default_params()
        params.threshold = 0.5
        params.min_speech_duration_ms = 250
        params.min_silence_duration_ms = 100
        params.max_speech_duration_s = .greatestFiniteMagnitude
        params.speech_pad_ms = 30
        params.samples_overlap = 0.1
        return params
    }()

    // Whisper guesses the language from the whole clip, and a short Polish one with silence around it sometimes
    // scores as English, which then comes out translated. An unsure guess is retried on the speech alone, and a
    // still unsure one (a word or two) follows the dictation just before it. Tested on his history: this fixed
    // the three Polish dictations that came out English and changed none of the other 97.
    private func language(of samples: [Float], padded: [Float], recentLanguage: String?, threads: Int32) -> (String, [String: Float]) {
        var scores = languageScores(in: padded, threads: threads)
        var best = scores.max { $0.value < $1.value }!
        guard best.value < 0.5 else { return (best.key, scores) }
        scores = languageScores(in: speechOnly(samples), threads: threads)
        best = scores.max { $0.value < $1.value }!
        if best.value < 0.3, let recentLanguage { return (recentLanguage, scores) }
        return (best.key, scores)
    }

    // Whisper takes the language from the start, and a dictation that switched to Polish partway came out with
    // the Polish part translated into English. Each six-second stretch of speech after the first is scored on its
    // own, at most four of them spread over the dictation, since each costs about a third of a second. On his
    // history this caught the one switch to Polish and none of 40 long English dictations.
    func switchedToPolish(_ recorded: [Float], from chosen: String) -> Bool {
        guard chosen == "en", Double(recorded.count) / 16_000 >= 10 else { return false }
        let speech = speechOnly(Self.louder(recorded))
        let stretch = 6 * 16_000
        let starts = Array(stride(from: stretch, to: speech.count - 2 * 16_000, by: stretch))
        guard !starts.isEmpty else { return false }
        let picked = Set((0..<min(4, starts.count)).map { starts[$0 * starts.count / min(4, starts.count)] })
        let threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        return picked.sorted().contains { start in
            languageScores(in: Array(speech[start..<min(start + stretch, speech.count)]), threads: threads)["pl"]! > 0.9
        }
    }

    // Written out again a part at a time, each in its own language. Forcing one language on all of it doesn't
    // work: Polish forced on his English dictations turned 11 of 40 into Polish nonsense. The speech is cut only
    // between phrases, into parts of at least six seconds; a part Whisper isn't sure about keeps the language
    // before it.
    // `stop` is asked between parts; a new dictation shouldn't wait behind a fix of the last one.
    func transcribeByLanguage(_ recorded: [Float], stop: () -> Bool = { false }) -> Transcription? {
        let samples = Self.louder(recorded)
        let threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        var parts: [(language: String, audio: [Float])] = []
        var current: [Float] = []
        let pause = [Float](repeating: 0, count: 3_200)
        func close() {
            guard !current.isEmpty else { return }
            let scores = languageScores(in: current, threads: threads)
            let best = scores.max { $0.value < $1.value }!
            let language = best.value >= 0.6 ? best.key : parts.last?.language ?? best.key
            if parts.last?.language == language { parts[parts.count - 1].audio += pause + current } else { parts.append((language, current)) }
            current = []
        }
        for range in speechRanges(samples) {
            current += (current.isEmpty ? [] : pause) + samples[range]
            if current.count >= 6 * 16_000 { close() }
        }
        close()
        guard parts.count > 1 else { return nil }
        var written: [Transcription] = []
        for part in parts {
            guard !stop() else { return nil }
            written.append(transcribe(part.audio, forcing: part.language))
        }
        let text = written.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
        return Transcription(
            text: text, raw: written.map(\.raw).joined(separator: " "), language: parts.map(\.language).joined(separator: "+"), languageScores: [:],
            engineStatus: written.map(\.engineStatus).first { $0 != 0 } ?? 0, confidence: nil, unsureWords: [], switchedLanguage: true
        )
    }

    private func speechRanges(_ samples: [Float]) -> [Range<Int>] {
        guard let segments = samples.withUnsafeBufferPointer({ whisper_vad_segments_from_samples(vad, Self.vadParams, $0.baseAddress, Int32($0.count)) }) else { return [] }
        defer { whisper_vad_free_segments(segments) }
        return (0..<whisper_vad_segments_n_segments(segments)).compactMap { i in
            // Segment times are in hundredths of a second.
            let start = Int(whisper_vad_segments_get_segment_t0(segments, i) * 160)
            let end = min(samples.count, Int(whisper_vad_segments_get_segment_t1(segments, i) * 160))
            return start < end ? start..<end : nil
        }
    }

    private func speechOnly(_ samples: [Float]) -> [Float] {
        let speech = speechRanges(samples).reduce(into: [Float]()) { $0 += samples[$1] }
        guard !speech.isEmpty else { return samples }
        return speech.count < 17_600 ? speech + [Float](repeating: 0, count: 17_600 - speech.count) : speech
    }

    private func languageScores(in samples: [Float], threads: Int32) -> [String: Float] {
        _ = samples.withUnsafeBufferPointer { whisper_pcm_to_mel(context, $0.baseAddress, Int32($0.count), threads) }
        var probabilities = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
        _ = whisper_lang_auto_detect(context, 0, threads, &probabilities)
        return Dictionary(uniqueKeysWithValues: Self.spokenLanguages.map { ($0, probabilities[Int(whisper_lang_id($0))]) })
    }

    // The GPU backend aborts at process exit if a model is still loaded.
    func close() {
        whisper_vad_free(vad)
        whisper_free(context)
    }
}
