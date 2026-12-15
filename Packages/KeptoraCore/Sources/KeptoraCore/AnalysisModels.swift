import Foundation

public enum MediaAnalysisVersion {
    public static let exact = "exact-library-v3"
    public static var visual: String {
        if #available(macOS 14.0, iOS 17.0, *) { return "visual-fit-v4-vision2" }
        return "visual-fit-v3-vision1"
    }
    public static let quality = "quality-luma-v3"
    public static var video: String {
        if #available(macOS 14.0, iOS 17.0, *) { return "video-frame-prints-v2-vision2-320px" }
        return "video-frame-prints-v1-vision1-320px"
    }
}
public struct AnalysisWorkMetrics: Codable, Sendable {
    public var decodedPreviews = 0
    public var featurePrintRequests = 0
    public var cacheHits = 0
    public var hashedOriginals = 0
    public init() {}
}

public enum AnalysisStage: String, Codable, CaseIterable, Sendable {
    case catalogue, exact, photos, videos
    public var titleKey: String {
        switch self {
        case .catalogue: return "Loading sources"
        case .exact: return "Checking exact copies"
        case .photos: return "Comparing photos and quality"
        case .videos: return "Comparing videos"
        }
    }
}

public enum AnalysisIssueReason: String, Codable, Sendable, CaseIterable {
    case downloadRequired, accessDenied, missing, unreadable, unsupported, cancelled, other
    public var titleKey: String {
        switch self {
        case .downloadRequired: return "Download required"
        case .accessDenied: return "Access unavailable"
        case .missing: return "Item unavailable"
        case .unreadable: return "Could not read this item"
        case .unsupported: return "Format could not be analyzed"
        case .cancelled: return "Analysis cancelled"
        case .other: return "Analysis could not finish"
        }
    }
}

public struct AnalysisIssue: Codable, Hashable, Sendable, Identifiable {
    public let assetID: String
    public let sourceID: String
    public let stage: AnalysisStage
    public let reason: AnalysisIssueReason
    public var id: String { stage.rawValue + ":" + assetID + ":" + reason.rawValue }
    public init(assetID: String, sourceID: String, stage: AnalysisStage, reason: AnalysisIssueReason) {
        self.assetID = assetID; self.sourceID = sourceID; self.stage = stage; self.reason = reason
    }
}

public struct AnalysisStageProgress: Equatable, Codable, Sendable {
    public enum Status: String, Codable, Sendable { case waiting, running, completed, partial, failed, cancelled }
    public var status: Status = .waiting
    public var processed = 0
    public var total = 0
    public init(status: Status = .waiting, processed: Int = 0, total: Int = 0) {
        self.status = status; self.processed = processed; self.total = total
    }
    public var isTerminal: Bool { [.completed, .partial, .failed, .cancelled].contains(status) }
}

public struct AnalysisSessionProgress: Codable, Sendable {
    public private(set) var stages: [AnalysisStage: AnalysisStageProgress] = [:]
    public init() { for stage in AnalysisStage.allCases { stages[stage] = .init() } }
    public mutating func update(_ stage: AnalysisStage, _ progress: AnalysisStageProgress) {
        guard stages[stage]?.isTerminal != true || progress.isTerminal else { return }
        stages[stage] = progress
    }
    public mutating func cancel() {
        for stage in AnalysisStage.allCases where stages[stage]?.isTerminal != true {
            stages[stage]?.status = .cancelled
        }
    }
    public var isFinished: Bool { AnalysisStage.allCases.allSatisfy { stages[$0]?.isTerminal == true } }
    public var isComplete: Bool { AnalysisStage.allCases.allSatisfy { stages[$0]?.status == .completed } }
}

