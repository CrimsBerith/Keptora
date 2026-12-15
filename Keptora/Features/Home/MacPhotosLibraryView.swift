import KeptoraCore
import AppKit
@preconcurrency import AVFoundation
import ImageIO
import Photos
import SwiftUI


// Thumbnail loading shared by the library grid. The old Photos-only library screen that used
// to live in this file was replaced by MacArchiveView.

struct MacPhotosThumbnail: View {
    let asset: UniversalMediaAsset
    var pixelSize: CGFloat = 512
    var fit = false
    var allowNetwork = false
    @State private var image: NSImage?
    @State private var finished = false
    private static let cachingManager = PHCachingImageManager()
    static func clearPhotoKitCache() { cachingManager.stopCachingImagesForAllAssets() }
    /// Full-size previews (inspector, compare) have their own small cache so a few of them can't push
    /// hundreds of grid thumbnails out.
    private var cache: MacArchiveThumbnailCache { pixelSize > 512 ? .large : .shared }
    private var cacheKey: String { "\(asset.id)|\(asset.modificationDate?.timeIntervalSince1970 ?? asset.creationDate?.timeIntervalSince1970 ?? 0)|\(asset.fileRevision?.changeToken ?? "")|\(pixelSize)|\(fit)|\(allowNetwork)" }
    var body: some View {
        // The flexible background sets the size; a filled image in an overlay can't widen the cell past its column.
        Color.secondary.opacity(0.10).overlay {
            if let image {
                if fit { Image(nsImage: image).resizable().scaledToFit() }
                else { Image(nsImage: image).resizable().scaledToFill() }
            } else if !finished { ProgressView() }
            else { Label("Preview unavailable", systemImage: asset.mediaKind == .video ? "video.slash" : "photo").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
        .task(id: cacheKey) {
            if let cached = cache.get(cacheKey) {
                self.image = cached
                self.finished = true
                return
            }
            await load()
        }
    }
    private func load() async {
        image = nil; finished = false
        defer {
            if !Task.isCancelled {
                finished = true
                if let image { cache.store(image, key: cacheKey) }
            }
        }
        if let cached = cache.get(cacheKey) { image = cached; return }
        if case .file(let url) = asset.reference {
            do { try await FolderSourceAdapter(rootURL: url.deletingLastPathComponent(), cleanupAvailable: false).prepareForAccess(url, allowNetwork: allowNetwork) }
            catch { return }
            if asset.mediaKind == .video {
                let size = pixelSize
                // Through the same gate as photos: a grid of videos otherwise starts dozens of decoders at once.
                let work = Task.detached(priority: .utility) { () -> CGImage? in
                    try? await MediaWorkGate.thumbnails.withPermit {
                        guard !Task.isCancelled else { return nil as CGImage? }
                        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                        generator.appliesPreferredTrackTransform = true
                        generator.maximumSize = CGSize(width: size, height: size)
                        return await withTaskCancellationHandler {
                            try? await generator.image(at: CMTime(seconds: 0, preferredTimescale: 600)).image
                        } onCancel: { generator.cancelAllCGImageGeneration() }
                    }
                }
                let cgImage = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                if let cgImage, !Task.isCancelled { image = NSImage(cgImage: cgImage, size: .zero) }
            } else {
                let size = pixelSize
                // Decode off the main actor as CGImage; NSImage is only Sendable from macOS 14.
                let work = Task.detached(priority: .utility) { () -> CGImage? in
                    try? await MediaWorkGate.thumbnails.withPermit {
                        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceThumbnailMaxPixelSize: Int(size),
                                kCGImageSourceCreateThumbnailWithTransform: true
                              ] as CFDictionary) else { return nil as CGImage? }
                        return cg
                    }
                }
                let decoded = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                if let decoded, !Task.isCancelled { image = NSImage(cgImage: decoded, size: .zero) }
            }
            return
        }
        guard case .photoLibrary(let identifier) = asset.reference else { return }
        let photo: PHAsset?
        if let cached = MacPHAssetCache.shared.get(identifier) {
            photo = cached
        } else {
            let fetched = await Task.detached(priority: .userInitiated) {
                PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
            }.value
            if let fetched { MacPHAssetCache.shared.set(identifier, asset: fetched) }
            photo = fetched
        }
        guard let photo else { return }
        let request = MacArchiveImageRequest(manager: Self.cachingManager)
        let decoded: NSImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.bind(continuation)
                let options = PHImageRequestOptions(); options.deliveryMode = .highQualityFormat
                options.resizeMode = .fast; options.isNetworkAccessAllowed = allowNetwork
                let id = Self.cachingManager.requestImage(for: photo, targetSize: NSSize(width: pixelSize, height: pixelSize),
                    contentMode: fit ? .aspectFit : .aspectFill, options: options) { value, info in
                        let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                        let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                        let failed = info?[PHImageErrorKey] != nil
                        let localCloud = !allowNetwork && (info?[PHImageResultIsInCloudKey] as? Bool) == true
                        if degraded && !cancelled && !failed && !localCloud { return }
                        request.resume { continuation.resume(returning: value) }
                    }
                request.install(id)
            }
        } onCancel: { request.cancel() }
        if !Task.isCancelled { image = decoded }
    }
}
private final class MacPHAssetCache: @unchecked Sendable {
    static let shared = MacPHAssetCache()
    private let cache = NSCache<NSString, PHAsset>()
    private init() { cache.countLimit = 4000 }
    func get(_ id: String) -> PHAsset? { cache.object(forKey: id as NSString) }
    func set(_ id: String, asset: PHAsset) { cache.setObject(asset, forKey: id as NSString) }
}
final class MacArchiveThumbnailCache: @unchecked Sendable {
    static let shared = MacArchiveThumbnailCache(countLimit: 1500, totalCostLimit: 256 * 1_048_576)
    static let large = MacArchiveThumbnailCache(countLimit: 16, totalCostLimit: 160 * 1_048_576)
    static func clearAll() { shared.clear(); large.clear() }
    private let cache = NSCache<NSString, NSImage>()
    private init(countLimit: Int, totalCostLimit: Int) { cache.totalCostLimit = totalCostLimit; cache.countLimit = countLimit }
    func get(_ key: String) -> NSImage? { cache.object(forKey: key as NSString) }
    func store(_ image: NSImage, key: String) {
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let cost = cg.map { $0.bytesPerRow * $0.height } ?? Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }
    func clear() { cache.removeAllObjects() }
}
private final class MacArchiveImageRequest: @unchecked Sendable {
    private let lock = NSLock()
    private let manager: PHImageManager
    private var id = PHInvalidImageRequestID
    private var cancelled = false
    private var resumed = false
    private var continuation: CheckedContinuation<NSImage?, Never>?

    init(manager: PHImageManager) { self.manager = manager }

    func bind(_ continuation: CheckedContinuation<NSImage?, Never>) {
        lock.lock()
        let cancelNow = cancelled
        if !cancelNow { self.continuation = continuation }
        lock.unlock()
        if cancelNow { continuation.resume(returning: nil) }
    }

    func install(_ value: PHImageRequestID) {
        lock.lock(); id = value; let cancelNow = cancelled; lock.unlock()
        if cancelNow { manager.cancelImageRequest(value) }
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let value = id
        let continuation = resumed ? nil : self.continuation
        resumed = true
        self.continuation = nil
        lock.unlock()
        if value != PHInvalidImageRequestID { manager.cancelImageRequest(value) }
        continuation?.resume(returning: nil)
    }
    func resume(_ operation: () -> Void) {
        lock.lock(); let shouldResume = !resumed; resumed = true; continuation = nil; lock.unlock()
        if shouldResume { operation() }
    }
}
