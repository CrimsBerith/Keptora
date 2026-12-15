import Foundation

public enum LibraryAnalysisUpdate: Sendable {
    case catalogue([UniversalMediaAsset], [LibrarySourceCoverage], LibrarySourceCatalogue)
    case progress(AnalysisStage, AnalysisStageProgress)
    case exact([UniversalExactGroup], [String: UniversalExactFingerprint], [UniversalMediaAsset], [AnalysisIssue])
    case photoGroups([UniversalSimilarityGroup])
    case exactGroups([UniversalExactGroup])
    case photos([UniversalSimilarityGroup], [String: QualityAssessment], [AnalysisIssue])
    case findings([String: QualityAssessment], [AnalysisIssue])
    case videos([UniversalSimilarityGroup], [AnalysisIssue])
    case bursts([BurstSequenceGroup])
    case failure(AnalysisStage, String)
    case metrics(AnalysisStage, AnalysisWorkMetrics)
    case finished(AnalysisSessionProgress)

    /// Progress ticks change nothing worth saving.
    public var isProgress: Bool {
        if case .progress = self { return true }
        return false
    }
}

/// Analyzers report progress for every item. Spawning a Task per item to reach the
/// coordinator actor queued thousands of tasks on large libraries; this gate drops
/// reports that would be throttled anyway before any task is created.
final class AnalysisProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    private let interval: TimeInterval
    init(interval: TimeInterval = 0.3) { self.interval = interval }
    func admit(done: Int, total: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard done == 0 || done >= total || now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
    }
}

