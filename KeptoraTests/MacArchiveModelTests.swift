import XCTest
import KeptoraCore
@testable import Keptora

@MainActor
final class MacArchiveModelTests: XCTestCase {
    func testPartialRollbackReconcilesMovedItemsBeforeReturning() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let firstURL = root.appendingPathComponent("a.jpg"), secondURL = root.appendingPathComponent("b.jpg")
        let firstBytes = Data("first original".utf8), secondBytes = Data("second original".utf8)
        let occupiedBytes = Data("new occupant must not be overwritten".utf8)
        try firstBytes.write(to: firstURL)
        try secondBytes.write(to: secondURL)
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        let access = MacSourceAccessCoordinator()
        access.scopes[adapter.source.id] = root
        access.adapters[adapter.source.id] = adapter
        let executor = FolderQuarantineExecutor(beforeQuarantineMove: { _, index in
            guard index == 1 else { return }
            try occupiedBytes.write(to: firstURL)
            throw CocoaError(.fileWriteUnknown)
        })
        let model = MacArchiveModel(sourceAccess: access, folderCleanup: executor, persistentSession: false)
        model.connectedFolders = [adapter.source]
        model.assets = try await adapter.enumerateAssets().sorted { $0.displayName < $1.displayName }
        let items = model.assets
        XCTAssertEqual(items.count, 2)
        model.selection = Set(items.map(\.id))

        let outcome = await model.removeSelectionOutcome(expectedIDs: model.selection, reviewedAssets: items)