/// Persistent evidence is usable only when the source exposes a meaningful revision.
public enum MediaRevisionPolicy {
    public static func key(for asset: UniversalMediaAsset, algorithm: String, stripNonIntrinsic: Bool = false) -> String? {
        guard let modified = asset.modificationDate, modified.timeIntervalSince1970.isFinite else { return nil }
        switch asset.reference {
        case .file:
            if !stripNonIntrinsic {
                guard let bytes = asset.byteCount, bytes >= 0, asset.fileRevision != nil else { return nil }
            } else {
                guard asset.fileRevision != nil else { return nil }
            }
        case .photoLibrary: break
        }
        // JSON keeps subsecond precision; include all resource/selection-relevant metadata.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var revision = asset.with(sourceID: "", requiresNetwork: false)
        if stripNonIntrinsic {
            var strippedContext = revision.context
            if strippedContext != nil {
                strippedContext?.albums = []
            }
            revision = revision.with(
                byteCount: .some(nil),
                isFavorite: false,
                hasAlbumMembership: false,
                context: .some(strippedContext)
            )
        }
        // An overlapping root is a route, not a different content revision.
        if case .file(let url) = revision.reference {
            revision = revision.with(reference: .file(ResolvedPathCache.shared.resolve(url)))
        }
        guard let data = try? encoder.encode(revision) else { return nil }
        return algorithm + ":" + data.base64EncodedString()
    }
    public static func fingerprintKey(for asset: UniversalMediaAsset, algorithm: String) -> String? {
        key(for: asset, algorithm: algorithm, stripNonIntrinsic: true)
    }
    public static func same(_ lhs: UniversalMediaAsset, _ rhs: UniversalMediaAsset, algorithm: String) -> Bool {
        guard let a = key(for: lhs, algorithm: algorithm), let b = key(for: rhs, algorithm: algorithm) else { return false }
        return a == b
    }
}

public struct PendingLibrarySelection: Sendable {
    public let available: [UniversalMediaAsset]
    public let pending: [UniversalMediaAsset]
    public let unresolvedIDs: Set<String>
    public var ids: Set<String> { Set((available + pending).map(\.id)).union(unresolvedIDs) }
    public init(ids: Set<String>, current: [UniversalMediaAsset], previous: [UniversalMediaAsset], coverage: [LibrarySourceCoverage]) {
        let currentIDs = Set(current.map(\.id))
        available = current.filter { ids.contains($0.id) }
        unresolvedIDs = ids.subtracting(Set((current + previous).map(\.id)))
        pending = UnifiedLibraryAdapter.uniqueReferences(previous).filter { item in
            guard ids.contains(item.id), !currentIDs.contains(item.id) else { return false }
            let report = coverage.first { $0.id == item.sourceID }
            // Photos access and partial folder enumeration cannot prove deletion.
            if case .photoLibrary = item.reference { return true }
            return report == nil || report?.authorization != .authorized || report?.error != nil || report?.enumerationComplete == false
        }
    }
}

public actor LibrarySelectionArchive {
    private let url: URL
    private var lastSequence = -1
    public init(name: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        url = base.appendingPathComponent("Keptora", isDirectory: true).appendingPathComponent(name + ".json")
    }
    public func load() -> [UniversalMediaAsset] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([UniversalMediaAsset].self, from: data)) ?? []
    }
    public func loadStrict() throws -> [UniversalMediaAsset] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([UniversalMediaAsset].self, from: Data(contentsOf: url))
    }
    public func save(_ assets: [UniversalMediaAsset], sequence: Int) throws {
        guard sequence > lastSequence else { return }
        let data = try JSONEncoder().encode(assets)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        lastSequence = sequence
    }
}

public enum LibraryFindingFilter: String, Codable, CaseIterable, Sendable, Identifiable {
    case all, copies, verySimilar, bursts, review
    public var id: String { rawValue }
    public var titleKey: String {
        switch self {
        case .all: return "All Items"
        case .copies: return "Exact Copies"
        case .verySimilar: return "Very Similar"
        case .bursts: return "Rapid Bursts"
        case .review: return "Worth Reviewing"
        }
    }
    public func ids(groups: [LibraryReviewGroup], quality: [String: QualityAssessment]) -> Set<String>? {
        switch self {
        case .all: return nil
        case .copies: return Set(groups.filter { $0.kind == .exact }.flatMap { $0.assets.map(\.id) })
        case .verySimilar: return Set(groups.filter { $0.kind == .verySimilar }.flatMap { $0.assets.map(\.id) })
        case .bursts: return Set(groups.filter { $0.kind == .burst }.flatMap { $0.assets.map(\.id) })
        case .review: return Set(quality.filter { $0.value.needsReview }.keys).union(groups.filter { $0.kind == .similar }.flatMap { $0.assets.map(\.id) })
        }
    }
}

public enum LibraryQualityFilter: String, Codable, CaseIterable, Sendable, Identifiable {
    case all, possibleBlur, lowResolution, dark, bright, issues
    public var id: String { rawValue }
    public var titleKey: String {
        switch self {
        case .all: return "All Quality Hints"
        case .possibleBlur: return "Possibly Blurry"
        case .lowResolution: return "Low Resolution"
        case .dark: return "Very Dark"
        case .bright: return "Very Bright"
        case .issues: return "Items with Problems"
        }
    }
    public func ids(quality: [String: QualityAssessment], issues: [AnalysisIssue]) -> Set<String>? {
        if self == .all { return nil }
        if self == .issues { return Set(issues.map(\.assetID)) }
        guard let finding = QualityAssessment.Finding(rawValue: rawValue) else { return [] }
        return Set(quality.filter { $0.value.findings.contains(finding) }.keys)
    }
}

