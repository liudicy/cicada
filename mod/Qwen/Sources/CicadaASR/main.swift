import Foundation
import MLX
import MLXAudioSTT

struct Request: Decodable {
    let audio: Data
    let language: String?
}

struct Reply: Encodable {
    let text: String
    let language: String?
}

func respond(_ reply: Reply) throws {
    var data = try JSONEncoder().encode(reply)
    data.append(10)
    try FileHandle.standardOutput.write(contentsOf: data)
}

func serve() async throws {
    guard CommandLine.arguments.count == 2 else { exit(2) }
    let source = URL(fileURLWithPath: CommandLine.arguments[1])
    let fm = FileManager.default
    let stage = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: stage) }
    for name in ["model.safetensors", "config.json", "tokenizer_config.json", "merges.txt", "vocab.json"] {
        try fm.createSymbolicLink(at: stage.appendingPathComponent(name), withDestinationURL: source.appendingPathComponent(name))
    }
    let model = try await Qwen3ASRModel.fromModelDirectory(stage)
    try fm.removeItem(at: stage)
    try respond(Reply(text: "", language: nil))
    while let line = readLine() {
        let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
        guard !request.audio.isEmpty, request.audio.count <= 16000 * 4 * 30, request.audio.count % 4 == 0 else { exit(3) }
        let samples = request.audio.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let result = model.generate(audio: MLXArray(samples), maxTokens: 448, temperature: 0,
                                    language: request.language, chunkDuration: 30)
        try respond(Reply(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines), language: result.language))
    }
}

do { try await serve() } catch { exit(1) }
