@preconcurrency import AVFoundation
import Foundation
import ImageIO

private final class EnumerationIssues: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    func append(_ message: String) { lock.lock(); messages.append(message); lock.unlock() }
    func snapshot() -> [String] { lock.lock(); defer { lock.unlock() }; return messages }
}

public actor FolderSourceAdapter: SourceAdapter, SimilarityImageProviding, SimilarityVideoProviding {
    public nonisolated let source: LibrarySource
    public nonisolated let capabilities: PlatformCapabilities
    public nonisolated let rootURL: URL

    private let supportedExtensions: Set<String> = SupportedMediaExtensions.allMedia
    private var warnings: [String] = []
    private let configuration: LibraryConfiguration
    public func enumerationWarnings() async -> [String] { warnings }

    public init(rootURL: URL, cleanupAvailable: Bool, configuration: LibraryConfiguration = .init()) {
        self.rootURL = rootURL
        self.configuration = configuration
        let cloudRoot = rootURL.path.contains("CloudStorage") || rootURL.path.contains("Mobile Documents") || (try? rootURL.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
        let kind: LibrarySource.Kind = cloudRoot ? .fileProvider : .folder
        self.source = LibrarySource(
            id: "folder:\(LibraryFileIdentity.key(for: rootURL))",
            kind: kind,
            displayName: rootURL.lastPathComponent
        )
        self.capabilities = PlatformCapabilities(
            exactScan: true,
            similarityReview: true,
            cleanupMode: cleanupAvailable ? .folderQuarantine : .unavailable,
            canRestoreInApp: cleanupAvailable,
            mayRequireNetworkDownload: kind == .fileProvider,
            canRevealInFileBrowser: true
        )
    }

    public func authorizationStatus() async -> SourceAuthorization { .authorized }
    public func requestAuthorization() async -> SourceAuthorization { .authorized }

    public func enumerateAssets() async throws -> [UniversalMediaAsset] {
        try await enumerateAssets(batchSize: 100, control: nil, onBatch: { _ in /* not reported */ })
    }
    public func enumerateAssets(batchSize: Int, control: LibraryAnalysisControl?, onBatch: @escaping @Sendable ([UniversalMediaAsset]) async -> Void) async throws -> [UniversalMediaAsset] {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isDirectoryKey, .isHiddenKey, .fileSizeKey,
            .creationDateKey, .contentModificationDateKey,
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
            .isSymbolicLinkKey, .fileResourceIdentifierKey
        ]
        let issues = EnumerationIssues()
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in issues.append(url.lastPathComponent + ": " + error.localizedDescription); return true }
        ) else { throw UniversalScanError.inaccessibleAsset(rootURL.lastPathComponent) }

        var assets: [UniversalMediaAsset] = []
        var visitedDirIdentities = Set<String>()
        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation(); try await control?.waitIfPaused()
            let filename = url.lastPathComponent
            if filename.hasPrefix(".") && filename.lowercased().hasSuffix(".icloud") {
                continue
            }
            // One read serves both the directory checks and the media fields; the enumerator
            // has already prefetched these keys.
            let valuesResult = Result { try url.resourceValues(forKeys: keys) }
            let dirFlags = try? valuesResult.get()
            if dirFlags?.isSymbolicLink == true {
                if dirFlags?.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if dirFlags?.isDirectory == true {
                if configuration.excludesDirectory(filename) {
                    enumerator.skipDescendants(); continue
                }
                if let resourceID = dirFlags?.fileResourceIdentifier {
                    let identity = String(describing: resourceID)
                    if !visitedDirIdentities.insert(identity).inserted {
                        enumerator.skipDescendants(); continue
                    }
                }
            }
            let ext = url.pathExtension.lowercased()
            guard supportedExtensions.contains(ext), !configuration.excludesExtension(ext) else { continue }
            let values: URLResourceValues?
            do { values = try valuesResult.get() }
            catch { issues.append(url.lastPathComponent + ": " + error.localizedDescription); continue }
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            let kind: UniversalMediaKind = SupportedMediaExtensions.videos.contains(ext) ? .video : .image
            let cloudOnly = values?.isUbiquitousItem == true && values?.ubiquitousItemDownloadingStatus == .notDownloaded
            let metadata = kind == .image && !cloudOnly ? PhotoMetadataExtractor.extract(from: url) : nil
            let video: (width: Int, height: Int, duration: TimeInterval?)?
            if kind == .video && !cloudOnly { video = await Self.videoInfo(url: url) } else { video = nil }
            let revision = LibraryFileRevision.capture(at: url)
            assets.append(
                UniversalMediaAsset(
                    id: LibraryFileIdentity.assetID(for: url, revision: revision),
                    sourceID: source.id,
                    reference: .file(url),
                    displayName: url.lastPathComponent,
                    mediaKind: kind,
                    byteCount: values?.fileSize.map { Int64($0) },
                    pixelWidth: metadata?.pixelWidth ?? video?.width ?? 0, pixelHeight: metadata?.pixelHeight ?? video?.height ?? 0,
                    duration: video?.duration,
                    creationDate: values?.creationDate,
                    modificationDate: values?.contentModificationDate,
                    requiresNetwork: cloudOnly,
                    context: MediaContext(location: metadata.flatMap { m in
                        guard let lat = m.latitude, let lon = m.longitude else { return nil }
                        return MediaLocation(latitude: lat, longitude: lon)
                    }, captureDate: metadata?.dateCaptured, captureTimeIsReliable: metadata?.captureTimeIsReliable == true, camera: metadata?.cameraModel, isLivePhoto: metadata?.isLivePhoto == true, captureDateText: metadata?.dateCapturedText),
                    fileRevision: revision
                )
            )
            if assets.count % max(25, batchSize) == 0 { await onBatch(assets) }
        }
        warnings = issues.snapshot()
        await onBatch(assets)
        return assets.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    public func exactFingerprint(
        for asset: UniversalMediaAsset,
        allowNetwork: Bool,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UniversalExactFingerprint {
        guard case .file(let url) = asset.reference else { throw UniversalScanError.unsupportedReference }
        try await ensureLocal(url, allowNetwork: allowNetwork)
        return try await StreamingSHA256.file(at: url, progress: progress)
    }

    public func similarityImage(
        for asset: UniversalMediaAsset,
        maximumPixelSize: Int,
        allowNetwork: Bool
    ) async throws -> CGImage {
        guard case .file(let url) = asset.reference, asset.mediaKind == .image else { throw UniversalScanError.unsupportedReference }
        try await ensureLocal(url, allowNetwork: allowNetwork)
        let name = asset.displayName
        return try await Task.detached(priority: .utility) {
            try await MediaWorkGate.thumbnails.withPermit {
                try Task.checkCancellation()
                guard let image = autoreleasepool(invoking: { () -> CGImage? in
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                        kCGImageSourceCreateThumbnailWithTransform: true
                    ] as CFDictionary)
                }) else {
                    throw UniversalScanError.inaccessibleAsset(name)
                }
                return image
            }
        }.value
    }

    public func similarityVideoSample(
        for asset: UniversalMediaAsset,
        maximumPixelSize: Int,
        allowNetwork: Bool
    ) async throws -> UniversalVideoSimilaritySample {
        guard case .file(let url) = asset.reference, asset.mediaKind == .video else {
            throw UniversalScanError.unsupportedReference
        }
        try await ensureLocal(url, allowNetwork: allowNetwork)
        let assetOptions: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: false]
        return try await UniversalVideoFrameSampler.sample(
            avAsset: AVURLAsset(url: url, options: assetOptions),
            maximumPixelSize: maximumPixelSize
        )
    }

    public func prepareForAccess(_ url: URL, allowNetwork: Bool) async throws {
        try await ensureLocal(url, allowNetwork: allowNetwork)
    }

    private func ensureLocal(_ url: URL, allowNetwork: Bool) async throws {
        guard LibraryFileIdentity.relativePath(url, root: rootURL) != nil else {
            throw UniversalScanError.inaccessibleAsset(url.lastPathComponent)
        }
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        var uncached = url
        uncached.removeCachedResourceValue(forKey: .isUbiquitousItemKey)
        uncached.removeCachedResourceValue(forKey: .ubiquitousItemDownloadingStatusKey)
        let values = try uncached.resourceValues(forKeys: keys)
        guard values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus != .current else { return }
        guard allowNetwork else { throw UniversalScanError.networkRequired(url.lastPathComponent) }
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
        // A large file can take minutes to arrive. Keep waiting while it makes progress;
        // give up when nothing has arrived for a while, the provider reports an error, or
        // the total time passes a cap scaled to the file's size.
        let watchKeys: Set<URLResourceKey> = [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey,
                                               .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        let clock = ContinuousClock()
        let started = clock.now
        var lastProgress = started
        var lastAllocated: Int = -1
        var totalCap: Duration = .seconds(120)
        while true {
            try Task.checkCancellation()
            var refreshedURL = url
            for key in watchKeys { refreshedURL.removeCachedResourceValue(forKey: key) }
            let fresh = try refreshedURL.resourceValues(forKeys: watchKeys)
            if fresh.ubiquitousItemDownloadingStatus == .current { return }
            if let error = fresh.ubiquitousItemDownloadingError { throw error }
            if let size = fresh.fileSize, size > 0 {
                // About 1 MB/s at worst, between two minutes and an hour.
                totalCap = .seconds(min(3_600, max(120, size / 1_000_000)))
            }
            let allocated = fresh.totalFileAllocatedSize ?? fresh.fileAllocatedSize ?? 0
            let now = clock.now
            if allocated > lastAllocated { lastAllocated = allocated; lastProgress = now }
            if now - lastProgress > .seconds(30) || now - started > totalCap { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw UniversalScanError.resourceUnavailable(url.lastPathComponent)
    }

    /// Duration and display size of a local video, so folder videos carry the same
    /// facts as Photos videos for grouping and review. Missing values stay unknown.
    static func videoInfo(url: URL) async -> (width: Int, height: Int, duration: TimeInterval?) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        var seconds: TimeInterval?
        if let duration = try? await asset.load(.duration), duration.isNumeric {
            let value = duration.seconds
            if value.isFinite, value >= 0 { seconds = value }
        }
        var width = 0, height = 0
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let shown = loaded.0.applying(loaded.1)
            let w = abs(shown.width), h = abs(shown.height)
            if w.isFinite, h.isFinite, w < 1_000_000, h < 1_000_000 { width = Int(w.rounded()); height = Int(h.rounded()) }
        }
        return (width, height, seconds)
    }
}