/// Memo for `LibraryReviewDecisions` group digests. Keyed by the full asset list, so a changed
/// asset (new size, date or file revision) is a different key and gets a fresh digest.
final class ReviewRevisionMemo: @unchecked Sendable {
    static let current = ReviewRevisionMemo()
    private struct Key: Hashable {
        let assets: [UniversalMediaAsset]
        let legacy: Bool
    }
    private let lock = NSLock()
    private var values: [Key: String] = [:]
    private let limit = 8_192

    func value(for assets: [UniversalMediaAsset], legacy: Bool, compute: () -> String) -> String {
        let key = Key(assets: assets, legacy: legacy)
        lock.lock()
        if let cached = values[key] { lock.unlock(); return cached }
        lock.unlock()
        let value = compute()
        lock.lock()
        if values.count >= limit { values.removeAll(keepingCapacity: true) }
        values[key] = value
        lock.unlock()
        return value
    }
}

public struct LibraryReviewDecisions: Codable, Equatable, Sendable {
    private struct Choice: Codable, Equatable, Sendable { let keeperID: String; let revision: String }
    private var choices: [String: Choice] = [:]
    public private(set) var protectedIDs: Set<String> = []
    public init() {}
    private func revision(_ group: LibraryReviewGroup) -> String {
        // Keeper lookups run for every group on every gallery redraw; the digest only depends on
        // the group's assets, so each distinct asset list is encoded once.
        ReviewRevisionMemo.current.value(for: group.assets, legacy: false) { Self.computeRevision(group) }
    }
    private static func computeRevision(_ group: LibraryReviewGroup) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let assets = group.assets.map { asset -> UniversalMediaAsset in
            if case .file = asset.reference {
                return asset.with(sourceID: "", reference: .file(URL(fileURLWithPath: "/identity/" + asset.id)), displayName: "")
            }
            return asset
        }.sorted { $0.id < $1.id }
        return StableDigest.fnv1a64((try? encoder.encode(assets).base64EncodedString()) ?? "")
    }
    private func matches(_ choice: Choice, group: LibraryReviewGroup) -> Bool {
        if choice.revision == revision(group) { return true }
        // Read pre-migration decisions only against their exact original snapshot.
        let legacy = ReviewRevisionMemo.current.value(for: group.assets, legacy: true) {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            return StableDigest.fnv1a64((try? encoder.encode(group.assets.sorted { $0.id < $1.id }).base64EncodedString()) ?? "")
        }
        return choice.revision == legacy
    }
    public mutating func migrateProtectedIDs(_ mapping: [String: String]) {
        protectedIDs = Set(protectedIDs.map { mapping[$0] ?? $0 })
    }
    public func keeper(in group: LibraryReviewGroup) -> String {
        guard let choice = choices[group.id], matches(choice, group: group), group.assets.contains(where: { $0.id == choice.keeperID }) else { return group.keeperID }
        return choice.keeperID
    }
    public func hasUserKeeper(in group: LibraryReviewGroup) -> Bool {
        guard let choice = choices[group.id] else { return false }
        return matches(choice, group: group) && group.assets.contains { $0.id == choice.keeperID }
    }
    /// Resolve group revisions once per rendered block rather than per thumbnail.
    public func keeperBadgeKeys(in groups: [LibraryReviewGroup]) -> [String: String] {
        var result: [String: String] = [:]
        for group in groups {
            let id = keeper(in: group)
            if hasUserKeeper(in: group) { result[id] = "Your Keep Choice" }
            else if result[id] == nil { result[id] = "Suggested Keep" }
        }
        return result
    }
    public mutating func keep(_ id: String, in group: LibraryReviewGroup) {
        guard group.assets.contains(where: { $0.id == id }) else { return }
        choices[group.id] = .init(keeperID: id, revision: revision(group))
    }
    public func keeperReason(in group: LibraryReviewGroup, quality: [String: QualityAssessment], configuration: LibraryConfiguration = .init()) -> String {
        if hasUserKeeper(in: group) { return "Chosen by You" }
        guard let item = group.assets.first(where: { $0.id == keeper(in: group) }) else { return "Suggested Keep" }
        if item.isFavorite { return "Favorite Kept" }
        if item.hasAdjustments { return "Edited Version Kept" }
        if group.kind == .exact { return "One Identical Copy Kept" }
        if configuration.keeper == .preserve, let score = quality[item.id]?.score,
           group.assets.contains(where: { other in other.id != item.id && UniversalKeeperPolicy.qualityScore(for: other) == UniversalKeeperPolicy.qualityScore(for: item) && (quality[other.id]?.score.map { $0 < score } ?? false) }) {
            return "Suggested from Measured Detail"
        }
        return "Suggested from Available Media Information"
    }
    public mutating func protect(_ group: LibraryReviewGroup) { protectedIDs.formUnion(group.assets.map(\.id)) }
    public mutating func toggleProtection(_ id: String) {
        if !protectedIDs.insert(id).inserted { protectedIDs.remove(id) }
    }
    public func candidates(in group: LibraryReviewGroup, respecting groups: [LibraryReviewGroup] = []) -> [UniversalMediaAsset] {
        eligibleMembers(group, excluding: exclusions(in: groups).union([keeper(in: group)]))
    }
    /// Compute the shared exclusions once for a whole gallery render.
    public func candidatesByGroup(_ groups: [LibraryReviewGroup]) -> [String: [UniversalMediaAsset]] {
        let excluded = exclusions(in: groups)
        var result: [String: [UniversalMediaAsset]] = [:]
        for group in groups { result[group.id] = eligibleMembers(group, excluding: excluded) }
        return result
    }
    private func exclusions(in groups: [LibraryReviewGroup]) -> Set<String> {
        Set(groups.map { keeper(in: $0) }).union(choices.values.map(\.keeperID)).union(protectedIDs)
    }
    private func eligibleMembers(_ group: LibraryReviewGroup, excluding ids: Set<String>) -> [UniversalMediaAsset] {
        group.assets.filter { !ids.contains($0.id) && !$0.isProtectedFromGlobalSelection }
    }
    public func exactSuggestions(_ groups: [LibraryReviewGroup]) -> [UniversalMediaAsset] {
        let exact = groups.filter { $0.kind == .exact }
        // Keepers in other overlapping groups are protected too.
        let excluded = exclusions(in: groups)
        return UnifiedLibraryAdapter.uniqueReferences(exact.flatMap { eligibleMembers($0, excluding: excluded) })
    }
    public func similarSuggestions(_ groups: [LibraryReviewGroup]) -> [UniversalMediaAsset] {
        let similar = groups.filter { $0.kind == .similar || $0.kind == .verySimilar }
        let byGroup = candidatesByGroup(groups)
        return UnifiedLibraryAdapter.uniqueReferences(similar.flatMap { byGroup[$0.id] ?? [] })
    }
    public func burstSuggestions(_ groups: [LibraryReviewGroup]) -> [UniversalMediaAsset] {
        let bursts = groups.filter { $0.kind == .burst }
        let byGroup = candidatesByGroup(groups)
        return UnifiedLibraryAdapter.uniqueReferences(bursts.flatMap { byGroup[$0.id] ?? [] })
    }
    /// Exact and similar copies. Bursts are left out: shots taken a moment apart can differ in
    /// what matters (eyes open, a smile), so they are offered only through `burstSuggestions`.
    public func suggestedCandidates(_ groups: [LibraryReviewGroup]) -> [UniversalMediaAsset] {
        var seen = Set<String>()
        return (exactSuggestions(groups) + similarSuggestions(groups))
            .filter { seen.insert($0.id).inserted }
    }
    /// Drops keeper choices whose group no longer exists, whose chosen item left the group, or
    /// whose group changed since the choice (such a choice is no longer applied). Every saved
    /// choice also shields its item from suggestions in other groups, so stale ones must go.
    /// Call it only with the complete groups of a finished analysis: a partial result would
    /// drop choices whose groups simply have not been found yet.
    public mutating func pruneChoices(keepingGroupsIn groups: [LibraryReviewGroup]) {
        let byID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        choices = choices.filter { id, choice in
            guard let group = byID[id], group.assets.contains(where: { $0.id == choice.keeperID }) else { return false }
            return matches(choice, group: group)
        }
    }
    /// Items about to be removed whose group's kept item is gone, so they may be the last copy.
    /// A group whose kept item is itself being removed is the person's own choice and is not reported.
    public func copiesWithoutKeptItem(in groups: [LibraryReviewGroup], removing ids: Set<String>,
                                      isAvailable: (UniversalMediaAsset) -> Bool) -> Set<String> {
        var orphaned = Set<String>()
        for group in groups {
            let removed = group.assets.lazy.map(\.id).filter { ids.contains($0) }
            guard !removed.isEmpty else { continue }
            let keeperID = keeper(in: group)
            guard !ids.contains(keeperID) else { continue }
            if let keeper = group.assets.first(where: { $0.id == keeperID }), isAvailable(keeper) { continue }
            orphaned.formUnion(removed)
        }
        return orphaned
    }
}

