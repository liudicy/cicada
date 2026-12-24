import Foundation
import CryptoKit

enum QwenMode: String {
    case automatic, apple, qwen, hybrid
    var usesQwen: Bool { self == .qwen || self == .hybrid }
}

enum QwenModel: String, CaseIterable, Sendable {
    case small = "0.6B", large = "1.7B"

    static var helper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/CicadaASR")
    }
    static var available: Bool {
        !Recognition.cloudOnly && FileManager.default.isExecutableFile(atPath: helper.path)
    }
    static var enabled: Bool {
        !Recognition.cloudOnly && (available || Bundle.main.object(forInfoDictionaryKey: "CicadaQwen") as? Bool == true)
    }
    static var mode: QwenMode {
        QwenMode(rawValue: UserDefaults.standard.string(forKey: "qwenMode") ?? "") ?? .automatic
    }
    static var selected: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "qwenSize") ?? "") ?? .large
    }
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Cicada").appendingPathComponent("Qwen")
    }
    var name: String { "Qwen3-ASR-\(rawValue)-4bit" }
    var directory: URL { Self.root.appendingPathComponent(name) }
    var bytes: Int64 { self == .small ? 712705305 : 1607549978 }
    var files: [(String, String)] {
        [
            ("config.json", self == .small ? "923618cf5ca452fda0253a6be5c1a17f94a2e4851d3b98beb45848565587bd72" : "539c6c9d482349066e2e740241e39896f3bf4de0866c245f6539c85dbb19d93c"),
            ("vocab.json", "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
            ("merges.txt", "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
            ("tokenizer_config.json", "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"),
            ("model.safetensors", self == .small ? "70c7e67e588062adce4f10796e47ad42ead51c6671eda61a0987eae38ca95ddf" : "9848eaf7a5c1589c671b35035ac27b72e248dd0c604eacae547e7e403d29db45")
        ]
    }
    var installed: Bool { files.allSatisfy { FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0.0).path) } }

    func remote(_ file: String, domestic: Bool) -> URL {
        let revision = self == .small ? "313d850181767edf09f00a9c289becca70e58cd0" : "78a389c776a5483b2d0d4ea5494e11012e0d6159"
        let base = domestic ? "https://modelscope.cn/models/mlx-community/\(name)/resolve/master" :
            "https://huggingface.co/mlx-community/\(name)/resolve/\(revision)"
        return URL(string: base + "/" + file)!
    }

    func verify(_ directory: URL) throws {
        for (name, digest) in files {
            try Task.checkCancellation()
            let url = directory.appendingPathComponent(name)
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw QwenError.invalid }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            while let chunk = try file.read(upToCount: 1048576), !chunk.isEmpty {
                try Task.checkCancellation()
                hash.update(data: chunk)
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest else { throw QwenError.invalid }
        }
    }
}

enum QwenError: Error { case invalid, unavailable, overload }

struct QwenReply: Codable, Sendable {
    let text: String
    let language: String?
    static let languages = ["zh-CN": "Chinese", "en": "English", "ja": "Japanese", "ko": "Korean",
                            "de": "German", "fr": "French", "es": "Spanish", "pt": "Portuguese"]
    var code: String? { Self.languages.first { $0.value.lowercased() == language?.lowercased() }?.key }
}

final class QwenWorker: @unchecked Sendable {
    static let shared = QwenWorker()
    private let queue = DispatchQueue(label: "Cicada.Qwen")
    private var process: Process?
    private var active: QwenModel?
    private var idle: DispatchWorkItem?
    private var input: FileHandle?
    private var output: FileHandle?
    private let executable: URL
    private let location: @Sendable (QwenModel) -> URL

    init(executable: URL = QwenModel.helper, location: @escaping @Sendable (QwenModel) -> URL = { $0.directory }) {
        self.executable = executable
        self.location = location
    }

    private struct Request: Encodable {
        let audio: Data
        let language: String?
    }

    private func read() throws -> QwenReply {
        var line = Data()
        guard let output else { throw QwenError.unavailable }
        var bytes = [UInt8](repeating: 0, count: 4096)
        while line.count < 65536 {
            let n = Darwin.read(output.fileDescriptor, &bytes, 4096)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw QwenError.unavailable }
            line.append(contentsOf: bytes.prefix(n))
            if line.last == 10 { return try JSONDecoder().decode(QwenReply.self, from: line) }
        }
        throw QwenError.unavailable
    }

    private func close() {
        idle?.cancel()
        try? input?.close()
        try? output?.close()
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil
        output = nil
        active = nil
    }

    func unload() { queue.async { self.close() } }

    private func run(_ size: QwenModel, samples: [Float], code: String?) throws -> QwenReply {
        idle?.cancel()
        if active != size || process?.isRunning != true {
            close()
            let directory = location(size)
            try size.verify(directory)
            let child = Process(), incoming = Pipe(), outgoing = Pipe()
            child.executableURL = executable
            child.arguments = [directory.path]
            child.standardInput = incoming
            child.standardOutput = outgoing
            child.standardError = FileHandle.nullDevice
            try child.run()
            process = child
            input = incoming.fileHandleForWriting
            _ = fcntl(incoming.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            output = outgoing.fileHandleForReading
        }
        guard let child = process, let input else { throw QwenError.unavailable }
        let timeout = DispatchWorkItem { if child.isRunning { child.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        defer { timeout.cancel() }
        if active == nil { _ = try read(); active = size }
        let request = Request(audio: samples.withUnsafeBytes { Data($0) }, language: code.flatMap { QwenReply.languages[$0] })
        var data = try JSONEncoder().encode(request)
        data.append(10)
        try input.write(contentsOf: data)
        let reply = try read()
        let release = DispatchWorkItem { [weak self] in self?.close() }
        idle = release
        queue.asyncAfter(deadline: .now() + 90, execute: release)
        return reply
    }

    func recognize(_ size: QwenModel, samples: [Float], code: String?) async throws -> QwenReply {
        try Task.checkCancellation()
        guard !samples.isEmpty, samples.count <= 480000 else { throw QwenError.invalid }
        let result: QwenReply = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try self.run(size, samples: samples, code: code)) }
                catch { self.close(); continuation.resume(throwing: QwenError.unavailable) }
            }
        }
        try Task.checkCancellation()
        return result
    }
}
