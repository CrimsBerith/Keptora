import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public struct LibrarySource: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case photos
        case folder
        case externalVolume
        case fileProvider
    }

    public let id: String
    public let kind: Kind
    public let displayName: String

    public init(id: String, kind: Kind, displayName: String) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
    }

    public static let photos = LibrarySource(
        id: "photos-system-library",
        kind: .photos,
        displayName: "Apple Photos"
    )
}

public enum CleanupExecutionMode: String, Codable, Sendable {
    case unavailable
    case folderQuarantine
    case photosRecentlyDeleted
}

public struct PlatformCapabilities: Hashable, Codable, Sendable {
    public let exactScan: Bool
    public let similarityReview: Bool
    public let cleanupMode: CleanupExecutionMode
    public let canRestoreInApp: Bool
    public let mayRequireNetworkDownload: Bool
    public let canRevealInFileBrowser: Bool

    public init(
        exactScan: Bool,
        similarityReview: Bool,
        cleanupMode: CleanupExecutionMode,
        canRestoreInApp: Bool,
        mayRequireNetworkDownload: Bool,
        canRevealInFileBrowser: Bool
    ) {
        self.exactScan = exactScan
        self.similarityReview = similarityReview
        self.cleanupMode = cleanupMode
        self.canRestoreInApp = canRestoreInApp
        self.mayRequireNetworkDownload = mayRequireNetworkDownload
        self.canRevealInFileBrowser = canRevealInFileBrowser
    }

    public static let photos = PlatformCapabilities(
        exactScan: true,
        similarityReview: true,
        cleanupMode: .photosRecentlyDeleted,
        canRestoreInApp: false,
        mayRequireNetworkDownload: true,
        canRevealInFileBrowser: false
    )
}

public enum MediaAssetReference: Hashable, Codable, Sendable {
    case file(URL)
    case photoLibrary(localIdentifier: String)
}

public enum UniversalMediaKind: String, Codable, Sendable {
    case image
    case video
}

public struct UniversalMediaAsset: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let sourceID: String
    public let reference: MediaAssetReference
    public let displayName: String
    public let mediaKind: UniversalMediaKind
    public let byteCount: Int64?
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let duration: TimeInterval?
    public let creationDate: Date?
    public let modificationDate: Date?
    public let fileRevision: LibraryFileRevision?
    public let isFavorite: Bool
    public let isHidden: Bool
    public let hasAdjustments: Bool
    public let isSharedLibraryAsset: Bool
    public let hasAlbumMembership: Bool
    public let context: MediaContext?
    public let requiresNetwork: Bool

    public init(
        id: String,
        sourceID: String,
        reference: MediaAssetReference,
        displayName: String,
        mediaKind: UniversalMediaKind,
        byteCount: Int64? = nil,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        duration: TimeInterval? = nil,
        creationDate: Date? = nil,
        modificationDate: Date? = nil,
        isFavorite: Bool = false,
        isHidden: Bool = false,
        hasAdjustments: Bool = false,
        isSharedLibraryAsset: Bool = false,
        hasAlbumMembership: Bool = false,
        requiresNetwork: Bool = false,
        context: MediaContext? = nil,
        fileRevision: LibraryFileRevision? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.reference = reference
        self.displayName = displayName
        self.mediaKind = mediaKind
        self.byteCount = byteCount
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.duration = duration
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.hasAdjustments = hasAdjustments
        self.isSharedLibraryAsset = isSharedLibraryAsset
        self.hasAlbumMembership = hasAlbumMembership
        self.requiresNetwork = requiresNetwork
        self.context = context
        self.fileRevision = fileRevision
    }

    public var isProtectedFromGlobalSelection: Bool {
        isFavorite || isHidden || hasAdjustments || isSharedLibraryAsset
    }

    public func with(
        id: String? = nil,
        sourceID: String? = nil,
        reference: MediaAssetReference? = nil,
        displayName: String? = nil,
        mediaKind: UniversalMediaKind? = nil,
        byteCount: Int64?? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        duration: TimeInterval?? = nil,
        creationDate: Date?? = nil,
        modificationDate: Date?? = nil,
        isFavorite: Bool? = nil,
        isHidden: Bool? = nil,
        hasAdjustments: Bool? = nil,
        isSharedLibraryAsset: Bool? = nil,
        hasAlbumMembership: Bool? = nil,
        requiresNetwork: Bool? = nil,
        context: MediaContext?? = nil,
        fileRevision: LibraryFileRevision?? = nil
    ) -> UniversalMediaAsset {
        UniversalMediaAsset(
            id: id ?? self.id,
            sourceID: sourceID ?? self.sourceID,
            reference: reference ?? self.reference,
            displayName: displayName ?? self.displayName,
            mediaKind: mediaKind ?? self.mediaKind,
            byteCount: byteCount != nil ? byteCount! : self.byteCount,
            pixelWidth: pixelWidth ?? self.pixelWidth,
            pixelHeight: pixelHeight ?? self.pixelHeight,
            duration: duration != nil ? duration! : self.duration,
            creationDate: creationDate != nil ? creationDate! : self.creationDate,
            modificationDate: modificationDate != nil ? modificationDate! : self.modificationDate,
            isFavorite: isFavorite ?? self.isFavorite,
            isHidden: isHidden ?? self.isHidden,
            hasAdjustments: hasAdjustments ?? self.hasAdjustments,
            isSharedLibraryAsset: isSharedLibraryAsset ?? self.isSharedLibraryAsset,
            hasAlbumMembership: hasAlbumMembership ?? self.hasAlbumMembership,
            requiresNetwork: requiresNetwork ?? self.requiresNetwork,
            context: context != nil ? context! : self.context,
            fileRevision: fileRevision != nil ? fileRevision! : self.fileRevision
        )
    }
}

