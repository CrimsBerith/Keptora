import Foundation

public struct PhysicalExportConfiguration: Sendable {
    public enum OrganizationStructure: String, Sendable, CaseIterable {
        case yearAndMonth = "year_and_month"             // 2026 / 08 / img.jpg
    }
    
    public enum TransferMode: String, Sendable, CaseIterable {
        case copy = "copy"
        case symlink = "symlink"
        case hardlink = "hardlink"
    }
    
    public let destinationURL: URL
    public let structure: OrganizationStructure
    public let transferMode: TransferMode
    public let skipDuplicates: Bool
    
    public init(
        destinationURL: URL,
        structure: OrganizationStructure = .yearAndMonth,
        transferMode: TransferMode = .copy,
        skipDuplicates: Bool = true
    ) {
        self.destinationURL = destinationURL
        self.structure = structure
        self.transferMode = transferMode
        self.skipDuplicates = skipDuplicates
    }
}

public struct PhysicalExportProgress: Sendable {
    public let processedCount: Int
    public let totalCount: Int
    public let bytesTransferred: Int64
    public let currentFilename: String
    public let isCancelled: Bool
}

/// Lossless physical archive exporter that organizes media assets into structured Finder directories.
public enum PhysicalArchiveExporter: Sendable {
    
    public static func export(
        assets: [UniversalMediaAsset],
        config: PhysicalExportConfiguration,
        progress: @escaping @Sendable (PhysicalExportProgress) -> Void
    ) async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: config.destinationURL, withIntermediateDirectories: true)
        
        var processed = 0
        var totalBytes: Int64 = 0
        let total = assets.count

        func pathExistsIncludingDanglingSymlink(_ url: URL) -> Bool {
            fileManager.fileExists(atPath: url.path) ||
                (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
        }
        
        let yearFormatter = DateFormatter()
        yearFormatter.dateFormat = "yyyy"
        yearFormatter.locale = Locale(identifier: "en_US_POSIX")
        
        let monthFormatter = DateFormatter()
        monthFormatter.dateFormat = "MM - MMMM"
        monthFormatter.locale = Locale(identifier: "en_US_POSIX")
        
        for asset in assets {
            try Task.checkCancellation()
            
            guard case .file(let sourceURL) = asset.reference else {
                processed += 1
                if processed % 5 == 0 || processed == total {
                    progress(PhysicalExportProgress(
                        processedCount: processed,
                        totalCount: total,
                        bytesTransferred: totalBytes,
                        currentFilename: asset.displayName,
                        isCancelled: false
                    ))
                }
                continue
            }
            
            // Build subpath
            let resolvedDate = asset.context?.captureDate ?? asset.creationDate ?? asset.modificationDate
            let targetSubdir: URL
            switch config.structure {
            case .yearAndMonth:
                if let resolvedDate {
                    targetSubdir = config.destinationURL
                        .appendingPathComponent(yearFormatter.string(from: resolvedDate))
                        .appendingPathComponent(monthFormatter.string(from: resolvedDate))
                } else {
                    targetSubdir = config.destinationURL.appendingPathComponent("Unknown Date")
                }
            }
            
            try fileManager.createDirectory(at: targetSubdir, withIntermediateDirectories: true)
            var targetFile = targetSubdir.appendingPathComponent(sourceURL.lastPathComponent)
            
            if pathExistsIncludingDanglingSymlink(targetFile) {
                var isExactDuplicate = false
                if config.skipDuplicates,
                   let srcAttr = try? fileManager.attributesOfItem(atPath: sourceURL.path),
                   let dstAttr = try? fileManager.attributesOfItem(atPath: targetFile.path) {
                    let srcSize = srcAttr[.size] as? Int64 ?? (srcAttr[.size] as? NSNumber)?.int64Value ?? -1
                    let dstSize = dstAttr[.size] as? Int64 ?? (dstAttr[.size] as? NSNumber)?.int64Value ?? -2
                    if srcSize == dstSize {
                        if let srcHash = try? await StreamingSHA256.file(at: sourceURL, progress: { _ in }),
                           let dstHash = try? await StreamingSHA256.file(at: targetFile, progress: { _ in }),
                           srcHash.digest == dstHash.digest {
                            isExactDuplicate = true
                        }
                    }
                }
                
                if config.skipDuplicates && isExactDuplicate {
                    processed += 1
                    if processed % 5 == 0 || processed == total {
                        progress(PhysicalExportProgress(
                            processedCount: processed,
                            totalCount: total,
                            bytesTransferred: totalBytes,
                            currentFilename: asset.displayName,
                            isCancelled: false
                        ))
                    }
                    continue
                } else {
                    // Different file or skipDuplicates disabled: generate unique destination name to avoid collision
                    let baseName = sourceURL.deletingPathExtension().lastPathComponent
                    let ext = sourceURL.pathExtension
                    var counter = 1
                    while pathExistsIncludingDanglingSymlink(targetFile) {
                        let newName = ext.isEmpty ? "\(baseName)_\(counter)" : "\(baseName)_\(counter).\(ext)"
                        targetFile = targetSubdir.appendingPathComponent(newName)
                        counter += 1
                    }
                }
            }
            
            // Transfer with graceful fallbacks
            switch config.transferMode {
            case .copy:
                try fileManager.copyItem(at: sourceURL, to: targetFile)
            case .symlink:
                try fileManager.createSymbolicLink(at: targetFile, withDestinationURL: sourceURL)
            case .hardlink:
                do {
                    try fileManager.linkItem(at: sourceURL, to: targetFile)
                } catch {
                    // Fallback to copy if hardlink fails (e.g. cross-volume link EXDEV or unsupported filesystem)
                    try fileManager.copyItem(at: sourceURL, to: targetFile)
                }
            }
            
            processed += 1
            totalBytes += (asset.byteCount ?? 0)
            
            // Emit progress throttled to avoid main-thread dispatch saturation
            if processed % 5 == 0 || processed == total {
                progress(PhysicalExportProgress(
                    processedCount: processed,
                    totalCount: total,
                    bytesTransferred: totalBytes,
                    currentFilename: asset.displayName,
                    isCancelled: false
                ))
            }
        }
    }
}
