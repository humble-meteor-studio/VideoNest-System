// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Speech

/// Keep the draft separate from the project until recognition and review finish.
enum SequenceAutoCaptions {
    typealias Failure = SequenceText.Failure
    typealias Progress = @MainActor @Sendable (Double) -> Void

    struct Language: Hashable, Sendable {
        enum Model: String { case speech = "Speech", dictation = "Dictation" }
        let locale: Locale
        let model: Model

        var name: String {
            let display = Locale(identifier: "en").localizedString(forIdentifier: locale.identifier) ?? locale.identifier
            return display + " · " + model.rawValue
        }
    }

    /// The installed list is local to each module. Do not request, reserve or
    /// download assets, and never retry with a different recognizer.
    static func languages() async -> [Language] {
        let speech = SpeechTranscriber.isAvailable ? await SpeechTranscriber.installedLocales : []
        let dictation = await DictationTranscriber.installedLocales
        let options = speech.map { Language(locale: $0, model: .speech) }
            + dictation.map { Language(locale: $0, model: .dictation) }
        return options.sorted { $0.name < $1.name }
    }

    static func checkMix(_ sequence: NLESequence, offline: Set<UUID>) throws {
        let tracks = sequence.tracks.filter { $0.kind == .audio }
        let solo = tracks.contains { $0.solo == true }
        let clips = tracks.filter { $0.muted != true && (!solo || $0.solo == true) && ($0.gain ?? 1) > 0 }
            .flatMap(\.clips).filter { $0.frozenAt == nil && $0.reverse != true && ($0.gain > 0 || $0.keyframes?.isEmpty == false) }
        guard !clips.isEmpty else { throw Failure("Add or unmute audio with speech in this sequence.") }
        guard !clips.contains(where: { offline.contains($0.sourceID) }) else {
            throw Failure("Reconnect missing audio sources before generating captions.")
        }
    }

    @concurrent static func transcribe(project: NLEProject, sequence: NLESequence, language: Language,
                                      limit: Int, progress: @escaping Progress) async throws -> [NLEMark] {
        try Task.checkCancellation()
        guard limit > 0 else { throw NLEDocument.Failure.capacity }
        guard await languages().contains(language) else {
            throw Failure("This speech model is no longer installed. Choose another language or import subtitles.")
        }
        switch language.model {
        case .speech:
            let module = SpeechTranscriber(locale: language.locale, transcriptionOptions: [],
                                           reportingOptions: [], attributeOptions: [.audioTimeRange])
            return try await analyze(module, project, sequence, limit, progress)
        case .dictation:
            let module = DictationTranscriber(locale: language.locale, preset: .timeIndexedLongDictation)
            return try await analyze(module, project, sequence, limit, progress)
        }
    }

