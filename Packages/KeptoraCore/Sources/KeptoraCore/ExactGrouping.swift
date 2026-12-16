#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation

public enum UniversalScanError: LocalizedError, Sendable {
    case inaccessibleAsset(String)
    case networkRequired(String)
    case resourceUnavailable(String)
    case downloadCancelled(String)
    case sourcePermissionDenied
    case unsupportedReference
    case cleanupNotPermitted(String)

    public var errorDescription: String? {
        switch self {
        case .inaccessibleAsset(let name): return L10n.format("Keptora could not read %@.", name)
        case .networkRequired(let name): return L10n.format("%@ is stored in iCloud and requires an approved download.", name)
        case .resourceUnavailable(let name): return L10n.format("%@ is unavailable on this device or iCloud.", name)
        case .downloadCancelled(let name): return L10n.format("Download of %@ was cancelled.", name)
        case .sourcePermissionDenied: return L10n.tr("Keptora does not have permission to access this source.")
        case .unsupportedReference: return L10n.tr("This source reference is not supported.")
        case .cleanupNotPermitted(let reason):
            #if canImport(Darwin)
            return L10n.tr(String.LocalizationValue(reason))
            #else
            return L10n.tr(reason)
            #endif
        }
    }
}

public extension AnalysisIssue {
    init(asset: UniversalMediaAsset, stage: AnalysisStage, error: Error) {
        let reason: AnalysisIssueReason
        switch error {
        case UniversalScanError.networkRequired: reason = .downloadRequired
        case UniversalScanError.sourcePermissionDenied: reason = .accessDenied
        case UniversalScanError.resourceUnavailable: reason = .missing
        case UniversalScanError.inaccessibleAsset: reason = .unreadable
        case UniversalScanError.unsupportedReference: reason = .unsupported
        case is CancellationError, UniversalScanError.downloadCancelled: reason = .cancelled
        case let value as CocoaError where value.code == .fileReadNoPermission: reason = .accessDenied
        case let value as CocoaError where value.code == .fileReadNoSuchFile: reason = .missing
        default: reason = .other
        }
        self.init(assetID: asset.id, sourceID: asset.sourceID, stage: stage, reason: reason)
    }
}

public struct UniversalScanCheckpoint: Hashable, Codable, Sendable {
    /// The full form, kept so older checkpoints still decode and callers can still build one.
    /// New checkpoints store `compactEntries` instead and leave this empty.
    public struct Entry: Hashable, Codable, Sendable {
        public let sourceAsset: UniversalMediaAsset
        public let fingerprintedAsset: UniversalMediaAsset
        public let fingerprint: UniversalExactFingerprint

        public init(sourceAsset: UniversalMediaAsset, fingerprintedAsset: UniversalMediaAsset, fingerprint: UniversalExactFingerprint) {
            self.sourceAsset = sourceAsset
            self.fingerprintedAsset = fingerprintedAsset
            self.fingerprint = fingerprint
        }
    }

    /// What a resumed scan needs to reuse a result: which item, which revision of it, and the
    /// fingerprint with the facts it added. The item itself comes from the fresh catalogue.
    public struct CompactEntry: Hashable, Codable, Sendable {
        public let assetID: String
        /// Digest of the item's revision key; nil when the item has no usable revision.
        public let revision: String?
        public let fingerprint: UniversalExactFingerprint
        /// Byte count of the item as fingerprinted (measured or recorded).
        public let byteCount: Int64?
        public let requiresNetwork: Bool

        public init(assetID: String, revision: String?, fingerprint: UniversalExactFingerprint, byteCount: Int64?, requiresNetwork: Bool) {
            self.assetID = assetID
            self.revision = revision
            self.fingerprint = fingerprint
            self.byteCount = byteCount
            self.requiresNetwork = requiresNetwork
        }

        init(sourceAsset: UniversalMediaAsset, fingerprintedAsset: UniversalMediaAsset, fingerprint: UniversalExactFingerprint) {
            self.init(assetID: sourceAsset.id, revision: Self.revision(of: sourceAsset), fingerprint: fingerprint,
                      byteCount: fingerprintedAsset.byteCount, requiresNetwork: fingerprintedAsset.requiresNetwork)
        }

