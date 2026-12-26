import Foundation
import AVFoundation
import Speech

// MARK: - Apple SpeechAnalyzer Dictation Engine (macOS 26+)

@available(macOS 26.0, *)
enum SpeechAnalyzerDictationEngine {
    static var isAvailable: Bool {
        SpeechTranscriber.isAvailable
    }

    /// Transcribes recorded 16 kHz mono PCM samples using Apple's new macOS 26+ `SpeechAnalyzer` / `SpeechTranscriber`.
    /// Checks all enabled system locales that are installed on-device and returns the winning transcript and locale.
    static func transcribe(samples16k: [Float], localeIdentifiers: [String]) async -> (transcript: String, localeID: String)? {
        guard isAvailable else { return nil }
        guard samples16k.count >= 4_000 else { return nil } // >= 0.25s

        let installed = await SpeechTranscriber.installedLocales
        var targetLocales: [Locale] = []

        for id in localeIdentifiers {
            let requested = Locale(identifier: id)
            if let match = await SpeechTranscriber.supportedLocale(equivalentTo: requested) {
                let isInstalled = installed.contains { $0.identifier == match.identifier || $0.language.languageCode == match.language.languageCode }
                if isInstalled && !targetLocales.contains(where: { $0.language.languageCode == match.language.languageCode }) {
                    targetLocales.append(match)
                }
            }
        }

        // If none of the requested locales matched installedLocales list, fall back to the first supported one.
        if targetLocales.isEmpty, let firstID = localeIdentifiers.first,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: firstID)) {
            targetLocales = [supported]
        }
        guard !targetLocales.isEmpty else { return nil }

        let candidates: [DictationRecognitionCandidate] = await withTaskGroup(
            of: DictationRecognitionCandidate?.self
        ) { group in
            for locale in targetLocales {
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    return await transcribeSingle(samples16k: samples16k, locale: locale)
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
            NSLog("[LangSwitcher] SpeechAnalyzer winner=%@ (len=%d)", best.localeID, best.transcript.count)
            return (best.transcript, best.localeID)
        }
        return nil
    }

    private static func transcribeSingle(samples16k: [Float], locale: Locale) async -> DictationRecognitionCandidate? {
        let transcriber = SpeechTranscriber(
            locale: locale,
            preset: .transcription
        )
        let analyzer = SpeechAnalyzer(modules: [transcriber])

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
                    compatibleWith: [transcriber],
                    considering: inputFormat16k
                ) ?? inputFormat16k

                let analysisBuffer = convertIfNeeded(sourceBuffer, to: targetFormat) ?? sourceBuffer
                try await analyzer.prepareToAnalyze(in: analysisBuffer.format)

                let resultsTask = Task<String, Error> {
                    var segments: [String] = []
                    for try await result in transcriber.results {
                        let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !piece.isEmpty {
                            segments.append(piece)
                        }
                    }
                    return segments.joined(separator: " ")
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

                let validity = await MainActor.run {
                    DictationCandidateSelector.evaluateWordValidity(
                        transcript: text,
                        localeID: locale.identifier
                    )
                }
                return DictationRecognitionCandidate(
                    localeID: locale.identifier,
                    transcript: text,
                    averageConfidence: 0.75,
                    validWordRatio: validity.ratio,
                    validWordCount: validity.validCount
                )
            } catch {
                NSLog("[LangSwitcher] SpeechAnalyzer[%@] failed: %@", locale.identifier, error.localizedDescription)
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
