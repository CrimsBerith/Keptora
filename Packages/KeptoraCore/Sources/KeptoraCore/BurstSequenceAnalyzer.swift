import Foundation

/// Represents a rapid succession / burst shot cluster where multiple similar photos were taken in seconds.
public struct BurstSequenceGroup: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let assets: [UniversalMediaAsset]
    public let keeperID: String
    public let timeSpanSeconds: Double
    
    public init(
        id: String,
        assets: [UniversalMediaAsset],
        keeperID: String,
        timeSpanSeconds: Double
    ) {
        self.id = id
        self.assets = assets
        self.keeperID = keeperID
        self.timeSpanSeconds = timeSpanSeconds
    }
    
    public var keeper: UniversalMediaAsset? {
        assets.first { $0.id == keeperID }
    }
    
    public var removableCopies: [UniversalMediaAsset] {
        assets.filter { $0.id != keeperID && !$0.isProtectedFromGlobalSelection }
    }
    
    public var reclaimableBytes: Int64 {
        removableCopies.reduce(0) { $0 + ($1.byteCount ?? 0) }
    }
}

/// Analyzer for detecting rapid sequential bursts and selecting the single sharpest keeper.
public enum BurstSequenceAnalyzer: Sendable {
    
    /// Groups images captured within `maximumInterval` (default: 2.5s) of adjacent photos.
    public static func analyzeBursts(
        assets: [UniversalMediaAsset],
        maximumInterval: TimeInterval = 2.5
    ) -> [BurstSequenceGroup] {
        let datedAssets = assets
            .filter {
                $0.mediaKind == .image && eventDate(for: $0) != nil &&
                    ($0.context?.captureTimeIsReliable == true || $0.context?.burstID != nil)
            }
            .sorted {
                if $0.sourceID != $1.sourceID { return $0.sourceID < $1.sourceID }
                let lhsDate = eventDate(for: $0) ?? .distantPast
                let rhsDate = eventDate(for: $1) ?? .distantPast
                return lhsDate == rhsDate ? $0.id < $1.id : lhsDate < rhsDate
            }
        
        guard datedAssets.count > 1 else { return [] }
        
        var clusters: [[UniversalMediaAsset]] = []
        var currentCluster: [UniversalMediaAsset] = [datedAssets[0]]
        
        for i in 1..<datedAssets.count {
            let prev = datedAssets[i - 1]
            let curr = datedAssets[i]
            
            let previousDate = eventDate(for: prev) ?? .distantPast
            let currentDate = eventDate(for: curr) ?? .distantFuture
            let clusterStart = currentCluster.first.flatMap(eventDate(for:)) ?? previousDate
            let timeDiff = currentDate.timeIntervalSince(previousDate)
            let totalSpan = currentDate.timeIntervalSince(clusterStart)
            
            // Check if within rapid sequence window and same dimension aspect ratio
            let hasValidDimensions = prev.pixelWidth > 0 && prev.pixelHeight > 0 && curr.pixelWidth > 0 && curr.pixelHeight > 0
            let sameAspect = !hasValidDimensions || {
                let aspectPrev = Float(prev.pixelWidth) / Float(max(prev.pixelHeight, 1))
                let aspectCurr = Float(curr.pixelWidth) / Float(max(curr.pixelHeight, 1))
                return abs(aspectPrev - aspectCurr) < 0.05
            }()
            
            if prev.sourceID == curr.sourceID && timeDiff >= 0 && timeDiff <= maximumInterval &&
                totalSpan <= 20.0 && currentCluster.count < 30 && sameAspect {
                currentCluster.append(curr)
            } else {
                if currentCluster.count >= 2 {
                    clusters.append(currentCluster)
                }
                currentCluster = [curr]
            }
        }
        
        if currentCluster.count >= 2 {
            clusters.append(currentCluster)
        }
        
        return clusters.map { cluster in
            let sortedMembers = cluster.sorted { lhs, rhs in
                let lhsScore = UniversalKeeperPolicy.qualityScore(for: lhs)
                let rhsScore = UniversalKeeperPolicy.qualityScore(for: rhs)
                if lhsScore != rhsScore { return lhsScore > rhsScore }
                
                let lhsPixels = lhs.pixelWidth * lhs.pixelHeight
                let rhsPixels = rhs.pixelWidth * rhs.pixelHeight
                if lhsPixels != rhsPixels { return lhsPixels > rhsPixels }
                
                let lhsBytes = lhs.byteCount ?? 0
                let rhsBytes = rhs.byteCount ?? 0
                if lhsBytes != rhsBytes { return lhsBytes > rhsBytes }
                
                return UniversalKeeperPolicy.prefersAsKeeper(lhs, rhs)
            }
            
            let startTime = cluster.first?.creationDate ?? Date()
            let endTime = cluster.last?.creationDate ?? Date()
            let span = max(0.1, endTime.timeIntervalSince(startTime))
            let stableDigest = StableDigest.fnv1a64(cluster.map(\.id).sorted().joined(separator: "|"))
            
            return BurstSequenceGroup(
                id: "burst:\(stableDigest)",
                assets: sortedMembers,
                keeperID: sortedMembers.first?.id ?? "",
                timeSpanSeconds: span
            )
        }
    }

    private static func eventDate(for asset: UniversalMediaAsset) -> Date? {
        if asset.context?.captureTimeIsReliable == true, let captureDate = asset.context?.captureDate {
            return captureDate
        }
        return asset.creationDate
    }
}
