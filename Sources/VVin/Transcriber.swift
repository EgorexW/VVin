import Foundation
import whisper

final class Transcriber {
    private let context: OpaquePointer
    private let vadModelPath: String

    init(modelPath: String, vadModelPath: String) {
        var contextParams = whisper_context_default_params()
        contextParams.use_gpu = true
        contextParams.flash_attn = true
        guard let context = whisper_init_from_file_with_params(modelPath, contextParams) else {
            fatalError("Could not load the speech model at \(modelPath)")
        }
        self.context = context
        self.vadModelPath = vadModelPath
    }

    struct Transcription {
        let text: String
        let raw: String
        let language: String
        let languageScores: [String: Float]
        let engineStatus: Int32
    }

    func transcribe(_ samples: [Float]) -> Transcription {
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

        var vadParams = whisper_vad_default_params()
        vadParams.threshold = 0.5
        vadParams.min_speech_duration_ms = 250
        vadParams.min_silence_duration_ms = 100
        vadParams.max_speech_duration_s = .greatestFiniteMagnitude
        vadParams.speech_pad_ms = 30
        vadParams.samples_overlap = 0.1
        params.vad_params = vadParams
        params.vad = true

        let scores = languageScores(in: padded, threads: params.n_threads)
        let chosen = scores.max { $0.value < $1.value }!.key
        // Without a punctuated example, Whisper can drop all capitals and punctuation for the rest of a long
        // dictation. Carrying the prompt into every 30-second window keeps each one punctuated.
        let prompt = Self.prompts[chosen]!
        params.carry_initial_prompt = true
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
        return Transcription(text: TextCleanup.clean(raw), raw: raw, language: chosen, languageScores: scores, engineStatus: status)
    }

    // Free auto-detection sometimes hears a third language; scoring all of them and keeping
    // only the best of these never transcribes into anything else.
    private static let spokenLanguages = ["en", "pl"]

    private static let prompts = ["en": "Hello. Here's what I think, so let's start.", "pl": "Cześć. Słuchaj, myślę, że zrobimy to tak."]

    private func languageScores(in samples: [Float], threads: Int32) -> [String: Float] {
        _ = samples.withUnsafeBufferPointer { whisper_pcm_to_mel(context, $0.baseAddress, Int32($0.count), threads) }
        var probabilities = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
        _ = whisper_lang_auto_detect(context, 0, threads, &probabilities)
        return Dictionary(uniqueKeysWithValues: Self.spokenLanguages.map { ($0, probabilities[Int(whisper_lang_id($0))]) })
    }

    // The GPU backend aborts at process exit if a model is still loaded.
    func close() {
        whisper_free(context)
    }
}
