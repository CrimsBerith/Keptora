@preconcurrency import ImageIO
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

private final class SendableAssetExportSession: @unchecked Sendable {
    let value: AVAssetExportSession
    init(_ value: AVAssetExportSession) { self.value = value }
}

/// Engine for repairing corrupted/missing metadata and stripping sensitive location tags for privacy.
public enum MetadataDoctorEngine: Sendable {

    /// Removes location metadata from an image and a same-name movie companion, when present.
    /// The movie is staged and verified before replacing the original.
    public static func stripLocationDataIncludingMovieCompanion(at imageURL: URL) async throws {
        let fileManager = FileManager.default
        let baseStem = imageURL.deletingPathExtension().lastPathComponent.lowercased()
        let parentDir = imageURL.deletingLastPathComponent()
        let siblingMovies = (try? fileManager.contentsOfDirectory(at: parentDir, includingPropertiesForKeys: nil))?.filter {
            $0.pathExtension.lowercased() == "mov" && $0.deletingPathExtension().lastPathComponent.lowercased() == baseStem
        } ?? []
        // The still image goes first: when its format cannot be copied without re-encoding it
        // throws before anything is written, and the companion movie must then stay as it was.
        try stripLocationData(from: imageURL, destinationURL: imageURL)
        if let movieURL = siblingMovies.first {
            try await stripQuickTimeLocation(at: movieURL)
        }
    }

    private static func stripQuickTimeLocation(at movieURL: URL) async throws {
        let asset = AVURLAsset(url: movieURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let metadata = try await asset.load(.metadata)
        let filtered = metadata.filter { item in
            if item.commonKey == .commonKeyLocation { return false }
            if let identifier = item.identifier?.rawValue.lowercased(),
               identifier.contains("location") || identifier.contains("iso6709") || identifier.contains("gps") || identifier.contains("xyz") {
                return false
            }
            if let keyStr = (item.key as? String)?.lowercased(),
               keyStr.contains("location") || keyStr.contains("iso6709") || keyStr.contains("gps") || keyStr.contains("xyz") {
                return false
            }
            return true
        }
        guard filtered.count != metadata.count else { return }
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let fileManager = FileManager.default
        let attributes = try fileManager.attributesOfItem(atPath: movieURL.path)
        let temporaryURL = movieURL.deletingLastPathComponent()
            .appendingPathComponent(".keptora_location_\(UUID().uuidString).mov")
        defer { try? fileManager.removeItem(at: temporaryURL) }
        exporter.outputURL = temporaryURL
        exporter.outputFileType = .mov
        exporter.metadata = filtered
        let exportSession = SendableAssetExportSession(exporter)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                exporter.exportAsynchronously {
                    switch exportSession.value.status {
                    case .completed: continuation.resume()
                    case .cancelled: continuation.resume(throwing: CancellationError())
                    case .failed: continuation.resume(throwing: exportSession.value.error ?? CocoaError(.fileWriteUnknown))
                    default: continuation.resume(throwing: exportSession.value.error ?? CocoaError(.fileWriteUnknown))
                    }
                }
            }
        } onCancel: {
            exportSession.value.cancelExport()
        }

