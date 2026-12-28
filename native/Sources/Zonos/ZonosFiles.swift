import CryptoKit
import Foundation

/// The files of the model: where they come from, and how they get ready for the GPU.
public enum ZonosFiles {
    static let model = "model.bin", codec = "codec.bin", tokenizer = "tokenizer.json"

    struct Source {
        let path: String, target: String, size: Int, hash: String
        /// Tables that take 16 bits per number after packing, and matrices that take 8.
        var halves: @Sendable (String) -> Bool = { _ in false }, bytes: @Sendable (String) -> Bool = { _ in false }
    }
    /// A fixed version, so that nobody can change what Spokn loads.
    private static let origin = URL(string: "https://huggingface.co/mlx-community/ZONOS3-Mini/resolve/c3b1320037be83fdbe57586bd6678573de1789f4/")!
    static let sources = [
        Source(path: "tokenizer.json", target: tokenizer, size: 559_287, hash: "90322f910600027dee7fe63d400d1d9dc1035c167d560aadf0871e3661d08bf3"),
        Source(path: "model.safetensors", target: model, size: 909_979_244, hash: "43c056e279153165c91ba691f030d2034bcbb23a760039e6f121fe409245ec66",
               halves: { $0.contains("_embd__") && !$0.contains("cond") }, bytes: { $0.contains("matrices.output__") }),
        Source(path: "codec/model.safetensors", target: codec, size: 452_335_255, hash: "1848f4160413d75f7e01bf2919bf23671f97fc0d2fb397c575a0a1ce18a2e9b6", halves: { $0.hasSuffix("table") })
    ]
    /// Megabytes to download.
    public static let downloadSize = sources.reduce(0) { $0 + $1.size } / 1_000_000

    public enum Failure: LocalizedError {
        case space(Int), damaged, refused(Int)
        public var errorDescription: String? {
            switch self {
            case .space(let bytes): "This voice needs \(bytes.formatted(.byteCount(style: .file))) of free space while it is being installed."
            case .damaged: "The download is damaged. Please try again."
            case .refused(let status): "The server answered with error \(status). Please try again later."
            }
        }
    }

    /// Every file gets its final name only when it is complete.
    public static func areInstalled(in folder: URL) -> Bool {
        sources.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.target).path) }
    }

    /// Downloads what is missing, checks it and packs it. What a canceled download has loaded is kept for the next one.
    public static func install(in folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let files = FileManager.default, missing = sources.filter { !files.fileExists(atPath: folder.appendingPathComponent($0.target).path) }
        guard !missing.isEmpty else { return }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        // Models can be downloaded again at any time, so a backup would only waste space.
        var place = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)

        // The download and its packed copy exist side by side for a moment.
        let total = missing.reduce(0) { $0 + $1.size }, need = total + missing.map(\.size).max()! + 200_000_000
        if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free > 0, free < need { throw Failure.space(need) }

        var done = 0
        for source in missing {
            let before = done
            let raw = folder.appendingPathComponent(source.target + ".download")
            if !files.fileExists(atPath: raw.path) {
                try await Download(origin.appendingPathComponent(source.path), to: raw) { progress(Double(before + min($0, source.size)) / Double(total)) }.run()
            }
            do {
                try Task.checkCancellation()
                try await prepare(source, from: raw, in: folder)
            } catch {
                if !(error is CancellationError) { try? files.removeItem(at: raw) }
                throw error
            }
            try? files.removeItem(at: raw)
            done += source.size
            progress(Double(done) / Double(total))
        }
    }

    @concurrent private static func prepare(_ source: Source, from raw: URL, in folder: URL) async throws {
        let data = try Data(contentsOf: raw, options: .alwaysMapped)
        guard data.count == source.size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == source.hash else { throw Failure.damaged }
        let part = folder.appendingPathComponent(source.target + ".part"), files = FileManager.default
        defer { try? files.removeItem(at: part) }
        try? files.removeItem(at: part)
        if source.target == tokenizer { try files.copyItem(at: raw, to: part) }
        else { try Packing.pack(raw, to: part, halves: source.halves, bytes: source.bytes) }
        try files.moveItem(at: part, to: folder.appendingPathComponent(source.target))
    }
}

/// One big file. It goes on where it stopped when the connection breaks or somebody cancels.
private final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let source: URL, target: URL, progress: @Sendable (Int) -> Void
    private var rest: URL { target.appendingPathExtension("rest") }
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?, task: URLSessionDownloadTask?, isCanceled = false, failure: Error?

    init(_ source: URL, to target: URL, progress: @escaping @Sendable (Int) -> Void) { self.source = source; self.target = target; self.progress = progress }

    func run() async throws {
        let settings = URLSessionConfiguration.ephemeral
        settings.waitsForConnectivity = false
        settings.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: settings, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let known = try? Data(contentsOf: rest)
                try? FileManager.default.removeItem(at: rest)
                let task = known.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: source)
                let canceled = lock.withLock { self.continuation = continuation; self.task = task; return isCanceled }
                if canceled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            lock.withLock { isCanceled = true; return task }?.cancel { @Sendable [rest] in try? $0?.write(to: rest) }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) { progress(Int(totalBytesWritten)) }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            guard status == 200 || status == 206 else { throw ZonosFiles.Failure.refused(status) }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: location, to: target)
        } catch { lock.withLock { failure = error } }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let known = (error as? URLError)?.downloadTaskResumeData { try? known.write(to: rest) }
        let (continuation, canceled, other) = lock.withLock { defer { self.continuation = nil }; return (self.continuation, isCanceled, failure) }
        if canceled { continuation?.resume(throwing: CancellationError()) }
        else if let failure = other ?? error { continuation?.resume(throwing: failure) }
        else { continuation?.resume() }
    }
}
