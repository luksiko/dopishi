import Foundation
import AVFoundation
import Speech
import os

// MARK: - Apple SpeechAnalyzer Dictation Engine (macOS 26+)

@available(macOS 26.0, *)
enum SpeechAnalyzerDictationEngine {
    private static let logger = Logger(subsystem: "com.dopishi.app", category: "Dictation")

    private struct ResolvedTarget {
        let locale: Locale
        let useDictationTranscriber: Bool
    }

    static var isAvailable: Bool {
        SpeechTranscriber.isAvailable
    }

    /// Transcribes recorded 16 kHz mono PCM samples using Apple's macOS 26+ `SpeechAnalyzer`.
    /// Prefers `SpeechTranscriber` when installed for a locale (e.g. English, German, French, Spanish),
    /// and falls back to `DictationTranscriber` for locales unsupported by `SpeechTranscriber`
    /// (such as Russian, Ukrainian, and Polish).
    static func transcribe(samples16k: [Float], localeIdentifiers: [String]) async -> (transcript: String, localeID: String)? {
        guard isAvailable else { return nil }
        guard samples16k.count >= 4_000 else { return nil } // >= 0.25s

        let installedSpeech = await SpeechTranscriber.installedLocales
        let installedDictation = await DictationTranscriber.installedLocales
        var targets: [ResolvedTarget] = []

        func appendIfUnique(_ locale: Locale, useDictation: Bool) {
            if !targets.contains(where: { $0.locale.language.languageCode == locale.language.languageCode }) {
                targets.append(ResolvedTarget(locale: locale, useDictationTranscriber: useDictation))
            }
        }

        for id in localeIdentifiers {
            let requested = Locale(identifier: id)

            if let speechMatch = await SpeechTranscriber.supportedLocale(equivalentTo: requested),
               installedSpeech.contains(where: { $0.identifier == speechMatch.identifier || $0.language.languageCode == speechMatch.language.languageCode }) {
                appendIfUnique(speechMatch, useDictation: false)
                continue
            }

            if let dictationMatch = await DictationTranscriber.supportedLocale(equivalentTo: requested),
               installedDictation.contains(where: { $0.identifier == dictationMatch.identifier || $0.language.languageCode == dictationMatch.language.languageCode }) {
                appendIfUnique(dictationMatch, useDictation: true)
            }
        }

        // If none of the requested locales matched installedLocales, fall back to the first supported one.
        if targets.isEmpty, let firstID = localeIdentifiers.first {
            let requested = Locale(identifier: firstID)
            if let speechMatch = await SpeechTranscriber.supportedLocale(equivalentTo: requested) {
                targets = [ResolvedTarget(locale: speechMatch, useDictationTranscriber: false)]
            } else if let dictationMatch = await DictationTranscriber.supportedLocale(equivalentTo: requested) {
                targets = [ResolvedTarget(locale: dictationMatch, useDictationTranscriber: true)]
            }
        }
        guard !targets.isEmpty else { return nil }

        let targetSummary = targets.map {
            "\($0.locale.identifier)(\($0.useDictationTranscriber ? "dictation" : "speech"))"
        }.joined(separator: ", ")
        logger.info("SpeechAnalyzer targets=[\(targetSummary, privacy: .public)]")

        let candidates: [DictationRecognitionCandidate] = await withTaskGroup(
            of: DictationRecognitionCandidate?.self
        ) { group in
            for target in targets {
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    return await transcribeSingle(samples16k: samples16k, target: target)
                }
            }
            var collected: [DictationRecognitionCandidate] = []
            for await item in group {
                if let item {
                    collected.append(item)
                }
            }
            return collected
        }