public struct LibraryReviewBlock: Identifiable, Sendable {
    public let id: String
    public let assets: [UniversalMediaAsset]
    public let groups: [LibraryReviewGroup]
    /// Built once per block rather than searching every group for every grid cell.
    public let groupsByAsset: [String: [LibraryReviewGroup]]
    init(id: String, assets: [UniversalMediaAsset], groups: [LibraryReviewGroup]) {
        self.id = id
        self.assets = assets
        self.groups = groups
        var membership: [String: [LibraryReviewGroup]] = [:]
        for group in groups { for asset in group.assets { membership[asset.id, default: []].append(group) } }
        self.groupsByAsset = membership
    }
    public var titleKey: String {
        if id == "quality" { return "Worth Reviewing" }
        if id == "other" || id == "timeline" { return "All Items" }
        if groups.count == 1 { return groups[0].titleKey }
        return "Related Shots"
    }
    /// Connected blocks retain their actual relationships; they don't assert transitivity.
    public static func make(assets: [UniversalMediaAsset], groups: [LibraryReviewGroup], quality: [String: QualityAssessment], smart: Bool) -> [Self] {
        if !smart { return [.init(id: "timeline", assets: assets, groups: [])] }
        if groups.isEmpty {
            if quality.isEmpty {
                return assets.isEmpty ? [] : [.init(id: "other", assets: assets, groups: [])]
            }
            var review: [UniversalMediaAsset] = []
            var remaining: [UniversalMediaAsset] = []
            review.reserveCapacity(min(quality.count, assets.count))
            remaining.reserveCapacity(assets.count)
            for asset in assets {
                if quality[asset.id]?.needsReview == true { review.append(asset) }
                else { remaining.append(asset) }
            }
            var result: [Self] = []
            if !review.isEmpty { result.append(.init(id: "quality", assets: review, groups: [])) }
            if !remaining.isEmpty { result.append(.init(id: "other", assets: remaining, groups: [])) }
            return result
        }
        let lookup = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var parent: [String: String] = [:]
        func root(_ id: String) -> String {
            var cursor = id
            while let next = parent[cursor], next != cursor { cursor = next }
            var node = id
            while let next = parent[node], next != node { parent[node] = cursor; node = next }
            return cursor
        }
        for group in groups {
            let members = group.assets.map(\.id).filter { lookup[$0] != nil }
            guard let first = members.first else { continue }
            for id in members { if parent[id] == nil { parent[id] = id } }
            for id in members.dropFirst() {
                let a = root(first)
                let b = root(id)
                if a != b { parent[max(a, b)] = min(a, b) }
            }
        }
        var buckets: [String: [UniversalMediaAsset]] = [:]
        for asset in assets where parent[asset.id] != nil { buckets[root(asset.id), default: []].append(asset) }
        var relationBuckets: [String: [LibraryReviewGroup]] = [:]
        for group in groups {
            if let id = group.assets.first(where: { lookup[$0.id] != nil })?.id {
                relationBuckets[root(id), default: []].append(group)
            }
        }
        var result = buckets.map { key, items in
            let relations = relationBuckets[key] ?? []
            let keepers = Set(relations.map(\.keeperID))
            return Self(id: "block:" + StableDigest.fnv1a64(items.map(\.id).sorted().joined(separator: "|")), assets: items.sorted {
                if keepers.contains($0.id) != keepers.contains($1.id) { return keepers.contains($0.id) }
                return $0.id < $1.id
            }, groups: relations)
        }.sorted {
            let a = $0.groups.map(\.priority).min() ?? 3
            let b = $1.groups.map(\.priority).min() ?? 3
            return a == b ? $0.id < $1.id : a < b
        }
        let singles = assets.filter { parent[$0.id] == nil }
        let review = singles.filter { quality[$0.id]?.needsReview == true }
        let remaining = singles.filter { quality[$0.id]?.needsReview != true }
        if !review.isEmpty { result.append(.init(id: "quality", assets: review, groups: [])) }
        if !remaining.isEmpty { result.append(.init(id: "other", assets: remaining, groups: [])) }
        return result
    }
}
