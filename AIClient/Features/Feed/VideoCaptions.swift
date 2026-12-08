import AVFoundation
import Speech
import SwiftUI
import Translation

extension Array where Element == VideoSubtitleCue {
    func caption(at timestamp: Int64) -> VideoSubtitleCue? {
        var lower = 0
        var upper = count
        while lower < upper {
            let middle = (lower + upper) / 2
            if self[middle].startMS <= timestamp { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0 else { return nil }
        let cue = self[lower - 1]
        return timestamp < cue.endMS ? cue : nil
    }
}

struct VideoCaptionOverlay: View {
    let text: String
    let fullscreen: Bool

    var body: some View {
        Text(text)
            .font(.system(size: fullscreen ? 21 : 14, weight: .semibold))
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(.white)
            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 5))
            .padding(.horizontal, fullscreen ? 36 : 12)
            .allowsHitTesting(false)
    }
}

@available(iOS 26.0, *)
enum EnglishVideoCaptionTranslation {
    static let source = Locale.Language(identifier: "en")
    static let target = Locale.Language(identifier: "zh-Hans")

    @MainActor
    static func translate(_ cues: [VideoSubtitleCue]) async throws -> [Int64: String] {
        let session = TranslationSession(installedSource: source, target: target)
        let requests = cues.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.id)) }
        var translations: [Int64: String] = [:]
        for try await response in session.translate(batch: requests) {
            try Task.checkCancellation()
            guard let id = response.clientIdentifier.flatMap(Int64.init),
                  let text = LocalTranslatedText.validTranslation(response.targetText, original: response.sourceText)
            else { continue }
            translations[id] = text
        }
        return translations
    }
}

@available(iOS 26.0, *)
struct VideoCaptionLanguageButton: View {
    let onInstalled: () -> Void
    @State private var configuration: TranslationSession.Configuration?
    @State private var failed = false

    var body: some View {
        Button {
            failed = false
            configuration = .init(source: EnglishVideoCaptionTranslation.source, target: EnglishVideoCaptionTranslation.target)
        } label: {
            Text(configuration != nil ? "正在准备语言包…" : (failed ? "重试下载英中语言包" : "下载英中语言包"))
        }
        .disabled(configuration != nil)
        .translationTask(configuration) { session in
            do {
                try await session.prepareTranslation()
                try Task.checkCancellation()
                configuration = nil
                onInstalled()
            } catch {
                guard !Task.isCancelled else { return }
                configuration = nil
                failed = true
            }
        }
    }
}

@MainActor
@Observable
final class XVideoCaptions {
    enum Phase {
        case transcribing, translating, needsLanguagePack, ready, unavailable, failed
    }

    private(set) var phase: Phase?
    private(set) var cues: [VideoSubtitleCue] = []
    private var sourceURL: URL?
    private var transcript: [VideoSubtitleCue] = []

    static func supports(_ url: URL) -> Bool {
        guard #available(iOS 26.0, *), SpeechTranscriber.isAvailable else { return false }
        return (MediaURL.proxiedVideoSource(for: url) ?? url).pathExtension.lowercased() == "mp4"
    }

    @available(iOS 26.0, *)
    func load(_ url: URL) async {
        if sourceURL != url {
            sourceURL = url
            transcript = []
            cues = []
            phase = nil
        }
        guard phase != .ready else { return }
        do {
            if transcript.isEmpty {
                phase = .transcribing
                let extracted = try await VideoSpeechTranscription.transcribe(url)
                try Task.checkCancellation()
                guard !extracted.isEmpty else {
                    phase = .unavailable
                    return
                }
                transcript = extracted
            }
            phase = .translating
            let translations = try await EnglishVideoCaptionTranslation.translate(transcript)
            try Task.checkCancellation()
            cues = transcript.compactMap { cue in
                translations[cue.id].map { VideoSubtitleCue(startMS: cue.startMS, endMS: cue.endMS, text: $0) }
            }
            phase = cues.isEmpty ? .unavailable : .ready
        } catch TranslationError.notInstalled {
            if !Task.isCancelled { phase = .needsLanguagePack }
        } catch VideoSpeechTranscription.Failure.noEnglishSpeech {
            if !Task.isCancelled { phase = .unavailable }
        } catch {
            if !Task.isCancelled { phase = .failed }
        }
    }
}

@available(iOS 26.0, *)
private enum VideoSpeechTranscription {
    enum Failure: Error {
        case download, noEnglishSpeech, audioExport
    }

    static func transcribe(_ url: URL) async throws -> [VideoSubtitleCue] {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw Failure.noEnglishSpeech
        }
        let transcriber = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange]
        )
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await install.downloadAndInstall()
        }
        try Task.checkCancellation()

        let (download, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: download) }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw Failure.download }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let videoURL = directory.appending(path: "video.mp4")
        let audioURL = directory.appending(path: "audio.m4a")
        try FileManager.default.moveItem(at: download, to: videoURL)
        let asset = AVURLAsset(url: videoURL)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure.noEnglishSpeech }
        if let tag = try await track.load(.extendedLanguageTag),
           let language = Locale(identifier: tag).language.languageCode,
           language.identifier != "und", language.identifier != "en" {
            throw Failure.noEnglishSpeech
        }
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw Failure.audioExport
        }
        try await exporter.export(to: audioURL, as: .m4a)
        try Task.checkCancellation()

        let file = try AVAudioFile(forReading: audioURL)
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .utility, modelRetention: .whileInUse))
        return try await withTaskCancellationHandler {
            async let cues = collect(from: transcriber)
            do {
                if let lastSample = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: lastSample)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                return try await cues.sorted { $0.startMS < $1.startMS }
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func collect(from transcriber: SpeechTranscriber) async throws -> [VideoSubtitleCue] {
        var cues: [VideoSubtitleCue] = []
        for try await result in transcriber.results where result.isFinal {
            var text = ""
            var range: CMTimeRange?
            for run in result.text.runs {
                let fragment = String(result.text[run.range].characters)
                guard let timing = run.audioTimeRange else {
                    text += fragment
                    continue
                }
                if let previous = range,
                   text.count + fragment.count > 100 || (timing.start - previous.end).seconds > 0.5 {
                    appendCue(text, range: previous, to: &cues)
                    text = ""
                    range = nil
                }
                text += fragment
                range = range.map { CMTimeRangeGetUnion($0, otherRange: timing) } ?? timing
            }
            appendCue(text, range: range ?? result.range, to: &cues)
        }
        return cues
    }

    private static func appendCue(_ text: String, range: CMTimeRange, to cues: inout [VideoSubtitleCue]) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = range.start.seconds
        let end = range.end.seconds
        guard !text.isEmpty, start.isFinite, end.isFinite, start >= 0, end > start else { return }
        let startMS = Int64(start * 1_000)
        let endMS = Int64(end * 1_000)
        guard endMS > startMS else { return }
        cues.append(.init(startMS: startMS, endMS: endMS, text: text))
    }
}