public struct UniversalExactFingerprint: Hashable, Codable, Sendable {
    public let algorithm: String
    public let digest: String
    public let byteCount: Int64

    public init(algorithm: String = "sha256-v1", digest: String, byteCount: Int64) {
        self.algorithm = algorithm
        self.digest = digest
        self.byteCount = byteCount
    }

    /// Exact grouping records "unique:<id>" for items with no same-size partner instead of hashing them.
    /// Such a value names no content, so it cannot be compared with a measured digest.
    public static let unmeasuredPrefix = "unique:"
    public var isUnmeasured: Bool { digest.hasPrefix(Self.unmeasuredPrefix) }

    /// Whether a fresh measurement still matches what was reviewed. A placeholder can only vouch for the size it recorded.
    public func matchesReviewed(_ reviewed: UniversalExactFingerprint) -> Bool {
        guard reviewed.isUnmeasured else { return self == reviewed }
        return reviewed.byteCount <= 0 || byteCount <= 0 || reviewed.byteCount == byteCount
    }
}

public enum UniversalKeeperPolicy: Sendable {
    /// Evaluates which asset is superior as the preserved keeper.
    /// Returns true if `lhs` is preferred over `rhs`.
    public static func prefersAsKeeper(_ lhs: UniversalMediaAsset, _ rhs: UniversalMediaAsset) -> Bool {
        // 1. User intent & protection flags (Favorites, edits, album placement)
        let lhsScore = qualityScore(for: lhs)
        let rhsScore = qualityScore(for: rhs)
        if lhsScore != rhsScore {
            return lhsScore > rhsScore
        }

        // 1b. Real camera photos preferred over screenshots
        let lhsScreenshot = lhs.context?.isScreenshot ?? false
        let rhsScreenshot = rhs.context?.isScreenshot ?? false
        if lhsScreenshot != rhsScreenshot {
            return !lhsScreenshot
        }
        
        // 2. Higher Resolution (Total Megapixels)
        let lhsPixels = Int64(max(0, lhs.pixelWidth)) * Int64(max(0, lhs.pixelHeight))
        let rhsPixels = Int64(max(0, rhs.pixelWidth)) * Int64(max(0, rhs.pixelHeight))
        if lhsPixels != rhsPixels {
            return lhsPixels > rhsPixels
        }
        
        // 3. Higher File Size / Fidelity (Uncompressed / Less lossy compression)
        let lhsBytes = lhs.byteCount ?? 0
        let rhsBytes = rhs.byteCount ?? 0
        if lhsBytes != rhsBytes {
            return lhsBytes > rhsBytes
        }
        
        // 4. Video duration (prefer full uncut version; total order across nil/non-finite)
        let lhsBucket: Int64 = if let d = lhs.duration, d.isFinite {
            Int64((min(max(0, d), 1e12) * 10.0).rounded())
        } else { -1 }
        let rhsBucket: Int64 = if let d = rhs.duration, d.isFinite {
            Int64((min(max(0, d), 1e12) * 10.0).rounded())
        } else { -1 }
        if lhsBucket != rhsBucket {
            return lhsBucket > rhsBucket
        }
        
        // 5. Earliest creation date (original authentic capture)
        let lhsDate = lhs.creationDate ?? lhs.modificationDate ?? .distantFuture
        let rhsDate = rhs.creationDate ?? rhs.modificationDate ?? .distantFuture
        if lhsDate != rhsDate {
            return lhsDate < rhsDate
        }
        
        // 6. Stable alphabetical tie-breaker
        let nameOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
        if nameOrder != .orderedSame {
            return nameOrder == .orderedAscending
        }
        return lhs.id < rhs.id
    }

