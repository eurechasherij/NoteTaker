import AVFoundation
import CWhisper

struct Segment: Codable {
    var start: Double
    var end: Double
    var text: String
}

/// Runs whisper.cpp inside the app. The model is loaded for one meeting and freed right after,
/// so nothing stays in memory between meetings.
final class Transcriber {
    /// Every language the Whisper library knows, as (code, name), sorted by name. Needs no model.
    static let languages: [(code: String, name: String)] = (0...whisper_lang_max_id())
        .map { (String(cString: whisper_lang_str($0)), String(cString: whisper_lang_str_full($0)).capitalized) }
        .sorted { $0.name < $1.name }
    private static let rate = 16_000.0
    // Homebrew's ggml loads its CPU and Metal backends as plugins; nothing works until they are loaded.
    private static let backends: Void = ggml_backend_load_all()
    private let ctx: OpaquePointer
    private let vadModel: String?
    private let languages: [String]

    init(model: String, vadModel: String?, language: String) throws {
        guard FileManager.default.fileExists(atPath: model) else { throw TranscriberError.missingModel(model) }
        Self.backends
        var params = whisper_context_default_params()
        params.use_gpu = true
        guard let ctx = whisper_init_from_file_with_params(model, params) else { throw TranscriberError.badModel(model) }
        self.ctx = ctx
        self.vadModel = vadModel.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        languages = language.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }

    deinit { whisper_free(ctx) }

    /// Transcribes one recorded part. `offset` is the part's start in seconds from the meeting start.
    func transcribe(_ url: URL, offset: Double) throws -> [Segment] {
        var segments: [Segment] = []
        try Self.pieces(of: url) { pieceStart, samples in
            segments += try run(samples).map {
                Segment(start: offset + pieceStart + $0.start, end: offset + pieceStart + $0.end, text: $0.text)
            }
        }
        return segments
    }

    /// Each piece is decoded on its own, so a Whisper loop ("19, 19, 19...") cannot run past
    /// about 30 seconds, and the language is detected again per piece (English and Indonesian mix).
    private func run(_ samples: [Float]) throws -> [Segment] {
        var params = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH)
        params.beam_search.beam_size = 5
        params.n_threads = Int32(min(8, ProcessInfo.processInfo.activeProcessorCount))
        params.no_context = true
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        let lang = strdup(pickLanguage(samples))
        let vad = vadModel.map { strdup($0) }
        defer { free(lang); vad.map { free($0) } }
        params.language = UnsafePointer(lang)
        if let vad {
            // Without VAD, Whisper invents "Terima kasih." / "Thank you." on silence.
            params.vad = true
            params.vad_model_path = UnsafePointer(vad)
            params.vad_params = whisper_vad_default_params()
        }
        let status = samples.withUnsafeBufferPointer { whisper_full(ctx, params, $0.baseAddress, Int32($0.count)) }
        guard status == 0 else { throw TranscriberError.failed(status) }
        return (0..<whisper_full_n_segments(ctx)).compactMap { i in
            let text = String(cString: whisper_full_get_segment_text(ctx, i)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !text.hasPrefix("[") else { return nil }
            return Segment(
                start: Double(whisper_full_get_segment_t0(ctx, i)) / 100,
                end: Double(whisper_full_get_segment_t1(ctx, i)) / 100,
                text: text
            )
        }
    }

    /// "auto" lets Whisper choose; "en, id" picks the likelier of those two for each piece, so a short
    /// Indonesian piece is not taken for Portuguese or Russian; one code is used as given.
    private func pickLanguage(_ samples: [Float]) -> String {
        guard languages.count > 1 else { return languages.first ?? "auto" }
        let threads = Int32(min(8, ProcessInfo.processInfo.activeProcessorCount))
        var probs = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
        let ok = samples.withUnsafeBufferPointer { whisper_pcm_to_mel(ctx, $0.baseAddress, Int32($0.count), threads) } == 0
            && whisper_lang_auto_detect(ctx, 0, threads, &probs) >= 0
        guard ok else { return languages[0] }
        return languages.max { a, b in
            probs[Int(max(0, whisper_lang_id(a)))] < probs[Int(max(0, whisper_lang_id(b)))]
        } ?? languages[0]
    }

    /// Streams a file as 16 kHz mono pieces of 25 to 30 seconds, cut at the quietest 100 ms
    /// in the last 5 seconds, so a cut rarely splits a word. Memory stays at one piece.
    private static func pieces(of url: URL, _ body: (Double, [Float]) throws -> Void) throws {
        let file = try AVAudioFile(forReading: url)
        guard let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: out),
              let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768),
              let outBuf = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: 16_384)
        else { throw TranscriberError.unreadable(url) }
        converter.downmix = true

        let max = Int(rate * 30), min = Int(rate * 25), frame = Int(rate / 10)
        var pending: [Float] = []
        var emitted = 0
        var finished = false
        while !finished {
            var error: NSError?
            let status = converter.convert(to: outBuf, error: &error) { _, state in
                guard file.framePosition < file.length, (try? file.read(into: inBuf)) != nil, inBuf.frameLength > 0 else {
                    state.pointee = .endOfStream
                    return nil
                }
                state.pointee = .haveData
                return inBuf
            }
            if status == .error { throw error ?? TranscriberError.unreadable(url) }
            finished = status == .endOfStream
            pending += UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: Int(outBuf.frameLength))

            while pending.count >= max {
                var cut = max, quietest = Float.greatestFiniteMagnitude
                for f in stride(from: min, to: max - frame, by: frame) {
                    let energy = pending[f..<f + frame].reduce(0) { $0 + $1 * $1 }
                    if energy < quietest { quietest = energy; cut = f + frame / 2 }
                }
                try body(Double(emitted) / rate, Array(pending[..<cut]))
                pending.removeFirst(cut)
                emitted += cut
            }
        }
        if pending.count > Int(rate) { try body(Double(emitted) / rate, pending) }
    }
}

enum TranscriberError: LocalizedError {
    case missingModel(String), badModel(String), unreadable(URL), failed(Int32)

    var errorDescription: String? {
        switch self {
        case let .missingModel(path): "Whisper model not found at \(path). Choose a model file in Settings."
        case let .badModel(path): "Whisper could not load \(path). Choose a ggml model file (.bin) in Settings."
        case let .unreadable(url): "Could not read the recording \(url.lastPathComponent)."
        case let .failed(code): "Whisper failed with code \(code)."
        }
    }
}
