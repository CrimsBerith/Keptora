import KeptoraCore
import Foundation
import Photos
import PhotosUI
import UIKit

protocol MobilePhotosDeletionAdapter: Sendable {
    func validateReviewedAssets(_ assets: [UniversalMediaAsset]) async throws
    func deleteSelectedAssets(
        localIdentifiers: [String],
        intent: PhotosRemovalIntent,
        reviewedAssets: [UniversalMediaAsset]?
    ) async throws
}

extension PhotoLibrarySourceAdapter: MobilePhotosDeletionAdapter {
    func validateReviewedAssets(_ assets: [UniversalMediaAsset]) async throws {
        try LibraryRevisionValidator.validate(assets)
    }
}

enum MobileTab: Int, CaseIterable, Identifiable {
    case library = 0
    case review = 1
    case history = 2

    var id: Int { rawValue }
}

enum MobileModalRoute: String, Identifiable {
    case filePicker
    case settings
    case paywall
    case onboarding
    case sourceSetup

    var id: String { rawValue }
}

@MainActor
final class MobileBackgroundTaskHandle {
    private var identifier: UIBackgroundTaskIdentifier = .invalid { didSet { deinitTaskID = identifier.rawValue } }
    /// Read by the nonisolated `deinit`, which must not touch main-actor state; written only on the main actor.
    nonisolated(unsafe) private var deinitTaskID = UIBackgroundTaskIdentifier.invalid.rawValue
    private let name: String

    init(name: String, expiration: (@MainActor () -> Void)? = nil) {
        self.name = name
        self.identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            expiration?()
            self?.end()
        }
        deinitTaskID = identifier.rawValue
    }

    func end() {
        guard identifier != .invalid else { return }
        let id = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    deinit {
        let taskID = deinitTaskID
        if taskID != UIBackgroundTaskIdentifier.invalid.rawValue {
            Task { @MainActor in
                UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: taskID))
            }
        }
    }
}

@MainActor
final class MobileKeptoraStore: ObservableObject {
    enum PhotosAuthorizationAction: Equatable {
        case requestSystemPermission
        case connect
        case showSettingsHelp
        case showRestrictedHelp
        case showUnavailableHelp
    }

    enum SourceSelection: Equatable {
        case none
        case photos
        case folder(URL)

        var title: String {
            switch self {
            case .none: return L10n.tr("Choose a source")
            case .photos: return L10n.tr("Photos")
            case .folder(let url): return url.lastPathComponent
            }
        }
    }

    enum ScanState: Equatable {
        case idle
        case scanning(processed: Int, total: Int, current: String)
        case paused
        case completed
        case failed(String)

        var isScanning: Bool {
            if case .scanning = self { return true }
            return false
        }
    }

    struct CleanupHistoryEntry: Identifiable, Codable, Hashable {
        enum Kind: String, Codable { case photosRecentlyDeleted, folderQuarantine }
        let id: UUID
        let kind: Kind
        let createdAt: Date
        let itemCount: Int
        let byteCount: Int64
        var folderRecord: FolderQuarantineRecord?
        var restoredAt: Date?
        var sourceBookmark: Data? = nil
        var operationState: RecoveryOperationState? = nil
    }

