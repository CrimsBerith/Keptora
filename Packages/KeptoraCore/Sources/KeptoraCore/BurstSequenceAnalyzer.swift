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
///
/// Capture time alone does not make a burst: photos taken seconds apart can show different
/// subjects. A time cluster only becomes a burst where its members share the camera's burst ID,
/// or where `isVisuallySimilar` confirms them; members that neither confirms are left out.
public enum BurstSequenceAnalyzer: Sendable {

    /// Groups images captured within `maximumInterval` (default: 2.5s) of adjacent photos.
    /// - Parameter isVisuallySimilar: Visual evidence, such as membership of one similarity group.
    ///   Without it, only photos that share a system burst ID are grouped.
    public static func analyzeBursts(
        assets: [UniversalMediaAsset],
        maximumInterval: TimeInterval = 2.5,
        isVisuallySimilar: ((UniversalMediaAsset, UniversalMediaAsset) -> Bool)? = nil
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
        
        return clusters.flatMap { confirmedMembers(of: $0, isVisuallySimilar: isVisuallySimilar) }.map { cluster in
            let sortedMembers = cluster.sorted(by: UniversalKeeperPolicy.prefersAsKeeper)
            
            let startTime = cluster.first.flatMap(eventDate(for:)) ?? Date()
            let endTime = cluster.last.flatMap(eventDate(for:)) ?? startTime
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

    /// Splits a time cluster into the parts that evidence ties together: a shared system burst ID
    /// or a visual match. Parts keep capture order; single photos are dropped.
    private static func confirmedMembers(
        of cluster: [UniversalMediaAsset],
        isVisuallySimilar: ((UniversalMediaAsset, UniversalMediaAsset) -> Bool)?
    ) -> [[UniversalMediaAsset]] {
        var parent = Array(cluster.indices)
        func root(_ index: Int) -> Int {
            var cursor = index
            while parent[cursor] != cursor { cursor = parent[cursor] }
            var node = index
            while parent[node] != cursor { let next = parent[node]; parent[node] = cursor; node = next }
            return cursor
        }
        for i in cluster.indices {
            for j in cluster.indices where j > i {
                let lhs = cluster[i], rhs = cluster[j]
                let sameBurst = lhs.context?.burstID != nil && lhs.context?.burstID == rhs.context?.burstID
                guard sameBurst || isVisuallySimilar?(lhs, rhs) == true else { continue }
                let a = root(i), b = root(j)
                if a != b { parent[max(a, b)] = min(a, b) }
            }
        }
        var parts: [Int: [UniversalMediaAsset]] = [:]
        var order: [Int] = []
        for index in cluster.indices {
            let key = root(index)
            if parts[key] == nil { order.append(key) }
            parts[key, default: []].append(cluster[index])
        }
        return order.compactMap { key in
            guard let members = parts[key], members.count >= 2 else { return nil }
            return members
        }
    }

    private static func eventDate(for asset: UniversalMediaAsset) -> Date? {
        if asset.context?.captureTimeIsReliable == true, let captureDate = asset.context?.captureDate {
            return captureDate
        }
        return asset.creationDate
    }
}