        XCTAssertEqual(outcome.completedIDs, [items[0].id])
        XCTAssertEqual(model.selection, [items[1].id])
        XCTAssertFalse(model.assets.contains { $0.id == items[0].id })
        let receipt = try XCTUnwrap(model.history.first { $0.folderRecord?.sourceRoot == root })
        let operation = try XCTUnwrap(receipt.folderRecord?.operations.first { $0.state == .moved })
        XCTAssertEqual(try Data(contentsOf: operation.quarantineURL), firstBytes)
        XCTAssertEqual(try Data(contentsOf: firstURL), occupiedBytes)
        XCTAssertEqual(try Data(contentsOf: secondURL), secondBytes)
    }

    func testRemovingOneOfThreeCopiesKeepsTheRemainingPairAndKeeper() {
        func item(_ id: String, _ bytes: Int64) -> UniversalMediaAsset {
            UniversalMediaAsset(id: id, sourceID: "test", reference: .photoLibrary(localIdentifier: id), displayName: id, mediaKind: .image, byteCount: bytes)
        }
        let a = item("a", 1), b = item("b", 3), c = item("c", 2)
        let exact = MacArchiveModel.removing(["c"], from: [UniversalExactGroup(digest: "d", assets: [a, b, c], keeperID: a.id),
                                                           UniversalExactGroup(digest: "e", assets: [b, c], keeperID: b.id)])
        XCTAssertEqual(exact.map(\.digest), ["d"])
        XCTAssertEqual(exact.first?.keeperID, a.id)
        let similar = MacArchiveModel.removing(["a"], from: [UniversalSimilarityGroup(id: "s", assets: [a, b, c], maximumDistance: 0.1, strength: .verySimilar, mediaKind: .image, keeperID: a.id)])
        XCTAssertEqual(similar.first?.assets.count, 2)
        XCTAssertEqual(similar.first?.strength, .verySimilar)
    }

    func testSelectSimilarSuggestionsSelectsCandidatesAndRespectsKeepersAndProtection() {
        let model = MacArchiveModel(persistentSession: false)
        func item(_ id: String) -> UniversalMediaAsset {
            UniversalMediaAsset(id: id, sourceID: "test", reference: .photoLibrary(localIdentifier: id), displayName: id, mediaKind: .image)
        }
        let a = item("a"), b = item("b"), c = item("c")
        model.assets = [a, b, c]
        model.similar = [UniversalSimilarityGroup(id: "sim1", assets: [a, b, c], maximumDistance: 0.1, strength: .verySimilar, mediaKind: .image, keeperID: a.id)]

        let candidates = model.similarSuggestionCandidates()
        XCTAssertEqual(Set(candidates.map(\.id)), [b.id, c.id])
        XCTAssertFalse(candidates.contains(where: { $0.id == a.id }), "Keeper 'a' must never be suggested")

        // Protect b: b is excluded
        model.toggleProtection(b)
        XCTAssertEqual(model.similarSuggestionCandidates().map(\.id), [c.id])

        // Unprotect b
        model.toggleProtection(b)
        model.selectSimilarSuggestions()
        XCTAssertEqual(model.selection, Set([b.id, c.id]))
        XCTAssertFalse(model.selection.contains(a.id))
        XCTAssertEqual(model.removalIntent(for: model.selected), .suggestedCopies)
    }

    func testRecommendationSelectionBlockedByBusyModelDoesNotConsumeTrialAllowance() {
        let model = MacArchiveModel(persistentSession: false)
        let keeper = UniversalMediaAsset(id: "keeper", sourceID: "test", reference: .photoLibrary(localIdentifier: "keeper"), displayName: "keeper", mediaKind: .image)
        let candidate = UniversalMediaAsset(id: "candidate", sourceID: "test", reference: .photoLibrary(localIdentifier: "candidate"), displayName: "candidate", mediaKind: .image)
        model.assets = [keeper, candidate]
        model.exact = [.init(digest: "exact", assets: [keeper, candidate], keeperID: keeper.id)]
        model.busy = true
        var consumedTrialIDs: [String] = []
        model.authorizeSuggestions = { ids in
            consumedTrialIDs.append(contentsOf: ids)
            return true
        }

        model.selectExactSuggestions()

        XCTAssertTrue(consumedTrialIDs.isEmpty)
        XCTAssertTrue(model.selection.isEmpty)
    }

    func testSelectAllSuggestionsAuthorizesCombinedCandidatesAndPreservesKeepersAndExistingSelection() {
        let model = MacArchiveModel(persistentSession: false)
        func item(_ id: String) -> UniversalMediaAsset {
            UniversalMediaAsset(id: id, sourceID: "test", reference: .photoLibrary(localIdentifier: id), displayName: id, mediaKind: .image)
        }
        let exactKeeper = item("exact-keeper"), exactCandidate = item("exact-candidate")
        let similarKeeper = item("similar-keeper"), similarCandidate = item("similar-candidate")
        let protectedCandidate = item("protected-candidate"), alreadySelected = item("already-selected")
        model.assets = [exactKeeper, exactCandidate, similarKeeper, similarCandidate, protectedCandidate, alreadySelected]
        model.exact = [.init(digest: "exact", assets: [exactKeeper, exactCandidate], keeperID: exactKeeper.id)]
        model.similar = [.init(id: "similar", assets: [similarKeeper, similarCandidate, protectedCandidate],
                               maximumDistance: 0.1, strength: .verySimilar, mediaKind: .image, keeperID: similarKeeper.id)]
        model.selection = [alreadySelected.id]
        model.toggleProtection(protectedCandidate)
        var authorizationCalls = 0
        model.authorizeSuggestions = { ids in
            authorizationCalls += 1
            XCTAssertEqual(Set(ids), [exactCandidate.id, similarCandidate.id])
            return true
        }

        model.selectAllSuggestions()

        XCTAssertEqual(authorizationCalls, 1)
        XCTAssertEqual(model.selection, [alreadySelected.id, exactCandidate.id, similarCandidate.id])
        XCTAssertFalse(model.selection.contains(exactKeeper.id))
        XCTAssertFalse(model.selection.contains(similarKeeper.id))
        XCTAssertFalse(model.selection.contains(protectedCandidate.id))
    }

    func testProtectedPhotosRequireExplicitUnprotectForManualAndBulkSelection() {
        let model = MacArchiveModel(persistentSession: false)
        let photo = UniversalMediaAsset(id: UUID().uuidString, sourceID: "test", reference: .photoLibrary(localIdentifier: "a"), displayName: "a.jpg", mediaKind: .image)
        model.assets = [photo]; model.toggleProtection(photo)
        model.toggleSelection(photo); model.selectItems([photo]); model.setSelection([photo.id])
        XCTAssertTrue(model.selection.isEmpty)
        model.unprotectAndSelect(photo)
        XCTAssertEqual(model.selection, [photo.id]); XCTAssertFalse(model.decisions.protectedIDs.contains(photo.id))
        model.undoSelection(); XCTAssertTrue(model.selection.isEmpty); XCTAssertTrue(model.decisions.protectedIDs.contains(photo.id))
    }
    func testSuggestionCategoryClearsUnrelatedFiltersPreservesSourcesBasketAndTimelineBadges() async {
        let model = MacArchiveModel(persistentSession: false), id = UUID().uuidString
        let a = UniversalMediaAsset(id: id + "a", sourceID: LibrarySource.photos.id, reference: .photoLibrary(localIdentifier: id + "a"), displayName: "a.jpg", mediaKind: .image)
        let b = a.with(id: id + "b", reference: .photoLibrary(localIdentifier: id + "b"), displayName: "b.jpg")
        model.assets = [a, b]; model.photosConnected = true; model.selection = [b.id]
        model.exact = [.init(digest: id, assets: [a, b], keeperID: a.id)]
        model.galleryContext.search = "missing"; model.galleryContext.albumID = "missing"; model.galleryContext.media = 2
        let sources = model.scanSourceSelection
        model.openFinding(.copies)
        await model.waitForGalleryProjection()
        XCTAssertEqual(model.gallery.visible.count, 2); XCTAssertEqual(model.selection, [b.id]); XCTAssertEqual(model.scanSourceSelection, sources)
        model.galleryContext.smartOrder = false
        await model.waitForGalleryProjection()
        XCTAssertEqual(model.gallery.membership[a.id]?.first?.kind, .exact)
        XCTAssertEqual(model.gallery.keeperBadges[a.id], "Suggested Keep")
    }
    func testFirstScanStartsAfterSetupOnlyWhenThereAreNoResults() {
        let model = MacArchiveModel(persistentSession: false), id = UUID().uuidString
        let a = UniversalMediaAsset(id: id + "a", sourceID: LibrarySource.photos.id, reference: .photoLibrary(localIdentifier: id + "a"), displayName: "a.jpg", mediaKind: .image)
        let b = a.with(id: id + "b", reference: .photoLibrary(localIdentifier: id + "b"), displayName: "b.jpg")
        model.assets = [a, b]; model.photosConnected = true
        model.exact = [.init(digest: id, assets: [a, b], keeperID: a.id)]
        model.startFirstScanWhenReady()
        XCTAssertFalse(model.analyzing, "Existing results are kept; no automatic rescan")
        model.exact = []
        model.startFirstScanWhenReady()
        XCTAssertTrue(model.analyzing, "A fresh library starts its first scan without another click")
        model.cancelAnalysis()
    }
    func testThreeThousandItemProjectionIsReusedDuringSelectionAndProgress() async {
        let model = MacArchiveModel(persistentSession: false); model.photosConnected = true
        model.assets = (0..<3_000).map { n in .init(id: "\(n)", sourceID: LibrarySource.photos.id,
            reference: .photoLibrary(localIdentifier: "\(n)"), displayName: "\(n).jpg", mediaKind: .image) }
        await model.waitForGalleryProjection()
        XCTAssertEqual(model.gallery.visible.count, 3_000)
        let builds = model.galleryProjectionBuilds
        for item in model.assets.prefix(100) { model.toggleSelection(item); _ = model.gallery }
        model.sessionProgress.update(.exact, .init(status: .running, processed: 100, total: 3_000)); _ = model.gallery
        XCTAssertEqual(model.galleryProjectionBuilds, builds)
        model.galleryContext.media = 2
        await model.waitForGalleryProjection()
        XCTAssertTrue(model.gallery.visible.isEmpty)
        XCTAssertEqual(model.galleryProjectionBuilds, builds + 1)
    }
    func testMacGalleryProjectionComputationFor50kItems() {
        let root = URL(fileURLWithPath: "/tmp/keptora-mac-performance", isDirectory: true)
        let start = Date(timeIntervalSince1970: 1_600_000_000)
        let assets = (0..<50_000).map { index in
            let name = "IMG_\(index).jpg"
            return UniversalMediaAsset(
                id: "mac-perf-\(index)",
                sourceID: LibrarySource.photos.id,
                reference: .file(root.appendingPathComponent(name)),
                displayName: name,
                mediaKind: index.isMultiple(of: 10) ? .video : .image,
                creationDate: start.addingTimeInterval(Double(index) * 60)
            )
        }
        var context = MacGalleryContext()
        context.media = 1
        let input = MacGalleryProjectionInput(
            assets: assets,
            groups: [],
            quality: [:],
            issues: [],
            decisions: LibraryReviewDecisions(),
            context: context,
            search: ""
        )
        var visibleCount = 0
        measure(metrics: [XCTClockMetric()]) {
            visibleCount = MacGalleryProjection.build(input)?.visible.count ?? 0
        }
        XCTAssertEqual(visibleCount, 45_000)
    }
    func testUnreadableSessionBlocksMutationsAndQuitAndPreservesOriginalDuringRepair() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("session.json"), broken = Data("unreadable original".utf8)
        try broken.write(to: url)
        let model = MacArchiveModel(repositoryURL: url)
        await model.restoreConnections(loadSources: false)
        XCTAssertEqual(model.persistenceHealth, .unreadable); XCTAssertFalse(model.canEditLibrary)
        model.setSelection(["unexpected"]); XCTAssertTrue(model.selection.isEmpty)
        let saved = await model.flushState(); XCTAssertFalse(saved)
        XCTAssertEqual(try Data(contentsOf: url), broken)
        await model.repairPersistence(); XCTAssertEqual(model.persistenceHealth, .healthy)
        let originals = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("unreadable-") }
        XCTAssertEqual(originals.count, 1); XCTAssertEqual(try Data(contentsOf: XCTUnwrap(originals.first)), broken)
    }
    func testWriteFailureKeepsSelectionBlocksCleanupAndCanBeRetried() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let blocker = root.appendingPathComponent("blocker"); try Data([1]).write(to: blocker)
        let model = MacArchiveModel(repositoryURL: blocker.appendingPathComponent("session.json"))
        await model.restoreConnections(loadSources: false); model.selection = ["kept"]
        let saved = await model.flushState(); XCTAssertFalse(saved)
        XCTAssertEqual(model.persistenceHealth, .writeFailed); XCTAssertFalse(model.canRemoveSelection)
        model.setSelection([]); XCTAssertEqual(model.selection, ["kept"])
        try FileManager.default.removeItem(at: blocker)
        await model.repairPersistence(); XCTAssertEqual(model.persistenceHealth, .healthy); XCTAssertEqual(model.selection, ["kept"])
    }
    func testFrequentContextWritesDoNotRewriteFullAnalysisCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("session.json"), model = MacArchiveModel(repositoryURL: url)
        await model.restoreConnections(loadSources: false)
        model.assets = (0..<3_000).map { n in .init(id: "\(n)", sourceID: LibrarySource.photos.id,
            reference: .photoLibrary(localIdentifier: "\(n)"), displayName: "\(n).jpg", mediaKind: .image) }
        let issue = AnalysisIssue(assetID: "2", sourceID: LibrarySource.photos.id, stage: .exact, reason: .downloadRequired)
        model.analysisIssues = [issue]
        let saved = await model.flushState(); XCTAssertTrue(saved)
        let cacheURL = url.appendingPathExtension("analysis-cache"), cache = try Data(contentsOf: cacheURL)
        model.galleryContext.search = "holiday"; model.selection = ["1"]
        let contextSaved = await model.flushState(includeAnalysis: false); XCTAssertTrue(contextSaved)
        XCTAssertEqual(try Data(contentsOf: cacheURL), cache)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let value = try XCTUnwrap(json["value"] as? [String: Any]); XCTAssertNil(value["analysis"])
        XCTAssertGreaterThan(cache.count, try Data(contentsOf: url).count * 10)
        let reopened = MacArchiveModel(repositoryURL: url)
        await reopened.restoreConnections(loadSources: false)
        XCTAssertEqual(reopened.analysisIssues, [issue]); XCTAssertEqual(reopened.skippedCloudItems, 1)
    }
    func testMacArchiveHonorsTerminationAndPaywallHost() throws {
        let owner = LibraryOperationCoordinator(), archive = MacArchiveModel(persistentSession: false, operations: owner)
        owner.beginTermination(); XCTAssertFalse(archive.canEditLibrary); owner.resumeAfterCancelledTermination()
        let store = StoreEntitlementController(); store.presentPaywall(.settings, host: .settings)
        XCTAssertFalse(store.paywallBinding(for: .main).wrappedValue); XCTAssertTrue(store.paywallBinding(for: .settings).wrappedValue)
        store.paywallBinding(for: .main).wrappedValue = false; XCTAssertTrue(store.isShowingPaywall)
        store.paywallBinding(for: .settings).wrappedValue = false; XCTAssertFalse(store.isShowingPaywall)
    }
    func testPendingRefreshResumesOnceWhenStorageWriterReleases() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = LibraryOperationCoordinator(), access = MacSourceAccessCoordinator()
        // App-owned test storage needs no user-selected security-scoped grant.
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        access.scopes[adapter.source.id] = root; access.adapters[adapter.source.id] = adapter
        let archive = MacArchiveModel(sourceAccess: access, persistentSession: false, operations: owner)
        archive.connectedFolders = [adapter.source]; archive.sourceReady = true
        let resources: Set<String> = [LibraryFileIdentity.volumeKey(for: root)]
        let writer = try XCTUnwrap(owner.acquire(resources, mode: .write))
        archive.refresh()
        XCTAssertFalse(archive.loading, "The writer blocks enumeration while retaining a pending refresh")
        owner.release(writer)
        XCTAssertTrue(archive.loading, "Releasing the writer starts the pending refresh without recursive acquisition")
        for _ in 0..<200 where archive.loading { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(archive.loading)
        XCTAssertEqual(archive.coverage.first?.authorization, .authorized)
        XCTAssertTrue(owner.canAcquire(resources, mode: .write), "The completed refresh releases its reader lease")
        XCTAssertNil(archive.error)
    }
    func testUnifiedRecommendationAllowanceDoesNotLimitManualSelection() {
        let model = MacArchiveModel(persistentSession: false), namespace = UUID().uuidString
        let a = UniversalMediaAsset(id: namespace + "a", sourceID: "test", reference: .photoLibrary(localIdentifier: namespace + "a"), displayName: "a.jpg", mediaKind: .image)
        let b = UniversalMediaAsset(id: namespace + "b", sourceID: "test", reference: .photoLibrary(localIdentifier: namespace + "b"), displayName: "b.jpg", mediaKind: .image)
        model.assets = [a, b]; model.exact = [.init(digest: namespace, assets: [a, b], keeperID: a.id)]
        model.authorizeSuggestions = { _ in false }
        model.selectExactSuggestions(); XCTAssertTrue(model.selection.isEmpty)
        model.toggleSelection(b); XCTAssertEqual(model.selection, [b.id])
    }
    func testUnifiedSelectionUsesNativeUndoManager() {
        let model = MacArchiveModel(persistentSession: false), manager = UndoManager()
        manager.groupsByEvent = false; model.undoManager = manager
        let item = UniversalMediaAsset(id: UUID().uuidString, sourceID: "test", reference: .photoLibrary(localIdentifier: "a"), displayName: "a.jpg", mediaKind: .image)
        model.assets = [item]
        manager.beginUndoGrouping(); model.toggleSelection(item); manager.endUndoGrouping()
        model.busy = true; model.undoSelection()
        XCTAssertTrue(manager.canUndo); XCTAssertEqual(model.selection, [item.id])
        model.busy = false
        XCTAssertTrue(manager.canUndo); manager.undo()
        XCTAssertTrue(model.selection.isEmpty); XCTAssertFalse(model.canUndoSelection)
        XCTAssertTrue(manager.canRedo); manager.redo(); XCTAssertEqual(model.selection, [item.id])
    }
    func testUnifiedDiagnosticsRedactPathsNamesAndRawErrors() throws {
        let model = MacArchiveModel(persistentSession: false), secret = "private-photo-" + UUID().uuidString
        model.assets = [.init(id: secret, sourceID: secret, reference: .file(URL(fileURLWithPath: "/private/" + secret)), displayName: secret, mediaKind: .image)]
        model.error = "Cannot open /private/" + secret
        let json = String(decoding: try model.diagnosticData(), as: UTF8.self)
        XCTAssertFalse(json.contains(secret)); XCTAssertFalse(json.contains("/private/")); XCTAssertTrue(json.contains("hasError"))
    }
    func testUnifiedRemovalAndRestoreCannotStartDuringAnalysis() async {
        let model = MacArchiveModel(persistentSession: false); model.analyzing = true
        let result = await model.removeSelection(expectedIDs: [])
        XCTAssertFalse(result); XCTAssertFalse(model.busy)
        let entry = MacRecoveryEntry(id: UUID(), date: Date(), count: 1, bytes: 1,
            folderRecord: .init(sourceRoot: URL(fileURLWithPath: "/unavailable"), operations: []), bookmark: nil, isPhotos: false)
        await model.restore(entry)
        XCTAssertFalse(model.busy); XCTAssertNil(model.error)
    }
    func testFinalReviewRejectsChangedSelectionAndRestoredStaleRevision() async {
        let model = MacArchiveModel(persistentSession: false), id = UUID().uuidString
        let original = UniversalMediaAsset(id: id, sourceID: "test", reference: .photoLibrary(localIdentifier: id), displayName: "a.jpg", mediaKind: .image, byteCount: 100)
        model.assets = [original]; model.selection = []
        let changedSelection = await model.removeSelection(expectedIDs: [id], reviewedAssets: [original])
        XCTAssertFalse(changedSelection)
        XCTAssertEqual(model.error, L10n.tr("Your selection changed. Review it again before removing items."))
        var review = FrozenSelectionReview([original])
        review.remove(id); review.undoRemoval()
        model.error = nil; model.selection = [id]; model.assets = [original.with(byteCount: .some(999))]
        let staleRevision = await model.removeSelection(expectedIDs: [id], reviewedAssets: review.items)
        XCTAssertFalse(staleRevision)
        XCTAssertEqual(model.error, L10n.tr("Your selection changed. Review it again before removing items."))
        XCTAssertEqual(model.selection, [id])
        XCTAssertFalse(model.busy)
    }

    func testRepeatedArchiveDecisionsPreserveMeaningfulUndo() {
        let model = MacArchiveModel(persistentSession: false), namespace = UUID().uuidString
        let a = UniversalMediaAsset(id: namespace + "a", sourceID: "test", reference: .photoLibrary(localIdentifier: namespace + "a"), displayName: "a.jpg", mediaKind: .image)
        let b = UniversalMediaAsset(id: namespace + "b", sourceID: "test", reference: .photoLibrary(localIdentifier: namespace + "b"), displayName: "b.jpg", mediaKind: .image)
        model.assets = [a, b]; model.decisions = LibraryReviewDecisions()
        model.exact = [UniversalExactGroup(digest: namespace, assets: [a, b], keeperID: a.id)]
        let group = model.reviewGroups[0], original = model.decisions
        model.selection = [a.id, b.id]
        model.keep(b, in: group); model.keep(b, in: group); model.undoSelection()
        XCTAssertEqual(model.selection, [a.id, b.id]); XCTAssertEqual(model.decisions, original)
        model.protect(group); model.protect(group); model.undoSelection()
        XCTAssertEqual(model.selection, [a.id, b.id]); XCTAssertEqual(model.decisions, original)
    }

    func testArchiveCopySuggestionsRespectVisibleScopeAndKeepOutsideSelection() {
        let model = MacArchiveModel(persistentSession: false), namespace = UUID().uuidString
        let items = (0..<3).map { n in UniversalMediaAsset(id: namespace + "\(n)", sourceID: "test", reference: .photoLibrary(localIdentifier: namespace + "\(n)"), displayName: "\(n).jpg", mediaKind: .image) }
        model.assets = items; model.decisions = LibraryReviewDecisions()
        model.exact = [UniversalExactGroup(digest: namespace, assets: items, keeperID: items[0].id)]
        model.selection = [items[2].id]
        model.selectExactSuggestions(visibleIDs: [items[1].id])
        XCTAssertEqual(model.selection, [items[1].id, items[2].id])
        model.selectExactSuggestions(visibleIDs: [items[1].id]); model.undoSelection()
        XCTAssertEqual(model.selection, [items[2].id])
        model.selectOthers(in: model.reviewGroups[0], visibleIDs: [items[1].id])
        XCTAssertEqual(model.selection, [items[1].id, items[2].id])
    }

    func testArchiveSelectionUndoRestoresProtectionAndKeeperTogether() {
        let model = MacArchiveModel(persistentSession: false), namespace = UUID().uuidString
        let a = UniversalMediaAsset(id: namespace + "a", sourceID: "test", reference: .photoLibrary(localIdentifier: namespace + "a"), displayName: "a.jpg", mediaKind: .image)
        let b = UniversalMediaAsset(id: namespace + "b", sourceID: "test", reference: .photoLibrary(localIdentifier: namespace + "b"), displayName: "b.jpg", mediaKind: .image)
        model.assets = [a, b]; model.exact = [UniversalExactGroup(digest: namespace, assets: [a, b], keeperID: a.id)]
        let group = model.reviewGroups[0]
        model.selection = [a.id, b.id]; model.keep(b, in: [group])
        let keptDecision = model.decisions
        model.protect(group); model.undoSelection()
        XCTAssertEqual(model.selection, [a.id]); XCTAssertEqual(model.decisions, keptDecision)
        XCTAssertTrue(model.canUndoSelection)
        model.undoSelection(); XCTAssertEqual(model.selection, [a.id, b.id])
    }

    func testArchiveSelectionUndoSurvivesEmptySelectionButExcludesRemovedItems() {
        let model = MacArchiveModel(persistentSession: false), namespace = UUID().uuidString
        let a = UniversalMediaAsset(id: namespace + "a", sourceID: "test", reference: .photoLibrary(localIdentifier: namespace + "a"), displayName: "a.jpg", mediaKind: .image)
        let b = UniversalMediaAsset(id: namespace + "b", sourceID: "test", reference: .photoLibrary(localIdentifier: namespace + "b"), displayName: "b.jpg", mediaKind: .image)
        model.assets = [a, b]; model.selection = [a.id, b.id]
        model.setSelection([]); model.setSelection([])
        XCTAssertTrue(model.canUndoSelection)
        model.assets = [b]; model.undoSelection()
        XCTAssertEqual(model.selection, [b.id])
    }

    func testMacSwipeAndExcludeLatencyAndSafetyInvariant() async throws {
        // The corpus lives on a specific external volume and is absent on CI and other
        // machines. Reading it from the sandboxed test host can also stall in the
        // kernel waiting for sandbox approval, so the measurement is opt-in only.
        guard ProcessInfo.processInfo.environment["KEPTORA_RUN_5000_BENCHMARK"] == "1" else {
            throw XCTSkip("Set KEPTORA_RUN_5000_BENCHMARK=1 to measure swipe latency against the DATA-disk corpus.")
        }
        let corpusURL = URL(fileURLWithPath: "/Volumes/DATA/Cullora_Phase_5O_Calisan_Xcode_Projesi/keptora_5000_photos_corpus")
        guard FileManager.default.fileExists(atPath: corpusURL.path) else {
            throw XCTSkip("Corpus not present at \(corpusURL.path)")
        }
        let adapter = FolderSourceAdapter(rootURL: corpusURL, cleanupAvailable: true)
        let sampleAssets = try await adapter.enumerateAssets().prefix(10)
        guard sampleAssets.count >= 5 else {
            throw XCTSkip("Corpus yielded only \(sampleAssets.count) assets; need at least 5.")
        }

        let model = MacArchiveModel(persistentSession: false)
        model.assets = Array(sampleAssets)

        let targetAsset = sampleAssets[0]
        guard case .file(let fileURL) = targetAsset.reference else {
            XCTFail("Asset should have file reference")
            return
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        // Measure selection (equivalent to delete swipe/keystroke)
        let selectStart = CFAbsoluteTimeGetCurrent()
        model.selection.insert(targetAsset.id)
        let selectDurationMs = (CFAbsoluteTimeGetCurrent() - selectStart) * 1000.0

        XCTAssertTrue(model.selection.contains(targetAsset.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "CRITICAL: Selection must never delete file without confirmation!")

        // Measure exclude (undo / remove from staging via minus.circle)
        let excludeStart = CFAbsoluteTimeGetCurrent()
        model.selection.remove(targetAsset.id)
        let excludeDurationMs = (CFAbsoluteTimeGetCurrent() - excludeStart) * 1000.0

        XCTAssertFalse(model.selection.contains(targetAsset.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        print("""
        ================================================================================
        [MEASURED MACOS SELECTION & EXCLUDE LATENCY]
        - Mac Mark for Removal Latency: \(String(format: "%.4f", selectDurationMs)) ms
        - Mac Exclude Latency: \(String(format: "%.4f", excludeDurationMs)) ms
        - Physical Deletion Occurred: NO (File preserved on DATA disk)
        ================================================================================
        """)

        XCTAssertLessThan(selectDurationMs, 16.6)
        XCTAssertLessThan(excludeDurationMs, 16.6)
    }
    func testKeeperGuardRejectsRewrittenOrMissingKeeper() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let keptURL = root.appendingPathComponent("a.jpg")
        try Data("same bytes".utf8).write(to: keptURL)
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        let scanned = try await adapter.enumerateAssets()
        let kept = try XCTUnwrap(scanned.first { $0.displayName == "a.jpg" })
        XCTAssertNotNil(kept.fileRevision)

        XCTAssertTrue(MacArchiveModel.keptItemIsUnchanged(kept, liveIDs: [kept.id]))
        XCTAssertFalse(MacArchiveModel.keptItemIsUnchanged(kept, liveIDs: []), "A keeper that is no longer in the library must block cleanup")

        try Data("rewritten with different bytes after review".utf8).write(to: keptURL)
        XCTAssertFalse(MacArchiveModel.keptItemIsUnchanged(kept, liveIDs: [kept.id]), "A keeper rewritten after review must block cleanup")

        try FileManager.default.removeItem(at: keptURL)
        XCTAssertFalse(MacArchiveModel.keptItemIsUnchanged(kept, liveIDs: [kept.id]), "A missing keeper must block cleanup")
    }

    func testCommandAInFindingViewSelectsOnlySuggestions() {
        let model = MacArchiveModel(persistentSession: false)
        func item(_ id: String) -> UniversalMediaAsset {
            UniversalMediaAsset(id: id, sourceID: "test", reference: .photoLibrary(localIdentifier: id), displayName: id, mediaKind: .image, byteCount: 1)
        }
        let a = item("a"), b = item("b")
        model.assets = [a, b]
        model.exact = [UniversalExactGroup(digest: "d", assets: [a, b], keeperID: a.id)]

        XCTAssertFalse(model.selectSuggestionsInFindingView(.all, visibleIDs: [a.id, b.id]))
        XCTAssertTrue(model.selection.isEmpty)

        XCTAssertTrue(model.selectSuggestionsInFindingView(.copies, visibleIDs: [a.id, b.id]))
        XCTAssertEqual(model.selection, [b.id], "The item to keep must never be selected by Command-A")
    }

    func testSidebarRouteFollowsGalleryContext() {
        var context = MacGalleryContext()
        XCTAssertEqual(SidebarRoute.route(for: context), .archive)
        context.finding = .copies
        XCTAssertEqual(SidebarRoute.route(for: context), .exact)
        context.finding = .bursts
        XCTAssertEqual(SidebarRoute.route(for: context), .bursts)
        context.finding = .all
        context.media = 2
        context.largestFirst = true
        XCTAssertEqual(SidebarRoute.route(for: context), .videos)
        context.media = 1
        XCTAssertEqual(SidebarRoute.route(for: context), .archive, "Largest-first only means Large Videos when the media filter is videos")
    }

    func testModelReadsLegacyPreferencesFromInjectedDefaults() throws {
        let suiteName = "KeptoraTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(["excluded-source"], forKey: AppStorageKeys.macExcludedScanSources)

        let isolated = MacArchiveModel(persistentSession: false, defaults: defaults)
        XCTAssertEqual(isolated.scanSourceSelection, LibrarySourceSelection(excludedIDs: ["excluded-source"]))
    }
}
