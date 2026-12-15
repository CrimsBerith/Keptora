@preconcurrency import Photos
@preconcurrency import AVFoundation
import CryptoKit
import Foundation
import ImageIO
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

private final class LockedPhotoHasher: @unchecked Sendable {
    private let lock = NSLock()
    private var hasher = SHA256()
    private var byteCount: Int64 = 0

    func append(_ data: Data, countAsContent: Bool = true) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        hasher.update(data: data)
        if countAsContent { byteCount += Int64(data.count) }
        return byteCount
    }

    func finish() -> UniversalExactFingerprint {
        lock.lock()
        defer { lock.unlock() }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return UniversalExactFingerprint(digest: digest, byteCount: byteCount)
    }
}

public final class PhotoLibraryAssetCache: @unchecked Sendable {
    public static let shared = PhotoLibraryAssetCache()
    private let cache = NSCache<NSString, PHAsset>()
    private init() { cache.countLimit = 5000 }
    public func asset(for id: String) -> PHAsset? { cache.object(forKey: id as NSString) }
    public func set(_ asset: PHAsset, for id: String) { cache.setObject(asset, forKey: id as NSString) }
    public func clear() { cache.removeAllObjects() }
}

/// PhotoKit does not promise to call a result handler after `cancelImageRequest`.
/// `bind` registers a resume path so a cancelled or timed-out request always ends
/// its continuation; otherwise the task group in `withTimeout` waits forever.
private final class CancellablePhotosRequest: @unchecked Sendable {
    private let lock = NSLock()
    private let manager: PHImageManager
    private var id: PHImageRequestID?
    private var cancelled = false
    private var abandon: (@Sendable () -> Void)?
    init(manager: PHImageManager = PHImageManager.default()) { self.manager = manager }
    func bind(_ abandon: @escaping @Sendable () -> Void) {
        lock.lock(); self.abandon = abandon; let shouldCancel = cancelled; lock.unlock()
        if shouldCancel { abandon() }
    }
    func install(_ id: PHImageRequestID) {
        lock.lock(); self.id = id; let shouldCancel = cancelled; lock.unlock()
        if shouldCancel { manager.cancelImageRequest(id) }
    }
    func cancel() {
        lock.lock(); cancelled = true; let current = id; let abandon = self.abandon; lock.unlock()
        if let current { manager.cancelImageRequest(current) }
        abandon?()
    }
}

/// Last time a Photos request showed signs of life (data or download progress).
/// A request is given up only after it has been idle for its stall limit, so a
/// slow but moving iCloud download is never cut off at a fixed deadline.
private final class PhotosStallWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ContinuousClock.now
    func touch() { lock.lock(); last = ContinuousClock.now; lock.unlock() }
    var idle: Duration { lock.lock(); defer { lock.unlock() }; return ContinuousClock.now - last }
}

private final class PhotosAVAssetBox: @unchecked Sendable {
    let asset: AVAsset
    init(_ asset: AVAsset) { self.asset = asset }
}

private final class SingleShotContinuation<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var isResumed = false
    private let continuation: CheckedContinuation<T, Error>

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let shouldResume = !isResumed
        if shouldResume { isResumed = true }
        lock.unlock()
        if shouldResume {
            continuation.resume(returning: value)
        }
    }

    func resume(throwing error: Error) {
        lock.lock()
        let shouldResume = !isResumed
        if shouldResume { isResumed = true }
        lock.unlock()
        if shouldResume {
            continuation.resume(throwing: error)
        }
    }
}

