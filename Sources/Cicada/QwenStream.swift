import AVFoundation

struct QwenSlice: Sendable {
    let samples: [Float]
    let offset: Int
    let final: Bool
    var start: Double { Double(offset) / 16000 }
    var end: Double { Double(offset + samples.count) / 16000 }
}

struct QwenWindow {
    var samples: [Float] = []
    var offset = 0
    var quiet = 0
    var nextDraft = 24000
    let drafts: Bool

    mutating func push(_ frames: [Float]) -> QwenSlice? {
        guard !frames.isEmpty else { return nil }
        let voiced = frames.reduce(Float(0)) { $0 + $1 * $1 } > Float(frames.count) * 0.000004
        quiet = voiced ? 0 : quiet + frames.count
        samples.append(contentsOf: frames)
        if quiet >= 7200 || samples.count >= (drafts ? 128000 : 192000) { return cut() }
        if drafts, samples.count >= nextDraft {
            nextDraft = samples.count + 24000
            return QwenSlice(samples: samples, offset: offset, final: false)
        }
        return nil
    }

    mutating func cut(at frame: Int? = nil) -> QwenSlice? {
        let count = min(samples.count, max(0, (frame ?? (offset + samples.count)) - offset))
        guard count > 0 else { return nil }
        defer {
            offset += count
            samples.removeFirst(count)
            quiet = min(quiet, samples.count)
            nextDraft = 24000
        }
        let part = Array(samples.prefix(count))
        guard count >= 3200, part.contains(where: { abs($0) > 0.003 }) else { return nil }
        return QwenSlice(samples: part, offset: offset, final: true)
    }
}

final class QwenStream: RecognitionStream, RecordHearing, @unchecked Sendable {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    private let converter = PCMConverter()
    private let lock = NSLock()
    private var window: QwenWindow
    private let feed = AsyncThrowingStream<QwenSlice, Error>.makeStream(bufferingPolicy: .bufferingOldest(12))
    private let live = AsyncThrowingStream<Recognition.Piece, Error>.makeStream()
    private let record = AsyncThrowingStream<(runs: [Recognition.Run], through: Double), Error>.makeStream()
    var results: AsyncThrowingStream<Recognition.Piece, Error> { live.stream }
    var sentences: AsyncThrowingStream<(runs: [Recognition.Run], through: Double), Error> { record.stream }
    private var reader: Task<Void, Never>?

    init(size: QwenModel, code: String?, drafts: Bool, worker: QwenWorker = .shared) {
        window = QwenWindow(drafts: drafts)
        reader = Task.detached { [feed, live, record] in
            defer { feed.continuation.finish(); live.continuation.finish(); record.continuation.finish() }
            do {
                for try await slice in feed.stream {
                    let reply = try await worker.recognize(size, samples: slice.samples, code: code)
                    if drafts {
                        live.continuation.yield(.init(text: reply.text, isFinal: slice.final, start: slice.start,
                                                     end: slice.end, confidence: nil, language: code ?? reply.code))
                    } else {
                        let run = Recognition.Run(text: reply.text, start: slice.start, end: slice.end)
                        record.continuation.yield(([run], slice.end))
                    }
                }
            } catch {
                live.continuation.finish(throwing: error)
                record.continuation.finish(throwing: error)
            }
        }
    }

    private func submit(_ slice: QwenSlice?) {
        guard let slice else { return }
        if case .dropped = feed.continuation.yield(slice), slice.final {
            feed.continuation.finish(throwing: QwenError.overload)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard let pcm = converter.convert(buffer, to: format), let data = pcm.floatChannelData else { return }
            let frames = Array(UnsafeBufferPointer(start: data[0], count: Int(pcm.frameLength)))
            submit(window.push(frames))
        }
    }

    func finalize(through seconds: Double) async throws {
        lock.withLock { submit(window.cut(at: Int(seconds * 16000))) }
    }

    func finish() async {
        lock.withLock { submit(window.cut()); feed.continuation.finish() }
        await reader?.value
    }

    func cancel() async {
        reader?.cancel()
        feed.continuation.finish()
    }
}
