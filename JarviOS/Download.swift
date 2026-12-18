import CryptoKit
import Foundation
import Observation

extension QwenFiles {
    static let folder = URL.applicationSupportDirectory.appending(path: "Qwen-" + revision, directoryHint: .isDirectory)
    static let total = assets.reduce(Int64(0)) { $0 + $1.size }
    static var installed: Bool {
        assets.allSatisfy { asset in
            let file = folder.appending(path: asset.name)
            return (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(asset.size)
        }
    }

    static func verify(_ url: URL, asset: Asset) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var length: Int64 = 0
        while let data = try handle.read(upToCount: 2 * 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            length += Int64(data.count)
            hash.update(data: data)
        }
        guard length == asset.size,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == asset.sha256 else {
            throw ChatError("Файл \(asset.name) повреждён. Повторите загрузку.")
        }
    }

    static func install(progress: @escaping @Sendable (Int64, Bool) -> Void) async throws {
        let fm = FileManager.default
        var staging = folder.deletingLastPathComponent().appending(path: "Qwen-partial", directoryHint: .isDirectory)
        if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try staging.setResourceValues(flags)
        let free = try staging.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = free.volumeAvailableCapacityForImportantUsage, available < total + 250_000_000 {
            throw ChatError("Для загрузки освободите не менее 3,4 ГБ.")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var done: Int64 = 0
        for asset in assets {
            try Task.checkCancellation()
            let url = URL(string: "https://huggingface.co/mlx-community/Qwen3.5-4B-4bit/resolve/\(revision)/\(asset.name)")!
            let base = done
            let meter = Task {
                while !Task.isCancelled {
                    let tasks = await session.allTasks
                    if let task = tasks.first {
                        progress(base + min(task.countOfBytesReceived, asset.size), false)
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
            let file: URL
            let response: URLResponse
            do {
                defer { meter.cancel() }
                (file, response) = try await session.download(from: url)
            }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw ChatError("Не удалось получить \(asset.name) с Hugging Face.")
            }
            let destination = staging.appending(path: asset.name)
            try fm.moveItem(at: file, to: destination)
            done += asset.size
            progress(done, true)
            try verify(destination, asset: asset)
        }
        try Task.checkCancellation()
        if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        try fm.moveItem(at: staging, to: folder)
    }
}

@MainActor @Observable
final class ModelDownload {
    var installed = QwenFiles.installed
    private(set) var bytes: Int64 = 0
    private(set) var checking = false
    private(set) var error: String?
    private(set) var running = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runID = UUID()

    func start() {
        guard !running, !installed else { return }
        bytes = 0
        checking = false
        error = nil
        running = true
        let id = UUID()
        runID = id
        task = Task {
            defer {
                running = false
                installed = QwenFiles.installed
                task = nil
            }
            do {
                try await QwenFiles.install { [weak self] amount, verifying in
                    Task { @MainActor [weak self] in
                        guard let self, self.runID == id, self.running, self.bytes <= amount else { return }
                        self.bytes = amount
                        self.checking = verifying
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() { task?.cancel() }
}
