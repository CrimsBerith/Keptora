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
    
    public init() {}

    deinit {
        source?.cancel()
        debounceTask?.cancel()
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
        onDuplicateDetected: @escaping @Sendable (_ filename: String, _ matchDigest: String) -> Void
    ) {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await self.checkForNewFiles(in: folderURL, onDuplicateDetected: onDuplicateDetected)
        }
    }
    
    private func checkForNewFiles(
        in folderURL: URL,
        onDuplicateDetected: @escaping @Sendable (_ filename: String, _ matchDigest: String) -> Void
    ) async {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        
        // Scan newly added files
        let recentCutoff = Date().addingTimeInterval(-15) // modified in last 15 seconds
        for file in files {
            guard SupportedMediaExtensions.allMedia.contains(file.pathExtension.lowercased()) else {
                continue
            }
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modDate = values.contentModificationDate,
                  modDate >= recentCutoff,
                  let size = values.fileSize, size > 0 else {
                continue
            }
            
            // Check streaming digest
            if let digest = try? await StreamingSHA256.file(at: file, progress: { _ in }).digest {
                if self.knownDigests.contains(digest) {
                    onDuplicateDetected(file.lastPathComponent, digest)
                }
            }
        }
    }
}