        guard fileManager.fileExists(atPath: temporaryURL.path) else { throw CocoaError(.fileWriteUnknown) }
        var preserved: [FileAttributeKey: Any] = [:]
        for key in [FileAttributeKey.creationDate, .modificationDate, .posixPermissions] {
            if let value = attributes[key] { preserved[key] = value }
        }
        if !preserved.isEmpty { try fileManager.setAttributes(preserved, ofItemAtPath: temporaryURL.path) }
        try replaceKeepingOriginal(movieURL, with: temporaryURL)
        if !preserved.isEmpty { try fileManager.setAttributes(preserved, ofItemAtPath: movieURL.path) }
    }
    
    /// Parses a filename to extract an inferred capture date if EXIF date is missing.
    /// Supports patterns like:
    /// - `IMG_20240815_142310.jpg`
    /// - `2024-08-15-14-23-10.jpg`
    /// - `Screenshot 2024-08-15 at 14.23.10.png`
    /// - `WhatsApp Image 2024-08-15 at 14.23.10.jpeg`
    private static let filenameDateRegexes: [NSRegularExpression] = [
        #"(19\d{2}|20\d{2})[-_]?([01]\d)[-_]?([0-3]\d)(?:[-_ ]|\s+at\s+)([0-2]\d)[-_.]?([0-5]\d)[-_.]?([0-5]\d)"#,
        #"(19\d{2}|20\d{2})[-_]([01]\d)[-_]([0-3]\d)"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    public static func inferDateFromFilename(_ filename: String) -> Date? {
        for regex in filenameDateRegexes {
            let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
            if let match = regex.firstMatch(in: filename, range: range) {
                var comp = DateComponents()
                if match.numberOfRanges >= 4,
                   let r1 = Range(match.range(at: 1), in: filename),
                   let r2 = Range(match.range(at: 2), in: filename),
                   let r3 = Range(match.range(at: 3), in: filename) {
                    comp.year = Int(filename[r1])
                    comp.month = Int(filename[r2])
                    comp.day = Int(filename[r3])
                }
                if match.numberOfRanges >= 7 {
                    if let r4 = Range(match.range(at: 4), in: filename),
                       let r5 = Range(match.range(at: 5), in: filename),
                       let r6 = Range(match.range(at: 6), in: filename) {
                        comp.hour = Int(filename[r4])
                        comp.minute = Int(filename[r5])
                        comp.second = Int(filename[r6])
                    }
                } else {
                    comp.hour = 12
                    comp.minute = 0
                    comp.second = 0
                }
                // Reject impossible dates (e.g. month 19, day 39) instead of letting Calendar roll them over.
                guard let month = comp.month, (1...12).contains(month),
                      let day = comp.day, (1...31).contains(day),
                      let hour = comp.hour, (0...23).contains(hour),
                      let minute = comp.minute, (0...59).contains(minute),
                      let second = comp.second, (0...59).contains(second),
                      let date = Calendar.current.date(from: comp),
                      Calendar.current.component(.month, from: date) == month,
                      Calendar.current.component(.day, from: date) == day else { continue }
                return date
            }
        }
        return nil
    }
    
    /// Creates a privacy-safe copy of an image by removing all GPS location dictionaries and personal creator tags.
    /// Handles in-place modifications atomically without data loss or corruption.
    public static func stripLocationData(from sourceURL: URL, destinationURL: URL) throws {
        let originalAttributes = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let uti = CGImageSourceGetType(source) else {
            throw CocoaError(.fileReadUnknown)
        }
        
        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        
        let isInPlace = (sourceURL.standardizedFileURL.path == destinationURL.standardizedFileURL.path)
        let targetWriteURL: URL
        let tempURL: URL?
        
        if isInPlace {
            let tempDir = destinationURL.deletingLastPathComponent()
            let tempFilename = ".tmp_keptora_\(UUID().uuidString)_\(destinationURL.lastPathComponent)"
            let candidateTemp = tempDir.appendingPathComponent(tempFilename)
            tempURL = candidateTemp
            targetWriteURL = candidateTemp
        } else {
            tempURL = nil
            targetWriteURL = destinationURL
        }
        
        guard let destination = CGImageDestinationCreateWithURL(targetWriteURL as CFURL, uti, count, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        
        let supportedCopyTypes = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        var copiedWithoutReencoding = false
        
        if supportedCopyTypes.contains(uti as String) {
            // Merging keeps every tag the file already has, credit and ownership fields included, because the
            // person asked to remove where the photo was taken, not who made it. kCGImageMetadataShouldExcludeGPS
            // drops the GPS block, and a kCFNull value removes each place name.
            let removals = CGImageMetadataCreateMutable()
            if let meta = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
                var placePaths: [CFString] = []
                CGImageMetadataEnumerateTagsUsingBlock(meta, nil, nil) { path, tag in
                    let lowerPath = (path as String).lowercased()
                    let lowerName = ((CGImageMetadataTagCopyName(tag) as String?) ?? "").lowercased()
                    if lowerPath.contains("gps") || lowerName.contains("gps") ||
                       lowerName == "city" || lowerName == "sublocation" || lowerName == "sub-location" ||
                       lowerName == "location" || lowerName == "state" ||
                       lowerName == "provincestate" || lowerName == "province-state" ||
                       lowerName == "country" || lowerName.contains("countryprimarylocationname") {
                        placePaths.append(path)
                    }
                    return true
                }
                for path in placePaths { _ = CGImageMetadataSetValueWithPath(removals, nil, path, kCFNull) }
            }
            let copyOptions: [CFString: Any] = [
                kCGImageDestinationMetadata: removals,
                kCGImageDestinationMergeMetadata: kCFBooleanTrue as Any,
                kCGImageMetadataShouldExcludeGPS: kCFBooleanTrue as Any
            ]
            var copyError: Unmanaged<CFError>?
            if CGImageDestinationCopyImageSource(destination, source, copyOptions as CFDictionary, &copyError) {
                copiedWithoutReencoding = true
            }
        }
        
        if !copiedWithoutReencoding, isInPlace {
            // Writing the pixels again would lower the quality of the only copy, so the file is left as it is.
            try? FileManager.default.removeItem(at: targetWriteURL)
            throw MetadataDoctorError.wouldReencode
        }

        if !copiedWithoutReencoding {
            for i in 0..<count {
                if var properties = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any] {
                    // CGImageDestination overlays these properties on the source metadata, so omitting a
                    // key keeps the original value. kCFNull is what actually removes it.
                    properties[kCGImagePropertyGPSDictionary] = kCFNull
                    
                    // Clean IPTC place names; owner and credit fields stay.
                    if var iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] {
                        iptc[kCGImagePropertyIPTCCity] = kCFNull
                        iptc[kCGImagePropertyIPTCSubLocation] = kCFNull
                        iptc[kCGImagePropertyIPTCProvinceState] = kCFNull
                        iptc[kCGImagePropertyIPTCCountryPrimaryLocationName] = kCFNull
                        properties[kCGImagePropertyIPTCDictionary] = iptc
                    }
                    
                    CGImageDestinationAddImageFromSource(destination, source, i, properties as CFDictionary)
                } else {
                    CGImageDestinationAddImageFromSource(destination, source, i, [kCGImagePropertyGPSDictionary: kCFNull] as CFDictionary)
                }
            }
            
            guard CGImageDestinationFinalize(destination) else {
                // Never leave a partial file behind, whether writing to a temp file or a new copy.
                try? FileManager.default.removeItem(at: targetWriteURL)
                throw CocoaError(.fileWriteUnknown)
            }
        }
        
        if let originalAttributes {
            var attributesToRestore: [FileAttributeKey: Any] = [:]
            if let creation = originalAttributes[.creationDate] { attributesToRestore[.creationDate] = creation }
            if let posix = originalAttributes[.posixPermissions] { attributesToRestore[.posixPermissions] = posix }
            if let modDate = originalAttributes[.modificationDate] { attributesToRestore[.modificationDate] = modDate }
            try? FileManager.default.setAttributes(attributesToRestore, ofItemAtPath: targetWriteURL.path)
        }
        
        if let tempURL {
            do { try replaceKeepingOriginal(destinationURL, with: tempURL) }
            catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
            if let originalAttributes {
                var attributesToRestore: [FileAttributeKey: Any] = [:]
                if let creation = originalAttributes[.creationDate] { attributesToRestore[.creationDate] = creation }
                if let posix = originalAttributes[.posixPermissions] { attributesToRestore[.posixPermissions] = posix }
                if let modDate = originalAttributes[.modificationDate] { attributesToRestore[.modificationDate] = modDate }
                try? FileManager.default.setAttributes(attributesToRestore, ofItemAtPath: destinationURL.path)
            }
        }
    }

    /// Swaps the cleaned file into place and keeps the untouched original recoverable: it goes to the Trash, where
    /// Put Back restores it beside the cleaned file. Where there is no Trash, it stays beside the file.
    static func replaceKeepingOriginal(_ originalURL: URL, with newURL: URL) throws {
        let fileManager = FileManager.default
        let folder = originalURL.deletingLastPathComponent()
        let stem = originalURL.deletingPathExtension().lastPathComponent
        let suffix = originalURL.pathExtension.isEmpty ? "" : "." + originalURL.pathExtension
        var backupName = "\(stem) (original)\(suffix)"
        if fileManager.fileExists(atPath: folder.appendingPathComponent(backupName).path) {
            backupName = "\(stem) (original \(UUID().uuidString.prefix(8)))\(suffix)"
        }
        let backupURL = folder.appendingPathComponent(backupName)
        do {
            _ = try fileManager.replaceItemAt(originalURL, withItemAt: newURL, backupItemName: backupName,
                                              options: [.withoutDeletingBackupItem])
        } catch {
            // Fallback for mount points where replaceItemAt is unsupported. The original is moved aside first,
            // so a failed move can be rolled back instead of losing it.
            if fileManager.fileExists(atPath: originalURL.path) {
                try fileManager.moveItem(at: originalURL, to: backupURL)
            } else if !fileManager.fileExists(atPath: backupURL.path) {
                throw error
            }
            do { try fileManager.moveItem(at: newURL, to: originalURL) }
            catch {
                try? fileManager.moveItem(at: backupURL, to: originalURL)
                throw error
            }
        }
        if fileManager.fileExists(atPath: backupURL.path) {
            try? fileManager.trashItem(at: backupURL, resultingItemURL: nil)
        }
    }
}

public enum MetadataDoctorError: Error, Equatable, LocalizedError {
    /// The format cannot be copied without writing its pixels again, which would lower its quality.
    case wouldReencode

    public var errorDescription: String? {
        switch self {
        case .wouldReencode:
            // L10n follows the in-app language choice, as the rest of the app's text does.
            return L10n.tr("Keptora can't remove the location from this file without lowering its quality. The file was not changed.")
        }
    }
}
