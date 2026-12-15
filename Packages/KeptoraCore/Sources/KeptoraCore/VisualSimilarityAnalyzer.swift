@preconcurrency import CoreGraphics
@preconcurrency import Vision
import Foundation

public actor VisualSimilarityAnalyzer {
    private typealias Cluster = (representative: VNFeaturePrintObservation?, coarseHash: UInt64, members: [UniversalMediaAsset], maximumDistance: Float, visionOnly: Bool)
    public private(set) var skippedPreviewCount = 0
    public private(set) var metrics = AnalysisWorkMetrics()
    public private(set) var qualityAssessments: [String: QualityAssessment] = [:]
    public private(set) var issues: [AnalysisIssue] = []
    /// 64-bit difference hashes of analysed previews (similarity mode only). The exact pass
    /// uses them to skip full-original hashing of photos that cannot be byte-identical.
    public private(set) var coarseHashes: [String: UInt64] = [:]
    private let fingerprintCache: MediaFingerprintDiskCache
    /// Cache rows read by a prefetch, so the item's own analysis does not read them again.
    private var prefetchedLookups: [String: CachedLookup] = [:]
    private struct CachedLookup {
        let quality: MediaFingerprintDiskCache.CacheEntry?
        let visual: MediaFingerprintDiskCache.CacheEntry?
    }
    public init(fingerprintCache: MediaFingerprintDiskCache = .shared) { self.fingerprintCache = fingerprintCache }

    public func analyze(
        assets: [UniversalMediaAsset],
        provider: any SimilarityImageProviding,
        allowNetwork: Bool = false,
        threshold: Float = 0.30,
        maximumAssets: Int = .max,
        control: LibraryAnalysisControl? = nil,
        similarityEnabled: Bool = true,
        groupsUpdate: @escaping @Sendable ([UniversalSimilarityGroup]) -> Void = { _ in /* not reported */ },
        findings: @escaping @Sendable ([String: QualityAssessment], [AnalysisIssue]) -> Void = { _, _ in /* not reported */ },
        progress: @escaping @Sendable (_ processed: Int, _ total: Int) -> Void
    ) async throws -> [UniversalSimilarityGroup] {
        let candidates = Array(assets.lazy.filter { $0.mediaKind == .image }.prefix(maximumAssets))
        var clusters: [Cluster] = []
        skippedPreviewCount = 0
        metrics = .init()
        qualityAssessments = [:]; issues = []; coarseHashes = [:]; prefetchedLookups = [:]
        defer { prefetchedLookups = [:] }
        var bandIndex: [UInt32: Set<Int>] = [:]
        var timeIndex: [Int: Set<Int>] = [:]
        var burstIndex: [String: Set<Int>] = [:]
        var locationIndex: [String: Set<Int>] = [:]
        var descriptors: [String: (feature: VNFeaturePrintObservation?, hash: UInt64)] = [:]
        var qualityByAssetID: [String: VisualQualityReport] = [:]
        var lastFindingsEmitTime = Date()
        var lastGroupsEmitTime = Date()
        // Preview requests wait on PhotoKit/disk, not CPU. Keeping a few in flight ahead of
        // the item being analysed hides that latency; Vision itself stays serial here.
        let lookahead = 3
        var prefetches: [Int: Task<CGImage?, Error>] = [:]
        defer { for task in prefetches.values { task.cancel() } }

        for (index, asset) in candidates.enumerated() {
            try await control?.waitIfPaused()
            try Task.checkCancellation()
            if index % 8 == 0 { await Task.yield() }
            progress(index, candidates.count)
            let prefetched = prefetches.removeValue(forKey: index)
            defer { prefetched?.cancel() }
            for ahead in (index + 1)..<min(candidates.count, index + 1 + lookahead) where prefetches[ahead] == nil {
                let next = candidates[ahead]
                prefetches[ahead] = Task { () async throws -> CGImage? in
                    if await self.hasCachedDescriptor(for: next, similarityEnabled: similarityEnabled) { return nil }
                    try Task.checkCancellation()
                    return try await provider.similarityImage(for: next, maximumPixelSize: 384, allowNetwork: allowNetwork)
                }
            }
            let value: (feature: VNFeaturePrintObservation?, hash: UInt64, quality: QualityAssessment)
            do { value = try await descriptor(for: asset, provider: provider, allowNetwork: allowNetwork, similarityEnabled: similarityEnabled, prefetched: prefetched) }
            catch is CancellationError { throw CancellationError() }
            catch {
                skippedPreviewCount += 1
                issues.append(.init(asset: asset, stage: .photos, error: error))
                qualityAssessments[asset.id] = .unavailable
                let now = Date()
            if (index % 50 == 0 && now.timeIntervalSince(lastFindingsEmitTime) >= 0.8) || index == candidates.count - 1 {
                lastFindingsEmitTime = now
                findings(qualityAssessments, issues)
            }
                continue
            }
            let feature = value.feature
            let hash = value.hash
            descriptors[asset.id] = (feature, hash)
            if similarityEnabled { coarseHashes[asset.id] = hash }
            qualityByAssetID[asset.id] = VisualQualityReport(assetID: asset.id,
                sharpnessScore: Float(value.quality.detailScore), exposureScore: Float(value.quality.exposureScore),
                faceScore: 0, formatBonus: 0, compositeScore: Float(value.quality.score ?? 0), badges: [], assessment: value.quality)
            qualityAssessments[asset.id] = value.quality
            let now = Date()
            if (index % 50 == 0 && now.timeIntervalSince(lastFindingsEmitTime) >= 0.8) || index == candidates.count - 1 {
                lastFindingsEmitTime = now
                findings(qualityAssessments, issues)
            }
            if !similarityEnabled { continue }
            
            var bestIndex: Int?
            var bestDistance = Float.greatestFiniteMagnitude
            var bestRank = Float.greatestFiniteMagnitude
            var bestVisionOnly = false
            let minute = asset.context?.captureTimeIsReliable == true ? asset.context?.captureDate.map { Int($0.timeIntervalSince1970 / 60) } : nil
            let locationKeys = nearbyLocationKeys(asset.context?.location)
            var candidateIndices = Set<Int>()
            func appendDeterministically(_ items: [Int]) {
                for item in items.sorted() {
                    if candidateIndices.count >= 500 { break }
                    candidateIndices.insert(item)
                }
            }
            if let burst = asset.context?.burstID {
                appendDeterministically(Array(burstIndex[burst] ?? []))
            }
            if let minute, candidateIndices.count < 500 {
                for bucket in (minute - 1)...(minute + 1) {
                    appendDeterministically(Array(timeIndex[bucket] ?? []))
                }
            }
            if hash != 0, candidateIndices.count < 500 {
                var bandHits: [Int: Int] = [:]
                for key in bandKeys(for: hash, neighbors: true) {
                    for clusterIdx in bandIndex[key] ?? [] {
                        bandHits[clusterIdx, default: 0] += 1
                    }
                }
                let rankedBands = bandHits.sorted {
                    if $0.value != $1.value { return $0.value > $1.value }
                    return $0.key < $1.key
                }.map(\.key)
                appendDeterministically(rankedBands)
            }
            if candidateIndices.count < 500 {
                for key in locationKeys {
                    appendDeterministically(Array(locationIndex[key] ?? []))
                }
            }
            
            for clusterIndex in candidateIndices {
                let rep = clusters[clusterIndex]
                let fallbackThreshold: Float = 0.08
                var distance: Float = 1.0
                var comparisonThreshold = fallbackThreshold
                var visionOnly = false
                if let feature, let repFeature = rep.representative {
                    var visionDistance: Float = 0
                    if (try? feature.computeDistance(&visionDistance, to: repFeature)) != nil, visionDistance.isFinite, visionDistance >= 0 {
                        distance = visionDistance
                        comparisonThreshold = max(0.01, threshold)
                        visionOnly = true
                    } else {
                        distance = Float((hash ^ rep.coarseHash).nonzeroBitCount) / 64.0
                    }
                } else {
                    distance = Float((hash ^ rep.coarseHash).nonzeroBitCount) / 64.0
                }
                
                // Every member must still be visually close. This prevents a chain
                // of intermediate shots from merging two distinct scenes.
                guard visionOnly || qualityAssessments[asset.id]?.state == .evaluated else { continue }
                let assetW = asset.pixelWidth
                let assetH = asset.pixelHeight
                let repW = rep.members[0].pixelWidth
                let repH = rep.members[0].pixelHeight
                if assetW > 0, assetH > 0, repW > 0, repH > 0 {
                    let aspect = Double(assetW) / Double(assetH)
                    let repAspect = Double(repW) / Double(repH)
                    guard abs(aspect - repAspect) < max(0.12, repAspect * 0.15) else { continue }
                }
                var pairwiseMaximum = distance / comparisonThreshold
                // Zero Vision distance means the same feature vector. Existing
                // pairwise bounds still apply without rechecking every identical copy.
                let identicalVector = visionOnly && distance == 0 && rep.visionOnly
                for member in rep.members.dropFirst() where !identicalVector {
                    guard let descriptor = descriptors[member.id] else { continue }
                    var memberDistance = Float((hash ^ descriptor.hash).nonzeroBitCount) / 64
                    var memberThreshold = fallbackThreshold
                    if let feature, let other = descriptor.feature {
                        var measured: Float = 0
                        if (try? feature.computeDistance(&measured, to: other)) != nil, measured.isFinite, measured >= 0 { memberDistance = measured; memberThreshold = max(0.01, threshold) } else { visionOnly = false }
                    }
                    if feature == nil || descriptor.feature == nil { visionOnly = false }
                    pairwiseMaximum = max(pairwiseMaximum, memberDistance / memberThreshold)
                    if pairwiseMaximum >= 1 { break }
                }
                guard pairwiseMaximum < 1 else { continue }
                let context = SimilarityContext(asset, rep.members[0])
                let rank = distance - context.rankingAdjustment(visualDistance: distance, threshold: threshold)
                if distance < comparisonThreshold, rank < bestRank {
                    bestDistance = pairwiseMaximum
                    bestRank = rank
                    bestIndex = clusterIndex
                    bestVisionOnly = visionOnly
                }
            }
            
            if let bestIndex {
                clusters[bestIndex].members.append(asset)
                clusters[bestIndex].visionOnly = clusters[bestIndex].visionOnly && bestVisionOnly
                clusters[bestIndex].maximumDistance = max(clusters[bestIndex].maximumDistance, bestDistance)
                for key in bandKeys(for: hash) { bandIndex[key, default: []].insert(bestIndex) }
                if let minute { timeIndex[minute, default: []].insert(bestIndex) }
                if let burst = asset.context?.burstID { burstIndex[burst, default: []].insert(bestIndex) }
                if let key = locationKeys.first { locationIndex[key, default: []].insert(bestIndex) }
            } else {
                let newIndex = clusters.count
                clusters.append((feature, hash, [asset], 0, feature != nil))
                for key in bandKeys(for: hash) { bandIndex[key, default: []].insert(newIndex) }
                if let minute { timeIndex[minute, default: []].insert(newIndex) }
                if let burst = asset.context?.burstID { burstIndex[burst, default: []].insert(newIndex) }
                if let key = locationKeys.first { locationIndex[key, default: []].insert(newIndex) }
            }
            if index % 50 == 0 && index < candidates.count - 1 && now.timeIntervalSince(lastGroupsEmitTime) >= 1.2 {
                lastGroupsEmitTime = now
                groupsUpdate(Self.groups(clusters, qualityByAssetID: qualityByAssetID))
            }
        }

        progress(candidates.count, candidates.count)
        findings(qualityAssessments, issues)
        return Self.groups(clusters, qualityByAssetID: qualityByAssetID)
    }

    /// Keeper order inside a similar group. The quality score comes from a small preview, so it
    /// cannot tell a full-size original from a downscaled or re-compressed copy; a resave can even
    /// score slightly higher. Resolution therefore wins whenever it differs clearly, unless the
    /// larger item has a visible problem (blur, very dark, very bright) that the smaller one lacks.
    static func prefersAsSimilarKeeper(_ lhs: UniversalMediaAsset, _ rhs: UniversalMediaAsset,
                                       quality: [String: VisualQualityReport]) -> Bool {
        let lhsScore = UniversalKeeperPolicy.qualityScore(for: lhs)
        let rhsScore = UniversalKeeperPolicy.qualityScore(for: rhs)
        if lhsScore != rhsScore { return lhsScore > rhsScore }

        let lhsFlagged = !(quality[lhs.id]?.assessment?.findings.filter { $0 != .lowResolution }.isEmpty ?? true)
        let rhsFlagged = !(quality[rhs.id]?.assessment?.findings.filter { $0 != .lowResolution }.isEmpty ?? true)
        if lhsFlagged != rhsFlagged { return !lhsFlagged }

        let lhsPixels = Int64(max(0, lhs.pixelWidth)) * Int64(max(0, lhs.pixelHeight))
        let rhsPixels = Int64(max(0, rhs.pixelWidth)) * Int64(max(0, rhs.pixelHeight))
        // Tiers 1.5× apart keep the comparison transitive: a clear size gap decides, near sizes
        // fall through to measured quality.
        let lhsTier = resolutionTier(lhsPixels)
        let rhsTier = resolutionTier(rhsPixels)
        if lhsTier != rhsTier { return lhsTier > rhsTier }

        let lhsReport = quality[lhs.id]?.compositeScore ?? 0
        let rhsReport = quality[rhs.id]?.compositeScore ?? 0
        let lhsBucket = lhsReport.isFinite ? Int((lhsReport / 2.0).rounded()) : Int.min
        let rhsBucket = rhsReport.isFinite ? Int((rhsReport / 2.0).rounded()) : Int.min
        if lhsBucket != rhsBucket { return lhsBucket > rhsBucket }

        // Remaining ties follow the shared keeper policy (pixels, bytes, duration, date, name).
        return UniversalKeeperPolicy.prefersAsKeeper(lhs, rhs)
    }

    static func resolutionTier(_ pixels: Int64) -> Int {
        guard pixels > 0 else { return 0 }
        return 1 + Int((log(Double(pixels)) / log(1.5)).rounded(.down))
    }

    private static func groups(_ clusters: [Cluster], qualityByAssetID: [String: VisualQualityReport]) -> [UniversalSimilarityGroup] {
        return clusters.compactMap { cluster in
            guard cluster.members.count > 1 else { return nil }
            let sortedMembers = cluster.members.sorted { prefersAsSimilarKeeper($0, $1, quality: qualityByAssetID) }
            return UniversalSimilarityGroup(
                id: "similar:" + StableDigest.fnv1a64(sortedMembers.map(\.id).sorted().joined(separator: "|")),
                assets: sortedMembers,
                maximumDistance: cluster.maximumDistance,
                strength: cluster.visionOnly && cluster.maximumDistance <= 0.4 ? .verySimilar : .similar,
                keeperID: sortedMembers.first?.id
            )
        }
    }

    /// The cache rows `descriptor` checks, read once per item: by its prefetch when it had one.
    private func cachedLookup(for asset: UniversalMediaAsset, similarityEnabled: Bool) async -> CachedLookup {
        if let known = prefetchedLookups.removeValue(forKey: asset.id) { return known }
        // Without similarity only the quality row is used; with it, only the visual row.
        if !similarityEnabled {
            let quality = await fingerprintCache.get(asset: asset, algorithm: MediaAnalysisVersion.quality)
            return CachedLookup(quality: quality, visual: nil)
        }
        let visual = await fingerprintCache.get(asset: asset, algorithm: MediaAnalysisVersion.visual)
        return CachedLookup(quality: nil, visual: visual)
    }

    /// Mirrors the cache checks in `descriptor` without unarchiving, so prefetch skips cached items.
    /// The rows it read are kept for that item's own analysis.
    private func hasCachedDescriptor(for asset: UniversalMediaAsset, similarityEnabled: Bool) async -> Bool {
        let lookup = await cachedLookup(for: asset, similarityEnabled: similarityEnabled)
        prefetchedLookups[asset.id] = lookup
        if !similarityEnabled, lookup.quality?.quality != nil { return true }
        guard let cached = lookup.visual else { return false }
        return cached.coarseHash != nil && cached.quality != nil && cached.featurePrintData != nil
    }

    private func descriptor(for asset: UniversalMediaAsset, provider: any SimilarityImageProviding,
                            allowNetwork: Bool, similarityEnabled: Bool,
                            prefetched: Task<CGImage?, Error>? = nil) async throws -> (feature: VNFeaturePrintObservation?, hash: UInt64, quality: QualityAssessment) {
        let algorithm = similarityEnabled ? MediaAnalysisVersion.visual : MediaAnalysisVersion.quality
        let lookup = await cachedLookup(for: asset, similarityEnabled: similarityEnabled)
        if !similarityEnabled, let cached = lookup.quality, let quality = cached.quality {
            metrics.cacheHits += 1; return (nil, 0, quality)
        }
        if similarityEnabled,
           let cached = lookup.visual,
           let hash = cached.coarseHash, let quality = cached.quality,
           let data = cached.featurePrintData,
           let feature = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data) {
            metrics.cacheHits += 1
            return (feature, hash, quality)
        }
        metrics.decodedPreviews += 1
        let image: CGImage
        if let prefetched, let ready = try await withTaskCancellationHandler(operation: {
            try await prefetched.value
        }, onCancel: {
            prefetched.cancel()
        }) {
            image = ready
        } else {
            image = try await provider.similarityImage(for: asset, maximumPixelSize: 384, allowNetwork: allowNetwork)
        }
        try Task.checkCancellation()
        if similarityEnabled { metrics.featurePrintRequests += 1 }
        let value = try autoreleasepool { () throws -> (VNFeaturePrintObservation?, UInt64, QualityAssessment) in
            (similarityEnabled ? featurePrint(for: image) : nil, similarityEnabled ? try coarseHash(for: image) : 0, VisualQualityEngine.evaluateQuality(for: image, asset: asset).assessment ?? .unavailable)
        }
        let data = value.0.flatMap { try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) }
        var entry = MediaFingerprintDiskCache.CacheEntry(assetID: asset.id, digest: "", byteCount: asset.byteCount ?? 0,
                                                        coarseHash: value.1, featurePrintData: data)
        entry.quality = value.2
        await fingerprintCache.store(asset: asset, algorithm: algorithm, entry: entry)
        return (value.0, value.1, value.2)
    }

    private func featurePrint(for image: CGImage) -> VNFeaturePrintObservation? {
        Self.computeFeaturePrint(for: image)
    }

    /// Computes normalized Vision feature prints (Revision 2 on macOS 14+ / iOS 17+) matching the [0, 1] similarity thresholds.
    static func computeFeaturePrint(for image: CGImage) -> VNFeaturePrintObservation? {
        autoreleasepool {
            let request = VNGenerateImageFeaturePrintRequest()
            if #available(macOS 14.0, iOS 17.0, *) {
                request.revision = VNGenerateImageFeaturePrintRequestRevision2
            } else {
                request.revision = VNGenerateImageFeaturePrintRequestRevision1
            }
            request.imageCropAndScaleOption = .scaleFit
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                return request.results?.first as? VNFeaturePrintObservation
            } catch {
                return nil
            }
        }
    }

    private func coarseHash(for image: CGImage) throws -> UInt64 {
        let width = 9
        let height = 8
        var rgbaPixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &rgbaPixels,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: srgbSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { throw UniversalScanError.inaccessibleAsset("image preview") }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var luma = [Int](repeating: 0, count: width * height)
        var minLuma = 255
        var maxLuma = 0
        for i in 0..<(width * height) {
            let offset = i * 4
            let r = Int(rgbaPixels[offset])
            let g = Int(rgbaPixels[offset + 1])
            let b = Int(rgbaPixels[offset + 2])
            // ITU-R BT.709 luminance: Y = 0.2126 R + 0.7152 G + 0.0722 B
            let y = (2126 * r + 7152 * g + 722 * b) / 10000
            luma[i] = y
            if y < minLuma { minLuma = y }
            if y > maxLuma { maxLuma = y }
        }

        // Degenerate solid flat color images
        guard (maxLuma - minLuma) >= 4 else { return 0 }

        var hash: UInt64 = 0
        for row in 0..<height {
            let rowOffset = row * width
            for column in 0..<(width - 1) {
                hash <<= 1
                if luma[rowOffset + column] > luma[rowOffset + column + 1] { hash |= 1 }
            }
        }
        return (hash == UInt64.max) ? 0 : hash
    }

    private func nearbyLocationKeys(_ location: MediaLocation?) -> [String] {
        guard let location, location.latitude.isFinite, location.longitude.isFinite,
              abs(location.latitude) <= 90, abs(location.longitude) <= 180 else { return [] }
        let lat = Int(floor(location.latitude * 1_000))
        let lon = Int(floor(location.longitude * 1_000))
        var keys = ["\(lat):\(lon)"]
        for a in -1...1 { for b in -1...1 where a != 0 || b != 0 { keys.append("\(lat + a):\(lon + b)") } }
        return keys
    }

    private func bandKeys(for hash: UInt64, neighbors: Bool = false) -> [UInt32] {
        (0..<8).flatMap { band -> [UInt32] in
            let value = UInt32((hash >> UInt64(band * 8)) & 0xff)
            let prefix = UInt32(band) << 8
            return [prefix | value] + (neighbors ? (0..<8).map { prefix | (value ^ (1 << $0)) } : [])
        }
    }
}