    private static func analyze<M: SpeechModule>(_ module: M, _ project: NLEProject, _ sequence: NLESequence,
                                                 _ limit: Int, _ progress: @escaping Progress) async throws -> [NLEMark]
        where M.Result: CaptionText {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw Failure("This speech model is unavailable on this Mac. Choose an installed language or import subtitles.")
        }
        try Task.checkCancellation()
        let input = try MixInput(project: project, sequence: sequence, format: format, progress: progress)
        let stream = AsyncThrowingStream<AnalyzerInput, Error>(unfolding: { try await input.next() })
        let analyzer = SpeechAnalyzer(modules: [module])
        return try await withTaskCancellationHandler {
            async let cues = collect(module, analyzer, duration: sequence.duration, limit: limit)
            do {
                _ = try await analyzer.analyzeSequence(stream)
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                let result = try await cues
                guard !result.isEmpty else {
                    throw Failure("No speech detected. Check the mix and the selected language.")
                }
                return result
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func collect<M: SpeechModule>(_ module: M, _ analyzer: SpeechAnalyzer,
                                duration: Int64, limit: Int) async throws -> [NLEMark] where M.Result: CaptionText {
        var draft = Draft(duration: duration, limit: limit)
        do {
            for try await result in module.results where result.isFinal {
                try Task.checkCancellation()
                try draft.append(result.text, range: result.range)
            }
            return draft.cues
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    /// The analyzer pulls small blocks of the same offline mix used by export.
    /// No intermediate audio file or unbounded queue of PCM samples.
    actor MixInput {
        private let mixer: NLEAudioMixer
        private let channels: Int
        private let source: AVAudioFormat
        private let converter: AnalyzerInputConverter
        private let duration: Double
        private let progress: Progress
        private var frames: Int64 = 0
        private var percent = 0
        private var pending: ArraySlice<AnalyzerInput> = []
        private var ended = false

        init(project: NLEProject, sequence: NLESequence, format: AVAudioFormat, progress: @escaping Progress) throws {
            mixer = try NLEAudioMixer(project: project, sequence: sequence)
            guard let source = AVAudioFormat(standardFormatWithSampleRate: Double(sequence.settings.sampleRate),
                                             channels: 1) else { throw NLEAudioMixer.Failure.format }
            self.source = source
            channels = sequence.settings.channels
            converter = AnalyzerInputConverter(analyzerFormat: format)
            duration = Double(sequence.duration) / Double(NLETime.scale)
            self.progress = progress
        }

        func next() async throws -> AnalyzerInput? {
            try Task.checkCancellation()
            while pending.isEmpty && !ended {
                guard let block = try await mixer.nextSamples() else {
                    ended = true
                    pending = try converter.flush()[...]
                    break
                }
                let count = block.count / channels
                guard let pcm = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(count)),
                      let data = pcm.floatChannelData?[0] else { throw NLEAudioMixer.Failure.buffer }
                pcm.frameLength = pcm.frameCapacity
                for i in 0..<count {
                    data[i] = channels == 1 ? block[i] : (block[2*i] + block[2*i+1]) * 0.5
                }
                let time = AVAudioTime(sampleTime: frames, atRate: source.sampleRate)
                pending = try converter.convert(pcm, at: time)[...]
                frames += Int64(count)
                let fraction = min(1, Double(frames) / source.sampleRate / duration)
                if Int(fraction * 100) > percent {
                    percent = Int(fraction * 100)
                    await progress(fraction)
                }
            }
            return pending.popFirst()
        }
    }

    struct Draft {
        let duration: Int64
        let limit: Int
        var cues = [NLEMark]()

        /// Keep punctuation and spacing exactly where the recognizer placed them.
        /// Split at real speech boundaries instead of inferring word times.
        mutating func append(_ text: AttributedString, range: CMTimeRange) throws {
            var phrase = ""
            var start: CMTime?
            var end = range.start
            for run in text.runs {
                let piece = String(text[run.range].characters)
                if let time = run.audioTimeRange, time.isValid, time.duration > .zero {
                    if let first = start, time.start > first,
                       (time.start - end).seconds > 0.7 || (time.end - first).seconds > 5 ||
                       phrase.count + piece.count > 72 || (phrase.count > 22 && ".,!?。！？".contains(phrase.last ?? " ")) {
                        try emit(phrase, from: first, to: end)
                        phrase = ""
                        start = nil
                    }
                    if start == nil { start = time.start }
                    end = time.end
                }
                phrase += piece
            }
            try emit(phrase, from: start ?? range.start, to: start == nil ? range.end : end)
        }

        private mutating func emit(_ phrase: String, from start: CMTime, to end: CMTime) throws {
            let text = phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty else { return }
            guard cues.count < limit else { throw NLEDocument.Failure.capacity }
            let ms = NLETime.scale / 1000
            guard start.isNumeric, end.isNumeric, end > start else {
                throw Failure("Speech returned an invalid time range. Try again or import subtitles.")
            }
            let lower = max((cues.last?.end ?? 0) / ms, start.convertScale(1000, method: .default).value)
            let upper = min(duration / ms, end.convertScale(1000, method: .default).value)
            guard lower < upper else {
                throw Failure("Speech timing falls outside the available sequence. Try again or import subtitles.")
            }
            var lines = text
            if text.count > 36 {
                let middle = text.count / 2
                let split = text.enumerated().filter { $0.element == " " }
                    .min { abs($0.offset - middle) < abs($1.offset - middle) }
                if let split {
                    let i = lines.index(lines.startIndex, offsetBy: split.offset)
                    lines.replaceSubrange(i...i, with: "\n")
                }
            }
            cues.append(.init(anchor: .sequence, start: lower * ms, end: upper * ms, text: lines, subtitle: true))
        }
    }
}


private protocol CaptionText {
    var text: AttributedString { get }
}

extension SpeechTranscriber.Result: CaptionText {}
extension DictationTranscriber.Result: CaptionText {}