        static func revision(of asset: UniversalMediaAsset) -> String? {
            MediaRevisionPolicy.key(for: asset, algorithm: MediaAnalysisVersion.exact).map(ExactRevisionDigest.sha256)
        }

        /// The fingerprinted form of `asset`, which must be the same revision this entry recorded.
        func fingerprinted(_ asset: UniversalMediaAsset) -> UniversalMediaAsset {
            asset.with(byteCount: .some(byteCount), requiresNetwork: requiresNetwork)
        }
    }

    public let sourceID: String
    public let allowNetwork: Bool
    public let entries: [Entry]
    public let algorithmVersion: String?
    /// Present in checkpoints written by this version; older ones carry only `entries`.
    public let compactEntries: [CompactEntry]?
    /// Increases with every checkpoint a scan emits, so an older save cannot replace a newer one.
    public let sequence: Int?

    public init(sourceID: String, allowNetwork: Bool, entries: [Entry]) {
        self.sourceID = sourceID
        self.allowNetwork = allowNetwork
        self.entries = entries
        self.algorithmVersion = MediaAnalysisVersion.exact
        self.compactEntries = nil
        self.sequence = nil
    }

    public init(sourceID: String, allowNetwork: Bool, compactEntries: [CompactEntry], sequence: Int? = nil) {
        self.sourceID = sourceID
        self.allowNetwork = allowNetwork
        self.entries = []
        self.algorithmVersion = MediaAnalysisVersion.exact
        self.compactEntries = compactEntries
        self.sequence = sequence
    }

    /// Every recorded result in compact form, whichever form this checkpoint was written in.
    public var resumableEntries: [CompactEntry] {
        (compactEntries ?? []) + entries.map {
            CompactEntry(sourceAsset: $0.sourceAsset, fingerprintedAsset: $0.fingerprintedAsset, fingerprint: $0.fingerprint)
        }
    }
}

/// Revision keys are about 1 KB of JSON; a checkpoint stores their SHA-256 instead.
enum ExactRevisionDigest {
    static func sha256(_ key: String) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        #else
        var hasher = PortableSHA256()
        hasher.update(data: Data(key.utf8))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #endif
    }
}

