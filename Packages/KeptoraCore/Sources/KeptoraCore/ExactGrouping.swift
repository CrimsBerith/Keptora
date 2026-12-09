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

    public let sourceID: String
    public let allowNetwork: Bool
    public let entries: [Entry]
    public let algorithmVersion: String?

    public init(sourceID: String, allowNetwork: Bool, entries: [Entry]) {
        self.sourceID = sourceID
        self.allowNetwork = allowNetwork
        self.entries = entries
        self.algorithmVersion = MediaAnalysisVersion.exact
    }
}

/// File I/O stays off the UI actor. A later ticket prevents stale saves after
/// completion, cancellation, or a source-scope change.
public actor LibraryCheckpointArchive {
    private var ticket = -1
    private var active = false
    public init() {}
    public func load(url: URL?, ticket: Int, sourceID: String, allowNetwork: Bool) -> UniversalScanCheckpoint? {
        guard ticket >= self.ticket else { return nil }
        self.ticket = ticket; active = true
        guard let url, let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode(UniversalScanCheckpoint.self, from: data),
              value.algorithmVersion == MediaAnalysisVersion.exact,
              value.sourceID == sourceID, value.allowNetwork == allowNetwork else { return nil }
        return value
    }
    public func save(_ value: UniversalScanCheckpoint, url: URL?, ticket: Int) throws {
        guard active, ticket == self.ticket, let url else { return }
        let data = try JSONEncoder().encode(value)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
    public func stop(url: URL?, ticket: Int, preserve: Bool) {
        guard ticket >= self.ticket else { return }
        self.ticket = ticket; active = false
        if !preserve, let url { try? FileManager.default.removeItem(at: url) }
    }
}

public actor UniversalExactScanner {
    public private(set) var metrics = AnalysisWorkMetrics()
    /// Originals hashed at the same time. Enough to overlap I/O and SHA-256 without flooding
    /// Photos or iCloud with downloads.
    static let hashConcurrency = 4
    public init() {}

    public func scan(
        adapter: any SourceAdapter,
        allowNetwork: Bool,
        fingerprintAllAssets: Bool = false,
        preloadedAssets: [UniversalMediaAsset]? = nil,
        coarseHashes: [String: UInt64] = [:],
        resuming checkpoint: UniversalScanCheckpoint? = nil,
        control: LibraryAnalysisControl? = nil,
        checkpointInterval: Int = 100,
        checkpointUpdate: @escaping @Sendable (UniversalScanCheckpoint) -> Void = { _ in },
        groupsUpdate: @escaping @Sendable ([UniversalExactGroup]) -> Void = { _ in },
        progress: @escaping @Sendable (_ processed: Int, _ total: Int, _ current: String) -> Void
    ) async throws -> (assets: [UniversalMediaAsset], groups: [UniversalExactGroup], skippedNetwork: Int, fingerprintsByAssetID: [String: UniversalExactFingerprint], issues: [AnalysisIssue]) {
        let assets: [UniversalMediaAsset]
        metrics = .init()
        if let preloadedAssets { assets = preloadedAssets } else { assets = try await adapter.enumerateAssets() }
        var groupsByFingerprint: [UniversalExactFingerprint: [UniversalMediaAsset]] = [:]
        var completedEntries: [UniversalScanCheckpoint.Entry] = []
        var skippedNetwork = 0
        var issues: [AnalysisIssue] = []
        let resumableEntries: [String: UniversalScanCheckpoint.Entry]
        if let checkpoint, checkpoint.algorithmVersion == MediaAnalysisVersion.exact, checkpoint.sourceID == adapter.source.id, checkpoint.allowNetwork == allowNetwork {
            resumableEntries = Dictionary(checkpoint.entries.map { ($0.sourceAsset.id, $0) }, uniquingKeysWith: { _, latest in latest })
        } else {
            resumableEntries = [:]
        }

        var lastCheckpointEmission = Date()
        var pendingEntriesCount = 0
        var lastProgressEmission = Date.distantPast
        // Bumped only when a fingerprint gains a second member, so unchanged groups are not resent.
        var groupRevision = 0
        var emittedGroupRevision = 0

        func add(_ fingerprint: UniversalExactFingerprint, _ item: UniversalMediaAsset) {
            groupsByFingerprint[fingerprint, default: []].append(item)
            if (groupsByFingerprint[fingerprint]?.count ?? 0) > 1 { groupRevision += 1 }
        }

        // Each checkpoint re-encodes every completed entry. Singletons finish in microseconds,
        // so a count-only trigger fired many full saves per second on large libraries.
        // A minimum spacing keeps the total write cost linear in practice.
        func emitCheckpointIfNeeded(force: Bool = false) {
            guard !completedEntries.isEmpty else { return }
            guard !force || pendingEntriesCount > 0 else { return }
            let now = Date()
            let elapsed = now.timeIntervalSince(lastCheckpointEmission)
            if force || (elapsed >= 3.0 && (pendingEntriesCount >= checkpointInterval || elapsed >= 10.0)) {
                checkpointUpdate(.init(sourceID: adapter.source.id, allowNetwork: allowNetwork, entries: completedEntries))
                if groupRevision != emittedGroupRevision {
                    emittedGroupRevision = groupRevision
                    groupsUpdate(groupsByFingerprint.compactMap { fingerprint, members in
                        members.count > 1 && !fingerprint.digest.hasPrefix("unique:") ? UniversalExactGroup(digest: fingerprint.digest, assets: members) : nil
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

            let safeDuration = (asset.duration?.isFinite == true) ? Int(max(0, asset.duration!)) : 0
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
                      Self.sameRevision(asset, prior.sourceAsset),
                      (prior.fingerprint.byteCount > 0 || (prior.fingerprintedAsset.byteCount ?? 0) > 0) {
                let b = prior.fingerprint.byteCount > 0 ? prior.fingerprint.byteCount : (prior.fingerprintedAsset.byteCount ?? 0)
                sig = "s:\(b)"
            } else if let queried = await adapter.assetByteCount(for: asset) {
                if queried == 0 {
                    sig = "zero:\(asset.id)"
                } else if queried > 0 {
                    sig = "s:\(queried)"
                } else {
                    sig = dimSig
                }
            } else if let cached = await MediaFingerprintDiskCache.shared.get(asset: asset, algorithm: MediaAnalysisVersion.exact), cached.byteCount > 0 {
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
            add(fingerprint, fingerprintedAsset)
            completedEntries.append(.init(sourceAsset: asset, fingerprintedAsset: fingerprintedAsset, fingerprint: fingerprint))
            pendingEntriesCount += 1
            emitCheckpointIfNeeded()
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
                add(fingerprint, fingerprintedAsset)
                completedEntries.append(.init(sourceAsset: asset, fingerprintedAsset: fingerprintedAsset, fingerprint: fingerprint))
                await MediaFingerprintDiskCache.shared.store(asset: asset, algorithm: MediaAnalysisVersion.exact,
                    entry: .init(assetID: asset.id, digest: fingerprint.digest, byteCount: fingerprint.byteCount, fingerprintAlgorithm: fingerprint.algorithm))
                pendingEntriesCount += 1
                emitCheckpointIfNeeded()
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
                if let prior = resumableEntries[asset.id], Self.sameRevision(asset, prior.sourceAsset) {
                    // Singletons can keep their unique fingerprint; candidates require real SHA256 (not "unique:")
                    if !isCandidate || !prior.fingerprint.digest.hasPrefix("unique:") {
                        add(prior.fingerprint, prior.fingerprintedAsset)
                        metrics.cacheHits += 1
                        completedEntries.append(prior)
                        continue
                    }
                }

                let cachedEntry: MediaFingerprintDiskCache.CacheEntry?
                if let inMemory = phase1Cached[asset.id] {
                    cachedEntry = inMemory
                } else {
                    cachedEntry = await MediaFingerprintDiskCache.shared.get(asset: asset, algorithm: MediaAnalysisVersion.exact)
                }
                if let cached = cachedEntry, !cached.digest.hasPrefix("unique:") {
                    metrics.cacheHits += 1
                    let fingerprint = UniversalExactFingerprint(
                        algorithm: cached.fingerprintAlgorithm ?? "sha256-v1",
                        digest: cached.digest,
                        byteCount: cached.byteCount
                    )
                    let updated = asset.with(byteCount: cached.byteCount, requiresNetwork: false)
                    add(fingerprint, updated)
                    completedEntries.append(.init(sourceAsset: asset, fingerprintedAsset: updated, fingerprint: fingerprint))
                    pendingEntriesCount += 1
                    emitCheckpointIfNeeded()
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
                        return (asset, .success(try await adapter.exactFingerprint(for: asset, allowNetwork: allowNetwork, progress: { _ in })))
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
            members.count > 1 ? UniversalExactGroup(digest: fingerprint.digest, assets: members) : nil
        }.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
        progress(assets.count, assets.count, "")

        let completedAssetMap = Dictionary(completedEntries.map { ($0.fingerprintedAsset.id, $0.fingerprintedAsset) }, uniquingKeysWith: { _, latest in latest })
        let finalizedAssets = assets.map { completedAssetMap[$0.id] ?? $0 }

        return (
            finalizedAssets,
            groups,
            skippedNetwork,
            Dictionary(completedEntries.map { ($0.fingerprintedAsset.id, $0.fingerprint) }, uniquingKeysWith: { _, latest in latest }),
            issues
        )
    }

    private static func sameRevision(_ current: UniversalMediaAsset, _ prior: UniversalMediaAsset) -> Bool {
        MediaRevisionPolicy.same(current, prior, algorithm: MediaAnalysisVersion.exact)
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
    private var buffer = Data()
    private var totalBytes: UInt64 = 0

    mutating func update(data: Data) {
        totalBytes &+= UInt64(data.count)
        buffer.append(data)
        while buffer.count >= 64 {
            let block = buffer.prefix(64)
            process(block: block)
            buffer.removeFirst(64)
        }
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

    private mutating func process(block: Data) {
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
