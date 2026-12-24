import AVFoundation
import Testing
@testable import Cicada

@MainActor
private final class LocalImportSettings: ImportSettings {
    let speakerVoices = false
    let importLanguage = "zh-CN"
    let translateEnabled = false
    func resolvedTarget(source: String?) -> String { "zh-CN" }
}

@Suite struct QwenTests {
    @Test func silenceAndPause() {
        var window = QwenWindow(drafts: true)
        #expect(window.push(Array(repeating: 0, count: 16000)) == nil)
        let draft = window.push(Array(repeating: 0.1, count: 24000))
        #expect(draft?.final == false)
        let final = window.push(Array(repeating: 0, count: 8000))
        #expect(final?.start == 1)
        #expect(final?.end == 3)
        #expect(final?.final == true)
        #expect(window.cut() == nil)
    }

    @Test func recordClock() {
        var window = QwenWindow(drafts: false)
        #expect(window.push(Array(repeating: 0.1, count: 48000)) == nil)
        #expect(window.cut(at: 16000)?.end == 1)
        #expect(window.cut(at: 16000) == nil)
        #expect(window.cut()?.start == 1)
        #expect(window.samples.isEmpty)
    }

    @Test func splitNearQuiet() {
        var samples = Array(repeating: Float(0.1), count: 320000)
        samples.replaceSubrange(280000..<280800, with: Array(repeating: 0, count: 800))
        #expect(QwenFile.boundary(samples) == 280400)
        #expect(QwenFile.boundary([0, 1]) == 2)
    }

    @Test func modelSources() {
        for size in QwenModel.allCases {
            #expect(size.files.count == 5)
            for (name, digest) in size.files {
                #expect(digest.count == 64)
                #expect(size.remote(name, domestic: true).host == "modelscope.cn")
                #expect(size.remote(name, domestic: false).host == "huggingface.co")
            }
        }
        #expect(QwenReply(text: "", language: "Chinese").code == "zh-CN")
        #expect(QwenReply(text: "", language: "unknown").code == nil)
    }

    @Test func rejectInvalidModel() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
        #expect(throws: QwenError.invalid) { try QwenModel.small.verify(dir) }
    }

    @MainActor
    @Test func failedAndCancelledRetryKeepOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(root: root)
        let file = root.appendingPathComponent("invalid.wav")
        try Data("invalid".utf8).write(to: file)
        let id = store.beginImport(file: file, recordedAt: Date(), duration: 10).id
        let original = TranscriptLine(id: "f1", t: 1, speaker: "them", src: "original", srcLang: "en", dstLang: "en")
        store.append(original, to: id)
        store.finishImport(id)
        let importer = FileImporter(store: store, settings: LocalImportSettings(), translator: TranslationService(ling: LingClient()), profiles: nil)
        for cancel in [true, false] {
            importer.retry(id, engine: .qwen(.large))
            if cancel { importer.cancel(id) }
            while importer.current != nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(store.session(id)?.lines == [original])
            #expect(store.session(id)?.importing != true)
            #expect(importer.qwenFailed == !cancel)
        }
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CICADA_QWEN_FIXTURE"] != nil))
    func offlineSmoke() async throws {
        let env = ProcessInfo.processInfo.environment
        let base = URL(fileURLWithPath: try #require(env["CICADA_QWEN_MODELS"]))
        let executable = URL(fileURLWithPath: try #require(env["CICADA_QWEN_HELPER"]))
        let source = URL(fileURLWithPath: try #require(env["CICADA_QWEN_FIXTURE"]))
        let worker = QwenWorker(executable: executable) { base.appendingPathComponent($0.name) }
        defer { worker.unload() }
        let pcm = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: pcm) }
        _ = try await FileImporter.extractAudio(source, to: pcm)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repeated = root.appendingPathComponent("repeated.caf")
        let store = SessionStore(root: root)
        do {
            let file = try AVAudioFile(forReading: pcm)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let output = try AVAudioFile(forWriting: repeated, settings: file.processingFormat.settings)
            for _ in 0..<9 { try output.write(from: buffer) }
        }
        let importer = FileImporter(store: store, settings: LocalImportSettings(), translator: TranslationService(ling: LingClient()), profiles: nil)
        importer.qwenWorker = worker
        let id = store.beginImport(file: source, recordedAt: Date(), duration: 8).id
        for size in QwenModel.allCases {
            importer.retry(id, engine: .qwen(size))
            while importer.current != nil { try await Task.sleep(for: .milliseconds(40)) }
            #expect(!importer.qwenFailed)
            #expect(store.session(id)?.lines.map(\.src).joined().contains("云南蒙自") == true)
            let pieces = try await QwenFile.transcribe(pcm, size: size, code: "zh-CN", worker: worker) { _ in }
            #expect(pieces.map(\.text).joined().contains("云南蒙自"))
            let long = try await QwenFile.transcribe(repeated, size: size, code: "zh-CN", worker: worker) { _ in }
            #expect(long.count >= 4)
            #expect(long.first?.start == 0)
            #expect((long.last?.end ?? 0) > 70)
            for (a, b) in zip(long, long.dropFirst()) {
                #expect(a.end == b.start)
                #expect(a.end - a.start <= 20.001)
            }
            for drafts in [true, false] {
                let stream = QwenStream(size: size, code: nil, drafts: drafts, worker: worker)
                let file = try AVAudioFile(forReading: pcm)
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1600))
                while file.framePosition < file.length {
                    try file.read(into: buffer, frameCount: 1600)
                    stream.append(buffer)
                }
                await stream.finish()
                var text = ""
                if drafts {
                    for try await piece in stream.results where piece.isFinal { text += piece.text }
                } else {
                    for try await sentence in stream.sentences { text += sentence.runs.map(\.text).joined() }
                }
                #expect(text.contains("云南蒙自"))
                #expect(text.contains("红河"))
            }
        }
    }
}
