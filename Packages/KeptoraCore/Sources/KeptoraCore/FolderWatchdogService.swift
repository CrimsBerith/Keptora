import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Low-overhead on-device folder watchdog that monitors directories (e.g. Downloads, Desktop)
/// for incoming duplicate files using DispatchSource with near-zero energy impact.
public actor FolderWatchdogService {
    public enum WatchdogStatus: Sendable {
        case stopped
        case monitoring(path: String)
        case error(String)
    }
    
    private var source: (any DispatchSourceFileSystemObject)?
    private var fileDescriptor: CInt = -1
    private(set) public var status: WatchdogStatus = .stopped
    private var knownDigests: Set<String> = []
    private var debounceTask: Task<Void, Never>?
    /// Hashing runs apart from the debounce task: a new folder event cancels and replaces the
    /// debounce task, and that must not abandon files already taken off the candidate list.
    private var hashTask: Task<Void, Never>?

    private struct FileStamp: Equatable, Sendable {
        let size: Int
        let modified: Date
    }
    /// Files present when monitoring started; an unchanged one is never reported.
    private var baseline: [String: FileStamp] = [:]
    /// New or changed files seen once; hashed only when the next check finds them unchanged,
    /// so a file still being written (a download, a copy) is not read half-finished.
    private var candidates: [String: FileStamp] = [:]
    /// The version of each file already checked, so one arrival is reported once.
    private var handled: [String: FileStamp] = [:]
    
    public init() {}

    deinit {
        source?.cancel()
        debounceTask?.cancel()
        hashTask?.cancel()
    }
    
    /// Updates the known digest set for instant matching.
    public func setKnownDigests(_ digests: Set<String>) {
        self.knownDigests = digests
    }
    
    /// Starts low-power background monitoring on the specified folder.
    public func startMonitoring(
        folderURL: URL,
        onDuplicateDetected: @escaping @Sendable (_ filename: String, _ matchDigest: String) -> Void
    ) {
        stopMonitoring()
        
        let fd = open(folderURL.path, O_EVTONLY)
        guard fd >= 0 else {
            status = .error("Failed to open directory file descriptor")
            return
        }
        
        self.fileDescriptor = fd
        baseline = Self.mediaFiles(in: folderURL).mapValues(\.stamp)
        candidates = [:]
        handled = [:]
        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib],
            queue: DispatchQueue.global(qos: .utility)
        )
        
        dispatchSource.setEventHandler { [weak self] in
            guard let self else { return }
            Task {
                await self.scheduleDebouncedScan(folderURL: folderURL, onDuplicateDetected: onDuplicateDetected)
            }
        }
        
        dispatchSource.setCancelHandler {
            close(fd)
        }
        
        dispatchSource.resume()
        self.source = dispatchSource
        self.status = .monitoring(path: folderURL.path)
    }
    
    /// Halts active monitoring and closes descriptors.
    public func stopMonitoring() {
        debounceTask?.cancel()
        debounceTask = nil
        hashTask?.cancel()
        hashTask = nil
        if let source {
            source.cancel()
            self.source = nil
        }
        // File descriptor is closed asynchronously by dispatchSource cancel handler.
        fileDescriptor = -1
        status = .stopped
    }

    private func scheduleDebouncedScan(
        folderURL: URL,
        delay: Duration = .milliseconds(500),
        onDuplicateDetected: @escaping @Sendable (_ filename: String, _ matchDigest: String) -> Void
    ) {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self.checkForNewFiles(in: folderURL, onDuplicateDetected: onDuplicateDetected)
        }
    }
    
    private static func mediaFiles(in folderURL: URL) -> [String: (url: URL, stamp: FileStamp)] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [:] }
        var result: [String: (url: URL, stamp: FileStamp)] = [:]
        for file in files where SupportedMediaExtensions.allMedia.contains(file.pathExtension.lowercased()) {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  let size = values.fileSize, size > 0 else { continue }
            result[file.standardizedFileURL.path] = (file, FileStamp(size: size, modified: modified))
        }
        return result
    }

    private func checkForNewFiles(
        in folderURL: URL,
        onDuplicateDetected: @escaping @Sendable (_ filename: String, _ matchDigest: String) -> Void
    ) async {
        let current = Self.mediaFiles(in: folderURL)
        // Forget files that left the folder, so a later arrival under the same name counts.
        candidates = candidates.filter { current[$0.key] != nil }
        handled = handled.filter { current[$0.key] != nil }
        baseline = baseline.filter { current[$0.key] != nil }

        var ready: [(path: String, url: URL, stamp: FileStamp)] = []
        for (path, entry) in current {
            if baseline[path] == entry.stamp || handled[path] == entry.stamp { continue }
            guard candidates[path] == entry.stamp else {
                candidates[path] = entry.stamp
                continue
            }
            candidates[path] = nil
            // Mark before hashing: another check may run while this one waits on the file.
            handled[path] = entry.stamp
            ready.append((path, entry.url, entry.stamp))
        }
        if !candidates.isEmpty {
            // Look again shortly, whether or not the folder sends another event.
            scheduleDebouncedScan(folderURL: folderURL, delay: .milliseconds(1_500), onDuplicateDetected: onDuplicateDetected)
        }
        guard !ready.isEmpty else { return }
        let urls = ready.map(\.url)
        let digests = knownDigests
        let previous = hashTask
        // Chained after earlier hashing so one large arrival is not read twice at once; stopping
        // the watchdog cancels the whole chain.
        hashTask = Task.detached(priority: .utility) {
            await withTaskCancellationHandler {
                await previous?.value
            } onCancel: {
                previous?.cancel()
            }
            for url in urls {
                guard !Task.isCancelled else { return }
                if let digest = try? await StreamingSHA256.file(at: url, progress: { _ in /* not reported */ }).digest,
                   digests.contains(digest) {
                    onDuplicateDetected(url.lastPathComponent, digest)
                }
            }
        }
    }
}