    public static func qualityScore(for asset: UniversalMediaAsset) -> Int {
        var score = 0
        if asset.isFavorite { score += 10_000 }
        if asset.hasAdjustments { score += 5_000 }
        if asset.isSharedLibraryAsset { score += 2_000 }
        // Hidden items are already protected from selection, so they never need a bonus to stay.
        // A small penalty keeps the visible copy as the keeper; a bonus made the hidden copy win
        // and put the visible one up for removal.
        if asset.isHidden { score -= 1 }
        if asset.context?.isScreenshot == true { score -= 3_000 }
        
        return score
    }
}

public struct UniversalExactGroup: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let digest: String
    public let assets: [UniversalMediaAsset]
    public let keeperID: String

    public init(digest: String, assets: [UniversalMediaAsset], keeperID: String? = nil) {
        let ordered = assets.sorted(by: UniversalKeeperPolicy.prefersAsKeeper)
        self.id = "exact:\(digest)"
        self.digest = digest
        self.assets = ordered
        self.keeperID = keeperID ?? ordered.first?.id ?? ""
    }

    public var keeper: UniversalMediaAsset? { assets.first { $0.id == keeperID } }
    public var safeCopies: [UniversalMediaAsset] {
        assets.filter { $0.id != keeperID && !$0.isProtectedFromGlobalSelection }
    }
    /// A file with more than one hard link keeps its bytes until every link is gone, so removing
    /// one of its links frees nothing and is not counted.
    public var reclaimableBytes: Int64 {
        safeCopies.reduce(0) { total, item in
            (item.fileRevision?.linkCount ?? 1) > 1 ? total : total + (item.byteCount ?? 0)
        }
    }

    /// Hard links to one file are one physical copy. Keeps the first entry of each physical file, in
    /// keeper order, so two links to the same inode are never offered against each other.
    /// Items without a recorded file identity (Photos items) are all kept.
    public static func distinctPhysicalCopies(_ assets: [UniversalMediaAsset]) -> [UniversalMediaAsset] {
        var seen = Set<String>()
        return assets.sorted(by: UniversalKeeperPolicy.prefersAsKeeper).filter { item in
            guard case .file = item.reference, let identity = item.fileRevision?.physicalIdentity else { return true }
            return seen.insert(identity).inserted
        }
    }
}

public struct UniversalSimilarityGroup: Identifiable, Hashable, Codable, Sendable {
    public enum Strength: String, Codable, Sendable { case verySimilar, similar }
    public let strength: Strength?

    public let id: String
    public let assets: [UniversalMediaAsset]
    /// The largest distance seen while the group formed. Its unit depends on `mediaKind` and
    /// on the analyzer that made the group, so compare it only with groups of the same kind:
    /// photo groups store the largest pairwise distance divided by the threshold it was checked
    /// against (below 1 means within the threshold), while video groups store the largest raw
    /// Vision feature-print distance, averaged over the sampled frames, between a member and the
    /// group's first video. Exact duplicates are not similarity groups and have no distance.
    public let maximumDistance: Float
    public let mediaKind: UniversalMediaKind
    public let keeperID: String

