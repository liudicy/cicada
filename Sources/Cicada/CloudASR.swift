import AVFoundation
import Foundation

@MainActor
final class CloudASRClient: ObservableObject {
    static let defaultBase = "https://api.xiaomimimo.com/v1"
    static let defaultModel = "mimo-v2.5-asr"

    enum Failure: Error, Equatable {
        case noKey, invalidKey, http(Int), network, parse, busy
    }

    var base: () -> String = { defaultBase }
    var model: () -> String = { defaultModel }

    var key: String? { AIKey.read("asr") }
    var hasKey: Bool { key != nil }

    private var running = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if !running { running = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        } else {
            running = false
        }
    }

    func setKey(_ raw: String) {
        let k = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        AIKey.save(k, "asr")
    }

    func removeKey() { AIKey.remove("asr") }

    func transcribe(samples: [Float], language: String) async throws -> String {
        try await transcribe(wav: Self.wav(samples), language: language)
    }

    func transcribe(wav: Data, language: String) async throws -> String {
        guard let key else { throw Failure.noKey }
        await acquire()
        defer { release() }
        let body: [String: Any] = [
            "model": model(),
            "messages": [[
                "role": "user",
                "content": [["type": "input_audio",
                             "input_audio": ["data": "data:audio/wav;base64," + wav.base64EncodedString()]]],
            ]],
            "asr_options": ["language": Self.asrLanguage(language)],
        ]
        guard let baseURL = URL(string: base().hasSuffix("/") ? base() : base() + "/") else { throw Failure.network }
        var req = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue(key, forHTTPHeaderField: "api-key")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data
        let response: URLResponse
        let started = Date()
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            debugLog("asr: network error \(error.localizedDescription)")
            throw Failure.network
        }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: break
        case 401, 403: throw Failure.invalidKey
        case let code: debugLog("asr: HTTP \(code)"); throw Failure.http(code)
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = (root["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] else {
            contentLog("asr: unexpected body: \(String(decoding: data, as: UTF8.self).prefix(300))")
            throw Failure.parse
        }
        let text: String
        if let s = message["content"] as? String {
            text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let parts = message["content"] as? [[String: Any]] {
            text = parts.compactMap { $0["text"] as? String }.joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            contentLog("asr: unexpected body: \(String(decoding: data, as: UTF8.self).prefix(300))")
            throw Failure.parse
        }
        guard !text.isEmpty else { throw Failure.parse }
        debugLog("asr: ok \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(max(0, wav.count - 44) / 32) ms of audio")
        return text
    }

    static func asrLanguage(_ locale: String) -> String {
        if locale.hasPrefix("zh") { return "zh" }
        if locale.hasPrefix("en") { return "en" }
        return "auto"
    }

    static func stripInventedEnumeration(_ text: String, original: String) -> String {
        let pattern = #"^\s*\d{1,2}\s*[.、)）]\s*(?=\p{L})"#
        guard original.range(of: pattern, options: .regularExpression) == nil,
              let r = text.range(of: pattern, options: .regularExpression) else { return text }
        let stripped = text[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return stripped.isEmpty ? text : stripped
    }

    static func samples(from url: URL, start: Double, end: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let rate = file.fileFormat.sampleRate
        let first = max(0, AVAudioFramePosition(start * rate))
        guard first < file.length else { return [] }
        let count = AVAudioFrameCount(min(AVAudioFramePosition(end * rate), file.length) - first)
        guard count > 0 else { return [] }
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return [] }
        file.framePosition = first
        try file.read(into: buf, frameCount: count)
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        guard let out = PCMConverter().convert(buf, to: mono), let d = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: d[0], count: Int(out.frameLength)))
    }

    static func wav(_ samples: [Float]) -> Data {
        var pcm = Data()
        pcm.reserveCapacity(samples.count * 2)
        for s in samples {
            var v = Int16(max(-1, min(1, s)) * 32767)
            pcm.append(Data(bytes: &v, count: 2))
        }
        var data = Data()
        let byteRate = UInt32(16000 * 2)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: "RIFF".utf8); u32(UInt32(36 + pcm.count)); data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8); u32(16); u16(1); u16(1); u32(16000); u32(byteRate); u16(2); u16(16)
        data.append(contentsOf: "data".utf8); u32(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