/// Three bounded passes share one catalogue. Each photo is decoded once for both
/// quality and similarity. Large original hashing cannot hold back preview results.
public actor LibraryAnalysisCoordinator {
    private var session = AnalysisSessionProgress()
    private var lastProgress: [AnalysisStage: Date] = [:]
    private var lastProcessed: [AnalysisStage: Int] = [:]
    private let receive: @Sendable (LibraryAnalysisUpdate) async -> Void
    private var configuration = LibraryConfiguration()
    private var control: LibraryAnalysisControl?
    private let fingerprintCache: MediaFingerprintDiskCache
    /// - Parameter fingerprintCache: Where analysis results are cached between scans. Tests pass
    ///   their own cache so they never read or write the person's real one.
    public init(fingerprintCache: MediaFingerprintDiskCache = .shared,
                receive: @escaping @Sendable (LibraryAnalysisUpdate) async -> Void) {
        self.fingerprintCache = fingerprintCache
        self.receive = receive
    }

    private func progress(_ stage: AnalysisStage, done: Int, total: Int) async {
        guard session.stages[stage]?.isTerminal != true else { return }
        guard done >= (lastProcessed[stage] ?? 0) else { return }
        let now = Date()
        guard done == 0 || done == total || now.timeIntervalSince(lastProgress[stage] ?? .distantPast) >= 0.35 else { return }
        lastProcessed[stage] = done
        lastProgress[stage] = now
        let value = AnalysisStageProgress(status: .running, processed: done, total: total)
        session.update(stage, value); await receive(.progress(stage, value))
    }
    private func complete(_ stage: AnalysisStage, count: Int, issues: [AnalysisIssue]) async {
        let value = AnalysisStageProgress(status: issues.isEmpty ? .completed : .partial, processed: count, total: count)
        session.update(stage, value); await receive(.progress(stage, value))
    }
    private func fail(_ stage: AnalysisStage, error: Error) async {
        let value = AnalysisStageProgress(status: .failed)
        session.update(stage, value); await receive(.progress(stage, value))
        await receive(.failure(stage, error.localizedDescription))
    }
    public func run(adapter: UnifiedLibraryAdapter, allowNetwork: Bool,
                    configuration: LibraryConfiguration = .init(), control: LibraryAnalysisControl? = nil,
                    checkpoint: UniversalScanCheckpoint? = nil,
                    forwardPartialCatalogue: Bool = true,
                    checkpointUpdate: @escaping @Sendable (UniversalScanCheckpoint) -> Void = { _ in /* not reported */ }) async throws {
        self.configuration = configuration; self.control = control
        self.session = AnalysisSessionProgress()
        lastProgress.removeAll(); lastProcessed.removeAll()
        // Decode the fingerprint cache while the catalogue loads instead of on the first lookup.
        let cache = fingerprintCache
        Task.detached(priority: .utility) { await cache.prewarm() }
        try await control?.waitIfPaused()
        await progress(.catalogue, done: 0, total: 0)
        // When the caller already shows a catalogue, partial snapshots only shrink it and make
        // the UI redo selection matching; the complete catalogue below is always sent.
        var onPartial: (@Sendable ([UniversalMediaAsset], [LibrarySourceCoverage], LibrarySourceCatalogue) async -> Void)?
        if forwardPartialCatalogue {
            onPartial = { items, coverage, catalogue in await self.receive(.catalogue(items, coverage, catalogue)) }
        }
        let assets = try await adapter.enumerateAssets(control: control, onSourceBatch: onPartial)
        let coverage = await adapter.coverage
        await receive(.catalogue(assets, coverage, await adapter.catalogue))
        let catalogueStatus = AnalysisStageProgress(status: coverage.contains { $0.error != nil } ? .partial : .completed,
                                                   processed: assets.count, total: assets.count)
        session.update(.catalogue, catalogueStatus); await receive(.progress(.catalogue, catalogueStatus))
        // Capture time alone is not evidence of a burst. Before the photo pass has visual
        // evidence, only photos that share the camera's burst ID are grouped; the photo pass
        // publishes the full result. Bursts are a similarity finding, so they follow its setting.
        if configuration.similarityEnabled {
            let bursts = BurstSequenceAnalyzer.analyzeBursts(assets: assets)
            if !bursts.isEmpty { await receive(.bursts(configuredBursts(bursts, quality: [:]))) }
        } else {
            await receive(.bursts([]))
        }
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask(priority: .utility) { try await self.exact(assets, adapter: adapter, allowNetwork: allowNetwork, checkpoint: checkpoint, checkpointUpdate: checkpointUpdate) }
                group.addTask(priority: .utility) { try await self.photos(assets, adapter: adapter, allowNetwork: allowNetwork) }
                if configuration.similarityEnabled {
                    group.addTask(priority: .utility) { try await self.videos(assets, adapter: adapter, allowNetwork: allowNetwork) }
                } else {
                    await complete(.videos, count: 0, issues: [])
                }
                try await group.waitForAll()
            }
            try Task.checkCancellation()
            // Results first: writing the cache can take a while on large libraries and must
            // not hold the UI at 100%.
            await receive(.finished(session))
            await fingerprintCache.persistToDisk()
        } catch {
            session.cancel()
            await fingerprintCache.persistToDisk()
            throw error
        }
    }
    private func exact(_ assets: [UniversalMediaAsset], adapter: UnifiedLibraryAdapter, allowNetwork: Bool,
                       checkpoint: UniversalScanCheckpoint?, checkpointUpdate: @escaping @Sendable (UniversalScanCheckpoint) -> Void) async throws {
        do {
            let scanner = UniversalExactScanner(fingerprintCache: fingerprintCache)
            let gate = AnalysisProgressGate()
            let result = try await scanner.scan(adapter: adapter, allowNetwork: allowNetwork,
                fingerprintAllAssets: false, preloadedAssets: assets, resuming: checkpoint, control: control,
                checkpointInterval: configuration.checkpointInterval, checkpointUpdate: checkpointUpdate, groupsUpdate: { groups in Task { await self.exactGroups(groups) } }) { done, total, _ in
                    guard gate.admit(done: done, total: total) else { return }
                    Task { await self.progress(.exact, done: done, total: total) }
                }
            try Task.checkCancellation()
            await complete(.exact, count: assets.count, issues: result.issues)
            await receive(.exact(configuredExact(result.groups), result.fingerprintsByAssetID, result.assets, result.issues))
            await receive(.metrics(.exact, await scanner.metrics))
        } catch is CancellationError { throw CancellationError() }
        catch { await fail(.exact, error: error) }
    }
    private func photos(_ assets: [UniversalMediaAsset], adapter: UnifiedLibraryAdapter, allowNetwork: Bool) async throws {
        let analyzer = VisualSimilarityAnalyzer(fingerprintCache: fingerprintCache)
        let gate = AnalysisProgressGate()
        do {
            let groups = try await analyzer.analyze(assets: assets, provider: adapter, allowNetwork: allowNetwork,
                threshold: configuration.visualThreshold, control: control, similarityEnabled: configuration.similarityEnabled,
                groupsUpdate: { groups in Task { await self.photoGroups(groups) } },
                findings: { quality, issues in Task { await self.photoFindings(quality, issues) } }) { done, total in
                    guard gate.admit(done: done, total: total) else { return }
                    Task { await self.progress(.photos, done: done, total: total) }
                }
            try Task.checkCancellation()
            let issues = await analyzer.issues
            let quality = await analyzer.qualityAssessments
            await complete(.photos, count: assets.filter { $0.mediaKind == .image }.count, issues: issues)
            await receive(.photos(configuredSimilar(groups), quality, issues))
            if configuration.similarityEnabled { await publishBursts(assets, similar: groups, quality: quality) }
            await receive(.metrics(.photos, await analyzer.metrics))
        } catch is CancellationError { throw CancellationError() }
        catch { await fail(.photos, error: error) }
    }
    private func photoGroups(_ groups: [UniversalSimilarityGroup]) async {
        guard session.stages[.photos]?.isTerminal != true else { return }
        await receive(.photoGroups(configuredSimilar(groups)))
    }
    private func exactGroups(_ groups: [UniversalExactGroup]) async {
        guard session.stages[.exact]?.isTerminal != true else { return }
        await receive(.exactGroups(configuredExact(groups)))
    }
    private func photoFindings(_ quality: [String: QualityAssessment], _ issues: [AnalysisIssue]) async {
        guard session.stages[.photos]?.isTerminal != true else { return }
        await receive(.findings(quality, issues))
    }
    private func videos(_ assets: [UniversalMediaAsset], adapter: UnifiedLibraryAdapter, allowNetwork: Bool) async throws {
        let analyzer = VideoSimilarityAnalyzer(fingerprintCache: fingerprintCache)
        let gate = AnalysisProgressGate()
        do {
            let groups = try await analyzer.analyze(assets: assets, provider: adapter, allowNetwork: allowNetwork, control: control) { done, total in
                guard gate.admit(done: done, total: total) else { return }
                Task { await self.progress(.videos, done: done, total: total) }
            }
            try Task.checkCancellation()
            let issues = await analyzer.issues
            await receive(.videos(configuredSimilar(groups), issues))
            await complete(.videos, count: assets.filter { $0.mediaKind == .video }.count, issues: issues)
        } catch is CancellationError { throw CancellationError() }
        catch { await fail(.videos, error: error) }
    }
    private func configuredExact(_ groups: [UniversalExactGroup]) -> [UniversalExactGroup] {
        groups.map { .init(digest: $0.digest, assets: $0.assets, keeperID: configuration.keeperID(in: $0.assets)) }
    }
    /// Bursts confirmed by a shared burst ID or by membership of one visual similarity group.
    private func publishBursts(_ assets: [UniversalMediaAsset], similar groups: [UniversalSimilarityGroup],
                               quality: [String: QualityAssessment]) async {
        var membership: [String: Set<Int>] = [:]
        for (index, group) in groups.enumerated() {
            for item in group.assets { membership[item.id, default: []].insert(index) }
        }
        let bursts = BurstSequenceAnalyzer.analyzeBursts(assets: assets, isVisuallySimilar: { lhs, rhs in
            guard let a = membership[lhs.id], let b = membership[rhs.id] else { return false }
            return !a.isDisjoint(with: b)
        })
        await receive(.bursts(configuredBursts(bursts, quality: quality)))
    }
    /// The burst keeper follows the person's keeper setting, like every other group.
    private func configuredBursts(_ bursts: [BurstSequenceGroup], quality: [String: QualityAssessment]) -> [BurstSequenceGroup] {
        bursts.map { burst in
            let keeperID = configuration.keeperID(in: burst.assets, recommendedKeeperID: burst.keeperID, quality: quality) ?? burst.keeperID
            var ordered = burst.assets
            if let index = ordered.firstIndex(where: { $0.id == keeperID }), index > 0 {
                ordered.insert(ordered.remove(at: index), at: 0)
            }
            return BurstSequenceGroup(id: burst.id, assets: ordered, keeperID: keeperID, timeSpanSeconds: burst.timeSpanSeconds)
        }
    }
    private func configuredSimilar(_ groups: [UniversalSimilarityGroup]) -> [UniversalSimilarityGroup] {
        guard configuration.similarityEnabled else { return [] }
        return groups.map { .init(id: $0.id, assets: $0.assets, maximumDistance: $0.maximumDistance, strength: $0.strength,
                          mediaKind: $0.mediaKind, keeperID: configuration.keeperID(in: $0.assets, recommendedKeeperID: $0.keeperID)) }
    }
}
