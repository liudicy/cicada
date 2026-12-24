import AVFoundation

enum QwenFile {
    static func boundary(_ data: [Float]) -> Int {
        guard data.count >= 320000 else { return data.count }
        var best = 320000
        var energy = Float.infinity
        for i in stride(from: 320000 - 800, through: 240000, by: -800) {
            let score = data[i..<(i + 800)].reduce(Float(0)) { $0 + $1 * $1 }
            if score < energy {
                energy = score
                best = i + 400
            }
            if score < 0.0008 { break }
        }
        return best
    }

    static func transcribe(_ pcm: URL, size: QwenModel, code: String?, worker: QwenWorker = .shared,
                           progress: @MainActor (Double) -> Void) async throws -> [Recognition.Piece] {
        let file = try AVAudioFile(forReading: pcm)
        var offset: Int64 = 0
        var pieces: [Recognition.Piece] = []
        while offset < file.length {
            try Task.checkCancellation()
            let start = Double(offset) / 16000
            let count = AVAudioFrameCount(min(320000, file.length - offset))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { throw QwenError.invalid }
            file.framePosition = offset
            try file.read(into: buffer, frameCount: count)
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData else { throw QwenError.invalid }
            var data = Array(UnsafeBufferPointer(start: channel[0], count: Int(buffer.frameLength)))
            if file.framePosition < file.length { data.removeSubrange(boundary(data)...) }
            offset += Int64(data.count)
            let end = Double(offset) / 16000
            if data.contains(where: { abs($0) > 0.003 }) {
                let result = try await worker.recognize(size, samples: data, code: code)
                if result.text.contains(where: \.isLetter) {
                    pieces.append(.init(text: result.text, isFinal: true, start: start, end: end,
                                        confidence: nil, language: code ?? result.code))
                }
            }
            await progress(end)
        }
        guard !pieces.isEmpty else { throw QwenError.invalid }
        return pieces
    }
}