        if let best = DictationCandidateSelector.pickBest(from: candidates) {
            let includeCommon = candidates.allSatisfy { DictationCandidateSelector.supportsFrequencyRanking(forLocaleID: $0.localeID) }
            let summary = candidates.map { c in
                let s = String(format: "%.2f", DictationCandidateSelector.score(for: c, includeCommonWords: includeCommon))
                let script = String(format: "%.2f", c.scriptMatchRatio)
                let common = String(format: "%.2f", c.commonWordRatio)
                return "\(c.localeID):len=\(c.transcript.count),valid=\(c.validWordCount),common=\(c.commonWordCount)(\(common)),script=\(script),score=\(s)"
            }.joined(separator: " | ")
            logger.info("SpeechAnalyzer winner=\(best.localeID, privacy: .public) [\(summary, privacy: .public)]")
            return (best.transcript, best.localeID)
        }
        return nil
    }

    private static func transcribeSingle(samples16k: [Float], target: ResolvedTarget) async -> DictationRecognitionCandidate? {
        let locale = target.locale
        if target.useDictationTranscriber {
            let transcriber = DictationTranscriber(locale: locale, preset: .longDictation)
            return await runAnalyzer(
                samples16k: samples16k,
                locale: locale,
                moduleName: "DictationTranscriber",
                module: transcriber,
                collectText: {
                    var segments: [String] = []
                    for try await result in transcriber.results {
                        let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !piece.isEmpty {
                            segments.append(piece)
                        }
                    }
                    return segments.joined(separator: " ")
                }
            )
        } else {
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            return await runAnalyzer(
                samples16k: samples16k,
                locale: locale,
                moduleName: "SpeechTranscriber",
                module: transcriber,
                collectText: {
                    var segments: [String] = []
                    for try await result in transcriber.results {
                        let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !piece.isEmpty {
                            segments.append(piece)
                        }
                    }
                    return segments.joined(separator: " ")
                }
            )
        }
    }

    private static func runAnalyzer<M: SpeechModule>(
        samples16k: [Float],
        locale: Locale,
        moduleName: String,
        module: M,
        collectText: @escaping @Sendable () async throws -> String
    ) async -> DictationRecognitionCandidate? {
        let analyzer = SpeechAnalyzer(modules: [module])

        return await withTaskCancellationHandler {
            do {
                let inputFormat16k = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: WhisperAudioAccumulator.targetSampleRate,
                    channels: 1,
                    interleaved: false
                )!
                guard let sourceBuffer = AVAudioPCMBuffer(
                    pcmFormat: inputFormat16k,
                    frameCapacity: AVAudioFrameCount(samples16k.count)
                ), let channelData = sourceBuffer.floatChannelData else {
                    return nil
                }
                sourceBuffer.frameLength = AVAudioFrameCount(samples16k.count)
                samples16k.withUnsafeBufferPointer { ptr in
                    if let base = ptr.baseAddress {
                        channelData[0].update(from: base, count: samples16k.count)
                    }
                }

                let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
                    compatibleWith: [module],
                    considering: inputFormat16k
                ) ?? inputFormat16k

                let analysisBuffer = convertIfNeeded(sourceBuffer, to: targetFormat) ?? sourceBuffer
                try await analyzer.prepareToAnalyze(in: analysisBuffer.format)

                let resultsTask = Task<String, Error> {
                    try await collectText()
                }
                defer { resultsTask.cancel() }

                let stream = AsyncStream<AnalyzerInput> { continuation in
                    continuation.yield(AnalyzerInput(buffer: analysisBuffer))
                    continuation.finish()
                }

                try await analyzer.start(inputSequence: stream)
                try await analyzer.finalizeAndFinishThroughEndOfInput()

                let text = try await resultsTask.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }

                let quality = await MainActor.run {
                    DictationCandidateSelector.evaluateCandidateQuality(
                        transcript: text,
                        localeID: locale.identifier
                    )
                }
                return DictationRecognitionCandidate(
                    localeID: locale.identifier,
                    transcript: text,
                    averageConfidence: 0.0,
                    validWordRatio: quality.validWordRatio,
                    validWordCount: quality.validWordCount,
                    scriptMatchRatio: quality.scriptMatchRatio,
                    commonWordRatio: quality.commonWordRatio,
                    commonWordCount: quality.commonWordCount
                )
            } catch {
                logger.error("\(moduleName, privacy: .public)[\(locale.identifier, privacy: .public)] failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        } onCancel: {
            Task {
                await analyzer.cancelAndFinishNow()
            }
        }
    }

    private static func convertIfNeeded(_ buffer: AVAudioPCMBuffer, to targetFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == targetFormat {
            return buffer
        }
        guard let converter = AVAudioConverter(from: buffer.format, to: targetFormat) else {
            return nil
        }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(max(1, Int(ceil(Double(buffer.frameLength) * ratio)) + 64))
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }
        var provided = false
        var err: NSError?
        let status = converter.convert(to: out, error: &err) { _, outStatus in
            if provided {
                outStatus.pointee = .endOfStream
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, err == nil, out.frameLength > 0 else {
            return nil
        }
        return out
    }
}