/// File I/O stays off the UI actor. A later ticket prevents stale saves after
/// completion, cancellation, or a source-scope change.
public actor LibraryCheckpointArchive {
    private var ticket = -1
    private var active = false
    /// Highest checkpoint sequence written under the current ticket. Saves are often started as
    /// separate tasks, which may run out of order.
    private var savedSequence = Int.min
    public init() {}
    public func load(url: URL?, ticket: Int, sourceID: String, allowNetwork: Bool) -> UniversalScanCheckpoint? {
        guard ticket >= self.ticket else { return nil }
        // A load starts a new scan run, whose checkpoint sequence starts again from 1.
        savedSequence = .min
        self.ticket = ticket; active = true
        guard let url, let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode(UniversalScanCheckpoint.self, from: data),
              value.algorithmVersion == MediaAnalysisVersion.exact,
              value.sourceID == sourceID, value.allowNetwork == allowNetwork else { return nil }
        return value
    }
    public func save(_ value: UniversalScanCheckpoint, url: URL?, ticket: Int) throws {
        guard active, ticket == self.ticket, let url else { return }
        if let sequence = value.sequence {
            guard sequence >= savedSequence else { return }
            savedSequence = sequence
        }
        let data = try JSONEncoder().encode(value)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
    public func stop(url: URL?, ticket: Int, preserve: Bool) {
        guard ticket >= self.ticket else { return }
        if ticket != self.ticket { savedSequence = .min }
        self.ticket = ticket; active = false
        if !preserve, let url { try? FileManager.default.removeItem(at: url) }
    }
}

public actor UniversalExactScanner {
    public private(set) var metrics = AnalysisWorkMetrics()
    /// Originals hashed at the same time. Enough to overlap I/O and SHA-256 without flooding
    /// Photos or iCloud with downloads.
    static let hashConcurrency = 4
    private let fingerprintCache: MediaFingerprintDiskCache
    /// - Parameter fingerprintCache: Where fingerprints are cached between scans. Tests pass their
    ///   own cache so they never touch the person's real one.
    public init(fingerprintCache: MediaFingerprintDiskCache = .shared) {
        self.fingerprintCache = fingerprintCache
    }

    /// Exact groups count each physical file once: hard links to one inode are not copies of
    /// each other. Returns nil when fewer than two physical copies remain.
    static func exactGroup(digest: String, members: [UniversalMediaAsset]) -> UniversalExactGroup? {
        guard members.count > 1, !digest.hasPrefix(UniversalExactFingerprint.unmeasuredPrefix) else { return nil }
        let distinct = UniversalExactGroup.distinctPhysicalCopies(members)
        return distinct.count > 1 ? UniversalExactGroup(digest: digest, assets: distinct) : nil
    }

    public func scan(
        adapter: any SourceAdapter,
        allowNetwork: Bool,
        fingerprintAllAssets: Bool = false,
        preloadedAssets: [UniversalMediaAsset]? = nil,
        coarseHashes: [String: UInt64] = [:],
        resuming checkpoint: UniversalScanCheckpoint? = nil,
        control: LibraryAnalysisControl? = nil,
        checkpointInterval: Int = 100,
        checkpointUpdate: @escaping @Sendable (UniversalScanCheckpoint) -> Void = { _ in /* not reported */ },
        groupsUpdate: @escaping @Sendable ([UniversalExactGroup]) -> Void = { _ in /* not reported */ },
        progress: @escaping @Sendable (_ processed: Int, _ total: Int, _ current: String) -> Void
    ) async throws -> (assets: [UniversalMediaAsset], groups: [UniversalExactGroup], skippedNetwork: Int, fingerprintsByAssetID: [String: UniversalExactFingerprint], issues: [AnalysisIssue]) {
        let assets: [UniversalMediaAsset]
        metrics = .init()
        if let preloadedAssets { assets = preloadedAssets } else { assets = try await adapter.enumerateAssets() }
        let cache = fingerprintCache
        var groupsByFingerprint: [UniversalExactFingerprint: [UniversalMediaAsset]] = [:]
        // Results in memory carry the full items; checkpoints carry only what a resume needs.
        var completedResults: [(asset: UniversalMediaAsset, fingerprint: UniversalExactFingerprint)] = []
        var completedEntries: [UniversalScanCheckpoint.CompactEntry] = []
        var skippedNetwork = 0
        var issues: [AnalysisIssue] = []
        let resumableEntries: [String: UniversalScanCheckpoint.CompactEntry]
        if let checkpoint, checkpoint.algorithmVersion == MediaAnalysisVersion.exact, checkpoint.sourceID == adapter.source.id, checkpoint.allowNetwork == allowNetwork {
            resumableEntries = Dictionary(checkpoint.resumableEntries.map { ($0.assetID, $0) }, uniquingKeysWith: { _, latest in latest })
        } else {
            resumableEntries = [:]
        }
        var revisions: [String: String?] = [:]
        func revision(of asset: UniversalMediaAsset) -> String? {
            if let known = revisions[asset.id] { return known }
            let value = UniversalScanCheckpoint.CompactEntry.revision(of: asset)
            revisions[asset.id] = .some(value)
            return value
        }
        func sameRevision(_ asset: UniversalMediaAsset, _ prior: UniversalScanCheckpoint.CompactEntry) -> Bool {
            guard let recorded = prior.revision else { return false }
            return revision(of: asset) == recorded
        }

        var lastCheckpointEmission = Date()
        var checkpointSequence = 0
        var pendingEntriesCount = 0
        var lastProgressEmission = Date.distantPast
        // Bumped only when a fingerprint gains a second member, so unchanged groups are not resent.
        var groupRevision = 0
        var emittedGroupRevision = 0

        func add(_ fingerprint: UniversalExactFingerprint, _ item: UniversalMediaAsset) {
            groupsByFingerprint[fingerprint, default: []].append(item)
            if (groupsByFingerprint[fingerprint]?.count ?? 0) > 1 { groupRevision += 1 }
        }

        // Each checkpoint encodes every completed entry. Singletons finish in microseconds,
        // so a count-only trigger fired many full saves per second on large libraries.
        // A minimum spacing keeps the total write cost linear in practice.
        func emitCheckpointIfNeeded(force: Bool = false) {
            guard !completedEntries.isEmpty else { return }
            guard !force || pendingEntriesCount > 0 else { return }
            let now = Date()
            let elapsed = now.timeIntervalSince(lastCheckpointEmission)
            if force || (elapsed >= 3.0 && (pendingEntriesCount >= checkpointInterval || elapsed >= 10.0)) {
                checkpointSequence += 1
                checkpointUpdate(.init(sourceID: adapter.source.id, allowNetwork: allowNetwork,
                                       compactEntries: completedEntries, sequence: checkpointSequence))
                if groupRevision != emittedGroupRevision {
                    emittedGroupRevision = groupRevision
                    groupsUpdate(groupsByFingerprint.compactMap { fingerprint, members in
                        Self.exactGroup(digest: fingerprint.digest, members: members)
                    }.sorted { $0.id < $1.id })
                }
                lastCheckpointEmission = now
                pendingEntriesCount = 0
            }
        }
        // Quit/cancellation saves the tail that did not reach the configured interval.
        defer { emitCheckpointIfNeeded(force: true) }

        // Phase 1: Candidate signature bucketing.
        // Exact duplicates must have identical byte count (or matching media metadata if size is unknown).
        // Assets with unique signatures cannot be duplicates and do not need full SHA-256 data hashing.
        var assetSignatures: [String: String] = [:]
        var assetDimSignatures: [String: String] = [:]
        var signatureCounts: [String: Int] = [:]
        var dimCounts: [String: Int] = [:]
        var dimHasUnknownByteCount: Set<String> = []
        var unknownDimensionKinds: Set<UniversalMediaKind> = []
        var phase1Cached: [String: MediaFingerprintDiskCache.CacheEntry] = [:]
        var coarseCounts: [UInt64: Int] = [:]
        for (_, ch) in coarseHashes where ch != 0 && ch != UInt64.max {
            coarseCounts[ch, default: 0] += 1
        }
        let kindCounts = Dictionary(grouping: assets, by: \.mediaKind).mapValues(\.count)

        for (index, asset) in assets.enumerated() {
            try await control?.waitIfPaused()
            try Task.checkCancellation()
            if index % 64 == 0 { await Task.yield() }
            let hasUnknownDim = asset.pixelWidth == 0 || asset.pixelHeight == 0

            let safeDuration: Int
            if let duration = asset.duration, duration.isFinite, duration > 0 {
                safeDuration = duration < 9.0e18 ? Int(duration) : Int(9.0e18)
            } else {
                safeDuration = 0
            }
            let dimSig = "d:\(asset.mediaKind.rawValue):\(asset.pixelWidth)x\(asset.pixelHeight):\(safeDuration)"
            assetDimSignatures[asset.id] = dimSig
            dimCounts[dimSig, default: 0] += 1

            let sig: String
            if let byteCount = asset.byteCount, byteCount == 0 {
                // 0-byte placeholder files must never be grouped as duplicate copies of one another
                sig = "zero:\(asset.id)"
            } else if let byteCount = asset.byteCount, byteCount > 0 {
                sig = "s:\(byteCount)"
            } else if let prior = resumableEntries[asset.id],
                      sameRevision(asset, prior),
                      (prior.fingerprint.byteCount > 0 || (prior.byteCount ?? 0) > 0) {
                let b = prior.fingerprint.byteCount > 0 ? prior.fingerprint.byteCount : (prior.byteCount ?? 0)
                sig = "s:\(b)"
            } else if let queried = await adapter.assetByteCount(for: asset) {
                if queried == 0 {
                    sig = "zero:\(asset.id)"
                } else if queried > 0 {
                    sig = "s:\(queried)"
                } else {
                    sig = dimSig
                }
            } else if let cached = await cache.get(asset: asset, algorithm: MediaAnalysisVersion.exact), cached.byteCount > 0 {
                phase1Cached[asset.id] = cached
                sig = "s:\(cached.byteCount)"
            } else {
                sig = dimSig
            }
            if hasUnknownDim {
                unknownDimensionKinds.insert(asset.mediaKind)
            }
            assetSignatures[asset.id] = sig
            signatureCounts[sig, default: 0] += 1
            if sig.hasPrefix("d:") {
                dimHasUnknownByteCount.insert(dimSig)
            }
        }

        func complete(_ asset: UniversalMediaAsset, as fingerprintedAsset: UniversalMediaAsset, _ fingerprint: UniversalExactFingerprint) {
            add(fingerprint, fingerprintedAsset)
            completedResults.append((fingerprintedAsset, fingerprint))
            completedEntries.append(.init(assetID: asset.id, revision: revision(of: asset), fingerprint: fingerprint,
                                          byteCount: fingerprintedAsset.byteCount, requiresNetwork: fingerprintedAsset.requiresNetwork))
            pendingEntriesCount += 1
            emitCheckpointIfNeeded()
        }

        func recordSingleton(_ asset: UniversalMediaAsset) {
            let sig = assetSignatures[asset.id] ?? ""
            let parsedSize = sig.hasPrefix("s:") ? Int64(sig.dropFirst(2)) : nil
            let resolvedByteCount = asset.byteCount ?? parsedSize ?? 0
            let fingerprint = UniversalExactFingerprint(
                digest: "unique:\(asset.id)",
                byteCount: resolvedByteCount
            )
            let fingerprintedAsset = asset.with(
                byteCount: resolvedByteCount > 0 ? resolvedByteCount : nil,
                requiresNetwork: asset.requiresNetwork
            )
            complete(asset, as: fingerprintedAsset, fingerprint)
        }

        // Candidate duplicate: two or more assets share the exact signature. Full SHA-256 fingerprint required.
        // Reading runs in child tasks; recording the result stays here, one result at a time.
        func recordHash(_ asset: UniversalMediaAsset, _ result: Result<UniversalExactFingerprint, Error>) async throws {
            do {
                let fingerprint = try result.get()
                let fingerprintedAsset = asset.with(
                    byteCount: fingerprint.byteCount,
                    requiresNetwork: false
                )
                await cache.store(asset: asset, algorithm: MediaAnalysisVersion.exact,
                    entry: .init(assetID: asset.id, digest: fingerprint.digest, byteCount: fingerprint.byteCount, fingerprintAlgorithm: fingerprint.algorithm))
                complete(asset, as: fingerprintedAsset, fingerprint)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let issue = AnalysisIssue(asset: asset, stage: .exact, error: error)
                issues.append(issue)
                if issue.reason == .downloadRequired { skippedNetwork += 1 }
            }
        }

        // Phase 2: Processing and hashing candidate assets. Several originals are read at once so
        // storage and the CPU stay busy; results are recorded in completion order.
        try await withThrowingTaskGroup(of: (asset: UniversalMediaAsset, result: Result<UniversalExactFingerprint, Error>).self) { hashing in
            var inFlight = 0
            for (index, asset) in assets.enumerated() {
                try await control?.waitIfPaused()
                try Task.checkCancellation()
                if index % 16 == 0 { await Task.yield() }
                let now = Date()
                if index == 0 || index == assets.count - 1 || now.timeIntervalSince(lastProgressEmission) >= 0.35 {
                    lastProgressEmission = now
                    progress(index, assets.count, asset.displayName)
                }

                let sig = assetSignatures[asset.id] ?? "unknown"
                let dimSig = assetDimSignatures[asset.id] ?? ""
                let hasUnknownDim = asset.pixelWidth == 0 || asset.pixelHeight == 0
                let hasKindWithUnknownDims = unknownDimensionKinds.contains(asset.mediaKind) && (kindCounts[asset.mediaKind] ?? 0) > 1

                let isCandidate: Bool
                if fingerprintAllAssets {
                    isCandidate = true
                } else if sig.hasPrefix("zero:") {
                    isCandidate = false
                } else if sig.hasPrefix("s:") {
                    let sizeCount = signatureCounts[sig] ?? 0
                    if sizeCount > 1 {
                        isCandidate = true
                    } else if dimHasUnknownByteCount.contains(dimSig) {
                        if let ch = coarseHashes[asset.id], ch != 0, ch != UInt64.max {
                            isCandidate = (coarseCounts[ch] ?? 0) > 1
                        } else {
                            isCandidate = true
                        }
                    } else {
                        isCandidate = hasUnknownDim && !dimHasUnknownByteCount.isEmpty
                    }
                } else {
                    if let ch = coarseHashes[asset.id], ch != 0, ch != UInt64.max {
                        isCandidate = (coarseCounts[ch] ?? 0) > 1
                    } else {
                        isCandidate = (dimCounts[dimSig] ?? 0) > 1 || hasKindWithUnknownDims
                    }
                }

                // Replay from prior checkpoint if valid and revision matches
                // Singletons can keep their unique fingerprint; candidates require real SHA256 (not "unique:")
                if let prior = resumableEntries[asset.id], sameRevision(asset, prior),
                   !isCandidate || !prior.fingerprint.digest.hasPrefix("unique:") {
                    let fingerprintedAsset = prior.fingerprinted(asset)
                    add(prior.fingerprint, fingerprintedAsset)
                    metrics.cacheHits += 1
                    completedResults.append((fingerprintedAsset, prior.fingerprint))
                    completedEntries.append(prior)
                    continue
                }

                let cachedEntry: MediaFingerprintDiskCache.CacheEntry?
                if let inMemory = phase1Cached[asset.id] {
                    cachedEntry = inMemory
                } else {
                    cachedEntry = await cache.get(asset: asset, algorithm: MediaAnalysisVersion.exact)
                }
                if let cached = cachedEntry, !cached.digest.hasPrefix("unique:") {
                    metrics.cacheHits += 1
                    let fingerprint = UniversalExactFingerprint(
                        algorithm: cached.fingerprintAlgorithm ?? "sha256-v1",
                        digest: cached.digest,
                        byteCount: cached.byteCount
                    )
                    let updated = asset.with(byteCount: cached.byteCount, requiresNetwork: false)
                    complete(asset, as: updated, fingerprint)
                    continue
                }

                // Singleton fast-path: prune hashing
                if !isCandidate {
                    recordSingleton(asset)
                    continue
                }

                if inFlight >= Self.hashConcurrency, let done = try await hashing.next() {
                    inFlight -= 1
                    try await recordHash(done.asset, done.result)
                }
                metrics.hashedOriginals += 1
                hashing.addTask {
                    do {
                        return (asset, .success(try await adapter.exactFingerprint(for: asset, allowNetwork: allowNetwork, progress: { _ in /* not reported */ })))
                    } catch {
                        return (asset, .failure(error))
                    }
                }
                inFlight += 1
            }
            while let done = try await hashing.next() { try await recordHash(done.asset, done.result) }
        }

        emitCheckpointIfNeeded(force: true)

        let groups = groupsByFingerprint.compactMap { fingerprint, members in
            Self.exactGroup(digest: fingerprint.digest, members: members)
        }.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
        progress(assets.count, assets.count, "")

        let completedAssetMap = Dictionary(completedResults.map { ($0.asset.id, $0.asset) }, uniquingKeysWith: { _, latest in latest })
        let finalizedAssets = assets.map { completedAssetMap[$0.id] ?? $0 }

        return (
            finalizedAssets,
            groups,
            skippedNetwork,
            Dictionary(completedResults.map { ($0.asset.id, $0.fingerprint) }, uniquingKeysWith: { _, latest in latest }),
            issues
        )
    }
}

enum StreamingSHA256 {
    static func file(at url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> UniversalExactFingerprint {
        // Task.detached does not inherit cancellation, so forward it explicitly; otherwise
        // cancelling a scan would keep hashing a multi-gigabyte file to the end.
        let work = Task.detached(priority: .utility) { () -> UniversalExactFingerprint in
            #if os(macOS) || os(iOS)
            var localURL = url
            localURL.removeCachedResourceValue(forKey: .isUbiquitousItemKey)
            localURL.removeCachedResourceValue(forKey: .ubiquitousItemDownloadingStatusKey)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
            let values = try localURL.resourceValues(forKeys: keys)
            guard values.isRegularFile == true else { throw UniversalScanError.inaccessibleAsset(url.lastPathComponent) }
            if values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus != .current {
                throw UniversalScanError.networkRequired(url.lastPathComponent)
            }
            #else
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { throw UniversalScanError.inaccessibleAsset(url.lastPathComponent) }
            #endif
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            #if canImport(CryptoKit)
            var hasher = SHA256()
            #else
            var hasher = PortableSHA256()
            #endif
            var bytes: Int64 = 0
            var finished = false
            while !finished {
                try Task.checkCancellation()
                #if canImport(ObjectiveC)
                let didReadChunk: Bool = try autoreleasepool {
                    guard let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty else {
                        return false
                    }
                    hasher.update(data: chunk)
                    bytes += Int64(chunk.count)
                    return true
                }
                #else
                let didReadChunk: Bool
                if let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
                    hasher.update(data: chunk)
                    bytes += Int64(chunk.count)
                    didReadChunk = true
                } else {
                    didReadChunk = false
                }
                #endif
                if didReadChunk {
                    progress(bytes)
                } else {
                    finished = true
                }
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return UniversalExactFingerprint(digest: digest, byteCount: bytes)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

#if !canImport(CryptoKit)
private struct PortableSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]
    private var state: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    ]
    /// Bytes not yet hashed; always fewer than 64 between calls. Kept as an array so indices
    /// start at 0 (a `Data` keeps its old indices after `removeFirst`).
    private var buffer: [UInt8] = []
    private var totalBytes: UInt64 = 0

    mutating func update(data: Data) {
        totalBytes &+= UInt64(data.count)
        buffer.append(contentsOf: data)
        var offset = 0
        while buffer.count - offset >= 64 {
            process(block: buffer[offset..<(offset + 64)])
            offset += 64
        }
        if offset > 0 { buffer.removeFirst(offset) }
    }

    mutating func finalize() -> [UInt8] {
        var padded = buffer
        padded.append(0x80)
        while (padded.count % 64) != 56 { padded.append(0x00) }
        var bitLen = (totalBytes &* 8).bigEndian
        withUnsafeBytes(of: &bitLen) { padded.append(contentsOf: $0) }
        var offset = 0
        while offset < padded.count {
            process(block: padded[offset..<(offset + 64)])
            offset += 64
        }
        var out: [UInt8] = []
        out.reserveCapacity(32)
        for word in state {
            var be = word.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        return out
    }

    private mutating func process(block: ArraySlice<UInt8>) {
        var w = [UInt32](repeating: 0, count: 64)
        let base = block.startIndex
        for i in 0..<16 {
            let o = base + i * 4
            w[i] = (UInt32(block[o]) << 24) | (UInt32(block[o + 1]) << 16) | (UInt32(block[o + 2]) << 8) | UInt32(block[o + 3])
        }
        for i in 16..<64 {
            let s0 = ((w[i - 15] >> 7) | (w[i - 15] << 25)) ^ ((w[i - 15] >> 18) | (w[i - 15] << 14)) ^ (w[i - 15] >> 3)
            let s1 = ((w[i - 2] >> 17) | (w[i - 2] << 15)) ^ ((w[i - 2] >> 19) | (w[i - 2] << 13)) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = state[0]
        var b = state[1]
        var c = state[2]
        var d = state[3]
        var e = state[4]
        var f = state[5]
        var g = state[6]
        var h = state[7]
        for i in 0..<64 {
            let s1 = ((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^ ((e >> 25) | (e << 7))
            let ch = (e & f) ^ ((~e) & g)
            let t1 = h &+ s1 &+ ch &+ Self.k[i] &+ w[i]
            let s0 = ((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19)) ^ ((a >> 22) | (a << 10))
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = s0 &+ maj
            h = g; g = f; f = e; e = d &+ t1
            d = c; c = b; b = a; a = t1 &+ t2
        }
        state[0] &+= a; state[1] &+= b; state[2] &+= c; state[3] &+= d
        state[4] &+= e; state[5] &+= f; state[6] &+= g; state[7] &+= h
    }
}
#endif