public actor PhotoLibrarySourceAdapter: SourceAdapter, SimilarityImageProviding, SimilarityVideoProviding {
    public nonisolated let source = LibrarySource.photos
    public nonisolated let capabilities = PlatformCapabilities.photos

    /// `PHAssetResource.assetResources(for:)` is the slow part of a catalogue load. Photos edits
    /// update `modificationDate`, so an unchanged date means the file name and edit state are too.
    private struct ResourceSummary: Codable, Sendable {
        let modified: Date
        let filename: String?
        let hasAdjustments: Bool
    }
    private var resourceSummaries: [String: ResourceSummary] = [:]
    private var hasLoadedResourceCache = false
    /// Album membership walks every album's members. A catalogue load and the scan that
    /// follows it would otherwise repeat that walk back to back.
    private var albumMembershipCache: (date: Date, assetCount: Int, value: [String: [MediaAlbum]])?

    private static var resourceCacheURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("KeptoraCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("photo_resource_summaries.json")
    }

    private func ensureResourceCacheLoaded() {
        guard !hasLoadedResourceCache else { return }
        hasLoadedResourceCache = true
        guard let data = try? Data(contentsOf: Self.resourceCacheURL),
              let decoded = try? JSONDecoder().decode([String: ResourceSummary].self, from: data) else { return }
        resourceSummaries = decoded
    }

    private func persistResourceCache() {
        guard !resourceSummaries.isEmpty else { return }
        guard let data = try? JSONEncoder().encode(resourceSummaries) else { return }
        try? data.write(to: Self.resourceCacheURL, options: .atomic)
    }

    public init() {}

    public func invalidateAlbumMembershipCache() {
        albumMembershipCache = nil
    }

    #if DEBUG
    var isAlbumMembershipCached: Bool {
        albumMembershipCache != nil
    }
    #endif

    public func authorizationStatus() async -> SourceAuthorization {
        Self.map(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    public func requestAuthorization() async -> SourceAuthorization {
        Self.map(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    public func enumerateAssets() async throws -> [UniversalMediaAsset] {
        try await enumerateAssets(batchSize: 100, control: nil, onBatch: { _ in /* not reported */ })
    }
    public func enumerateAssets(batchSize: Int, control: LibraryAnalysisControl?, onBatch: @escaping @Sendable ([UniversalMediaAsset]) async -> Void) async throws -> [UniversalMediaAsset] {
        let authorization = await authorizationStatus()
        guard authorization == .authorized || authorization == .limited else {
            throw UniversalScanError.sourcePermissionDenied
        }
        ensureResourceCacheLoaded()
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = true
        let fetch = PHAsset.fetchAssets(with: options)
        let albumMemberships: [String: [MediaAlbum]]
        if let cached = albumMembershipCache, cached.assetCount == fetch.count, Date().timeIntervalSince(cached.date) < 15 {
            albumMemberships = cached.value
        } else {
            albumMemberships = Self.albumMemberships()
            albumMembershipCache = (Date(), fetch.count, albumMemberships)
        }
        var output: [UniversalMediaAsset] = []
        output.reserveCapacity(fetch.count)
        // Rebuilt each load, so deleted items do not stay cached.
        var summaries: [String: ResourceSummary] = [:]
        summaries.reserveCapacity(fetch.count)
        for index in 0..<fetch.count {
            try Task.checkCancellation(); try await control?.waitIfPaused()
            if index % 64 == 0 { await Task.yield() }
            let asset = fetch.object(at: index)
            PhotoLibraryAssetCache.shared.set(asset, for: asset.localIdentifier)
            guard asset.mediaType == .image || asset.mediaType == .video else { continue }
            let summary: ResourceSummary
            if let modified = asset.modificationDate, let cached = resourceSummaries[asset.localIdentifier], abs(cached.modified.timeIntervalSince(modified)) < 0.001, cached.filename != nil {
                summary = cached
            } else if asset.modificationDate == nil, let cached = resourceSummaries[asset.localIdentifier], cached.filename != nil {
                summary = cached
            } else {
                let resources = autoreleasepool { PHAssetResource.assetResources(for: asset) }
                let foundFilename = Self.primaryResource(in: resources, mediaType: asset.mediaType)?.originalFilename ?? resources.first?.originalFilename
                let adjustments = resources.contains { $0.type == .adjustmentData || $0.type == .adjustmentBasePhoto || $0.type == .adjustmentBaseVideo }
                summary = ResourceSummary(
                    modified: asset.modificationDate ?? .distantPast,
                    filename: foundFilename,
                    hasAdjustments: adjustments
                )
            }
            // Without a modification date a change cannot be detected, so such items are never reused.
            if asset.modificationDate != nil && summary.filename != nil { summaries[asset.localIdentifier] = summary }
            let filename = summary.filename ?? (asset.mediaType == .video ? "Video_\(index + 1)" : "Photo_\(index + 1)")
            // PhotoKit has no public size property. Unknown is honest; a completed
            // fingerprint supplies measured bytes without private KVC keys.
            let byteCount: Int64? = nil
            output.append(
                UniversalMediaAsset(
                    id: "photos:\(asset.localIdentifier)",
                    sourceID: source.id,
                    reference: .photoLibrary(localIdentifier: asset.localIdentifier),
                    displayName: filename,
                    mediaKind: asset.mediaType == .video ? .video : .image,
                    byteCount: byteCount,
                    pixelWidth: asset.pixelWidth,
                    pixelHeight: asset.pixelHeight,
                    duration: asset.mediaType == .video ? asset.duration : nil,
                    creationDate: asset.creationDate,
                    modificationDate: asset.modificationDate,
                    isFavorite: asset.isFavorite,
                    isHidden: asset.isHidden,
                    hasAdjustments: summary.hasAdjustments,
                    isSharedLibraryAsset: Self.isSharedAsset(asset),
                    hasAlbumMembership: !(albumMemberships[asset.localIdentifier] ?? []).isEmpty,
                    context: MediaContext(albums: albumMemberships[asset.localIdentifier] ?? [],
                        location: asset.location.map { MediaLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) },
                        captureDate: asset.creationDate, captureTimeIsReliable: true, burstID: asset.burstIdentifier,
                        isLivePhoto: asset.mediaSubtypes.contains(.photoLive), isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot))
                )
            )
            if output.count % max(25, batchSize) == 0 { await onBatch(output) }
        }
        await onBatch(output)
        resourceSummaries = summaries
        persistResourceCache()
        return output
    }

    public func exactFingerprint(
        for asset: UniversalMediaAsset,
        allowNetwork: Bool,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UniversalExactFingerprint {
        guard case .photoLibrary(let localIdentifier) = asset.reference else {
            throw UniversalScanError.unsupportedReference
        }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let photo = fetch.firstObject else { throw UniversalScanError.inaccessibleAsset(asset.displayName) }

        // Each Photos request below has its own stall limit. Hashing a file that is already
        // local is not limited, so a long video is never cut off by a fixed deadline.
        if photo.mediaType == .image {
            return try await Self.fingerprintImage(
                photo: photo,
                displayName: asset.displayName,
                allowNetwork: allowNetwork,
                progress: progress
            )
        } else if photo.mediaType == .video {
            return try await Self.fingerprintVideo(
                photo: photo,
                displayName: asset.displayName,
                allowNetwork: allowNetwork,
                progress: progress
            )
        } else {
            throw UniversalScanError.inaccessibleAsset(asset.displayName)
        }
    }

    private static func fingerprintImage(
        photo: PHAsset,
        displayName: String,
        allowNetwork: Bool,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UniversalExactFingerprint {
        let resources = Self.originalResources(in: PHAssetResource.assetResources(for: photo), mediaType: .image)
        if photo.mediaSubtypes.contains(.photoLive) || resources.count > 1 {
            guard !resources.isEmpty else { throw UniversalScanError.inaccessibleAsset(displayName) }
            if photo.mediaSubtypes.contains(.photoLive), !resources.contains(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) {
                throw UniversalScanError.resourceUnavailable(displayName)
            }
            let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = allowNetwork
            var family = SHA256()
            var bytes: Int64 = 0
            for resource in resources {
                let accumulator = LockedPhotoHasher()
                try await requestData(for: resource, options: options, displayName: displayName, allowNetwork: allowNetwork) { data in
                    _ = accumulator.append(data)
                }
                let part = accumulator.finish()
                family.update(data: Data("\(resource.type.rawValue)|\(part.byteCount)|\(part.digest)|".utf8))
                bytes += part.byteCount; progress(bytes)
            }
            return UniversalExactFingerprint(algorithm: "photos-family-sha256-v2", digest: family.finalize().map { String(format: "%02x", $0) }.joined(), byteCount: bytes)
        }
        let imgOptions = PHImageRequestOptions()
        imgOptions.isNetworkAccessAllowed = allowNetwork
        imgOptions.isSynchronous = false
        imgOptions.deliveryMode = .highQualityFormat
        let watch = PhotosStallWatch()
        imgOptions.progressHandler = { _, _, _, _ in watch.touch() }
        return try await withStallTimeout(seconds: allowNetwork ? 60 : 15, name: displayName, watch: watch) {
        let request = CancellablePhotosRequest()
        return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
            let singleShot = SingleShotContinuation(continuation)
            request.bind { singleShot.resume(throwing: CancellationError()) }
            let requestID = PHImageManager.default().requestImageDataAndOrientation(for: photo, options: imgOptions) { data, _, _, info in
                autoreleasepool {
                    if let error = info?[PHImageErrorKey] as? Error {
                        if !allowNetwork && Self.isNetworkAccessRequired(error) {
                            singleShot.resume(throwing: UniversalScanError.networkRequired(displayName))
                        } else if Self.isResourceUnavailable(error) {
                            singleShot.resume(throwing: UniversalScanError.resourceUnavailable(displayName))
                        } else if Self.isDownloadCancelled(error) {
                            singleShot.resume(throwing: UniversalScanError.downloadCancelled(displayName))
                        } else {
                            singleShot.resume(throwing: error)
                        }
                    } else if (info?[PHImageResultIsDegradedKey] as? Bool) == true {
                        if !allowNetwork, (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                            singleShot.resume(throwing: UniversalScanError.networkRequired(displayName))
                        }
                        // Wait for full-resolution image data before hashing.
                    } else if let isInCloud = info?[PHImageResultIsInCloudKey] as? Bool, isInCloud, !allowNetwork, data == nil {
                        singleShot.resume(throwing: UniversalScanError.networkRequired(displayName))
                    } else if let data {
                        var hasher = SHA256()
                        hasher.update(data: data)
                        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                        let count = Int64(data.count)
                        progress(count)
                        singleShot.resume(returning: UniversalExactFingerprint(digest: digest, byteCount: count))
                    } else {
                        singleShot.resume(throwing: UniversalScanError.inaccessibleAsset(displayName))
                    }
                }
            }
                request.install(requestID)
            }
            } onCancel: { request.cancel() }
        }
    }

    private static func fingerprintVideo(
        photo: PHAsset,
        displayName: String,
        allowNetwork: Bool,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UniversalExactFingerprint {
        let vidOptions = PHVideoRequestOptions()
        vidOptions.isNetworkAccessAllowed = allowNetwork
        vidOptions.deliveryMode = .highQualityFormat
        let watch = PhotosStallWatch()
        vidOptions.progressHandler = { _, _, _, _ in watch.touch() }
        // Only the request (which may download from iCloud) is time-limited, by inactivity.
        let avAssetBox: PhotosAVAssetBox = try await withStallTimeout(seconds: allowNetwork ? 60 : 15, name: displayName, watch: watch) {
        let request = CancellablePhotosRequest()
        let loaded: AVAsset = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
            let singleShot = SingleShotContinuation(continuation)
            request.bind { singleShot.resume(throwing: CancellationError()) }
            let requestID = PHImageManager.default().requestAVAsset(forVideo: photo, options: vidOptions) { avAsset, _, info in
                if let error = info?[PHImageErrorKey] as? Error {
                    if !allowNetwork && Self.isNetworkAccessRequired(error) {
                        singleShot.resume(throwing: UniversalScanError.networkRequired(displayName))
                    } else if Self.isResourceUnavailable(error) {
                        singleShot.resume(throwing: UniversalScanError.resourceUnavailable(displayName))
                    } else if Self.isDownloadCancelled(error) {
                        singleShot.resume(throwing: UniversalScanError.downloadCancelled(displayName))
                    } else {
                        singleShot.resume(throwing: error)
                    }
                } else if avAsset == nil, let isInCloud = info?[PHImageResultIsInCloudKey] as? Bool, isInCloud, !allowNetwork {
                    singleShot.resume(throwing: UniversalScanError.networkRequired(displayName))
                } else if let avAsset {
                    singleShot.resume(returning: avAsset)
                } else {
                    singleShot.resume(throwing: UniversalScanError.inaccessibleAsset(displayName))
                }
            }
                request.install(requestID)
            }
            } onCancel: { request.cancel() }
        return PhotosAVAssetBox(loaded)
        }
        let avAsset = avAssetBox.asset
        if let urlAsset = avAsset as? AVURLAsset {
            return try await StreamingSHA256.file(at: urlAsset.url, progress: progress)
        }
        let availableResources = PHAssetResource.assetResources(for: photo)
        // An edited AVComposition without a current file URL must not be compared
        // to its unedited resource as if those were the bytes the user sees.
        guard !availableResources.contains(where: { $0.type == .adjustmentData || $0.type == .adjustmentBaseVideo }) else {
            throw UniversalScanError.resourceUnavailable(displayName)
        }
        let resources = Self.originalResources(in: availableResources, mediaType: .video)
        guard let primary = resources.first else {
            throw UniversalScanError.inaccessibleAsset(displayName)
        }
        let resOptions = PHAssetResourceRequestOptions()
        resOptions.isNetworkAccessAllowed = allowNetwork
        let accumulator = LockedPhotoHasher()
        try await requestData(for: primary, options: resOptions, displayName: displayName, allowNetwork: allowNetwork) { chunk in
            progress(accumulator.append(chunk))
        }
        return accumulator.finish()
    }

    /// A timeout reports the item's own name, so the person sees which item could not be read.
    private static func withTimeout<T: Sendable>(seconds: Double, name: String = "", operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw UniversalScanError.resourceUnavailable(name.isEmpty ? "Timeout after \(Int(seconds))s" : name)
            }
            guard let result = try await group.next() else {
                throw UniversalScanError.resourceUnavailable("No result")
            }
            group.cancelAll()
            return result
        }
    }

    /// Like `withTimeout`, but the limit counts only time with no sign of progress.
    private static func withStallTimeout<T: Sendable>(seconds: Double, name: String, watch: PhotosStallWatch,
                                                      operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    if watch.idle > .seconds(seconds) { throw UniversalScanError.resourceUnavailable(name) }
                }
                throw CancellationError()
            }
            guard let result = try await group.next() else {
                throw UniversalScanError.resourceUnavailable(name)
            }
            group.cancelAll()
            return result
        }
    }

    public func assetByteCount(for asset: UniversalMediaAsset) async -> Int64? {
        if let byteCount = asset.byteCount, byteCount > 0 { return byteCount }
        return nil
    }

    /// The error and the errors beneath it (NSUnderlyingErrorKey), at most four deep.
    private static func errorChain(_ error: Error) -> [NSError] {
        var chain: [NSError] = []
        var current: NSError? = error as NSError
        while let ns = current, chain.count < 4 {
            chain.append(ns)
            current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return chain
    }

    private static let knownErrorDomains: Set<String> = ["PHPhotosErrorDomain", NSURLErrorDomain, NSCocoaErrorDomain]

    /// Classify by domain and code. The English description is only a fallback for
    /// errors from domains this adapter does not know, since it is localized.
    private static func matches(_ error: Error, codes: [String: Set<Int>], words: [String]) -> Bool {
        let chain = errorChain(error)
        if chain.contains(where: { codes[$0.domain]?.contains($0.code) == true }) { return true }
        guard !chain.contains(where: { knownErrorDomains.contains($0.domain) }) else { return false }
        let desc = (error as NSError).localizedDescription.lowercased()
        return words.contains { desc.contains($0) }
    }

    private static func isNetworkAccessRequired(_ error: Error) -> Bool {
        matches(error, codes: [
            "PHPhotosErrorDomain": [3164, 3169],
            NSURLErrorDomain: [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut]
        ], words: ["network", "icloud", "download"])
    }

    private static func isResourceUnavailable(_ error: Error) -> Bool {
        matches(error, codes: [
            "PHPhotosErrorDomain": [3169, 3114, 3302, 3303],
            NSURLErrorDomain: [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut],
            NSCocoaErrorDomain: [NSFileNoSuchFileError, NSFileReadNoSuchFileError]
        ], words: ["unavailable", "not available"])
    }

    private static func isDownloadCancelled(_ error: Error) -> Bool {
        matches(error, codes: [
            "PHPhotosErrorDomain": [3072, 3054],
            NSURLErrorDomain: [NSURLErrorCancelled],
            NSCocoaErrorDomain: [NSUserCancelledError]
        ], words: ["cancelled", "canceled"])
    }

    /// Detailed camera/lens/EXIF data is fetched only when a person opens Details.
    public func metadata(for asset: UniversalMediaAsset, allowNetwork: Bool = false) async throws -> DetailedPhotoMetadata {
        guard case .photoLibrary(let id) = asset.reference, asset.mediaKind == .image,
              let photo = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            throw UniversalScanError.unsupportedReference
        }
        let displayName = asset.displayName
        return try await Self.withTimeout(seconds: allowNetwork ? 60 : 15, name: displayName) {
            let request = CancellablePhotosRequest()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let singleShot = SingleShotContinuation<DetailedPhotoMetadata>(continuation)
                    request.bind { singleShot.resume(throwing: CancellationError()) }
                    let options = PHImageRequestOptions(); options.isNetworkAccessAllowed = allowNetwork
                    options.deliveryMode = .highQualityFormat; options.version = .current
                    let requestID = PHImageManager.default().requestImageDataAndOrientation(for: photo, options: options) { data, _, _, info in
                        autoreleasepool {
                            if let data, let source = CGImageSourceCreateWithData(data as CFData, nil) {
                                singleShot.resume(returning: PhotoMetadataExtractor.extract(from: source))
                            } else if let error = info?[PHImageErrorKey] as? Error {
                                singleShot.resume(throwing: Self.mapPhotoKitError(error, displayName: displayName, allowNetwork: allowNetwork))
                            } else {
                                singleShot.resume(throwing: UniversalScanError.inaccessibleAsset(displayName))
                            }
                        }
                    }
                    request.install(requestID)
                }
            } onCancel: { request.cancel() }
        }
    }

    private static func mapPhotoKitError(_ error: Error, displayName: String, allowNetwork: Bool) -> Error {
        if !allowNetwork && isNetworkAccessRequired(error) {
            return UniversalScanError.networkRequired(displayName)
        } else if isResourceUnavailable(error) {
            return UniversalScanError.resourceUnavailable(displayName)
        } else if isDownloadCancelled(error) {
            return UniversalScanError.downloadCancelled(displayName)
        }
        return error
    }

    private static let cachingImageManager = PHCachingImageManager()

    public func similarityImage(
        for asset: UniversalMediaAsset,
        maximumPixelSize: Int,
        allowNetwork: Bool
    ) async throws -> CGImage {
        guard case .photoLibrary(let localIdentifier) = asset.reference,
              asset.mediaKind == .image,
              let photo = PhotoLibraryAssetCache.shared.asset(for: localIdentifier) ?? PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw UniversalScanError.inaccessibleAsset(asset.displayName)
        }
        return try await Self.withTimeout(seconds: allowNetwork ? 60 : 10, name: asset.displayName) {
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .exact
            options.isNetworkAccessAllowed = allowNetwork
            options.isSynchronous = false
            let targetSize = CGSize(width: maximumPixelSize, height: maximumPixelSize)
            let request = CancellablePhotosRequest(manager: Self.cachingImageManager)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                let singleShot = SingleShotContinuation(continuation)
                request.bind { singleShot.resume(throwing: CancellationError()) }
                let requestID = Self.cachingImageManager.requestImage(
                    for: photo,
                    targetSize: targetSize,
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    autoreleasepool {
                        if let error = info?[PHImageErrorKey] as? Error {
                            if !allowNetwork && Self.isNetworkAccessRequired(error) {
                                singleShot.resume(throwing: UniversalScanError.networkRequired(asset.displayName))
                            } else if Self.isResourceUnavailable(error) {
                                singleShot.resume(throwing: UniversalScanError.resourceUnavailable(asset.displayName))
                            } else if Self.isDownloadCancelled(error) {
                                singleShot.resume(throwing: UniversalScanError.downloadCancelled(asset.displayName))
                            } else {
                                singleShot.resume(throwing: error)
                            }
                            return
                        }
                        if let isInCloud = info?[PHImageResultIsInCloudKey] as? Bool, isInCloud, !allowNetwork {
                            singleShot.resume(throwing: UniversalScanError.networkRequired(asset.displayName))
                            return
                        }
#if os(macOS)
                        let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
#else
                        let cgImage = Self.orientedPreview(image)
#endif
                        if (info?[PHImageResultIsDegradedKey] as? Bool) == true {
                            if !allowNetwork {
                                if let cgImage {
                                    singleShot.resume(returning: cgImage)
                                } else {
                                    singleShot.resume(throwing: UniversalScanError.networkRequired(asset.displayName))
                                }
                            }
                            return
                        }
                        if let cgImage {
                            singleShot.resume(returning: cgImage)
                        } else {
                            singleShot.resume(throwing: UniversalScanError.inaccessibleAsset(asset.displayName))
                        }
                    }
                }
                request.install(requestID)
            }
            } onCancel: { request.cancel() }
        }
    }

    public func deleteExactAssets(localIdentifiers: [String]) async throws {
        try await deleteSelectedAssets(localIdentifiers: localIdentifiers)
    }

    public func deleteSelectedAssets(localIdentifiers: [String], intent: PhotosRemovalIntent = .suggestedCopies,
                                     reviewedAssets: [UniversalMediaAsset]? = nil) async throws {
        let identifiers = Array(Set(localIdentifiers))
        guard !identifiers.isEmpty else { return }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        guard fetched.count == identifiers.count else {
            throw UniversalScanError.cleanupNotPermitted("Some Photos items changed after review. Scan again before cleanup.")
        }
        if case .suggestedCopies = intent {
            var protectedNames: [String] = []
            fetched.enumerateObjects { asset, _, _ in
                let resources = PHAssetResource.assetResources(for: asset)
                if asset.isFavorite || asset.isHidden || Self.isSharedAsset(asset) ||
                    resources.contains(where: { $0.type == .adjustmentData || $0.type == .adjustmentBasePhoto || $0.type == .adjustmentBaseVideo }) {
                    protectedNames.append(resources.first?.originalFilename ?? asset.localIdentifier)
                }
            }
            guard protectedNames.isEmpty else {
                throw UniversalScanError.cleanupNotPermitted("Protected Photos items must be reviewed individually before removal.")
            }
        }
        if let reviewedAssets {
            let reviewedIDs = Set(reviewedAssets.compactMap { item -> String? in
                if case .photoLibrary(let id) = item.reference { return id }; return nil
            })
            guard reviewedIDs == Set(identifiers), reviewedAssets.count == identifiers.count else { throw UnifiedLibraryError.selectionChanged }
            try LibraryRevisionValidator.validate(reviewedAssets)
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(fetched)
        }
    }

    public func similarityVideoSample(
        for asset: UniversalMediaAsset,
        maximumPixelSize: Int,
        allowNetwork: Bool
    ) async throws -> UniversalVideoSimilaritySample {
        guard case .photoLibrary(let localIdentifier) = asset.reference,
              asset.mediaKind == .video,
              let video = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw UniversalScanError.inaccessibleAsset(asset.displayName)
        }
        // requestAVAsset and frame generation have no deadline of their own; an
        // unresponsive iCloud item must not hold the video pass.
        return try await Self.withTimeout(seconds: allowNetwork ? 90 : 20, name: asset.displayName) {
            let options = PHVideoRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = allowNetwork
            let request = CancellablePhotosRequest()
            let avAsset: AVAsset = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                let singleShot = SingleShotContinuation(continuation)
                request.bind { singleShot.resume(throwing: CancellationError()) }
                let requestID = PHImageManager.default().requestAVAsset(forVideo: video, options: options) { avAsset, _, info in
                    if let error = info?[PHImageErrorKey] as? Error {
                        if !allowNetwork && Self.isNetworkAccessRequired(error) {
                            singleShot.resume(throwing: UniversalScanError.networkRequired(asset.displayName))
                        } else if Self.isResourceUnavailable(error) {
                            singleShot.resume(throwing: UniversalScanError.resourceUnavailable(asset.displayName))
                        } else if Self.isDownloadCancelled(error) {
                            singleShot.resume(throwing: UniversalScanError.downloadCancelled(asset.displayName))
                        } else {
                            singleShot.resume(throwing: error)
                        }
                    } else if let avAsset {
                        singleShot.resume(returning: avAsset)
                    } else if let inCloud = info?[PHImageResultIsInCloudKey] as? Bool, inCloud, !allowNetwork {
                        singleShot.resume(throwing: UniversalScanError.networkRequired(asset.displayName))
                    } else {
                        singleShot.resume(throwing: UniversalScanError.inaccessibleAsset(asset.displayName))
                    }
                }
                    request.install(requestID)
                }
                } onCancel: { request.cancel() }
            return try await UniversalVideoFrameSampler.sample(
                avAsset: avAsset,
                maximumPixelSize: maximumPixelSize
            )
        }
    }

    private static func primaryResource(in resources: [PHAssetResource], mediaType: PHAssetMediaType) -> PHAssetResource? {
        let preferred: [PHAssetResourceType] = mediaType == .video
            ? [.fullSizeVideo, .video, .pairedVideo]
            : [.fullSizePhoto, .photo]
        for type in preferred {
            if let resource = resources.first(where: { $0.type == type }) { return resource }
        }
        return resources.first
    }

    private static func originalResources(
        in resources: [PHAssetResource],
        mediaType: PHAssetMediaType
    ) -> [PHAssetResource] {
        let originalTypes: Set<PHAssetResourceType> = mediaType == .video
            ? [.fullSizeVideo, .video, .pairedVideo, .fullSizePairedVideo]
            : [.fullSizePhoto, .photo, .alternatePhoto, .pairedVideo, .fullSizePairedVideo]
        let originals = resources.filter { originalTypes.contains($0.type) }
        let selected = originals.isEmpty ? Array(resources.prefix(1)) : originals
        return selected.sorted {
            if $0.type.rawValue != $1.type.rawValue { return $0.type.rawValue < $1.type.rawValue }
            return $0.originalFilename.localizedStandardCompare($1.originalFilename) == .orderedAscending
        }
    }

    private static func requestData(
        for resource: PHAssetResource,
        options: PHAssetResourceRequestOptions,
        displayName: String = "",
        allowNetwork: Bool = false,
        dataReceived: @escaping @Sendable (Data) -> Void
    ) async throws {
        let name = displayName.isEmpty ? resource.originalFilename : displayName
        final class RequestBox: @unchecked Sendable {
            private let lock = NSLock()
            private var requestID: PHAssetResourceDataRequestID?
            private var cancelled = false
            private var abandon: (@Sendable () -> Void)?
            func bind(_ abandon: @escaping @Sendable () -> Void) {
                lock.lock(); self.abandon = abandon; let pending = cancelled; lock.unlock()
                if pending { abandon() }
            }
            func install(_ id: PHAssetResourceDataRequestID) {
                lock.lock(); requestID = id; let pending = cancelled; lock.unlock()
                if pending { PHAssetResourceManager.default().cancelDataRequest(id) }
            }
            func cancel() {
                lock.lock(); cancelled = true; let id = requestID; let abandon = self.abandon; lock.unlock()
                if let id { PHAssetResourceManager.default().cancelDataRequest(id) }
                abandon?()
            }
        }
        // Give up only when no data or download progress has arrived for a while.
        let watch = PhotosStallWatch()
        options.progressHandler = { _ in watch.touch() }
        try await withStallTimeout(seconds: allowNetwork ? 60 : 15, name: name, watch: watch) { () async throws -> Void in
        let box = RequestBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let singleShot = SingleShotContinuation(continuation)
                box.bind { singleShot.resume(throwing: CancellationError()) }
                let requestID = PHAssetResourceManager.default().requestData(
                    for: resource,
                    options: options,
                    dataReceivedHandler: { data in watch.touch(); dataReceived(data) },
                    completionHandler: { error in
                        if let error {
                            if !allowNetwork && Self.isNetworkAccessRequired(error) {
                                singleShot.resume(throwing: UniversalScanError.networkRequired(name))
                            } else if Self.isResourceUnavailable(error) {
                                singleShot.resume(throwing: UniversalScanError.resourceUnavailable(name))
                            } else if Self.isDownloadCancelled(error) {
                                singleShot.resume(throwing: UniversalScanError.downloadCancelled(name))
                            } else {
                                singleShot.resume(throwing: error)
                            }
                        } else {
                            singleShot.resume(returning: ())
                        }
                    }
                )
                box.install(requestID)
            }
        } onCancel: {
            box.cancel()
        }
        }
    }

    private static func map(_ status: PHAuthorizationStatus) -> SourceAuthorization {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        case .limited: return .limited
        @unknown default: return .unavailable
        }
    }

    private static func albumMemberships() -> [String: [MediaAlbum]] {
        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        let smartAlbums = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil)
        var membership: [String: [MediaAlbum]] = [:]
        // Recents/All Photos and Recently Added contain (nearly) the whole library: walking
        // them costs one enumeration per asset and gives every item a meaningless album.
        let skippedSubtypes: Set<PHAssetCollectionSubtype> = [.smartAlbumUserLibrary, .smartAlbumRecentlyAdded]
        let processCollection: (PHAssetCollection) -> Void = { collection in
            guard !skippedSubtypes.contains(collection.assetCollectionSubtype) else { return }
            guard let title = collection.localizedTitle, !title.isEmpty else { return }
            let album = MediaAlbum(id: collection.localIdentifier, title: title)
            let members = PHAsset.fetchAssets(in: collection, options: nil)
            members.enumerateObjects { asset, _, _ in membership[asset.localIdentifier, default: []].append(album) }
        }
        userAlbums.enumerateObjects { col, _, _ in processCollection(col) }
        smartAlbums.enumerateObjects { col, _, _ in processCollection(col) }
        return membership
    }

    private static func isSharedAsset(_ asset: PHAsset) -> Bool {
#if os(iOS) || os(macOS)
        return asset.sourceType.contains(.typeCloudShared)
#else
        return false
#endif
    }
}

#if os(iOS)
import CoreImage
import UIKit
private extension PhotoLibrarySourceAdapter {
    private static let sharedCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .priorityRequestLow: true
    ])

    static func orientedPreview(_ image: UIImage?) -> CGImage? {
        guard let image, let cg = image.cgImage else { return nil }
        guard image.imageOrientation != .up else { return cg }
        let orientation: Int32
        switch image.imageOrientation {
        case .up: orientation = 1
        case .upMirrored: orientation = 2
        case .down: orientation = 3
        case .downMirrored: orientation = 4
        case .leftMirrored: orientation = 5
        case .right: orientation = 6
        case .rightMirrored: orientation = 7
        case .left: orientation = 8
        @unknown default: orientation = 1
        }
        let oriented = CIImage(cgImage: cg).oriented(forExifOrientation: orientation)
        return sharedCIContext.createCGImage(oriented, from: oriented.extent)
    }
}
#endif