    public init(
        id: String,
        assets: [UniversalMediaAsset],
        maximumDistance: Float,
        strength: Strength? = nil,
        mediaKind: UniversalMediaKind? = nil,
        keeperID: String? = nil
    ) {
        self.id = id
        self.strength = strength
        self.maximumDistance = maximumDistance
        let resolvedKeeperID = keeperID ?? assets.sorted(by: UniversalKeeperPolicy.prefersAsKeeper).first?.id ?? ""
        self.keeperID = resolvedKeeperID
        if let keeperIndex = assets.firstIndex(where: { $0.id == resolvedKeeperID }), keeperIndex > 0 {
            var reordered = assets
            let keeper = reordered.remove(at: keeperIndex)
            reordered.insert(keeper, at: 0)
            self.assets = reordered
        } else if keeperID == nil {
            self.assets = assets.sorted(by: UniversalKeeperPolicy.prefersAsKeeper)
        } else {
            self.assets = assets
        }
        self.mediaKind = mediaKind ?? self.assets.first?.mediaKind ?? .image
    }

    public var keeper: UniversalMediaAsset? { assets.first { $0.id == keeperID } }
    public var safeCandidates: [UniversalMediaAsset] {
        assets.filter { $0.id != keeperID && !$0.isProtectedFromGlobalSelection }
    }
    public var selectableBytes: Int64 {
        safeCandidates.reduce(0) { $0 + ($1.byteCount ?? 0) }
    }
}

#if canImport(CoreGraphics)
public struct UniversalVideoSimilaritySample: @unchecked Sendable {
    public let duration: TimeInterval
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let frames: [CGImage]

    public init(duration: TimeInterval, pixelWidth: Int, pixelHeight: Int, frames: [CGImage]) {
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.frames = frames
    }
}

#endif

public enum SourceAuthorization: String, Codable, Sendable {
    case notDetermined
    case denied
    case restricted
    case limited
    case authorized
    case unavailable
}

public protocol SourceAdapter: Sendable {
    var source: LibrarySource { get }
    var capabilities: PlatformCapabilities { get }
    func authorizationStatus() async -> SourceAuthorization
    func requestAuthorization() async -> SourceAuthorization
    func enumerateAssets() async throws -> [UniversalMediaAsset]
    func enumerateAssets(batchSize: Int, control: LibraryAnalysisControl?, onBatch: @escaping @Sendable ([UniversalMediaAsset]) async -> Void) async throws -> [UniversalMediaAsset]
    func exactFingerprint(
        for asset: UniversalMediaAsset,
        allowNetwork: Bool,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UniversalExactFingerprint
    func assetByteCount(for asset: UniversalMediaAsset) async -> Int64?
    func enumerationWarnings() async -> [String]
}

extension SourceAdapter {
    public func enumerateAssets(batchSize _: Int, control: LibraryAnalysisControl?, onBatch: @escaping @Sendable ([UniversalMediaAsset]) async -> Void) async throws -> [UniversalMediaAsset] {
        try await control?.waitIfPaused()
        let items = try await enumerateAssets(); await onBatch(items); return items
    }
    public func enumerationWarnings() async -> [String] { [] }
    public func assetByteCount(for asset: UniversalMediaAsset) async -> Int64? {
        asset.byteCount
    }
}

#if canImport(CoreGraphics)
public protocol SimilarityImageProviding: Sendable {
    func similarityImage(
        for asset: UniversalMediaAsset,
        maximumPixelSize: Int,
        allowNetwork: Bool
    ) async throws -> CGImage
}

public protocol SimilarityVideoProviding: Sendable {
    func similarityVideoSample(
        for asset: UniversalMediaAsset,
        maximumPixelSize: Int,
        allowNetwork: Bool
    ) async throws -> UniversalVideoSimilaritySample
}

#endif

public struct DashboardSnapshot: Hashable, Codable, Sendable {
    public let scannedItems: Int
    public let exactGroups: Int
    public let safeCopies: Int
    public let potentialRecoveryBytes: Int64

    public init(scannedItems: Int, groups: [UniversalExactGroup]) {
        self.scannedItems = scannedItems
        self.exactGroups = groups.count
        self.safeCopies = groups.reduce(0) { $0 + $1.safeCopies.count }
        self.potentialRecoveryBytes = groups.reduce(0) { $0 + $1.reclaimableBytes }
    }

    public static let empty = DashboardSnapshot(scannedItems: 0, groups: [])
}
