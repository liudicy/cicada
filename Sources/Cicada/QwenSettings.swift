import SwiftUI

@MainActor
final class QwenInstaller: ObservableObject {
    static let shared = QwenInstaller()
    @Published var busy: QwenModel?
    @Published var progress = 0.0
    @Published var speed: Int64 = 0
    @Published var paused = false
    @Published var transferring = false
    @Published var failure: String?
    private var task: Task<Void, Never>?
    private var transfer: URLSessionDownloadTask?
    private var poll: Task<Void, Never>?

    func pause() {
        guard let transfer else { return }
        if paused { transfer.resume() } else { transfer.suspend() }
        paused.toggle()
    }

    func cancel() {
        task?.cancel()
        transfer?.cancel()
    }

    private func download(_ url: URL, to file: URL, completed: Int64, total: Int64) async throws {
        var resume: Data?
        for attempt in 0...2 {
            try Task.checkCancellation()
            do {
                try await fetch(url, to: file, completed: completed, total: total, resume: resume)
                return
            } catch let error as URLError where attempt < 2 && error.code != .cancelled {
                resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                try await Task.sleep(for: .seconds(1 + attempt))
            }
        }
    }

    private func fetch(_ url: URL, to file: URL, completed: Int64, total: Int64, resume: Data?) async throws {
        defer { poll?.cancel(); transfer = nil; paused = false; transferring = false }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let done: @Sendable (URL?, URLResponse?, Error?) -> Void = { tmp, response, error in
                do {
                    if let error { throw error }
                    guard let tmp, let status = (response as? HTTPURLResponse)?.statusCode, status == 200 || (resume != nil && status == 206) else { throw QwenError.invalid }
                    try FileManager.default.moveItem(at: tmp, to: file)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
            let download = resume.map { URLSession.shared.downloadTask(withResumeData: $0, completionHandler: done) }
                ?? URLSession.shared.downloadTask(with: url, completionHandler: done)
            transfer = download
            transferring = true
            poll = Task {
                var previous: Int64 = 0
                while !Task.isCancelled {
                    let count = download.countOfBytesReceived
                    progress = Double(completed + count) / Double(total)
                    speed = max(0, count - previous)
                    previous = count
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            download.resume()
        }
    }

    func install(_ model: QwenModel, domestic: Bool, from source: URL? = nil) {
        guard busy == nil else { return }
        busy = model
        progress = 0
        speed = 0
        failure = nil
        task = Task {
            let fm = FileManager.default
            let stage = QwenModel.root.appendingPathComponent(UUID().uuidString)
            defer {
                try? fm.removeItem(at: stage)
                busy = nil
                task = nil
            }
            do {
                try fm.createDirectory(at: stage, withIntermediateDirectories: true)
                let space = try stage.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                if let free = space.volumeAvailableCapacityForImportantUsage, free < model.bytes {
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                var completed: Int64 = 0
                for (name, _) in model.files {
                    try Task.checkCancellation()
                    let target = stage.appendingPathComponent(name)
                    if let source {
                        let original = source.appendingPathComponent(name)
                        try await Task.detached {
                            guard try original.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw QwenError.invalid }
                            try FileManager.default.copyItem(at: original, to: target)
                        }.value
                    } else {
                        try await download(model.remote(name, domestic: domestic), to: target, completed: completed, total: model.bytes)
                    }
                    completed += Int64(try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                    progress = Double(completed) / Double(model.bytes)
                }
                try await Task.detached { try model.verify(stage) }.value
                try Task.checkCancellation()
                try fm.moveItem(at: stage, to: model.directory)
                if !QwenModel.selected.installed || !QwenModel.mode.usesQwen {
                    UserDefaults.standard.set(model.rawValue, forKey: "qwenSize")
                }
            } catch {
                if !Task.isCancelled { failure = error is QwenError ? L("模型校验失败，请检查来源") : error.localizedDescription }
            }
        }
    }

    func remove(_ model: QwenModel) {
        do {
            QwenWorker.shared.unload()
            try FileManager.default.removeItem(at: model.directory)
            if model == QwenModel.selected && QwenModel.mode.usesQwen { UserDefaults.standard.set("apple", forKey: "qwenMode") }
            objectWillChange.send()
        } catch { failure = error.localizedDescription }
    }
}

struct QwenSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var importer: FileImporter
    @ObservedObject private var installer = QwenInstaller.shared
    @AppStorage("qwenMode") var mode = QwenMode.automatic.rawValue
    @AppStorage("qwenSize") var size = QwenModel.large.rawValue
    @AppStorage("qwenDomestic") var domestic = true
    @State private var removing: QwenModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard {
                SettingsRow(title: L("会议识别模式"), detail: model.running ? L("下一场会议起生效") : nil, divider: false) {
                    Picker("", selection: $mode) {
                        Text("默认").tag("automatic")
                        Text(verbatim: "Apple").tag("apple")
                        Text(verbatim: "Qwen").tag("qwen").disabled(!QwenModel.selected.installed)
                        Text(verbatim: "Apple + Qwen").tag("hybrid").disabled(!QwenModel.selected.installed)
                    }.labelsHidden().frame(width: 170)
                }
            }
            Text("混合模式用 Apple 显示字幕，Qwen 校准记录。").font(.caption).foregroundStyle(Palette.secondary)
            SettingsCard {
                SettingsRow(title: L("下载来源")) {
                    Picker("", selection: $domestic) {
                        Text("魔搭社区").tag(true)
                        Text(verbatim: "Hugging Face").tag(false)
                    }.labelsHidden().frame(width: 170)
                }
                ForEach(QwenModel.allCases, id: \.self) { item in
                    SettingsRow(title: "Qwen3-ASR " + item.rawValue, detail: ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file), divider: item == .small) {
                        if item.installed {
                            Button { size = item.rawValue } label: {
                                Text(size == item.rawValue ? L("已选择") : L("选择"))
                            }.disabled(size == item.rawValue)
                            Button { removing = item } label: { LineIcon(.trash2) }.help(L("删除模型")).accessibilityLabel(L("删除模型"))
                                .disabled(model.running || importer.current != nil || model.proofreading != nil)
                        } else {
                            Button("导入模型") {
                                let panel = NSOpenPanel()
                                panel.canChooseDirectories = true
                                panel.canChooseFiles = false
                                panel.allowsMultipleSelection = false
                                if panel.runModal() == .OK, let url = panel.url {
                                    installer.install(item, domestic: domestic, from: url)
                                }
                            }
                            Button("下载") { installer.install(item, domestic: domestic) }
                        }
                    }
                }
            }
            .disabled(installer.busy != nil)
            if let item = installer.busy {
                ProgressView(value: min(1, installer.progress))
                HStack {
                    let remaining = Int64(max(0, 1 - installer.progress) * Double(item.bytes))
                    Text(verbatim: installer.progress.formatted(.percent) + " · " +
                         ByteCountFormatter.string(fromByteCount: remaining, countStyle: .file) + " ↓ " +
                         ByteCountFormatter.string(fromByteCount: installer.speed, countStyle: .file) + "/s")
                        .font(.caption.monospacedDigit())
                    Spacer()
                    if installer.transferring {
                        Button(installer.paused ? L("继续") : L("暂停")) { installer.pause() }
                    }
                    Button("取消") { installer.cancel() }
                }
            }
            if let error = installer.failure { Text(error).foregroundStyle(Palette.error) }
        }
        .alert(L("删除模型"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("删除", role: .destructive) { if let removing { installer.remove(removing) } }
            Button("取消", role: .cancel) {}
        }
    }
}