    @Published private(set) var source: SourceSelection = .none
    @Published private(set) var authorization: SourceAuthorization = .notDetermined
    @Published var scanState: ScanState = .idle
    @Published private(set) var galleryRevision: UInt64 = 0
    @Published private(set) var assets: [UniversalMediaAsset] = [] { didSet { invalidateScope() } }
    private var cachedScopedAssets: [UniversalMediaAsset]?
    private var cachedAlbums: [MediaAlbum]?
    private var pendingGalleryRevisionBump: Task<Void, Never>?
    /// User-driven changes (selection, filters, decisions) redraw at once.
    private func bumpGalleryRevision() {
        pendingGalleryRevisionBump?.cancel(); pendingGalleryRevisionBump = nil
        galleryRevision &+= 1
    }
    /// Scan results arrive several times a second. Each revision rebuilds the whole gallery
    /// projection, so while a scan runs they are coalesced to one rebuild per interval.
    private func bumpGalleryRevisionForAnalysis() {
        guard scanState.isScanning || isAnalyzing else { bumpGalleryRevision(); return }
        guard pendingGalleryRevisionBump == nil else { return }
        pendingGalleryRevisionBump = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
            guard let self else { return }
            self.pendingGalleryRevisionBump = nil
            self.galleryRevision &+= 1
        }
    }
    private func invalidateScope() {
        cachedScopedAssets = nil
        cachedScopedAssetIDs = nil
        cachedScopedHiddenAssetIDs = nil
        cachedAlbums = nil
        cachedLibrarySelection = nil
        invalidateDerivedResults()
        bumpGalleryRevisionForAnalysis()
    }
    /// Results derived from analysis, decisions and scope. Screens read them on every redraw
    /// (several times a second during a scan), so each is built once per change instead.
    private var cachedScopedAssetIDs: Set<String>?
    private var cachedScopedHiddenAssetIDs: Set<String>?
    private var cachedSuggestionSummary: MobileSuggestionSummary?
    private var cachedSuggestionCollections: MobileSuggestionCollections?
    private var cachedLibrarySelection: [UniversalMediaAsset]?
    private func invalidateDerivedResults() {
        cachedSuggestionSummary = nil
        cachedSuggestionCollections = nil
    }
    #if DEBUG || KEPTORA_TESTING
    // Test fixtures use the same selection logic without exposing catalogue mutation in release builds.
    func replaceAssetsForTesting(_ items: [UniversalMediaAsset]) { assets = items }
    func replaceSimilarityGroupsForTesting(_ groups: [UniversalSimilarityGroup]) { similarityGroups = groups }
    func connectLocalFolderForTesting(_ url: URL) {
        let adapter = FolderSourceAdapter(rootURL: url, cleanupAvailable: true)
        folderScopes[adapter.source.id] = url
        folderAdapters[adapter.source.id] = adapter
        connectedFolders = [adapter.source]
        source = .folder(url)
    }
    #endif
    @Published var exactGroups: [UniversalExactGroup] = [] { didSet { cachedReviewGroups = nil; invalidateDerivedResults(); bumpGalleryRevisionForAnalysis() } }
    @Published private(set) var similarityGroups: [UniversalSimilarityGroup] = [] { didSet { cachedReviewGroups = nil; invalidateDerivedResults(); bumpGalleryRevisionForAnalysis() } }
    @Published var similarVideoGroups: [UniversalSimilarityGroup] = [] { didSet { cachedReviewGroups = nil; invalidateDerivedResults(); bumpGalleryRevisionForAnalysis() } }
    @Published private(set) var burstGroups: [BurstSequenceGroup] = [] { didSet { cachedReviewGroups = nil; invalidateDerivedResults(); bumpGalleryRevisionForAnalysis() } }
    /// The gallery reads `reviewGroups` about ten times per redraw; build it once per change.
    private var cachedReviewGroups: [LibraryReviewGroup]?
    @Published var similarityProgress: (processed: Int, total: Int)?
    @Published var videoSimilarityProgress: (processed: Int, total: Int)?
    @Published private(set) var skippedCloudItems = 0
    @Published private(set) var history: [CleanupHistoryEntry] = []
    @Published private(set) var recoveryCatalogueIssues: [FolderRecoveryIssue] = []
    @Published private(set) var hasScanCheckpoint = false
    @Published private(set) var reviewedAssetIDs: Set<String> = []
    @Published private(set) var isCleaningUp = false
    var exactAssetIDs: Set<String> {
        var ids = Set<String>()
        for group in exactGroups {
            for asset in group.assets {
                ids.insert(asset.id)
            }
        }
        return ids
    }
    var selectedAssetIDs: Set<String> {
        get { selectedLibraryIDs.intersection(exactAssetIDs) }
        set {
            let exactIDs = exactAssetIDs
            selectedLibraryIDs.subtract(exactIDs)
            selectedLibraryIDs.formUnion(newValue)
            saveLibrarySelection()
        }
    }
    var similarVideoAssetIDs: Set<String> {
        var ids = Set<String>()
        for group in similarVideoGroups {
            for asset in group.assets {
                ids.insert(asset.id)
            }
        }
        return ids
    }
    var selectedSimilarVideoAssetIDs: Set<String> {
        get { selectedLibraryIDs.intersection(similarVideoAssetIDs) }
        set {
            let videoIDs = similarVideoAssetIDs
            selectedLibraryIDs.subtract(videoIDs)
            selectedLibraryIDs.formUnion(newValue)
            saveLibrarySelection()
        }
    }
    @Published var currentGroupIndex = 0
    @Published var currentSimilarityGroupIndex = 0
    @Published var selectedTab: MobileTab = .library
    @Published var modalRoute: MobileModalRoute?
    @Published var startupSourcesPrepared = false
    @Published private(set) var isRequestingPhotosAccess = false
    @Published var isShowingPhotosPermissionHelp = false
    @Published var errorMessage: String?
    @Published private(set) var isLoadingCatalogue = false
    @Published var catalogueError: String?
    @Published var skippedSimilarityPreviews = 0
    @Published var similarityError: String?
    @Published var videoSimilarityError: String?
    @Published var selectedLibraryIDs: Set<String> = [] {
        didSet { if oldValue != selectedLibraryIDs { selectionRevision &+= 1; cachedLibrarySelection = nil } }
    }
    @Published var libraryCollectionIDs: Set<String>? { didSet { bumpGalleryRevision() } }
    @Published var libraryCollectionTitle: String?
    @Published var libraryCollectionSortBySize = false { didSet { bumpGalleryRevision() } }
    @Published var libraryCollectionKind: String? { didSet { bumpGalleryRevision() } }
    @Published var cleanupStatus: String?
    private var catalogueTask: Task<Void, Never>? { didSet { deinitCatalogueTask = catalogueTask } }
    private var isRestoringSavedSources = false
    private var catalogueGeneration = UUID()
    private var scanGeneration = UUID()
    private var selectionRevision: UInt64 = 0
    private var lastFindingsPublishTime = Date.distantPast
    private var lastProgressPublish: [AnalysisStage: Date] = [:]
    private var manualSelectionIsLoaded = false
    private var photoObserver: MobilePhotoChangeObserver?


    private var pendingProUnlockAction: (() -> Void)?

    func present(_ route: MobileModalRoute) {
        if route != .paywall {
            pendingProUnlockAction = nil
        }
        modalRoute = route
    }

    func dismissModal() {
        modalRoute = nil
    }

    func requireProUnlock(then action: @escaping () -> Void) {
        pendingProUnlockAction = action
        modalRoute = .paywall
    }

    func completePendingProUnlockIfNeeded(isUnlocked: Bool) {
        guard isUnlocked, let action = pendingProUnlockAction else { return }
        pendingProUnlockAction = nil
        action()
    }

    func clearPendingProUnlockIfModalClosed(isUnlocked: Bool) {
        guard modalRoute != .paywall, !isUnlocked else { return }
        pendingProUnlockAction = nil
    }

    func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: "hasSeenMobileOnboarding")
        dismissModal()
    }

    func completeSourceSetup() {
        UserDefaults.standard.set(true, forKey: AppStorageKeys.iOSSourceSetupCompleted)
        dismissModal()
        // First run: start finding copies right away instead of asking for another tap.
        if !connectedSources.isEmpty, scanState == .idle, reviewGroups.isEmpty {
            startsScanWhenCatalogueLoads = true
            startPendingFirstScanIfReady()
        }
    }

    /// Set when source setup finishes; the scan starts once the catalogue has loaded.
    private var startsScanWhenCatalogueLoads = false

    private func startPendingFirstScanIfReady() {
        guard startsScanWhenCatalogueLoads, canScanSelectedSources, !scopedAssets.isEmpty else { return }
        startsScanWhenCatalogueLoads = false
        startScan()
    }

    private let photosAdapter = PhotoLibrarySourceAdapter()
    private let photosDeletionAdapter: any MobilePhotosDeletionAdapter
    private let folderCleanup: FolderQuarantineExecutor
    @Published private(set) var connectedFolders: [LibrarySource] = [] { didSet { invalidateScope() } }
    /// Coverage decides which sources count as selected, so it changes the scope too.
    @Published private(set) var coverage: [LibrarySourceCoverage] = [] { didSet { if oldValue != coverage { invalidateScope() } } }
    @Published private(set) var connectionErrors: [String] = []
    @Published private(set) var scanSourceSelection = LibrarySourceSelection(excludedIDs: Set(UserDefaults.standard.stringArray(forKey: AppStorageKeys.iOSExcludedScanSources) ?? []))
    private var sourceCatalogue = LibrarySourceCatalogue()
    private var folderAdapters: [String: FolderSourceAdapter] = [:]
    private var folderScopes: [String: URL] = [:] { didSet { deinitFolderScopes = Array(folderScopes.values) } }
    private var folderBookmarks: [String: Data] = [:]
    #if DEBUG
    private var debugSourceAdapters: [String: any SourceAdapter] = [:]
    private var syntheticScanSourceAdapter: SyntheticScanSourceAdapter?
    #endif
    private var photosConnected = false { didSet { invalidateScope() } }
    var connectedSources: [LibrarySource] { (photosConnected ? [.photos] : []) + connectedFolders }
    var libraryTitle: String { sourceSelectionState == .all ? L10n.tr("All Connected Sources") : L10n.tr("Selected Sources") }
    var selectedSourceIDs: Set<String> { scanSourceSelection.selectedIDs(in: connectedSources, coverage: coverage) }
    var scopedAssets: [UniversalMediaAsset] {
        if let cached = cachedScopedAssets { return cached }
        let value = sourceCatalogue.assets(in: connectedSources, selectedIDs: selectedSourceIDs, current: assets)
        cachedScopedAssets = value
        return value
    }
    /// IDs of `scopedAssets`, built once per scope change.
    var scopedAssetIDs: Set<String> {
        if let cached = cachedScopedAssetIDs { return cached }
        let value = Set(scopedAssets.map(\.id))
        cachedScopedAssetIDs = value
        return value
    }
    /// Items of `scopedAssets` the person hid in Photos. Lists leave them out unless Show Hidden is on,
    /// so counts that describe those lists leave them out too.
    var scopedHiddenAssetIDs: Set<String> {
        if let cached = cachedScopedHiddenAssetIDs { return cached }
        var value = Set<String>()
        for asset in scopedAssets where asset.isHidden { value.insert(asset.id) }
        cachedScopedHiddenAssetIDs = value
        return value
    }
    /// Scan results for the selected sources: what the status card and Suggestions show.
    var suggestionSummary: MobileSuggestionSummary {
        if let cached = cachedSuggestionSummary { return cached }
        let scope = scopedAssetIDs
        let groups = reviewGroups
        let exact = decisions.exactSuggestions(groups).filter { scope.contains($0.id) }
        let similar = decisions.similarSuggestions(groups).filter { scope.contains($0.id) }
        let all = decisions.suggestedCandidates(groups).filter { scope.contains($0.id) }
        let value = MobileSuggestionSummary(
            exactCopies: exact,
            exactBytes: exact.reduce(Int64(0)) { $0 + ($1.byteCount ?? 0) },
            similar: similar,
            similarBytes: similar.reduce(Int64(0)) { $0 + ($1.byteCount ?? 0) },
            allCandidates: all,
            hasFindings: !exact.isEmpty || !similar.isEmpty || !groups.isEmpty || qualityAssessments.values.contains { $0.needsReview }
        )
        cachedSuggestionSummary = value
        return value
    }
    /// Category contents for the Suggestions tab.
    var suggestionCollections: MobileSuggestionCollections {
        if let cached = cachedSuggestionCollections { return cached }
        var screenshots: [UniversalMediaAsset] = []
        var recordings: [UniversalMediaAsset] = []
        var videos: [UniversalMediaAsset] = []
        var livePhotos: [UniversalMediaAsset] = []
        var worthReviewing: [UniversalMediaAsset] = []
        var hasUnsizedVideos = false
        for asset in scopedAssets {
            let isScreenshot = asset.context?.isScreenshot == true
            if isScreenshot { screenshots.append(asset) }
            if asset.context?.isLivePhoto == true { livePhotos.append(asset) }
            if qualityAssessments[asset.id]?.needsReview == true { worthReviewing.append(asset) }
            guard asset.mediaKind == .video else { continue }
            videos.append(asset)
            if asset.byteCount == nil { hasUnsizedVideos = true }
            let name = asset.displayName
            if isScreenshot || name.localizedCaseInsensitiveContains("screen recording")
                || name.localizedCaseInsensitiveContains("screen_recording") || name.localizedCaseInsensitiveContains("RPReplay") {
                recordings.append(asset)
            }
        }
        videos.sort { ($0.byteCount ?? 0) > ($1.byteCount ?? 0) }
        let groups = reviewGroups
        let value = MobileSuggestionCollections(
            screenshots: screenshots,
            screenRecordings: recordings,
            videosBySize: videos,
            hasUnsizedVideos: hasUnsizedVideos,
            bursts: UnifiedLibraryAdapter.uniqueReferences(burstGroups.flatMap { $0.assets }),
            livePhotos: livePhotos,
            duplicatesAndSimilar: UnifiedLibraryAdapter.uniqueReferences(groups.flatMap { $0.assets }),
            worthReviewing: worthReviewing
        )
        cachedSuggestionCollections = value
        return value
    }
    var sourceControlsDisabled: Bool { isCleaningUp || scanState.isScanning || isAnalyzing || isLoadingCatalogue || isRequestingPhotosAccess }
    var canScanSelectedSources: Bool { !sourceControlsDisabled && !selectedSourceIDs.isEmpty }
    var sourceSelectionState: LibrarySourceSelection.State { scanSourceSelection.state(in: connectedSources, coverage: coverage) }
    func toggleScanSource(_ id: String) {
        guard !sourceControlsDisabled, connectedSources.contains(where: { $0.id == id }),
              LibrarySourceSelection().selectedIDs(in: connectedSources, coverage: coverage).contains(id) else { return }
        scanSourceSelection.setSelected(!selectedSourceIDs.contains(id), id: id)
        scanSourcesChanged()
    }
    func toggleAllScanSources() {
        guard !sourceControlsDisabled else { return }
        scanSourceSelection.toggleAll(in: connectedSources, coverage: coverage)
        scanSourcesChanged()
    }
    private func scanSourcesChanged() {
        invalidateScope()
        UserDefaults.standard.set(Array(scanSourceSelection.excludedIDs).sorted(), forKey: AppStorageKeys.iOSExcludedScanSources)
        exactGroups = []; similarityGroups = []; similarVideoGroups = []; burstGroups = []
        selectedAssetIDs = []; selectedSimilarVideoAssetIDs = []
        scanFingerprintsByAssetID = [:]; scanState = .idle
        qualityAssessments = [:]; analysisIssues = []; sessionProgress = .init()
        skippedCloudItems = 0; similarityError = nil; videoSimilarityError = nil
        libraryCollectionIDs = nil; libraryCollectionTitle = nil; libraryCollectionKind = nil
        libraryCollectionSortBySize = false
        clearScanCheckpoint()
    }
    private var connectedAdapters: [any SourceAdapter] {
        var adapters: [any SourceAdapter] = []
        if photosConnected { adapters.append(photosAdapter) }
        adapters.append(contentsOf: connectedFolders.compactMap { folderAdapters[$0.id] })
        #if DEBUG
        adapters.append(contentsOf: connectedFolders.compactMap { debugSourceAdapters[$0.id] })
        #endif
        return adapters
    }
    var unifiedAdapter: UnifiedLibraryAdapter { UnifiedLibraryAdapter(adapters: connectedAdapters) }
    private var scanAdapter: UnifiedLibraryAdapter { UnifiedLibraryAdapter(adapters: connectedAdapters, selectedSourceIDs: selectedSourceIDs) }
    var reviewGroups: [LibraryReviewGroup] {
        if let cachedReviewGroups { return cachedReviewGroups }
        let groups = LibraryReviewGroup.combined(exact: exactGroups, similar: similarityGroups + similarVideoGroups, bursts: burstGroups)
        cachedReviewGroups = groups; return groups
    }
    func sourceLabel(_ asset: UniversalMediaAsset) -> String {
        asset.sourceLabel(in: connectedSources)
    }
    private var scanTask: Task<Void, Never>? { didSet { deinitScanTask = scanTask } }
    #if DEBUG
    private var syntheticScanUITestTask: Task<Void, Never>?
    #endif
    private(set) var lastScanAllowedNetwork = false
    private(set) var suspendedForBackground = false
    private var shouldConnectPhotosWhenAuthorized = false
    private var scanFingerprintsByAssetID: [String: UniversalExactFingerprint] = [:]
    private let isPhotosDeniedUITesting: Bool
    private var isSyntheticScanUITesting: Bool {
        #if DEBUG
        syntheticScanSourceAdapter != nil
        #else
        false
        #endif
    }

    private let bookmarkKey = AppStorageKeys.iOSSourceBookmark
    private let historyKey = AppStorageKeys.iOSCleanupHistory
    private let scanCheckpointKey = AppStorageKeys.iOSScanCheckpoint
    nonisolated private var scanCheckpointFileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("scan_checkpoint.json")
    }
    private let reviewedAssetsKey = AppStorageKeys.iOSReviewedAssets
    private let freeReviewLimit = AppStoreConfiguration.freeReviewLimit

    init(
        folderCleanup: FolderQuarantineExecutor = .init(),
        photosDeletionAdapter: any MobilePhotosDeletionAdapter = PhotoLibrarySourceAdapter()
    ) {
        self.folderCleanup = folderCleanup
        self.photosDeletionAdapter = photosDeletionAdapter
        #if DEBUG
        if LaunchArguments.isUITestFixtureEnabled(LaunchArguments.resetSourceSetupUITesting) {
            UserDefaults.standard.removeObject(forKey: AppStorageKeys.iOSSourceSetupCompleted)
        }
        isPhotosDeniedUITesting = LaunchArguments.isUITestFixtureEnabled(LaunchArguments.photosDeniedUITesting)
        #else
        isPhotosDeniedUITesting = false
        #endif
        if let data = UserDefaults.standard.data(forKey: historyKey),
           let decoded = try? JSONDecoder().decode([CleanupHistoryEntry].self, from: data) {
            history = decoded
        }
        let checkpointFileExists = scanCheckpointFileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        hasScanCheckpoint = checkpointFileExists || UserDefaults.standard.data(forKey: scanCheckpointKey) != nil
        reviewedAssetIDs = Set(UserDefaults.standard.stringArray(forKey: reviewedAssetsKey) ?? [])
        #if DEBUG
        if LaunchArguments.isUITestFixtureEnabled(LaunchArguments.syntheticScanUITesting) {
            seedSyntheticScanForUITesting()
        } else if LaunchArguments.isUITestFixtureEnabled(LaunchArguments.thousandsStressUITesting) {
            seedThousandsStressUITesting()
        } else if LaunchArguments.isUITestFixtureEnabled(LaunchArguments.comprehensiveUITesting) {
            seedComprehensiveReviewForUITesting()
        } else if LaunchArguments.isUITestFixtureEnabled(LaunchArguments.videoReviewUITesting) {
            seedVideoReviewForUITesting()
        } else if isPhotosDeniedUITesting {
            authorization = .denied
        }
        if LaunchArguments.isUITestFixtureEnabled(LaunchArguments.videoReviewUITesting)
            || LaunchArguments.isUITestFixtureEnabled(LaunchArguments.comprehensiveUITesting)
            || LaunchArguments.isUITestFixtureEnabled(LaunchArguments.thousandsStressUITesting)
            || LaunchArguments.isUITestFixtureEnabled(LaunchArguments.syntheticScanUITesting) {
            connectedFolders = Set(assets.map(\.sourceID)).sorted().map { LibrarySource(id: $0, kind: .folder, displayName: "Test Library") }
            sourceCatalogue = LibrarySourceCatalogue(batches: Dictionary(grouping: assets, by: \.sourceID))
            coverage = connectedFolders.map { LibrarySourceCoverage(source: $0, authorization: .authorized, itemCount: sourceCatalogue.batches[$0.id]?.count ?? 0) }
            if LaunchArguments.isUITestFixtureEnabled(LaunchArguments.syntheticScanUITesting) {
                coverage = connectedFolders.map {
                    LibrarySourceCoverage(source: $0, authorization: .authorized, itemCount: 10_000, enumerationComplete: false)
                }
                startScan()
            }
        }
        #endif
    }

    /// Copies of the state `deinit` needs. A nonisolated `deinit` must not read main-actor properties,
    /// so these mirror them; every write happens on the main actor while the store is alive.
    nonisolated(unsafe) private var deinitCatalogueTask: Task<Void, Never>?
    nonisolated(unsafe) private var deinitScanTask: Task<Void, Never>?
    nonisolated(unsafe) private var deinitFolderScopes: [URL] = []

    deinit {
        deinitCatalogueTask?.cancel()
        deinitScanTask?.cancel()
        for url in deinitFolderScopes { url.stopAccessingSecurityScopedResource() }
    }

    var dashboard: DashboardSnapshot {
        DashboardSnapshot(scannedItems: assets.count, groups: exactGroups)
    }

    var hasSelectedKeeper: Bool {
        let exactSelection = selectedAssetIDs
        let videoSelection = selectedSimilarVideoAssetIDs
        return exactGroups.contains { exactSelection.contains($0.keeperID) } || similarVideoGroups.contains { videoSelection.contains($0.keeperID) }
    }

    func connectPhotos() async {
        guard !isCleaningUp, !scanState.isScanning, !isAnalyzing, !isRequestingPhotosAccess else { return }
        isRequestingPhotosAccess = true
        defer { isRequestingPhotosAccess = false }
        if photosConnected && (authorization == .authorized || authorization == .limited) { return }
        if isPhotosDeniedUITesting {
            authorization = .denied
            source = connectedFolders.first.flatMap { folderScopes[$0.id] }.map(SourceSelection.folder) ?? .none
            shouldConnectPhotosWhenAuthorized = true
            isShowingPhotosPermissionHelp = true
            return
        }
        authorization = await photosAdapter.authorizationStatus()

        switch Self.photosAuthorizationAction(for: authorization) {
        case .requestSystemPermission:
            shouldConnectPhotosWhenAuthorized = true
            authorization = await photosAdapter.requestAuthorization()
        case .connect:
            break
        case .showSettingsHelp, .showRestrictedHelp, .showUnavailableHelp:
            shouldConnectPhotosWhenAuthorized = true
            source = connectedFolders.first.flatMap { folderScopes[$0.id] }.map(SourceSelection.folder) ?? .none
            isShowingPhotosPermissionHelp = true
            return
        }

        guard authorization == .authorized || authorization == .limited else {
            source = connectedFolders.first.flatMap { folderScopes[$0.id] }.map(SourceSelection.folder) ?? .none
            isShowingPhotosPermissionHelp = true
            return
        }
        shouldConnectPhotosWhenAuthorized = false
        photosConnected = true
        source = .photos
        resetResults(clearCheckpoint: false)
        // Permission resolution must not keep the setup's Continue button locked
        // while a large catalogue is loading.
        isRequestingPhotosAccess = false
        await loadCatalogue()
    }

    func handleAppLaunchAuthorization() async {
        guard !isPhotosDeniedUITesting,
              !hasActiveUITestFixture else { return }

        let status = await photosAdapter.authorizationStatus()
        authorization = status

        if status == .authorized || status == .limited {
            photosConnected = true
            source = .photos
            await loadCatalogue()
        }
    }

    private var hasActiveUITestFixture: Bool {
        LaunchArguments.isUITestFixtureEnabled(LaunchArguments.comprehensiveUITesting)
            || LaunchArguments.isUITestFixtureEnabled(LaunchArguments.videoReviewUITesting)
            || LaunchArguments.isUITestFixtureEnabled(LaunchArguments.thousandsStressUITesting)
            || LaunchArguments.isUITestFixtureEnabled(LaunchArguments.syntheticScanUITesting)
    }

    func refreshPhotosAuthorization() async {
        guard startupSourcesPrepared, !isRequestingPhotosAccess, !isPhotosDeniedUITesting,
              !LaunchArguments.isUITestFixtureEnabled(LaunchArguments.comprehensiveUITesting),
              !LaunchArguments.isUITestFixtureEnabled(LaunchArguments.videoReviewUITesting),
              !LaunchArguments.isUITestFixtureEnabled(LaunchArguments.thousandsStressUITesting),
              !LaunchArguments.isUITestFixtureEnabled(LaunchArguments.syntheticScanUITesting) else { return }
        let previous = authorization
        let latest = await photosAdapter.authorizationStatus()
        authorization = latest
        if latest != .authorized && latest != .limited {
            if photosConnected {
                photosConnected = false
                source = connectedFolders.first.flatMap { folderScopes[$0.id] }.map(SourceSelection.folder) ?? .none
                resetResults(clearCheckpoint: false)
                await loadCatalogue()
            }
            return
        }
        let wasConnected = photosConnected
        photosConnected = true
        source = .photos
        shouldConnectPhotosWhenAuthorized = false
        // Coming back from Control Center, a banner or another app changes nothing by itself; library edits
        // made meanwhile arrive through the change observer. Reload only when access changed or a change waits.
        let needsReload = !wasConnected || latest != previous || photoReloadPending || photoObserver == nil
            || catalogueError != nil || assets.isEmpty
        if needsReload && !isCleaningUp && !scanState.isScanning && !isAnalyzing { await loadCatalogue() }
    }

    func openPhotosSettings() {
        guard authorization == .denied || authorization == .limited,
              let url = URL(string: UIApplication.openSettingsURLString),
              UIApplication.shared.canOpenURL(url) else { return }
        UIApplication.shared.open(url)
    }

    var canOpenPhotosSettings: Bool { authorization == .denied || authorization == .limited }

    var photosPermissionHelpMessage: String {
        switch authorization {
        case .denied:
            return L10n.tr("Photos access was denied. Open Settings and allow Photos access for Keptora, then return to the app.")
        case .restricted:
            return L10n.tr("Photos access is restricted by this device. Check Screen Time or device-management restrictions.")
        case .unavailable:
            return L10n.tr("Photos is not available on this device.")
        default:
            return L10n.tr("Keptora needs Photos access only when you choose Photos as a source.")
        }
    }

    static func photosAuthorizationAction(for status: SourceAuthorization) -> PhotosAuthorizationAction {
        switch status {
        case .notDetermined: return .requestSystemPermission
        case .authorized, .limited: return .connect
        case .denied: return .showSettingsHelp
        case .restricted: return .showRestrictedHelp
        case .unavailable: return .showUnavailableHelp
        }
    }

    func manageLimitedPhotosAccess() {
        guard authorization == .limited,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.keyWindow?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }

    func connectFolder(_ url: URL) {
        attachFolder(url, reportsErrors: true)
    }

    /// Connects a folder and returns whether it is connected. A restore at launch reports failures as an
    /// unavailable folder in Sources instead of an alert on every launch.
    @discardableResult
    private func attachFolder(_ url: URL, reportsErrors: Bool) -> Bool {
        guard !isCleaningUp, !scanState.isScanning, !isAnalyzing else { return false }
        let adapter = FolderSourceAdapter(rootURL: url, cleanupAvailable: true)
        guard folderAdapters[adapter.source.id] == nil else { return true }
        guard url.startAccessingSecurityScopedResource() else {
            if reportsErrors { errorMessage = L10n.tr("Keptora could not access this folder.") }
            return false
        }
        unavailableFolders.removeAll { $0.id == adapter.source.id }
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            folderScopes[adapter.source.id] = url
            folderAdapters[adapter.source.id] = adapter
            folderBookmarks[adapter.source.id] = bookmark
            connectedFolders.append(adapter.source)
            UserDefaults.standard.set(folderBookmarks, forKey: "Keptora.UnifiedFolderBookmarks.iOS")
            if !photosConnected { source = .folder(url) }
            resetResults(clearCheckpoint: false)
            if !isRestoringSavedSources { Task { await loadCatalogue() } }
            return true
        } catch {
            url.stopAccessingSecurityScopedResource()
            if reportsErrors { errorMessage = error.localizedDescription }
            return false
        }
    }

    /// A folder saved from an earlier session that could not be opened this time (moved, renamed,
    /// on a drive that is not attached, or its permission expired). It stays listed in Sources so it
    /// can be removed, and is tried again on the next launch.
    struct UnavailableFolder: Identifiable, Equatable {
        let id: String
        let name: String
    }
    @Published private(set) var unavailableFolders: [UnavailableFolder] = []

    func removeUnavailableFolder(_ id: String) {
        unavailableFolders.removeAll { $0.id == id }
        folderBookmarks.removeValue(forKey: id)
        UserDefaults.standard.set(folderBookmarks, forKey: "Keptora.UnifiedFolderBookmarks.iOS")
        if unavailableFolders.isEmpty { connectionErrors.removeAll() }
    }

    func disconnectFolder(_ id: String) {
        guard !isCleaningUp, !scanState.isScanning, !isAnalyzing else { return }
        pendingSelection = UnifiedLibraryAdapter.uniqueReferences(pendingSelection + librarySelection.filter { $0.sourceID == id })
        assets.removeAll { $0.sourceID == id }
        folderScopes.removeValue(forKey: id)?.stopAccessingSecurityScopedResource()
        folderAdapters.removeValue(forKey: id); folderBookmarks.removeValue(forKey: id)
        connectedFolders.removeAll { $0.id == id }
        UserDefaults.standard.set(folderBookmarks, forKey: "Keptora.UnifiedFolderBookmarks.iOS")
        source = photosConnected ? .photos : connectedFolders.first.flatMap { folderScopes[$0.id] }.map(SourceSelection.folder) ?? .none
        resetResults(clearCheckpoint: false)
        Task { await loadCatalogue() }
    }

    @Published var qualityAssessments: [String: QualityAssessment] = [:] { didSet { invalidateDerivedResults(); bumpGalleryRevisionForAnalysis() } }
    @Published var analysisIssues: [AnalysisIssue] = []
    @Published var sessionProgress = AnalysisSessionProgress()
    @Published var pendingSelection: [UniversalMediaAsset] = [] { didSet { cachedLibrarySelection = nil } }
    @Published var unresolvedSelectionIDs: Set<String> = []
    @Published var decisions = (UserDefaults.standard.data(forKey: "Keptora.ReviewDecisions.iOS").flatMap { try? JSONDecoder().decode(LibraryReviewDecisions.self, from: $0) }) ?? LibraryReviewDecisions() { didSet { invalidateDerivedResults(); bumpGalleryRevision() } }
    @Published private(set) var canUndoLibrarySelection = false
    /// Recent selection and decision states, newest last. Undo steps back through them one at a time.
    private var selectionUndoStack: [(ids: Set<String>, decisions: LibraryReviewDecisions)] = []
    private let selectionUndoLimit = 20
    private let selectionArchive = LibrarySelectionArchive(name: "selection-ios-v3")
    private let selectionIDsRepository: LibraryRepository<[String]>? = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first
        .map { LibraryRepository<[String]>(url: $0.appendingPathComponent("Keptora", isDirectory: true).appendingPathComponent("selection-ids-ios-v1.json")) }
    private var selectionSequence = 0
    private var archivedSelectionLoaded = false
    private let checkpointArchive = LibraryCheckpointArchive()
    private var checkpointSequence = 0
    private var activeScanCheckpoint: LockedLatestCheckpoint?

    func keep(_ asset: UniversalMediaAsset, in group: LibraryReviewGroup) {
        keep(asset, in: [group])
    }
    func keep(_ asset: UniversalMediaAsset, in groups: [LibraryReviewGroup]) {
        guard !isCleaningUp else { return }
        let related = groups.filter { $0.assets.contains { $0.id == asset.id } }
        guard !related.isEmpty else { return }
        var updated = decisions
        for group in related { updated.keep(asset.id, in: group) }
        applyLibraryDecisions(updated, selection: selectedLibraryIDs.subtracting([asset.id]))
    }
    func toggleProtection(_ asset: UniversalMediaAsset) {
        guard !isCleaningUp else { return }
        var updated = decisions
        updated.toggleProtection(asset.id)
        applyLibraryDecisions(updated, selection: updated.protectedIDs.contains(asset.id) ? selectedLibraryIDs.subtracting([asset.id]) : selectedLibraryIDs)
    }
    func protect(_ group: LibraryReviewGroup) {
        guard !isCleaningUp else { return }
        var updated = decisions
        updated.protect(group)
        applyLibraryDecisions(updated, selection: selectedLibraryIDs.subtracting(group.assets.map(\.id)))
    }
    private func applyLibraryDecisions(_ updated: LibraryReviewDecisions, selection ids: Set<String>) {
        guard !isCleaningUp, updated != decisions || ids != selectedLibraryIDs else { return }
        rememberLibrarySelection(); decisions = updated; selectedLibraryIDs = ids
        persistDecisions(); saveLibrarySelection()
    }
    func groupSuggestionCandidates(_ group: LibraryReviewGroup) -> [UniversalMediaAsset] {
        decisions.candidates(in: group, respecting: reviewGroups)
    }
    func exactSuggestionCandidates(visibleIDs: Set<String>? = nil) -> [UniversalMediaAsset] {
        decisions.exactSuggestions(reviewGroups).filter { visibleIDs?.contains($0.id) ?? true }
    }
    func similarSuggestionCandidates(visibleIDs: Set<String>? = nil) -> [UniversalMediaAsset] {
        decisions.similarSuggestions(reviewGroups).filter { visibleIDs?.contains($0.id) ?? true }
    }
    func suggestedCandidates(visibleIDs: Set<String>? = nil) -> [UniversalMediaAsset] {
        decisions.suggestedCandidates(reviewGroups).filter { visibleIDs?.contains($0.id) ?? true }
    }
    @discardableResult
    func selectOthers(in group: LibraryReviewGroup, isUnlocked: Bool, visibleIDs: Set<String>? = nil) -> Bool {
        guard !isCleaningUp else { return false }
        let candidates = groupSuggestionCandidates(group).filter { !selectedLibraryIDs.contains($0.id) && (visibleIDs?.contains($0.id) ?? true) }
        guard !candidates.isEmpty else { return true }
        guard authorizeReview(assetIDs: candidates.map(\.id), isUnlocked: isUnlocked) else { return false }
        selectLibraryItems(candidates); return true
    }
    @discardableResult
    func selectAllSuggestions(isUnlocked: Bool, visibleIDs: Set<String>? = nil) -> Bool {
        guard !isCleaningUp else { return false }
        let candidates = suggestedCandidates(visibleIDs: visibleIDs).filter { !selectedLibraryIDs.contains($0.id) }
        guard !candidates.isEmpty else { return true }
        guard authorizeReview(assetIDs: candidates.map(\.id), isUnlocked: isUnlocked) else { return false }
        selectLibraryItems(candidates)
        return true
    }
    @discardableResult
    func selectExactSuggestions(isUnlocked: Bool, visibleIDs: Set<String>? = nil) -> Bool {
        guard !isCleaningUp else { return false }
        let candidates = exactSuggestionCandidates(visibleIDs: visibleIDs).filter { !selectedLibraryIDs.contains($0.id) }
        guard !candidates.isEmpty else { return true }
        guard authorizeReview(assetIDs: candidates.map(\.id), isUnlocked: isUnlocked) else { return false }
        selectLibraryItems(candidates); return true
    }
    @discardableResult
    func selectSimilarSuggestions(isUnlocked: Bool, visibleIDs: Set<String>? = nil) -> Bool {
        guard !isCleaningUp else { return false }
        let candidates = similarSuggestionCandidates(visibleIDs: visibleIDs).filter { !selectedLibraryIDs.contains($0.id) }
        guard !candidates.isEmpty else { return true }
        guard authorizeReview(assetIDs: candidates.map(\.id), isUnlocked: isUnlocked) else { return false }
        selectLibraryItems(candidates); return true
    }
    private func persistDecisions() { UserDefaults.standard.set(try? JSONEncoder().encode(decisions), forKey: "Keptora.ReviewDecisions.iOS") }
    func discardPendingSelection() {
        selectedLibraryIDs.subtract(pendingSelection.map(\.id)); selectedLibraryIDs.subtract(unresolvedSelectionIDs); unresolvedSelectionIDs = []; pendingSelection = []; saveLibrarySelection()
    }
    private func reconcileLibrarySelection(previous: [UniversalMediaAsset]) {
        let resolved = PendingLibrarySelection(ids: selectedLibraryIDs, current: assets, previous: previous + pendingSelection, coverage: coverage)
        pendingSelection = resolved.pending; unresolvedSelectionIDs = resolved.unresolvedIDs; selectedLibraryIDs = resolved.ids
        saveLibrarySelection()
    }
    private func reconcileLibrarySelectionAsync(previous: [UniversalMediaAsset]) async {
        let selection = selectedLibraryIDs
        let revision = selectionRevision
        let current = assets
        let previousItems = previous + pendingSelection
        let reports = coverage
        let resolved = await Task.detached(priority: .userInitiated) {
            PendingLibrarySelection(ids: selection, current: current, previous: previousItems, coverage: reports)
        }.value
        guard !Task.isCancelled else { return }
        guard selectionRevision == revision else {
            reconcileLibrarySelection(previous: previous)
            return
        }
        pendingSelection = resolved.pending
        unresolvedSelectionIDs = resolved.unresolvedIDs
        selectedLibraryIDs = resolved.ids
        saveLibrarySelection()
    }

    var librarySelection: [UniversalMediaAsset] {
        if let cached = cachedLibrarySelection { return cached }
        let ids = selectedLibraryIDs
        let value = ids.isEmpty ? [] : assets.filter { ids.contains($0.id) } + pendingSelection.filter { ids.contains($0.id) }
        cachedLibrarySelection = value
        return value
    }

    var albums: [MediaAlbum] {
        if let cached = cachedAlbums { return cached }
        var unique: [String: MediaAlbum] = [:]
        for asset in scopedAssets { for album in asset.context?.albums ?? [] { unique[album.id] = album } }
        let value = unique.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        cachedAlbums = value
        return value
    }

    private var librarySelectionKey: String { "Keptora.ManualSelection.unified.iOS" }

    private let compactUserDefaultsSelectionLimit = 2_500

    private var pendingSelectionSave: Task<Void, Never>?
    /// Taps change the selection many times a second, and a cleanup reconciles it several times in a row.
    /// Each save sorts every ID and writes two files, so saves are folded into one after a short pause.
    func saveLibrarySelection() {
        guard manualSelectionIsLoaded, source != .none else { return }
        guard !Self.isRunningUnitTests else { flushLibrarySelection(); return }
        pendingSelectionSave?.cancel()
        pendingSelectionSave = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            self?.flushLibrarySelection()
        }
    }

    /// Writes a selection change that is still waiting for its pause. Called when the app moves to the background.
    func flushPendingLibrarySelection() {
        guard pendingSelectionSave != nil else { return }
        flushLibrarySelection()
    }

    private func flushLibrarySelection() {
        pendingSelectionSave?.cancel()
        pendingSelectionSave = nil
        guard manualSelectionIsLoaded, source != .none else { return }
        let sortedIDs = Array(selectedLibraryIDs).sorted()
        if sortedIDs.count <= compactUserDefaultsSelectionLimit {
            UserDefaults.standard.set(sortedIDs, forKey: librarySelectionKey)
        } else {
            UserDefaults.standard.removeObject(forKey: librarySelectionKey)
        }
        selectionSequence += 1
        let sequence = selectionSequence
        let snapshot = librarySelection
        Task {
            try? await selectionIDsRepository?.save(sortedIDs, sequence: sequence)
            try? await selectionArchive.save(snapshot, sequence: sequence)
        }
    }

    func toggleLibrarySelection(_ asset: UniversalMediaAsset) {
        guard !isCleaningUp else { return }
        guard !decisions.protectedIDs.contains(asset.id) else {
            errorMessage = L10n.tr("Unprotect these photos before selecting them for removal.")
            return
        }
        var ids = selectedLibraryIDs
        if !ids.insert(asset.id).inserted { ids.remove(asset.id) }
        replaceLibrarySelection(ids)
    }
    func selectLibraryItems(_ items: [UniversalMediaAsset]) {
        replaceLibrarySelection(selectedLibraryIDs.union(items.map(\.id)))
    }
    /// Collections built from review groups list every group member, suggested keepers included.
    var isReviewGroupCollection: Bool {
        libraryCollectionKind == "Duplicates & Similar Photos" || libraryCollectionKind == "Rapid Bursts"
    }
    /// Bulk selection from the gallery. Inside a review-group collection only suggested copies are added, so a
    /// keeper is never swept in with its copies, and the free review allowance applies as for other suggestions.
    @discardableResult
    func bulkSelectLibraryItems(_ items: [UniversalMediaAsset], isUnlocked: Bool) -> Bool {
        guard isReviewGroupCollection else { selectLibraryItems(items); return true }
        let visibleIDs = Set(items.map(\.id))
        guard libraryCollectionKind == "Rapid Bursts" else {
            return selectAllSuggestions(isUnlocked: isUnlocked, visibleIDs: visibleIDs)
        }
        // Burst shots are suggested only inside their own collection, not in Select All Suggestions.
        guard !isCleaningUp else { return false }
        let candidates = decisions.burstSuggestions(reviewGroups)
            .filter { visibleIDs.contains($0.id) && !selectedLibraryIDs.contains($0.id) }
        guard !candidates.isEmpty else { return true }
        guard authorizeReview(assetIDs: candidates.map(\.id), isUnlocked: isUnlocked) else { return false }
        selectLibraryItems(candidates)
        return true
    }
    func replaceLibrarySelection(_ ids: Set<String>) {
        let permitted = ids.subtracting(decisions.protectedIDs)
        guard !isCleaningUp, permitted != selectedLibraryIDs else { return }
        rememberLibrarySelection()
        selectedLibraryIDs = permitted
        saveLibrarySelection()
    }
    func unprotectAndSelect(_ asset: UniversalMediaAsset) {
        guard !isCleaningUp else { return }
        var updated = decisions
        if updated.protectedIDs.contains(asset.id) { updated.toggleProtection(asset.id) }
        applyLibraryDecisions(updated, selection: selectedLibraryIDs.union([asset.id]))
    }
    private func rememberLibrarySelection() {
        selectionUndoStack.append((selectedLibraryIDs, decisions))
        if selectionUndoStack.count > selectionUndoLimit {
            selectionUndoStack.removeFirst(selectionUndoStack.count - selectionUndoLimit)
        }
        canUndoLibrarySelection = true
    }
    func undoLibrarySelection() {
        guard !isCleaningUp, let previous = selectionUndoStack.popLast() else { return }
        // Do not resurrect items removed by cleanup or a successful catalogue refresh.
        let available = Set((assets + pendingSelection).map(\.id)).union(unresolvedSelectionIDs)
        selectedLibraryIDs = previous.ids.intersection(available)
        decisions = previous.decisions
        canUndoLibrarySelection = !selectionUndoStack.isEmpty
        persistDecisions(); saveLibrarySelection()
    }

    func openCollection(_ items: [UniversalMediaAsset], title: String, sortBySize: Bool = false, kind: String? = nil) {
        libraryCollectionIDs = Set(items.map(\.id))
        libraryCollectionTitle = title
        libraryCollectionSortBySize = sortBySize
        libraryCollectionKind = kind
        selectedTab = .library
    }

    func collectionContains(_ item: UniversalMediaAsset) -> Bool {
        switch libraryCollectionKind {
        case "Screenshots": return item.context?.isScreenshot == true
        case "Videos by Size": return item.mediaKind == .video
        case "Live Photos": return item.context?.isLivePhoto == true
        default: return libraryCollectionIDs?.contains(item.id) ?? true
        }
    }

    private func ensureSavedSelectionLoaded(for _: SourceSelection) async {
        if !archivedSelectionLoaded {
            pendingSelection = await selectionArchive.load()
            archivedSelectionLoaded = true
        }
        guard !manualSelectionIsLoaded else { return }
        let hasUserDefaultsOverride = ProcessInfo.processInfo.arguments.contains("-" + librarySelectionKey)
            || UserDefaults.standard.object(forKey: librarySelectionKey) != nil
        if selectedLibraryIDs.isEmpty {
            if let defaultsIDs = UserDefaults.standard.stringArray(forKey: librarySelectionKey), !defaultsIDs.isEmpty {
                selectedLibraryIDs = Set(defaultsIDs)
            } else if !hasUserDefaultsOverride, let repository = selectionIDsRepository, let repoIDs = try? await repository.load().value {
                selectedLibraryIDs = Set(repoIDs)
                // Loading resumes the repository at last session's write counter. Saves from this session must count
                // past it, or every change is dropped as stale and the old selection comes back on the next launch.
                selectionSequence = max(selectionSequence, await repository.nextSequence() - 1)
            } else if !hasUserDefaultsOverride, UserDefaults.standard.object(forKey: librarySelectionKey) == nil {
                selectedLibraryIDs.formUnion(UserDefaults.standard.stringArray(forKey: "Keptora.ManualSelection.photos") ?? [])
                for url in folderScopes.values {
                    selectedLibraryIDs.formUnion(UserDefaults.standard.stringArray(forKey: "Keptora.ManualSelection." + StableDigest.fnv1a64(url.standardizedFileURL.path)) ?? [])
                }
            }
        }
        manualSelectionIsLoaded = true
    }

    func loadCatalogue() async {
        guard source != .none, !isCleaningUp, !scanState.isScanning, !isAnalyzing else { return }
        catalogueTask?.cancel()
        let generation = UUID()
        catalogueGeneration = generation
        let requestedSource = source
        isLoadingCatalogue = true
        catalogueError = nil
        await ensureSavedSelectionLoaded(for: requestedSource)
        guard !Task.isCancelled, requestedSource == source, catalogueGeneration == generation else {
            if catalogueGeneration == generation { isLoadingCatalogue = false }
            return
        }
        let initialAssets = assets
        // Listen before enumerating, so a change made while the catalogue loads is not missed;
        // it waits as a pending reload until this load finishes.
        registerPhotoObserverIfNeeded()
        catalogueTask = Task { [weak self] in
            guard let self else { return }
            defer { if catalogueGeneration == generation { isLoadingCatalogue = false } }
            do {
                let adapter = unifiedAdapter
                let catalogue = try await adapter.enumerateAssets(onSourceBatch: { [weak self] partialItems, reports, cat in
                    await self?.receiveCatalogueBatch(partialItems, reports: reports, catalogue: cat, generation: generation)
                })
                let reports = await adapter.coverage
                guard !Task.isCancelled, requestedSource == source, catalogueGeneration == generation else { return }
                coverage = reports
                sourceCatalogue = await adapter.catalogue
                if !archivedSelectionLoaded {
                    pendingSelection = await selectionArchive.load(); archivedSelectionLoaded = true
                    guard !Task.isCancelled, catalogueGeneration == generation else { return }
                }
                let previousSelection = assets + pendingSelection
                let fingerprints = scanFingerprintsByAssetID
                let prepared = await Task.detached(priority: .userInitiated) { () -> ([UniversalMediaAsset], Bool, Set<String>) in
                    let previous = Dictionary(initialAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let ids = Set(catalogue.map(\.id))
                    let contentChanged = catalogue.contains { item in previous[item.id]?.modificationDate != item.modificationDate }
                        || Set(previous.keys) != ids
                    let unchangedIDs = LibraryCatalogueReconciliation.unchangedIDs(current: catalogue, previous: initialAssets)
                    let sortedAssets = catalogue.map { item -> UniversalMediaAsset in
                        guard item.byteCount == nil else { return item }
                        if let known = previous[item.id], known.modificationDate == item.modificationDate, let bytes = known.byteCount {
                            return item.with(byteCount: bytes)
                        }
                        guard let fingerprint = fingerprints[item.id] else { return item }
                        return item.with(byteCount: fingerprint.byteCount)
                    }.sorted(by: MobileKeptoraStore.galleryOrder)
                    return (sortedAssets, contentChanged, unchangedIDs)
                }.value
                guard !Task.isCancelled, requestedSource == source, catalogueGeneration == generation else { return }
                let (sortedAssets, contentChanged, unchangedIDs) = prepared
                assets = sortedAssets
                if unchangedIDs.count != catalogue.count || contentChanged { keepResults(for: unchangedIDs) }
                if contentChanged { sessionProgress = .init(); scanState = .idle }
                if case .folder = requestedSource, !selectedLibraryIDs.isEmpty {
                    // Older versions identified files differently. Only such IDs are missing from the catalogue,
                    // so the per-file digests run only when one is there, and the selection is published once.
                    var ids = selectedLibraryIDs
                    if !ids.isSubset(of: Set(catalogue.map(\.id))) {
                        for item in catalogue {
                            if case .file(let url) = item.reference {
                                let legacyID = "file:" + StableDigest.fnv1a64(item.sourceID + "|" + url.standardizedFileURL.path)
                                if ids.remove(legacyID) != nil { ids.insert(item.id) }
                                let pathID = "file:" + StableDigest.fnv1a64(url.standardizedFileURL.resolvingSymlinksInPath().path)
                                if ids.remove(pathID) != nil { ids.insert(item.id) }
                            }
                        }
                        if ids != selectedLibraryIDs { selectedLibraryIDs = ids }
                    }
                }
                manualSelectionIsLoaded = true
                await reconcileLibrarySelectionAsync(previous: previousSelection)
                var recoveryIssues: [FolderRecoveryIssue] = []
                for connected in connectedFolders {
                    guard let root = folderScopes[connected.id] else { continue }
                    // One unreadable recovery folder must not fail the whole library load.
                    let recovery: FolderRecoveryCatalogue
                    do {
                        recovery = try await folderCleanup.recoveryCatalogue(root: root)
                    } catch is CancellationError {
                        return
                    } catch {
                        guard !Task.isCancelled, catalogueGeneration == generation else { return }
                        let directory = root.appendingPathComponent(".Keptora Quarantine", isDirectory: true)
                        recoveryIssues.append(FolderRecoveryIssue(manifestURL: directory, message: error.localizedDescription))
                        continue
                    }
                    guard !Task.isCancelled, catalogueGeneration == generation else { return }
                    recoveryIssues.append(contentsOf: recovery.issues)
                    for record in recovery.records {
                        if let index = history.firstIndex(where: { $0.id == record.id }) {
                            history[index].folderRecord = record; history[index].restoredAt = record.restoredAt; history[index].sourceBookmark = folderBookmarks[connected.id]
                            continue
                        }
                        history.insert(CleanupHistoryEntry(id: record.id, kind: .folderQuarantine, createdAt: record.createdAt,
                            itemCount: record.movedCount, byteCount: record.recoveryBytes, folderRecord: record, restoredAt: record.restoredAt,
                            sourceBookmark: folderBookmarks[connected.id]), at: 0)
                    }
                    persistHistory()
                }
                recoveryCatalogueIssues = recoveryIssues
            } catch is CancellationError {
                // A newer catalogue load replaced this one; it reports its own result.
            }
            catch { if catalogueGeneration == generation { catalogueError = error.localizedDescription } }
        }
        await catalogueTask?.value
        guard catalogueGeneration == generation else { return }
        startPendingFirstScanIfReady()
        resumePendingPhotoReload()
    }

    /// Newest first by the date the gallery shows: the capture date, else the file or library date.
    /// Month sections, the date filter and Oldest First all read this same date.
    nonisolated static func galleryOrder(_ lhs: UniversalMediaAsset, _ rhs: UniversalMediaAsset) -> Bool {
        let left = lhs.context?.captureDate ?? lhs.creationDate ?? .distantPast
        let right = rhs.context?.captureDate ?? rhs.creationDate ?? .distantPast
        return left == right ? lhs.id > rhs.id : left > right
    }

    /// True in the unit-test host. Selection is then saved at once, so a test's saved defaults are
    /// never overwritten by a delayed save after the test has restored them.
    nonisolated static let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Drops analysis for items that changed or left the catalogue and rebases the rest
    /// onto the reloaded items, keeping each group's keeper and strength.
    func keepResults(for unchangedIDs: Set<String>) {
        let current = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func valid(_ items: [UniversalMediaAsset]) -> Bool { items.allSatisfy { unchangedIDs.contains($0.id) } }
        // A copy picked from a group was safe to remove only because that group kept another item. When the kept
        // item changed or left the library (for example, deleted on another device), the copy may now be the only
        // one left, so it must not stay selected on the strength of a group that no longer exists.
        let orphanedCopyIDs = Set(reviewGroups.filter { !valid($0.assets) }.flatMap { group -> [String] in
            let keeper = decisions.keeper(in: group)
            return unchangedIDs.contains(keeper) ? [] : group.assets.map(\.id).filter { $0 != keeper }
        })
        let staleSelection = selectedLibraryIDs.intersection(orphanedCopyIDs)
        if !staleSelection.isEmpty { replaceLibrarySelection(selectedLibraryIDs.subtracting(staleSelection)) }
        exactGroups = exactGroups.filter { valid($0.assets) }.map {
            UniversalExactGroup(digest: $0.digest, assets: $0.assets.map { current[$0.id] ?? $0 }, keeperID: $0.keeperID)
        }
        func rebase(_ groups: [UniversalSimilarityGroup]) -> [UniversalSimilarityGroup] {
            groups.filter { valid($0.assets) }.map {
                UniversalSimilarityGroup(id: $0.id, assets: $0.assets.map { current[$0.id] ?? $0 }, maximumDistance: $0.maximumDistance,
                                         strength: $0.strength, mediaKind: $0.mediaKind, keeperID: $0.keeperID)
            }
        }
        similarityGroups = rebase(similarityGroups); similarVideoGroups = rebase(similarVideoGroups)
        burstGroups = burstGroups.filter { valid($0.assets) }.map {
            BurstSequenceGroup(id: $0.id, assets: $0.assets.map { current[$0.id] ?? $0 },
                               keeperID: $0.keeperID, timeSpanSeconds: $0.timeSpanSeconds)
        }
        qualityAssessments = qualityAssessments.filter { unchangedIDs.contains($0.key) }
        analysisIssues = analysisIssues.filter { unchangedIDs.contains($0.assetID) }
        scanFingerprintsByAssetID = scanFingerprintsByAssetID.filter { unchangedIDs.contains($0.key) }
        skippedCloudItems = Set(analysisIssues.filter { $0.reason == .downloadRequired }.map(\.assetID)).count
    }

    // Photos posts change notifications in bursts (iCloud sync, edits, our own removals).
    // Restarting the catalogue on each one could keep a large library loading forever,
    // so changes are coalesced and wait until a scan, cleanup or load has finished.
    private var photoReloadPending = false
    private var photoReloadTask: Task<Void, Never>?
    private func registerPhotoObserverIfNeeded() {
        guard photosConnected, photoObserver == nil else { return }
        photoObserver = MobilePhotoChangeObserver { [weak self] in
            Task { @MainActor in self?.photoLibraryDidChange() }
        }
    }
    func photoLibraryDidChange() {
        Task { await photosAdapter.invalidateAlbumMembershipCache() }
        photoReloadPending = true
        guard photoReloadTask == nil else { return }
        photoReloadTask = Task { [weak self] in
            // Each reload enumerates the whole library; iCloud sync posts changes for many seconds,
            // so a longer quiet period folds them into fewer reloads.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self else { return }
            photoReloadTask = nil
            guard photoReloadPending, !isLoadingCatalogue, !isCleaningUp, !scanState.isScanning, !isAnalyzing else { return }
            photoReloadPending = false
            await loadCatalogue()
        }
    }
    private func resumePendingPhotoReload() {
        if photoReloadPending { photoLibraryDidChange() }
    }

    func removalIntent(for snapshot: [UniversalMediaAsset]) -> PhotosRemovalIntent {
        if snapshot.contains(where: \.isProtectedFromGlobalSelection) {
            return .manualSelection
        }
        let suggestedIDs = Set(decisions.suggestedCandidates(reviewGroups).map(\.id))
        let snapshotIDs = Set(snapshot.map(\.id))
        if !snapshotIDs.isEmpty && snapshotIDs.isSubset(of: suggestedIDs) {
            return .suggestedCopies
        }
        return .manualSelection
    }

    @discardableResult
    func cleanupLibrarySelection(expectedIDs: Set<String>, reviewedAssets: [UniversalMediaAsset]? = nil, allowPartialFamilies: Bool = false, intent: PhotosRemovalIntent? = nil) async -> Bool {
        guard selectedLibraryIDs == expectedIDs else {
            errorMessage = L10n.tr("Your selection changed. Review it again before removing items.")
            return false
        }
        guard unresolvedSelectionIDs.intersection(selectedLibraryIDs).isEmpty, pendingSelection.filter({ selectedLibraryIDs.contains($0.id) }).isEmpty else {
            errorMessage = L10n.tr("Reconnect unavailable sources or remove their items from your selection."); return false
        }
        let snapshot = librarySelection
        guard snapshot.count == expectedIDs.count else { return false }
        guard decisions.protectedIDs.intersection(expectedIDs).isEmpty else {
            errorMessage = L10n.tr("Unprotect these photos before selecting them for removal.")
            return false
        }
        if let reviewedAssets, Set(snapshot) != Set(reviewedAssets) {
            errorMessage = L10n.tr("Your selection changed. Review it again before removing items."); return false
        }
        // A copy is only safe to remove while its group's kept item still exists.
        let liveIDs = Set(assets.map(\.id))
        let orphaned = decisions.copiesWithoutKeptItem(in: reviewGroups, removing: expectedIDs) { kept in
            guard liveIDs.contains(kept.id) else { return false }
            if case .file(let url) = kept.reference { return FileManager.default.fileExists(atPath: url.path) }
            return true
        }
        guard orphaned.isEmpty else {
            replaceLibrarySelection(selectedLibraryIDs.subtracting(orphaned))
            errorMessage = L10n.tr("A selected file changed after review. Scan again before cleanup."); return false
        }
        let effectiveIntent = intent ?? removalIntent(for: snapshot)
        return await executeCleanup(selection: snapshot,
            intent: effectiveIntent, allowPartialFamilies: allowPartialFamilies,
            resolveFolderCandidates: { [weak self] in
                guard let self else { return [] }
                let adapter = unifiedAdapter
                return try await LibraryCleanupPreflight().prepare(
                    snapshot.filter { if case .file = $0.reference { return true }; return false },
                    adapter: adapter,
                    reviewedFingerprints: scanFingerprintsByAssetID
                )
            }, onSuccess: { [weak self] in self?.selectedLibraryIDs.removeAll(); self?.saveLibrarySelection() })
    }

    #if DEBUG || KEPTORA_TESTING
    @discardableResult
    func cleanupLibraryAssetImmediately(_ asset: UniversalMediaAsset) async -> Bool {
        guard !isCleaningUp, !isLoadingCatalogue, !scanState.isScanning, !isAnalyzing else {
            errorMessage = L10n.tr("Wait for analysis to finish or cancel it before cleanup.")
            return false
        }
        guard let current = assets.first(where: { $0.id == asset.id }), current == asset else {
            errorMessage = L10n.tr("Your selection changed. Review it again before removing items.")
            return false
        }
        guard !unresolvedSelectionIDs.contains(asset.id),
              !pendingSelection.contains(where: { $0.id == asset.id }) else {
            errorMessage = L10n.tr("Reconnect unavailable sources or remove their items from your selection.")
            return false
        }
        guard !decisions.protectedIDs.contains(asset.id) else {
            errorMessage = L10n.tr("Unprotect these photos before selecting them for removal.")
            return false
        }

        return await executeCleanup(
            selection: [current],
            intent: .manualSelection,
            resolveFolderCandidates: { [self] in
                try await LibraryCleanupPreflight().prepare(
                    [current],
                    adapter: unifiedAdapter,
                    reviewedFingerprints: scanFingerprintsByAssetID
                )
            },
            onSuccess: { /* a single-item removal leaves the multi-selection untouched */ }
        )
    }
    #endif

    func restoreSavedSource() async {
        guard !hasActiveUITestFixture else { return }
        var saved = UserDefaults.standard.dictionary(forKey: "Keptora.UnifiedFolderBookmarks.iOS")?.compactMapValues { $0 as? Data } ?? [:]
        if saved.isEmpty, let legacy = UserDefaults.standard.data(forKey: bookmarkKey) { saved["legacy"] = legacy }
        folderBookmarks = saved
        connectionErrors.removeAll()
        unavailableFolders.removeAll()
        isRestoringSavedSources = true
        for (previousID, bookmark) in saved.sorted(by: { $0.key < $1.key }) {
            do {
                var stale = false
                let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutImplicitStartAccessing], relativeTo: nil, bookmarkDataIsStale: &stale)
                guard attachFolder(url, reportsErrors: false) else {
                    markFolderUnavailable(previousID, name: url.lastPathComponent)
                    continue
                }
                let newID = "folder:" + LibraryFileIdentity.key(for: url)
                if previousID != newID {
                    if scanSourceSelection.excludedIDs.contains(previousID) { scanSourceSelection.setSelected(false, id: newID) }
                    folderBookmarks.removeValue(forKey: previousID)
                }
                if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                    folderBookmarks[newID] = fresh
                }
            } catch {
                let name = URL.resourceValues(forKeys: [.nameKey], fromBookmarkData: bookmark)?.name
                markFolderUnavailable(previousID, name: name ?? L10n.tr("Access unavailable"))
            }
        }
        isRestoringSavedSources = false
        UserDefaults.standard.set(folderBookmarks, forKey: "Keptora.UnifiedFolderBookmarks.iOS")
        UserDefaults.standard.set(Array(scanSourceSelection.excludedIDs).sorted(), forKey: AppStorageKeys.iOSExcludedScanSources)
        if !connectedFolders.isEmpty { Task { await loadCatalogue() } }
    }

    private func markFolderUnavailable(_ id: String, name: String) {
        guard !unavailableFolders.contains(where: { $0.id == id }) else { return }
        unavailableFolders.append(UnavailableFolder(id: id, name: name))
        connectionErrors = [L10n.tr("Reconnect an unavailable folder in Sources.")]
    }

    func startScan(allowNetwork: Bool = false) {
        guard canScanSelectedSources else { return }
        scanTask?.cancel(); catalogueTask?.cancel()
        catalogueGeneration = UUID(); isLoadingCatalogue = false
        let generation = UUID(); scanGeneration = generation
        checkpointSequence += 1
        #if DEBUG
        let checkpointURL = isSyntheticScanUITesting ? nil : scanCheckpointFileURL
        let configuration = isSyntheticScanUITesting ? LibraryConfiguration(similarityEnabled: false) : LibraryConfiguration.stored()
        #else
        let checkpointURL = scanCheckpointFileURL
        let configuration = LibraryConfiguration.stored()
        #endif
        for (id, root) in folderScopes {
            folderAdapters[id] = FolderSourceAdapter(rootURL: root, cleanupAvailable: true, configuration: configuration)
        }
        let adapter = scanAdapter
        let checkpointTicket = checkpointSequence
        lastScanAllowedNetwork = allowNetwork; suspendedForBackground = false
        similarityError = nil; videoSimilarityError = nil
        qualityAssessments = [:]; analysisIssues = []; sessionProgress = .init()
        exactGroups = []; similarityGroups = []; similarVideoGroups = []; burstGroups = []
        scanState = .scanning(processed: 0, total: max(scopedAssets.count, 1), current: L10n.tr("Loading sources"))
        UIApplication.shared.isIdleTimerDisabled = true
        lastFindingsPublishTime = .distantPast
        lastProgressPublish = [:]
        let forwardPartialCatalogue = scopedAssets.isEmpty || isSyntheticScanUITesting
        let tailCheckpoint = LockedLatestCheckpoint()
        activeScanCheckpoint = tailCheckpoint
        scanTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { if scanGeneration == generation { UIApplication.shared.isIdleTimerDisabled = false; resumePendingPhotoReload() } }
            let checkpoint = await checkpointArchive.load(url: checkpointURL, ticket: checkpointTicket, sourceID: adapter.source.id, allowNetwork: allowNetwork)
            guard !Task.isCancelled, scanGeneration == generation else { return }
            let coordinator = LibraryAnalysisCoordinator { [weak self] update in
                await self?.receiveAnalysis(update, generation: generation)
            }
            do {
                try await coordinator.run(adapter: adapter, allowNetwork: allowNetwork, configuration: configuration, checkpoint: checkpoint,
                    forwardPartialCatalogue: forwardPartialCatalogue,
                    checkpointUpdate: { [weak self] checkpoint in
                        tailCheckpoint.store(checkpoint)
                        Task { @MainActor in
                            guard let self, self.scanGeneration == generation, self.scanState.isScanning,
                                  !self.isSyntheticScanUITesting else { return }
                            self.hasScanCheckpoint = true
                            Task { try? await self.checkpointArchive.save(checkpoint, url: checkpointURL, ticket: checkpointTicket) }
                        }
                    })
            } catch is CancellationError {
                guard scanGeneration == generation else { return }
                sessionProgress.cancel(); scanState = suspendedForBackground ? .paused : .idle
                similarityProgress = nil; videoSimilarityProgress = nil
            } catch {
                guard scanGeneration == generation else { return }
                scanState = .failed(error.localizedDescription); errorMessage = error.localizedDescription
                similarityProgress = nil; videoSimilarityProgress = nil
            }
        }
    }
    private func receiveCatalogueBatch(_ items: [UniversalMediaAsset], reports: [LibrarySourceCoverage], catalogue: LibrarySourceCatalogue, generation: UUID) async {
        guard catalogueGeneration == generation, !Task.isCancelled else { return }
        var updatedCatalogue = sourceCatalogue
        updatedCatalogue.merge(catalogue)
        let sources = connectedSources
        let selectedIDs = Set(sources.map(\.id))
        let current = items + assets
        let sortedAssets = await Task.detached(priority: .userInitiated) {
            updatedCatalogue.assets(in: sources, selectedIDs: selectedIDs, current: current)
                .sorted(by: MobileKeptoraStore.galleryOrder)
        }.value
        guard catalogueGeneration == generation, !Task.isCancelled else { return }
        let previous = assets + pendingSelection
        sourceCatalogue = updatedCatalogue
        assets = sortedAssets
        coverage = connectedSources.compactMap { source in reports.first { $0.id == source.id } ?? coverage.first { $0.id == source.id } }
        await reconcileLibrarySelectionAsync(previous: previous)
    }
    private func receiveAnalysis(_ update: LibraryAnalysisUpdate, generation: UUID) async {
        guard scanGeneration == generation, !Task.isCancelled else { return }
        switch update {
        case .catalogue(let items, let reports, let catalogue):
            var updatedCatalogue = sourceCatalogue
            updatedCatalogue.merge(catalogue)
            let sources = connectedSources
            let selectedIDs = Set(sources.map(\.id))
            let current = items + assets
            // Same order as a catalogue load, so the gallery does not reshuffle when a scan starts.
            let updatedAssets = await Task.detached(priority: .userInitiated) {
                updatedCatalogue.assets(in: sources, selectedIDs: selectedIDs, current: current)
                    .sorted(by: MobileKeptoraStore.galleryOrder)
            }.value
            guard scanGeneration == generation, !Task.isCancelled else { return }
            let previous = assets + pendingSelection
            sourceCatalogue = updatedCatalogue
            assets = updatedAssets
            coverage = connectedSources.compactMap { source in reports.first { $0.id == source.id } ?? coverage.first { $0.id == source.id } }
            #if DEBUG
            if isSyntheticScanUITesting,
               let sourceID = syntheticScanSourceAdapter?.source.id,
               let sourceProgress = reports.first(where: { $0.id == sourceID }) {
                scanState = .scanning(
                    processed: sourceProgress.itemCount,
                    total: 10_000,
                    current: L10n.tr("Loading sources")
                )
            }
            #endif
            await reconcileLibrarySelectionAsync(previous: previous)
        case .progress(let stage, let value):
            guard sessionProgress.stages[stage]?.isTerminal != true || value.isTerminal else { return }
            // Counts arrive many times a second; each publish redraws every screen that reads the
            // store. Status changes and the first and last values always go through.
            let now = Date()
            let statusChanged = sessionProgress.stages[stage]?.status != value.status
            let startsAnalysis = (stage == .photos && similarityProgress == nil) || (stage == .videos && videoSimilarityProgress == nil)
            if !value.isTerminal, !statusChanged, !startsAnalysis,
               let last = lastProgressPublish[stage], now.timeIntervalSince(last) < 0.25 { return }
            lastProgressPublish[stage] = now
            sessionProgress.update(stage, value)
            if let focus = [AnalysisStage.photos, .exact, .videos, .catalogue].first(where: { sessionProgress.stages[$0]?.status == .running }),
               let progress = sessionProgress.stages[focus] {
                scanState = .scanning(processed: progress.processed, total: progress.total, current: L10n.tr(String.LocalizationValue(focus.titleKey)))
            }
            if stage == .photos { similarityProgress = value.isTerminal ? nil : (value.processed, value.total) }
            if stage == .videos { videoSimilarityProgress = value.isTerminal ? nil : (value.processed, value.total) }
        case .exact(let groups, let fingerprints, let items, let issues):
            let currentAssets = assets
            let rebasedAssets = await Task.detached(priority: .userInitiated) {
                let latest = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                return currentAssets.map { latest[$0.id] ?? $0 }
            }.value
            guard scanGeneration == generation, !Task.isCancelled else { return }
            sessionProgress.update(.exact, .init(status: issues.isEmpty ? .completed : .partial, processed: items.count, total: items.count))
            exactGroups = groups; scanFingerprintsByAssetID = fingerprints
            assets = rebasedAssets
            replaceIssues(.exact, issues)
        case .photoGroups(let groups): if sessionProgress.stages[.photos]?.isTerminal != true { similarityGroups = groups }
        case .exactGroups(let groups): if sessionProgress.stages[.exact]?.isTerminal != true { exactGroups = groups }
        case .photos(let groups, let quality, let issues):
            sessionProgress.update(.photos, .init(status: issues.isEmpty ? .completed : .partial, processed: quality.count, total: quality.count))
            similarityGroups = groups; qualityAssessments = quality; replaceIssues(.photos, issues)
            skippedSimilarityPreviews = issues.count
        case .findings(let quality, let issues):
            guard sessionProgress.stages[.photos]?.isTerminal != true else { return }
            let now = Date()
            guard now.timeIntervalSince(lastFindingsPublishTime) >= 1.0 else { return }
            lastFindingsPublishTime = now
            qualityAssessments = quality; replaceIssues(.photos, issues)
        case .videos(let groups, let issues): similarVideoGroups = groups; replaceIssues(.videos, issues)
        case .bursts(let bursts): burstGroups = bursts; cachedReviewGroups = nil; invalidateDerivedResults()
        case .metrics: break
        case .failure(let stage, let message):
            if stage == .videos { videoSimilarityError = message } else { similarityError = message }
        case .finished(let progress):
            sessionProgress = progress; scanState = .completed
            bumpGalleryRevision()
            similarityProgress = nil; videoSimilarityProgress = nil
            currentGroupIndex = 0; currentSimilarityGroupIndex = 0
            if !isSyntheticScanUITesting {
                clearScanCheckpoint()
                saveLibrarySelection()
            }
            resumePendingPhotoReload()
        }
    }
    private func replaceIssues(_ stage: AnalysisStage, _ issues: [AnalysisIssue]) {
        analysisIssues.removeAll { $0.stage == stage }; analysisIssues.append(contentsOf: issues)
        skippedCloudItems = Set(analysisIssues.filter { $0.reason == .downloadRequired }.map(\.assetID)).count
    }

    /// True while the similarity passes are still running after the exact scan completed.
    var isAnalyzing: Bool { similarityProgress != nil || videoSimilarityProgress != nil }

    func cancelScan() {
        scanGeneration = UUID()
        sessionProgress.cancel()
        scanTask?.cancel()
        scanTask = nil
        scanState = .idle
        similarityProgress = nil
        videoSimilarityProgress = nil
        if !isSyntheticScanUITesting { clearScanCheckpoint() }
        UIApplication.shared.isIdleTimerDisabled = false
        resumePendingPhotoReload()
    }

    #if DEBUG
    private func seedSyntheticScanForUITesting() {
        let sourceID = "synthetic-scan-ui-\(UUID().uuidString)"
        let root = URL(fileURLWithPath: "/tmp/keptora-synthetic-scan", isDirectory: true)
        let adapter = SyntheticScanSourceAdapter(
            sourceID: sourceID,
            assetCount: 10_000,
            initialBatchSize: 1_000,
            batchDelayNanoseconds: 500_000_000
        )
        syntheticScanSourceAdapter = adapter
        debugSourceAdapters[sourceID] = adapter
        source = .folder(root)
        authorization = .authorized
        assets = (0..<1_000).map { SyntheticScanSourceAdapter.asset(at: $0, sourceID: sourceID) }
        sourceCatalogue = LibrarySourceCatalogue(batches: [sourceID: assets])
    }
    #endif

    func suspendScanForBackground() {
        guard scanState.isScanning else { return }
        let runningTask = scanTask
        let checkpointBox = activeScanCheckpoint
        let activeTicket = checkpointSequence
        let url = scanCheckpointFileURL
        scanTask?.cancel()
        scanTask = nil
        suspendedForBackground = true
        scanGeneration = UUID(); sessionProgress.cancel()
        similarityProgress = nil; videoSimilarityProgress = nil
        UIApplication.shared.isIdleTimerDisabled = false
        checkpointSequence += 1
        let stopTicket = checkpointSequence
        let bgHandle = MobileBackgroundTaskHandle(name: "KeptoraSuspendScan")
        Task {
            _ = await runningTask?.result
            if let tail = checkpointBox?.take() {
                hasScanCheckpoint = true
                try? await checkpointArchive.save(tail, url: url, ticket: activeTicket)
            }
            await checkpointArchive.stop(url: url, ticket: stopTicket, preserve: true)
            bgHandle.end()
        }
        scanState = .paused
    }

    @discardableResult
    func selectAllSafeCopies(in group: UniversalExactGroup? = nil, isUnlocked: Bool) -> Bool {
        let candidates = group.map(\.safeCopies) ?? exactGroups.flatMap(\.safeCopies)
        return selectAssets(candidates, isUnlocked: isUnlocked)
    }

    /// Bulk selection outside the gallery. Protected items and every chosen keeper stay out, as in
    /// the gallery's suggestions, and the change can be undone.
    @discardableResult
    func selectAssets(_ candidates: [UniversalMediaAsset], isUnlocked: Bool) -> Bool {
        guard !isCleaningUp else { return false }
        let keepers = Set(reviewGroups.map { decisions.keeper(in: $0) })
        let permitted = candidates.filter {
            !keepers.contains($0.id) && !decisions.protectedIDs.contains($0.id) && !selectedLibraryIDs.contains($0.id)
        }
        guard !permitted.isEmpty else { return true }
        guard authorizeReview(assetIDs: permitted.map(\.id), isUnlocked: isUnlocked) else { return false }
        replaceLibrarySelection(selectedLibraryIDs.union(permitted.map(\.id)))
        return true
    }

    @discardableResult
    func toggleSelection(_ asset: UniversalMediaAsset, in group: UniversalExactGroup, isUnlocked: Bool) -> Bool {
        let keeper = reviewGroups.first { $0.id == group.id }.map { decisions.keeper(in: $0) } ?? group.keeperID
        guard asset.id != keeper, !asset.isProtectedFromGlobalSelection else {
            errorMessage = L10n.tr("Use Library to select this item manually. Suggested cleanup keeps it out of bulk selection.")
            return true
        }
        if selectedLibraryIDs.contains(asset.id) {
            replaceLibrarySelection(selectedLibraryIDs.subtracting([asset.id]))
            return true
        }
        guard !decisions.protectedIDs.contains(asset.id) else {
            errorMessage = L10n.tr("Unprotect these photos before selecting them for removal.")
            return true
        }
        guard authorizeReview(assetIDs: [asset.id], isUnlocked: isUnlocked) else { return false }
        replaceLibrarySelection(selectedLibraryIDs.union([asset.id]))
        return true
    }

    func clearSimilarVideoSelection() {
        selectedSimilarVideoAssetIDs.removeAll()
    }

    func clearExactSelection() {
        selectedAssetIDs.removeAll()
    }

    private func executeCleanup(
        selection: [UniversalMediaAsset],
        intent: PhotosRemovalIntent,
        allowPartialFamilies: Bool = false,
        resolveFolderCandidates: () async throws -> [(asset: UniversalMediaAsset, expectedDigest: String)],
        onSuccess: () -> Void
    ) async -> Bool {
        guard !isCleaningUp, !isLoadingCatalogue, !scanState.isScanning, !isAnalyzing else { return false }
        guard !selection.isEmpty else { return false }
        isCleaningUp = true
        cleanupStatus = L10n.tr("Reviewing selected items…")
        let bgHandle = MobileBackgroundTaskHandle(name: "KeptoraCleanupRemoval")
        defer {
            bgHandle.end()
            isCleaningUp = false; cleanupStatus = nil; resumePendingPhotoReload()
        }
        var completedIDs: Set<String> = []
        // Run after error reconciliation too: a failed compensation can leave verified
        // files in recovery even though the overall request did not complete.
        defer { reconcileRemoved(completedIDs); persistHistory() }
        do {
            let photosSelection = selection.filter {
                if case .photoLibrary = $0.reference { return true }
                return false
            }
            try LibraryRevisionValidator.validate(selection.filter {
                if case .file = $0.reference { return true }
                return false
            })
            try await photosDeletionAdapter.validateReviewedAssets(photosSelection)
            var candidates: [(asset: UniversalMediaAsset, expectedDigest: String)] = []
            if selection.contains(where: { if case .file = $0.reference { return true }; return false }) {
                candidates = try await resolveFolderCandidates()
            }
            let batches = Dictionary(grouping: selection, by: \.sourceID)
            // Preflight every folder before the first operation. Photos confirmation
            // runs first so cancelling the system dialog leaves files untouched.
            for (id, batch) in batches where id != LibrarySource.photos.id {
                guard let root = folderScopes[id], await folderCleanup.preflight(root: root),
                      candidates.filter({ $0.asset.sourceID == id }).count == batch.count else {
                    throw UniversalScanError.cleanupNotPermitted("Review the selection again before cleanup.")
                }
            }
            if let photosBatch = batches[LibrarySource.photos.id] {
                let ids = photosBatch.compactMap { item -> String? in if case .photoLibrary(let id) = item.reference { return id }; return nil }
                guard ids.count == photosBatch.count else { throw UniversalScanError.unsupportedReference }
                let receiptID = UUID()
                history.insert(CleanupHistoryEntry(id: receiptID, kind: .photosRecentlyDeleted, createdAt: Date(), itemCount: photosBatch.count,
                    byteCount: MediaSelectionSummary(photosBatch).knownBytes, folderRecord: nil, restoredAt: nil, operationState: .planned), at: 0)
                guard persistHistory() else {
                    history.removeAll { $0.id == receiptID }
                    throw UniversalScanError.cleanupNotPermitted("Cleanup history could not be saved. No Photos items were removed.")
                }
                do {
                    try await photosDeletionAdapter.deleteSelectedAssets(localIdentifiers: ids, intent: intent, reviewedAssets: photosBatch)
                } catch {
                    if Self.isUserCancellation(error) {
                        history.removeAll { $0.id == receiptID }
                    } else if let index = history.firstIndex(where: { $0.id == receiptID }) {
                        history[index].operationState = .failed
                    }
                    persistHistory()
                    throw error
                }
                if let index = history.firstIndex(where: { $0.id == receiptID }) {
                    history[index].operationState = .moved
                }
                persistHistory()
                completedIDs.formUnion(photosBatch.map(\.id))
            }
            for connected in connectedFolders {
                guard let batch = batches[connected.id], let root = folderScopes[connected.id] else { continue }
                let record = try await folderCleanup.quarantine(root: root, selections: candidates.filter { $0.asset.sourceID == connected.id }, allowPartialFamilies: allowPartialFamilies)
                history.insert(CleanupHistoryEntry(id: record.id, kind: .folderQuarantine, createdAt: record.createdAt,
                    itemCount: record.operations.count, byteCount: MediaSelectionSummary(batch).knownBytes, folderRecord: record,
                    restoredAt: nil, sourceBookmark: folderBookmarks[connected.id]), at: 0)
                completedIDs.formUnion(batch.map(\.id))
            }
            onSuccess()
            return true
        } catch {
            if let partial = error as? FolderCleanupFailure {
                let record = partial.record
                let movedPaths = Set(record.operations.filter { $0.state == .moved }.map(\.originalURL))
                completedIDs.formUnion(selection.filter {
                    if case .file(let url) = $0.reference { return movedPaths.contains(url) }
                    return false
                }.map(\.id))
                let sourceID = "folder:" + LibraryFileIdentity.key(for: record.sourceRoot)
                history.insert(CleanupHistoryEntry(id: record.id, kind: .folderQuarantine, createdAt: record.createdAt,
                    itemCount: record.movedCount, byteCount: record.recoveryBytes, folderRecord: record,
                    restoredAt: record.restoredAt, sourceBookmark: folderBookmarks[sourceID]), at: 0)
            }
            guard !Self.isUserCancellation(error) || !completedIDs.isEmpty else { return false }
            errorMessage = completedIDs.isEmpty ? error.localizedDescription :
                L10n.format("Moved: %lld items. Not moved: %lld items. See History for recovery.", completedIDs.count, selection.count - completedIDs.count) + "\n\n" + error.localizedDescription
            Task { await loadCatalogue() }
            return false
        }
    }

    func reconcileRemoved(_ removedIDs: Set<String>) {
        guard !removedIDs.isEmpty else { return }
        exactGroups = exactGroups.compactMap { group in
            let remaining = group.assets.filter { !removedIDs.contains($0.id) }
            guard remaining.count > 1 else { return nil }
            let newKeeper = remaining.contains(where: { $0.id == group.keeperID }) ? group.keeperID : remaining.first?.id ?? ""
            return UniversalExactGroup(digest: group.digest, assets: remaining, keeperID: newKeeper)
        }
        similarVideoGroups = similarVideoGroups.compactMap { group in
            let remaining = group.assets.filter { !removedIDs.contains($0.id) }
            guard remaining.count > 1 else { return nil }
            let newKeeper = remaining.contains(where: { $0.id == group.keeperID }) ? group.keeperID : remaining.first?.id ?? ""
            return UniversalSimilarityGroup(
                id: group.id,
                assets: remaining,
                maximumDistance: group.maximumDistance,
                strength: group.strength,
                mediaKind: group.mediaKind,
                keeperID: newKeeper
            )
        }
        similarityGroups = similarityGroups.compactMap { group in
            let remaining = group.assets.filter { !removedIDs.contains($0.id) }
            guard remaining.count > 1 else { return nil }
            // Keep the chosen keeper and "very similar" strength; the plain initializer re-derives both.
            let keeper = remaining.contains { $0.id == group.keeperID } ? group.keeperID : nil
            return UniversalSimilarityGroup(id: group.id, assets: remaining, maximumDistance: group.maximumDistance,
                                            strength: group.strength, mediaKind: group.mediaKind, keeperID: keeper)
        }
        burstGroups = burstGroups.compactMap { group in
            let remaining = group.assets.filter { !removedIDs.contains($0.id) }
            guard remaining.count > 1 else { return nil }
            let newKeeper = remaining.contains(where: { $0.id == group.keeperID }) ? group.keeperID : remaining.first?.id ?? ""
            return BurstSequenceGroup(id: group.id, assets: remaining, keeperID: newKeeper, timeSpanSeconds: group.timeSpanSeconds)
        }
        assets.removeAll { removedIDs.contains($0.id) }
        pendingSelection.removeAll { removedIDs.contains($0.id) }
        qualityAssessments = qualityAssessments.filter { !removedIDs.contains($0.key) }
        selectedLibraryIDs.subtract(removedIDs)
        saveLibrarySelection()
        for id in removedIDs {
            scanFingerprintsByAssetID.removeValue(forKey: id)
        }
        if currentGroupIndex >= exactGroups.count {
            currentGroupIndex = max(0, exactGroups.count - 1)
        }
        if currentSimilarityGroupIndex >= similarVideoGroups.count {
            currentSimilarityGroupIndex = max(0, similarVideoGroups.count - 1)
        }
        selectedAssetIDs.subtract(removedIDs)
        selectedSimilarVideoAssetIDs.subtract(removedIDs)
    }

    private static func isUserCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError { return true }
        if nsError.domain == "PHPhotosErrorDomain" && nsError.code == 3072 { return true }
        return false
    }

    func deleteHistory(at offsets: IndexSet) {
        let removable = offsets.filter { index in
            history.indices.contains(index) && (history[index].kind != .folderQuarantine || history[index].restoredAt != nil)
        }
        if removable.count != offsets.count {
            errorMessage = L10n.tr("Restore these files before removing their recovery record.")
        }
        history.remove(atOffsets: IndexSet(removable))
        persistHistory()
    }

    func restore(_ entry: CleanupHistoryEntry) async {
        guard !isCleaningUp, !isLoadingCatalogue, !scanState.isScanning, !isAnalyzing else { return }
        guard var record = entry.folderRecord else { return }
        isCleaningUp = true; cleanupStatus = L10n.tr("Restoring files…")
        var recoveryScope: URL?
        defer {
            recoveryScope?.stopAccessingSecurityScopedResource()
            isCleaningUp = false
            cleanupStatus = nil
            Task { await loadCatalogue() }
        }
        do {
            if let bookmark = entry.sourceBookmark {
                var stale = false
                let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutImplicitStartAccessing], relativeTo: nil, bookmarkDataIsStale: &stale)
                guard url.startAccessingSecurityScopedResource() else { throw UniversalScanError.sourcePermissionDenied }
                recoveryScope = url
                record = try record.rebased(to: url)
            }
            if record.operations.isEmpty {
                let catalogue = try await folderCleanup.recoveryCatalogue(root: record.sourceRoot)
                guard let hydrated = catalogue.records.first(where: { $0.id == record.id }) else {
                    throw UniversalScanError.cleanupNotPermitted("Recovery details could not be loaded for this folder.")
                }
                record = hydrated
            }
            let restored = try await folderCleanup.restore(record)
            if let index = history.firstIndex(where: { $0.id == entry.id }) {
                history[index].folderRecord = restored
                history[index].restoredAt = restored.restoredAt
            }
            persistHistory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    private func persistHistory() -> Bool {
        // Operations for large folder cleanups are stored in each recovery folder's recovery.json;
        // omit them from UserDefaults to stay well under the 4 MB preference limit.
        let compactHistory = history.map { entry -> CleanupHistoryEntry in
            guard var record = entry.folderRecord, !record.operations.isEmpty else { return entry }
            record.operations = []
            var compact = entry
            compact.folderRecord = record
            return compact
        }
        guard let data = try? JSONEncoder().encode(compactHistory) else { return false }
        UserDefaults.standard.set(data, forKey: historyKey)
        return true
    }

    private func resetResults(clearCheckpoint shouldClearCheckpoint: Bool = true) {
        // A selection change still waiting for its save belongs to the state being reset.
        flushPendingLibrarySelection()
        catalogueTask?.cancel(); catalogueGeneration = UUID(); isLoadingCatalogue = false
        scanGeneration = UUID()
        photoObserver = nil; photoReloadPending = false
        manualSelectionIsLoaded = false
        selectedLibraryIDs.removeAll()
        libraryCollectionSortBySize = false
        libraryCollectionKind = nil
        libraryCollectionIDs = nil
        libraryCollectionTitle = nil
        scanTask?.cancel()
        assets = []
        recoveryCatalogueIssues = []
        exactGroups = []
        similarityGroups = []
        similarVideoGroups = []
        burstGroups = []
        qualityAssessments = [:]
        analysisIssues = []
        sessionProgress = .init()
        similarityProgress = nil
        videoSimilarityProgress = nil
        scanFingerprintsByAssetID = [:]
        skippedCloudItems = 0
        skippedSimilarityPreviews = 0
        similarityError = nil
        videoSimilarityError = nil
        selectedAssetIDs = []
        selectedSimilarVideoAssetIDs = []
        currentGroupIndex = 0
        currentSimilarityGroupIndex = 0
        scanState = .idle
        if shouldClearCheckpoint { clearScanCheckpoint() }
    }

    private func clearScanCheckpoint() {
        checkpointSequence += 1
        let ticket = checkpointSequence
        let url = scanCheckpointFileURL
        Task { await checkpointArchive.stop(url: url, ticket: ticket, preserve: false) }
        UserDefaults.standard.removeObject(forKey: scanCheckpointKey)
        hasScanCheckpoint = false
    }

    private func authorizeReview(assetIDs: [String], isUnlocked: Bool) -> Bool {
        if isUnlocked { return true }
        let newIDs = Set(assetIDs).subtracting(reviewedAssetIDs)
        guard reviewedAssetIDs.count + newIDs.count <= freeReviewLimit else { return false }
        reviewedAssetIDs.formUnion(newIDs)
        UserDefaults.standard.set(Array(reviewedAssetIDs).sorted(), forKey: reviewedAssetsKey)
        return true
    }

    private func withScannedByteCount(_ asset: UniversalMediaAsset) -> UniversalMediaAsset {
        guard let fingerprint = scanFingerprintsByAssetID[asset.id] else { return asset }
        return asset.with(byteCount: fingerprint.byteCount)
    }

    #if DEBUG
    private func seedVideoReviewForUITesting() {
        selectedLibraryIDs = []
        pendingSelection = []
        unresolvedSelectionIDs = []
        selectionUndoStack = []
        canUndoLibrarySelection = false
        let root = URL(fileURLWithPath: "/tmp/Keptora-Video-UI-Test", isDirectory: true)
        let exactKeeper = UniversalMediaAsset(
            id: "ui-exact-keeper",
            sourceID: "ui-test",
            reference: .file(root.appendingPathComponent("Original.mov")),
            displayName: "Original.mov",
            mediaKind: .video,
            byteCount: 8_000_000,
            pixelWidth: 1920,
            pixelHeight: 1080,
            duration: 14
        )
        let exactCopy = UniversalMediaAsset(
            id: "ui-exact-copy",
            sourceID: "ui-test",
            reference: .file(root.appendingPathComponent("Exact Copy.mov")),
            displayName: "Exact Copy.mov",
            mediaKind: .video,
            byteCount: 8_000_000,
            pixelWidth: 1920,
            pixelHeight: 1080,
            duration: 14
        )
        let similarKeeper = UniversalMediaAsset(
            id: "ui-similar-keeper",
            sourceID: "ui-test",
            reference: .file(root.appendingPathComponent("Best Take.mov")),
            displayName: "Best Take.mov",
            mediaKind: .video,
            byteCount: 12_000_000,
            pixelWidth: 3840,
            pixelHeight: 2160,
            duration: 16
        )
        let similarCandidate = UniversalMediaAsset(
            id: "ui-similar-candidate",
            sourceID: "ui-test",
            reference: .file(root.appendingPathComponent("Second Take.mov")),
            displayName: "Second Take.mov",
            mediaKind: .video,
            byteCount: 7_000_000,
            pixelWidth: 1920,
            pixelHeight: 1080,
            duration: 16
        )
        source = .folder(root)
        authorization = .authorized
        scanState = .completed
        assets = [exactKeeper, exactCopy, similarKeeper, similarCandidate]
        exactGroups = [UniversalExactGroup(digest: "ui-exact", assets: [exactKeeper, exactCopy], keeperID: exactKeeper.id)]
        similarVideoGroups = [UniversalSimilarityGroup(
            id: "ui-similar-video",
            assets: [similarKeeper, similarCandidate],
            maximumDistance: 0.18,
            mediaKind: .video,
            keeperID: similarKeeper.id
        )]
    }

    private func seedComprehensiveReviewForUITesting() {
        selectedLibraryIDs = []
        pendingSelection = []
        unresolvedSelectionIDs = []
        selectionUndoStack = []
        canUndoLibrarySelection = false
        decisions = LibraryReviewDecisions()
        seedVideoReviewForUITesting()
        let root = URL(fileURLWithPath: "/tmp/Keptora-Comprehensive-UI-Test", isDirectory: true)
        let photoKeeper = UniversalMediaAsset(
            id: "ui-photo-keeper",
            sourceID: "ui-test",
            reference: .file(root.appendingPathComponent("Portrait Original.heic")),
            displayName: "Portrait Original.heic",
            mediaKind: .image,
            byteCount: 4_200_000,
            pixelWidth: 4032,
            pixelHeight: 3024,
            isFavorite: true,
            context: MediaContext(captureDate: Date(timeIntervalSince1970: 1_786_000_000), captureTimeIsReliable: true)
        )
        let photoCopy = UniversalMediaAsset(
            id: "ui-photo-copy",
            sourceID: "ui-test",
            reference: .file(root.appendingPathComponent("Portrait Copy.heic")),
            displayName: "Portrait Copy.heic",
            mediaKind: .image,
            byteCount: 4_200_000,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        let similarPhotoA = UniversalMediaAsset(
            id: "ui-similar-photo-a",
            sourceID: "ui-test",
            reference: .file(root.appendingPathComponent("Golden Hour 1.heic")),
            displayName: "Golden Hour 1.heic",
            mediaKind: .image,
            byteCount: 3_800_000,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        let similarPhotoB = UniversalMediaAsset(
            id: "ui-similar-photo-b",
            sourceID: "ui-test",
            reference: .file(root.appendingPathComponent("Golden Hour 2.heic")),
            displayName: "Golden Hour 2.heic",
            mediaKind: .image,
            byteCount: 3_600_000,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        assets.append(contentsOf: [photoKeeper, photoCopy, similarPhotoA, similarPhotoB])
        exactGroups.append(
            UniversalExactGroup(
                digest: "ui-photo-exact",
                assets: [photoKeeper, photoCopy],
                keeperID: photoKeeper.id
            )
        )
        similarityGroups = [UniversalSimilarityGroup(
            id: "ui-similar-photo",
            assets: [similarPhotoA, similarPhotoB],
            maximumDistance: 0.12,
            strength: .verySimilar,
            mediaKind: .image,
            keeperID: similarPhotoA.id
        )]
        qualityAssessments[similarPhotoB.id] = QualityAssessment.evaluate(luma: Array(repeating: 0, count: 128 * 128),
            width: 128, height: 128, originalWidth: similarPhotoB.pixelWidth, originalHeight: similarPhotoB.pixelHeight)
        history = [
            CleanupHistoryEntry(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
                kind: .photosRecentlyDeleted,
                createdAt: Date(timeIntervalSince1970: 1_786_000_000),
                itemCount: 3,
                byteCount: 12_000_000,
                folderRecord: nil,
                restoredAt: nil
            ),
            CleanupHistoryEntry(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000102")!,
                kind: .folderQuarantine,
                createdAt: Date(timeIntervalSince1970: 1_786_000_100),
                itemCount: 2,
                byteCount: 8_000_000,
                folderRecord: nil,
                restoredAt: Date(timeIntervalSince1970: 1_786_000_200)
            )
        ]
    }

    private func seedThousandsStressUITesting() {
        let root = URL(fileURLWithPath: "/tmp/keptora_simulator_corpus", isDirectory: true)
        source = .folder(root)
        authorization = .authorized
        scanState = .completed
        
        var generatedAssets: [UniversalMediaAsset] = []
        var generatedExactGroups: [UniversalExactGroup] = []
        var generatedSimilarPhotoGroups: [UniversalSimilarityGroup] = []
        var generatedSimilarVideoGroups: [UniversalSimilarityGroup] = []
        
        // 300 Exact Photo Groups (750 photos)
        for i in 1...300 {
            let keeper = UniversalMediaAsset(
                id: "stress-photo-keeper-\(i)",
                sourceID: "stress-test",
                reference: .file(root.appendingPathComponent("Photo_Group_\(i)_Original.jpg")),
                displayName: "Photo_Group_\(i)_Original.jpg",
                mediaKind: .image,
                byteCount: Int64(2_400_000 + (i * 10_000)),
                pixelWidth: 3840,
                pixelHeight: 2160
            )
            let copyA = UniversalMediaAsset(
                id: "stress-photo-copy-a-\(i)",
                sourceID: "stress-test",
                reference: .file(root.appendingPathComponent("Photo_Group_\(i)_Copy_A.jpg")),
                displayName: "Photo_Group_\(i)_Copy_A.jpg",
                mediaKind: .image,
                byteCount: keeper.byteCount,
                pixelWidth: 3840,
                pixelHeight: 2160
            )
            var groupAssets = [keeper, copyA]
            if i % 2 == 0 {
                let copyB = UniversalMediaAsset(
                    id: "stress-photo-copy-b-\(i)",
                    sourceID: "stress-test",
                    reference: .file(root.appendingPathComponent("Photo_Group_\(i)_Copy_B.jpg")),
                    displayName: "Photo_Group_\(i)_Copy_B.jpg",
                    mediaKind: .image,
                    byteCount: keeper.byteCount,
                    pixelWidth: 3840,
                    pixelHeight: 2160
                )
                groupAssets.append(copyB)
            }
            generatedAssets.append(contentsOf: groupAssets)
            generatedExactGroups.append(UniversalExactGroup(digest: "stress-digest-\(i)", assets: groupAssets, keeperID: keeper.id))
        }
        
        // 25 Exact Video Groups (60 videos)
        for i in 1...25 {
            let keeper = UniversalMediaAsset(
                id: "stress-video-keeper-\(i)",
                sourceID: "stress-test",
                reference: .file(root.appendingPathComponent("Video_Group_\(i)_Original.mp4")),
                displayName: "Video_Group_\(i)_Original.mp4",
                mediaKind: .video,
                byteCount: Int64(45_000_000 + (i * 1_000_000)),
                pixelWidth: 1920,
                pixelHeight: 1080,
                duration: Double(15 + i)
            )
            let copy = UniversalMediaAsset(
                id: "stress-video-copy-\(i)",
                sourceID: "stress-test",
                reference: .file(root.appendingPathComponent("Video_Group_\(i)_Copy.mp4")),
                displayName: "Video_Group_\(i)_Copy.mp4",
                mediaKind: .video,
                byteCount: keeper.byteCount,
                pixelWidth: 1920,
                pixelHeight: 1080,
                duration: keeper.duration
            )
            generatedAssets.append(contentsOf: [keeper, copy])
            generatedExactGroups.append(UniversalExactGroup(digest: "stress-video-digest-\(i)", assets: [keeper, copy], keeperID: keeper.id))
        }
        
        // 50 Similar Photo Groups (150 photos)
        for i in 1...50 {
            let keeper = UniversalMediaAsset(
                id: "stress-burst-keeper-\(i)",
                sourceID: "stress-test",
                reference: .file(root.appendingPathComponent("Burst_Set_\(i)_Shot_1.jpg")),
                displayName: "Burst_Set_\(i)_Shot_1.jpg",
                mediaKind: .image,
                byteCount: Int64(3_000_000 + (i * 5_000)),
                pixelWidth: 3840,
                pixelHeight: 2160
            )
            let burst2 = UniversalMediaAsset(
                id: "stress-burst-shot2-\(i)",
                sourceID: "stress-test",
                reference: .file(root.appendingPathComponent("Burst_Set_\(i)_Shot_2.jpg")),
                displayName: "Burst_Set_\(i)_Shot_2.jpg",
                mediaKind: .image,
                byteCount: Int64(3_050_000 + (i * 5_000)),
                pixelWidth: 3840,
                pixelHeight: 2160
            )
            generatedAssets.append(contentsOf: [keeper, burst2])
            generatedSimilarPhotoGroups.append(UniversalSimilarityGroup(
                id: "stress-burst-group-\(i)",
                assets: [keeper, burst2],
                maximumDistance: 0.12,
                mediaKind: .image,
                keeperID: keeper.id
            ))
        }
        
        // 15 Similar Video Groups (30 videos)
        for i in 1...15 {
            let vid1 = UniversalMediaAsset(
                id: "stress-sim-video-1-\(i)",
                sourceID: "stress-test",
                reference: .file(root.appendingPathComponent("Similar_Video_\(i)_Take_1.mp4")),
                displayName: "Similar_Video_\(i)_Take_1.mp4",
                mediaKind: .video,
                byteCount: Int64(30_000_000 + (i * 500_000)),
                pixelWidth: 1920,
                pixelHeight: 1080,
                duration: 20
            )
            let vid2 = UniversalMediaAsset(
                id: "stress-sim-video-2-\(i)",
                sourceID: "stress-test",
                reference: .file(root.appendingPathComponent("Similar_Video_\(i)_Take_2.mp4")),
                displayName: "Similar_Video_\(i)_Take_2.mp4",
                mediaKind: .video,
                byteCount: Int64(31_000_000 + (i * 500_000)),
                pixelWidth: 1920,
                pixelHeight: 1080,
                duration: 20
            )
            generatedAssets.append(contentsOf: [vid1, vid2])
            generatedSimilarVideoGroups.append(UniversalSimilarityGroup(
                id: "stress-sim-video-group-\(i)",
                assets: [vid1, vid2],
                maximumDistance: 0.15,
                mediaKind: .video,
                keeperID: vid1.id
            ))
        }
        
        assets = generatedAssets
        exactGroups = generatedExactGroups
        similarityGroups = generatedSimilarPhotoGroups
        similarVideoGroups = generatedSimilarVideoGroups
        
        history = [
            CleanupHistoryEntry(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
                kind: .photosRecentlyDeleted,
                createdAt: Date(timeIntervalSince1970: 1_786_000_000),
                itemCount: 48,
                byteCount: 840_000_000,
                folderRecord: nil,
                restoredAt: nil
            )
        ]
    }
    #endif
}

private final class LockedLatestCheckpoint: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: UniversalScanCheckpoint?

    func store(_ checkpoint: UniversalScanCheckpoint) {
        lock.lock()
        latest = checkpoint
        lock.unlock()
    }

    func take() -> UniversalScanCheckpoint? {
        lock.lock()
        let copy = latest
        latest = nil
        lock.unlock()
        return copy
    }
}

private final class MobilePhotoChangeObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let onChange: @Sendable () -> Void
    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        super.init()
        PHPhotoLibrary.shared().register(self)
    }
    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
    func photoLibraryDidChange(_ _: PHChange) { onChange() }
}

/// Scan results for the selected sources, built once per change of analysis, decisions or scope.
struct MobileSuggestionSummary {
    let exactCopies: [UniversalMediaAsset]
    let exactBytes: Int64
    let similar: [UniversalMediaAsset]
    let similarBytes: Int64
    let allCandidates: [UniversalMediaAsset]
    let hasFindings: Bool
}

struct MobileSuggestionCollections {
    let screenshots: [UniversalMediaAsset]
    let screenRecordings: [UniversalMediaAsset]
    let videosBySize: [UniversalMediaAsset]
    let hasUnsizedVideos: Bool
    let bursts: [UniversalMediaAsset]
    let livePhotos: [UniversalMediaAsset]
    let duplicatesAndSimilar: [UniversalMediaAsset]
    let worthReviewing: [UniversalMediaAsset]
}
