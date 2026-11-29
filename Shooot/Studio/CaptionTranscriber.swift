import AVFoundation
import Speech

/// Transcribes a recording's sound on this Mac with `SpeechAnalyzer` and `SpeechTranscriber`
/// (macOS 26), for the studio's captions. Never the network-based recognizer: the audio
/// doesn't leave the Mac. The language model is downloaded once by the system
/// (`AssetInventory`) when it isn't installed yet.
nonisolated enum CaptionTranscriber {
    enum Phase: Sendable {
        case downloading(Double)
        case transcribing(Double)
    }

    enum Failure: LocalizedError {
        case unavailable, unsupportedLanguage, noAudio

        var errorDescription: String? {
            switch self {
            case .unavailable: String(localized: "On-device transcription isn't available on this Mac.")
            case .unsupportedLanguage: String(localized: "This language can't be transcribed on this Mac.")
            case .noAudio: String(localized: "This recording has no sound to transcribe.")
            }
        }
    }

    static var isAvailable: Bool { SpeechTranscriber.isAvailable }

    /// Languages the transcriber knows, sorted by their name in the user's language.
    static func supportedLocales() async -> [Locale] {
        let locales = await SpeechTranscriber.supportedLocales
        return locales.sorted { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
    }

    /// The user's first preferred language the transcriber supports, else English, else any.
    static func defaultLocale(among supported: [Locale]) async -> Locale? {
        for identifier in Locale.preferredLanguages {
            if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier)) { return locale }
        }
        if let english = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) { return english }
        return supported.first
    }

    static func displayName(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// Words spoken in `recording` (its audio), in source time: shifted by `offset`, the
    /// source time at which the recording starts. Runs off the main actor (it reads the
    /// whole soundtrack).
    @concurrent static func transcribe(recording: URL, offset: Double, locale: Locale, progress: @escaping @Sendable (Phase) -> Void) async throws -> [TranscriptWord] {
        guard isAvailable else { throw Failure.unavailable }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Failure.unsupportedLanguage }
        do {
            return try await run(recording: recording, offset: offset, locale: supported, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A failure caused by stopping it is a cancellation, not a reason to ask anything.
            try Task.checkCancellation()
            // Speech recognition may need the user's consent: asked once, then tried again.
            guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else { throw error }
            let granted = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
            guard granted else { throw error }
            return try await run(recording: recording, offset: offset, locale: supported, progress: progress)
        }
    }

    private static func run(recording: URL, offset: Double, locale: Locale, progress: @escaping @Sendable (Phase) -> Void) async throws -> [TranscriptWord] {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        try await installAssets(for: transcriber, progress: progress)
        try Task.checkCancellation()

        let asset = AVURLAsset(url: recording)
        let tracks = try await speechTracks(of: asset)
        guard !tracks.isEmpty else { throw Failure.noAudio }
        let duration = max(try await asset.load(.duration).seconds, 0.001)
        guard let format = await analyzerFormat(for: transcriber) else { throw Failure.unavailable }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings(for: format))
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.noAudio }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure.noAudio }

        progress(.transcribing(0))
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (inputs, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let collector = Task {
            var words: [TranscriptWord] = []
            for try await result in transcriber.results {
                words += Self.words(in: result, offset: offset)
                progress(.transcribing(min(0.99, result.range.end.seconds / duration)))
            }
            return words
        }
        return try await withTaskCancellationHandler {
            do {
                try await analyzer.start(inputSequence: inputs)
                while let sample = output.copyNextSampleBuffer() {
                    try Task.checkCancellation()
                    guard let buffer = pcmBuffer(sample, format: format) else { continue }
                    feed.yield(AnalyzerInput(buffer: buffer, bufferStartTime: CMSampleBufferGetPresentationTimeStamp(sample)))
                }
                feed.finish()
                try Task.checkCancellation()
                if reader.status == .failed { throw reader.error ?? Failure.noAudio }
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                let words = try await collector.value
                // Cancelled while finishing: the words may be partial, and nobody wants them.
                try Task.checkCancellation()
                progress(.transcribing(1))
                return words
            } catch {
                feed.finish()
                reader.cancelReading()
                collector.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            // The collector is an unstructured task: it doesn't inherit the cancellation.
            feed.finish()
            collector.cancel()
        }
    }

    /// Downloads the language model when it isn't installed, reporting its progress.
    private static func installAssets(for transcriber: SpeechTranscriber, progress: @escaping @Sendable (Phase) -> Void) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
        progress(.downloading(0))
        let watcher = Task {
            while !Task.isCancelled {
                progress(.downloading(request.progress.fractionCompleted))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { watcher.cancel() }
        try await request.downloadAndInstall()
    }

    /// The microphone when it can be told apart (the only mono track among several),
    /// else every audio track mixed.
    private static func speechTracks(of asset: AVURLAsset) async throws -> [AVAssetTrack] {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.count > 1 else { return tracks }
        var mono: [AVAssetTrack] = []
        for track in tracks {
            let descriptions = (try? await track.load(.formatDescriptions)) ?? []
            let channels = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame }
            if channels == 1 { mono.append(track) }
        }
        return mono.count == 1 ? mono : tracks
    }

    /// The analyzer's preferred format, as plain PCM the reader can produce.
    private static func analyzerFormat(for transcriber: SpeechTranscriber) async -> AVAudioFormat? {
        let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        if let best, best.commonFormat != .otherFormat { return best }
        return AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: best?.sampleRate ?? 16_000, channels: 1, interleaved: true)
    }

    private static func settings(for format: AVAudioFormat) -> [String: Any] {
        let isFloat = format.commonFormat == .pcmFormatFloat32 || format.commonFormat == .pcmFormatFloat64
        let bits = switch format.commonFormat {
        case .pcmFormatInt16: 16
        case .pcmFormatFloat64: 64
        default: 32
        }
        return [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: bits,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: !format.isInterleaved,
        ]
    }

    private static func pcmBuffer(_ sample: CMSampleBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }

    /// The words of a result with their timings. Pieces glued to the previous one (a
    /// contraction, punctuation) join that word.
    private static func words(in result: SpeechTranscriber.Result, offset: Double) -> [TranscriptWord] {
        let text = result.text
        let resultStart = result.range.start.seconds + offset, resultEnd = result.range.end.seconds + offset
        guard text.runs.contains(where: { $0[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] != nil }) else {
            // No word timings: the words share the result's time evenly.
            let tokens = String(text.characters).split(whereSeparator: \.isWhitespace).map(String.init)
            let step = (resultEnd - resultStart) / Double(max(tokens.count, 1))
            return tokens.enumerated().map { index, token in
                TranscriptWord(text: token, start: resultStart + step * Double(index), end: resultStart + step * Double(index + 1))
            }
        }
        var words: [TranscriptWord] = []
        var joinsPrevious = false
        for run in text.runs {
            let piece = String(text[run.range].characters)
            let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self]
            let tokens = piece.split(whereSeparator: \.isWhitespace).map(String.init)
            defer { joinsPrevious = !(piece.last?.isWhitespace ?? true) }
            guard !tokens.isEmpty else { continue }
            let start = range.map { $0.start.seconds + offset } ?? words.last?.end ?? resultStart
            let end = range.map { $0.end.seconds + offset } ?? start
            let step = (end - start) / Double(tokens.count)
            for (index, token) in tokens.enumerated() {
                let wordStart = start + step * Double(index), wordEnd = wordStart + step
                let glued = index == 0 && joinsPrevious && !(piece.first?.isWhitespace ?? true)
                if glued || (range == nil && token.allSatisfy(\.isPunctuation)), !words.isEmpty {
                    words[words.count - 1].text += token
                    words[words.count - 1].end = max(words[words.count - 1].end, wordEnd)
                } else {
                    words.append(TranscriptWord(text: token, start: wordStart, end: wordEnd))
                }
            }
        }
        return words
    }
}
