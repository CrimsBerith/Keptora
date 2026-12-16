import XCTest
@testable import KeptoraCore

final class KeptoraCoreTests: XCTestCase {
    private func recoveryFixture(count: Int = 2) async throws -> (URL, FolderQuarantineRecord) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for n in 0..<count { try Data("reviewed photo \(n)".utf8).write(to: root.appendingPathComponent("\(n).jpg")) }
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        var selections: [(asset: UniversalMediaAsset, expectedDigest: String)] = []
        for item in try await adapter.enumerateAssets() {
            let hash = try await adapter.exactFingerprint(for: item, allowNetwork: false, progress: { _ in })
            selections.append((item, hash.digest))
        }
        return (root, try await FolderQuarantineExecutor().quarantine(root: root, selections: selections))
    }
    func testRecoveryCatalogueKeepsHealthyRecordsBesideCorruptAndUnsafeManifests() async throws {
        let (root, record) = try await recoveryFixture(count: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent(".Keptora Quarantine")
        let corrupt = directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: corrupt, withIntermediateDirectories: true)
        try Data("unreadable".utf8).write(to: corrupt.appendingPathComponent("recovery.json"))
        let id = UUID(), unsafe = directory.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: unsafe, withIntermediateDirectories: true)
        let invalid = FolderQuarantineRecord(id: id, sourceRoot: root, operations: [
            .init(originalURL: URL(fileURLWithPath: "/outside/photo.jpg"), quarantineURL: unsafe.appendingPathComponent("photo.jpg"), expectedDigest: "x")])
        try JSONEncoder().encode(invalid).write(to: unsafe.appendingPathComponent("recovery.json"))
        let result = try await FolderQuarantineExecutor().recoveryCatalogue(root: root)
        XCTAssertEqual(result.records.map(\.id), [record.id]); XCTAssertEqual(result.issues.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.operations[0].quarantineURL.path))
    }
    func testCompletedRestoreReceiptSurvivesSubsequentEditAndRename() async throws {
        let (root, record) = try await recoveryFixture(count: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await FolderQuarantineExecutor().restore(record)
        let original = record.operations[0].originalURL
        try Data("user edited this later".utf8).write(to: original)
        try FileManager.default.moveItem(at: original, to: root.appendingPathComponent("renamed.jpg"))
        let catalogue = try await FolderQuarantineExecutor().recoveryCatalogue(root: root)
        let receipt = try XCTUnwrap(catalogue.records.first)
        XCTAssertNotNil(receipt.restoredAt); XCTAssertEqual(receipt.unresolvedCount, 0); XCTAssertTrue(catalogue.issues.isEmpty)
    }
    func testRestoreRejectsLateContentChangeAndPersistsCompensatedLedger() async throws {
        let (root, record) = try await recoveryFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = FolderQuarantineExecutor(beforeRestoreMove: { operation, index in
            if index == 1 { try Data("changed after initial preflight".utf8).write(to: operation.quarantineURL) }
        })
        do { _ = try await executor.restore(record); XCTFail("Late changes must stop restore") } catch { }
        let ledgerURL = root.appendingPathComponent(".Keptora Quarantine/\(record.id.uuidString)/recovery.json")
        let ledger = try JSONDecoder().decode(FolderQuarantineRecord.self, from: Data(contentsOf: ledgerURL))
        XCTAssertNil(ledger.restoredAt); XCTAssertEqual(ledger.operations[0].state, .moved)
        XCTAssertEqual(ledger.operations[1].state, .interrupted)
        XCTAssertTrue(ledger.operations.allSatisfy { FileManager.default.fileExists(atPath: $0.quarantineURL.path) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.operations[0].originalURL.path))
    }
    func testRestoreVerifiesAfterMoveBeforeWritingCompletedReceipt() async throws {
        let (root, record) = try await recoveryFixture(count: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = FolderQuarantineExecutor(afterRestoreMove: { operation, _ in
            try Data("changed during move".utf8).write(to: operation.originalURL)
        })
        do { _ = try await executor.restore(record); XCTFail("Changed target must not become a completed receipt") } catch { }
        let catalogue = try await executor.recoveryCatalogue(root: root)
        let remaining = try XCTUnwrap(catalogue.records.first)
        XCTAssertNil(remaining.restoredAt); XCTAssertEqual(remaining.unresolvedCount, 1)
        XCTAssertEqual(try Data(contentsOf: remaining.operations[0].quarantineURL), Data("changed during move".utf8))
    }
    func testRestoreCancellationCompensatesAndKeepsDurableRecoveryState() async throws {
        let (root, record) = try await recoveryFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = FolderQuarantineExecutor(beforeRestoreMove: { _, index in
            if index == 1 { withUnsafeCurrentTask { $0?.cancel() }; throw CancellationError() }
        })
        let work = Task { try await executor.restore(record) }
        do { _ = try await work.value; XCTFail("Cancellation must interrupt the restore") } catch is CancellationError { }
        let catalogue = try await FolderQuarantineExecutor().recoveryCatalogue(root: root)
        let remaining = try XCTUnwrap(catalogue.records.first)
        XCTAssertNil(remaining.restoredAt); XCTAssertEqual(remaining.movedCount, 2); XCTAssertEqual(remaining.unresolvedCount, 0)
    }
    func testHardLinkEntriesCanBothBeQuarantinedAndRestored() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a.jpg"), b = root.appendingPathComponent("b.jpg")
        try Data("one physical image, two entries".utf8).write(to: a); try FileManager.default.linkItem(at: a, to: b)
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true), executor = FolderQuarantineExecutor()
        let items = try await adapter.enumerateAssets(); XCTAssertEqual(Set(items.map(\.id)).count, 2)
        let prepared = try await LibraryCleanupPreflight().prepare(items, adapter: adapter)
        let record = try await executor.quarantine(root: root, selections: prepared)
        XCTAssertEqual(record.movedCount, 2)
        _ = try await executor.restore(record)
        XCTAssertEqual(LibraryFileIdentity.key(for: a), LibraryFileIdentity.key(for: b))
        XCTAssertEqual(try Data(contentsOf: a), Data("one physical image, two entries".utf8))
    }
    func testRestoreSkipsAnItemAlreadyBackAndEditedAtItsOriginalPath() async throws {
        let (root, record) = try await recoveryFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        // An earlier restore put the first item back before stopping; the person then edited it.
        let first = record.operations[0]
        try FileManager.default.moveItem(at: first.quarantineURL, to: first.originalURL)
        try Data("edited after an earlier restore".utf8).write(to: first.originalURL)
        let restored = try await FolderQuarantineExecutor().restore(record)
        XCTAssertNotNil(restored.restoredAt)
        XCTAssertEqual(try Data(contentsOf: first.originalURL), Data("edited after an earlier restore".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.operations[1].originalURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.operations[1].quarantineURL.path))
    }
    func testRecoveryCatalogueKeepsNeverMovedPlansPlanned() async throws {
        let (root, record) = try await recoveryFixture(count: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        // A plan whose move never happened: the original is where it was, nothing is in recovery.
        let untouched = root.appendingPathComponent("untouched.jpg")
        try Data("never moved".utf8).write(to: untouched)
        let folder = root.appendingPathComponent(".Keptora Quarantine/\(record.id.uuidString)")
        var withPlan = record
        withPlan.operations.append(.init(originalURL: untouched, quarantineURL: folder.appendingPathComponent("untouched.jpg"),
                                         expectedDigest: "never-verified"))
        try JSONEncoder().encode(withPlan).write(to: folder.appendingPathComponent("recovery.json"), options: .atomic)

        let catalogue = try await FolderQuarantineExecutor().recoveryCatalogue(root: root)
        let listed = try XCTUnwrap(catalogue.records.first)
        XCTAssertEqual(listed.operations.map(\.state), [.moved, .planned])
        XCTAssertNil(listed.restoredAt)

        let restored = try await FolderQuarantineExecutor().restore(listed)
        XCTAssertEqual(restored.operations.map(\.state), [.restored, .planned])
        XCTAssertNotNil(restored.restoredAt); XCTAssertEqual(restored.unresolvedCount, 0)
        XCTAssertEqual(try Data(contentsOf: untouched), Data("never moved".utf8))
    }
    func testExactGroupNeverSelectsKeeperOrProtectedAssets() {
        let keeper = asset(id: "keeper")
        let favorite = asset(id: "favorite", favorite: true)
        let copy = asset(id: "copy")
        let group = UniversalExactGroup(digest: "abc", assets: [keeper, favorite, copy], keeperID: keeper.id)
        XCTAssertEqual(group.safeCopies.map(\.id), [copy.id])
    }

    func testPhotosCapabilitiesUseRecentlyDeletedWithoutInAppRestore() {
        XCTAssertEqual(PlatformCapabilities.photos.cleanupMode, .photosRecentlyDeleted)
        XCTAssertFalse(PlatformCapabilities.photos.canRestoreInApp)
        XCTAssertTrue(PlatformCapabilities.photos.similarityReview)
    }

    func testSimilarVideoSelectionKeepsBestAndExcludesProtectedAssets() throws {
        let protected = UniversalMediaAsset(
            id: "favorite-video",
            sourceID: "test",
            reference: .photoLibrary(localIdentifier: "favorite-video"),
            displayName: "favorite.mov",
            mediaKind: .video,
            byteCount: 300,
            pixelWidth: 1920,
            pixelHeight: 1080,
            duration: 12,
            isFavorite: true
        )
        let reviewCandidate = UniversalMediaAsset(
            id: "candidate-video",
            sourceID: "test",
            reference: .photoLibrary(localIdentifier: "candidate-video"),
            displayName: "candidate.mov",
            mediaKind: .video,
            byteCount: 200,
            pixelWidth: 1280,
            pixelHeight: 720,
            duration: 12
        )
        let group = UniversalSimilarityGroup(
            id: "similar-video:test",
            assets: [reviewCandidate, protected],
            maximumDistance: 0.2,
            mediaKind: .video
        )

        XCTAssertEqual(group.keeperID, protected.id)
        XCTAssertEqual(group.safeCandidates.map(\.id), [reviewCandidate.id])
        XCTAssertEqual(group.selectableBytes, 200)
    }

    func testVisualQualityEngineEvaluatesSharpnessAndBadges() throws {
        let width = 64
        let height = 64
        var pixels = [UInt8](repeating: 128, count: width * height)
        // Draw high contrast edges
        for y in 0..<height {
            for x in 0..<width {
                if (x + y) % 4 == 0 {
                    pixels[y * width + x] = 255
                }
            }
        }
        
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let image = ctx.makeImage() else {
            XCTFail("Failed to create test CGImage")
            return
        }
        
        let testAsset = UniversalMediaAsset(
            id: "quality-asset-1",
            sourceID: "test",
            reference: .file(URL(fileURLWithPath: "/tmp/sharp.dng")),
            displayName: "sharp.dng",
            mediaKind: .image,
            byteCount: 20_000_000,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        
        let report = VisualQualityEngine.evaluateQuality(for: image, asset: testAsset)
        XCTAssertGreaterThan(report.sharpnessScore, 10.0)
        XCTAssertFalse(report.badges.contains(.eyesOpen))
        XCTAssertFalse(report.badges.contains(.proRawOriginal))
        XCTAssertEqual(report.formatBonus, 0)
        XCTAssertEqual(report.faceScore, 0)
        XCTAssertNotNil(report.assessment)
    }

    func testFolderQuarantineRehashesMovesAndRestoresWithoutOverwrite() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeptoraCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("copy.jpg")
        try Data("verified duplicate".utf8).write(to: file)
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        let enumerated = try await adapter.enumerateAssets()
        let asset = try XCTUnwrap(enumerated.first)
        let fingerprint = try await adapter.exactFingerprint(for: asset, allowNetwork: false) { _ in }
        let executor = FolderQuarantineExecutor()
        let record = try await executor.quarantine(root: root, selections: [(asset, fingerprint.digest)])

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(record.operations.first).quarantineURL.path))

        let restored = try await executor.restore(record)
        XCTAssertNotNil(restored.restoredAt)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testFolderRestoreFailsClosedWhenOriginalPathIsOccupied() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeptoraCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("copy.jpg")
        try Data("verified duplicate".utf8).write(to: file)
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        let enumerated = try await adapter.enumerateAssets()
        let asset = try XCTUnwrap(enumerated.first)
        let fingerprint = try await adapter.exactFingerprint(for: asset, allowNetwork: false) { _ in }
        let executor = FolderQuarantineExecutor()
        let record = try await executor.quarantine(root: root, selections: [(asset, fingerprint.digest)])
        try Data("new occupant".utf8).write(to: file)

        do {
            _ = try await executor.restore(record)
            XCTFail("Restore must never overwrite an occupied original path.")
        } catch UniversalScanError.cleanupNotPermitted {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(record.operations.first).quarantineURL.path))
        }
    }

    func testRecoveryManifestSurvivesLostInAppHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("unique.jpg")
        try Data("a unique manually selected photo".utf8).write(to: file)
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        let items = try await adapter.enumerateAssets()
        let item = try XCTUnwrap(items.first)
        let fingerprint = try await adapter.exactFingerprint(for: item, allowNetwork: false) { _ in }
        let executor = FolderQuarantineExecutor()
        let record = try await executor.quarantine(root: root, selections: [(item, fingerprint.digest)])
        let reloaded = try await FolderQuarantineExecutor().recoveryRecords(root: root)
        XCTAssertEqual(reloaded.first?.id, record.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.operations[0].quarantineURL.deletingLastPathComponent().appendingPathComponent("recovery.json").path))
    }

    func testRecoveryAfterFolderRenameUsesVerifiedNewRootAndPreservesLedger() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("Before"), renamed = base.appendingPathComponent("After")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("verified photo".utf8).write(to: root.appendingPathComponent("one.jpg"))
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        let items = try await adapter.enumerateAssets()
        let asset = try XCTUnwrap(items.first)
        let hash = try await adapter.exactFingerprint(for: asset, allowNetwork: false, progress: { _ in })
        let executor = FolderQuarantineExecutor()
        let record = try await executor.quarantine(root: root, selections: [(asset, hash.digest)])
        try FileManager.default.moveItem(at: root, to: renamed)
        let records = try await executor.recoveryRecords(root: renamed)
        XCTAssertEqual(records.first?.id, record.id); XCTAssertEqual(records.first?.movedCount, 1)
        let restored = try await executor.restore(try XCTUnwrap(records.first))
        XCTAssertNotNil(restored.restoredAt); XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.appendingPathComponent("one.jpg").path))
    }
    func testUnifiedFolderEnumerationAppliesSnapshotAndAlwaysSkipsInternalFolders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["photo.jpg", "keep.png", "node_modules/ignored.jpg", "CACHE/ignored.jpg", "nested/photo.jpg", ".Keptora Quarantine/ignored.jpg"] {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("test media".utf8).write(to: url)
        }
        let config = LibraryConfiguration(excludedFolders: ["cache"], excludedExtensions: ["png"])
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: false, configuration: config)
        let items = try await adapter.enumerateAssets()
        XCTAssertEqual(items.count, 2); XCTAssertTrue(items.allSatisfy { $0.displayName == "photo.jpg" })
    }

    func testMainFileCleanupRequiresExplicitConsentForIncompleteFamily() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("photo".utf8).write(to: root.appendingPathComponent("capture.jpg"))
        try Data("editing instructions".utf8).write(to: root.appendingPathComponent("capture.xmp"))
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        let items = try await adapter.enumerateAssets()
        let asset = try XCTUnwrap(items.first)
        let hash = try await adapter.exactFingerprint(for: asset, allowNetwork: false, progress: { _ in })
        let executor = FolderQuarantineExecutor()
        do { _ = try await executor.quarantine(root: root, selections: [(asset, hash.digest)]); XCTFail("Family needs a review") } catch UniversalScanError.cleanupNotPermitted { }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("capture.jpg").path))
        let record = try await executor.quarantine(root: root, selections: [(asset, hash.digest)], allowPartialFamilies: true)
        XCTAssertEqual(record.movedCount, 1); XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("capture.xmp").path))
    }

    func testRestoreResumesAfterInterruptionWithoutOverwritingVerifiedOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["one.jpg", "two.jpg"] { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        var selections: [(asset: UniversalMediaAsset, expectedDigest: String)] = []
        for item in try await adapter.enumerateAssets() {
            let fingerprint = try await adapter.exactFingerprint(for: item, allowNetwork: false) { _ in }
            selections.append((item, fingerprint.digest))
        }
        let executor = FolderQuarantineExecutor()
        let record = try await executor.quarantine(root: root, selections: selections)
        let first = record.operations[0]
        try FileManager.default.moveItem(at: first.quarantineURL, to: first.originalURL)
        let restored = try await executor.restore(record)
        XCTAssertNotNil(restored.restoredAt)
        for operation in restored.operations {
            XCTAssertTrue(FileManager.default.fileExists(atPath: operation.originalURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: operation.quarantineURL.path))
        }
    }

    func testManualFileChangeFailsBeforeAnyMove() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("selected.jpg")
        try Data("original".utf8).write(to: file)
        let adapter = FolderSourceAdapter(rootURL: root, cleanupAvailable: true)
        let items = try await adapter.enumerateAssets(); let item = try XCTUnwrap(items.first)
        let fingerprint = try await adapter.exactFingerprint(for: item, allowNetwork: false) { _ in }
        try Data("changed after review".utf8).write(to: file)
        do {
            _ = try await FolderQuarantineExecutor().quarantine(root: root, selections: [(item, fingerprint.digest)])
            XCTFail("Changed content must stay at its original path")
        } catch UniversalScanError.cleanupNotPermitted { }
        XCTAssertEqual(try Data(contentsOf: file), Data("changed after review".utf8))
    }

    func testResumedScanReusesOnlySameRevisionCheckpointEntries() async throws {
        let first = asset(id: "copy-1").with(modificationDate: .some(Date(timeIntervalSince1970: 100)))
        let second = asset(id: "copy-2")
        let unique = asset(id: "unique")
        let fingerprinted = UniversalMediaAsset(
            id: first.id,
            sourceID: first.sourceID,
            reference: first.reference,
            displayName: first.displayName,
            mediaKind: first.mediaKind,
            byteCount: 100
        )
        let fingerprint = UniversalExactFingerprint(digest: "same", byteCount: 100)
        let checkpoint = UniversalScanCheckpoint(
            sourceID: "test",
            allowNetwork: false,
            entries: [.init(sourceAsset: first, fingerprintedAsset: fingerprinted, fingerprint: fingerprint)]
        )
        let adapter = CountingSourceAdapter(assets: [first, second, unique])
        let result = try await UniversalExactScanner(fingerprintCache: .isolatedForTesting()).scan(
            adapter: adapter,
            allowNetwork: false,
            resuming: checkpoint,
            progress: { _, _, _ in }
        )

        let hashCount = await adapter.hashCount()
        XCTAssertEqual(hashCount, 2)
        XCTAssertEqual(result.groups.count, 1)
        XCTAssertEqual(result.groups.first?.assets.count, 2)
    }

    func testCandidatePruningSkipsSingletons() async throws {
        let dupA = UniversalMediaAsset(id: "dup-a", sourceID: "test", reference: .photoLibrary(localIdentifier: "dup-a"), displayName: "dup-a.jpg", mediaKind: .image, byteCount: 1000)
        let dupB = UniversalMediaAsset(id: "dup-b", sourceID: "test", reference: .photoLibrary(localIdentifier: "dup-b"), displayName: "dup-b.jpg", mediaKind: .image, byteCount: 1000)
        let singleton1 = UniversalMediaAsset(id: "single-1", sourceID: "test", reference: .photoLibrary(localIdentifier: "single-1"), displayName: "s1.jpg", mediaKind: .image, byteCount: 2000)
        let singleton2 = UniversalMediaAsset(id: "single-2", sourceID: "test", reference: .photoLibrary(localIdentifier: "single-2"), displayName: "s2.jpg", mediaKind: .image, byteCount: 3000)

        let adapter = CountingSourceAdapter(assets: [dupA, dupB, singleton1, singleton2])
        let result = try await UniversalExactScanner(fingerprintCache: .isolatedForTesting()).scan(
            adapter: adapter,
            allowNetwork: false,
            progress: { _, _, _ in }
        )

        let hashCount = await adapter.hashCount()
        // Only dupA and dupB share the same byte count, singletons must never be hashed
        XCTAssertEqual(hashCount, 2)
        XCTAssertEqual(result.groups.count, 1)
        XCTAssertEqual(result.groups.first?.assets.count, 2)
        XCTAssertEqual(result.assets.count, 4)
    }

    func testMediaFingerprintDiskCacheStoresAndRetrieves() async {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("test_cache_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        
        let cache = MediaFingerprintDiskCache(customCacheURL: tempURL)
        let now = Date()
        let entry = MediaFingerprintDiskCache.CacheEntry(
            assetID: "asset-123",
            digest: "sha256-abc",
            byteCount: 2048,
            sharpnessScore: 0.85
        )
        
        let revision = asset(id: "asset-123").with(byteCount: .some(2048), modificationDate: .some(now))
        await cache.store(asset: revision, algorithm: MediaAnalysisVersion.exact, entry: entry)
        await cache.persistToDisk()
        
        let fetched = await cache.get(asset: revision, algorithm: MediaAnalysisVersion.exact)
        XCTAssertEqual(fetched?.digest, "sha256-abc")
        XCTAssertEqual(fetched?.sharpnessScore, 0.85)
        
        // Non-existent key should return nil
        let missing = await cache.get(asset: asset(id: "asset-999").with(modificationDate: .some(now)), algorithm: MediaAnalysisVersion.exact)
        XCTAssertNil(missing)
    }

    func testBurstSequenceAnalyzerGroupsRapidPhotosAndPicksSharpest() {
        let baseTime = Date()
        let photo1 = UniversalMediaAsset(
            id: "burst-1",
            sourceID: "test",
            reference: .file(URL(fileURLWithPath: "/tmp/b1.jpg")),
            displayName: "b1.jpg",
            mediaKind: .image,
            byteCount: 3_000_000,
            pixelWidth: 4032,
            pixelHeight: 3024,
            creationDate: baseTime,
            context: MediaContext(captureDate: baseTime, captureTimeIsReliable: true, burstID: "camera-burst")
        )
        let photo2 = UniversalMediaAsset(
            id: "burst-2",
            sourceID: "test",
            reference: .file(URL(fileURLWithPath: "/tmp/b2.jpg")),
            displayName: "b2.jpg",
            mediaKind: .image,
            byteCount: 3_000_000,
            pixelWidth: 4032,
            pixelHeight: 3024,
            creationDate: baseTime.addingTimeInterval(0.8),
            isFavorite: true, // Favorite bonus makes it keeper
            context: MediaContext(captureDate: baseTime.addingTimeInterval(0.8), captureTimeIsReliable: true, burstID: "camera-burst")
        )
        let photo3 = UniversalMediaAsset(
            id: "burst-3",
            sourceID: "test",
            reference: .file(URL(fileURLWithPath: "/tmp/b3.jpg")),
            displayName: "b3.jpg",
            mediaKind: .image,
            byteCount: 3_000_000,
            pixelWidth: 4032,
            pixelHeight: 3024,
            creationDate: baseTime.addingTimeInterval(1.6),
            context: MediaContext(captureDate: baseTime.addingTimeInterval(1.6), captureTimeIsReliable: true, burstID: "camera-burst")
        )
        let distantPhoto = UniversalMediaAsset(
            id: "distant-1",
            sourceID: "test",
            reference: .file(URL(fileURLWithPath: "/tmp/d1.jpg")),
            displayName: "d1.jpg",
            mediaKind: .image,
            byteCount: 3_000_000,
            pixelWidth: 4032,
            pixelHeight: 3024,
            creationDate: baseTime.addingTimeInterval(300.0), // 5 minutes later
            context: MediaContext(captureDate: baseTime.addingTimeInterval(300.0), captureTimeIsReliable: true)
        )
        
        // The camera's burst ID ties the three shots together; capture time alone would not.
        let bursts = BurstSequenceAnalyzer.analyzeBursts(assets: [photo1, photo2, photo3, distantPhoto])
        XCTAssertEqual(bursts.count, 1)
        
        let burst = bursts[0]
        XCTAssertEqual(burst.assets.count, 3)
        XCTAssertEqual(burst.keeperID, photo2.id) // Favorite photo2 must be chosen as keeper
        XCTAssertEqual(burst.removableCopies.map(\.id), [photo1.id, photo3.id])
    }

    func testMetadataDoctorInfersDateFromStandardFilenamePattern() {
        let filename = "IMG_20240815_142310.jpg"
        let date = MetadataDoctorEngine.inferDateFromFilename(filename)
        XCTAssertNotNil(date)
        
        let cal = Calendar.current
        if let date {
            XCTAssertEqual(cal.component(.year, from: date), 2024)
            XCTAssertEqual(cal.component(.month, from: date), 8)
            XCTAssertEqual(cal.component(.day, from: date), 15)
            XCTAssertEqual(cal.component(.hour, from: date), 14)
            XCTAssertEqual(cal.component(.minute, from: date), 23)
            XCTAssertEqual(cal.component(.second, from: date), 10)
        }
    }

    func testPhysicalArchiveExporterOrganizesByYearAndMonth() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sourceDir = tempDir.appendingPathComponent("source")
        let destDir = tempDir.appendingPathComponent("export")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        
        let testFile = sourceDir.appendingPathComponent("sample.jpg")
        try Data("test image bytes".utf8).write(to: testFile)
        
        let testDate = DateComponents(calendar: .current, year: 2026, month: 5, day: 20).date ?? Date()
        let asset = UniversalMediaAsset(
            id: "exp-1",
            sourceID: "test",
            reference: .file(testFile),
            displayName: "sample.jpg",
            mediaKind: .image,
            byteCount: 16,
            creationDate: testDate
        )
        
        let config = PhysicalExportConfiguration(destinationURL: destDir, structure: .yearAndMonth, transferMode: .copy)
        try await PhysicalArchiveExporter.export(assets: [asset], config: config) { _ in }
        
        let expectedSubdir = destDir.appendingPathComponent("2026").appendingPathComponent("05 - May")
        let exportedFile = expectedSubdir.appendingPathComponent("sample.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportedFile.path))
        
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testFolderWatchdogServiceStatusLifecycle() async {
        let service = FolderWatchdogService()
        let initialStatus = await service.status
        if case .stopped = initialStatus {
            XCTAssertTrue(true)
        } else {
            XCTFail("Watchdog should start stopped")
        }
    }

    func testAppStoreConfigurationDefaultsAndFallbacks() {
        XCTAssertEqual(AppStoreConfiguration.fallbackLifetimeProductID, "com.keptora.app.pro.lifetime")
        XCTAssertFalse(AppStoreConfiguration.defaultLifetimeProductID.isEmpty)
        XCTAssertEqual(AppStoreConfiguration.privacyPolicyURL.scheme, "https")
        XCTAssertEqual(AppStoreConfiguration.supportURL.scheme, "https")
        XCTAssertEqual(AppStoreConfiguration.termsOfUseURL.scheme, "https")
        XCTAssertEqual(AppStoreConfiguration.marketingURL.scheme, "https")
        XCTAssertTrue(AppStoreConfiguration.privacyPolicyURL.absoluteString.contains("alfagolab.com"))
        XCTAssertTrue(AppStoreConfiguration.termsOfUseURL.absoluteString.contains("apple.com") || AppStoreConfiguration.termsOfUseURL.absoluteString.contains("alfagolab.com"))
    }

    func testUniversalScanErrorDescriptions() {
        let errUnavailable = UniversalScanError.resourceUnavailable("IMG_0001.HEIC")
        XCTAssertNotNil(errUnavailable.errorDescription)
        XCTAssertTrue(errUnavailable.errorDescription?.contains("IMG_0001.HEIC") == true)

        let errCancelled = UniversalScanError.downloadCancelled("IMG_0002.HEIC")
        XCTAssertNotNil(errCancelled.errorDescription)
        XCTAssertTrue(errCancelled.errorDescription?.contains("IMG_0002.HEIC") == true)
    }

    private func asset(id: String, favorite: Bool = false) -> UniversalMediaAsset {
        UniversalMediaAsset(
            id: id,
            sourceID: "test",
            reference: .photoLibrary(localIdentifier: id),
            displayName: "\(id).jpg",
            mediaKind: .image,
            byteCount: 100,
            isFavorite: favorite
        )
    }

    func testStableDigestFNV1a64MatchesKnownVectors() {
        // FNV-1a 64-bit offset basis in hex is cbf29ce484222325
        XCTAssertEqual(StableDigest.fnv1a64(""), "cbf29ce484222325")
        // Same string produces same digest deterministically
        let digest1 = StableDigest.fnv1a64("folder:/Volumes/Media/Photos")
        let digest2 = StableDigest.fnv1a64("folder:/Volumes/Media/Photos")
        XCTAssertEqual(digest1, digest2)
        XCTAssertFalse(digest1.isEmpty)
        // Different strings produce different digests
        XCTAssertNotEqual(StableDigest.fnv1a64("asset:1"), StableDigest.fnv1a64("asset:2"))
    }

    func testSupportedMediaExtensionsIntegrity() {
        XCTAssertTrue(SupportedMediaExtensions.standardImages.contains("jpg"))
        XCTAssertTrue(SupportedMediaExtensions.standardImages.contains("heic"))
        XCTAssertTrue(SupportedMediaExtensions.rawImages.contains("dng"))
        XCTAssertTrue(SupportedMediaExtensions.rawImages.contains("cr2"))
        XCTAssertTrue(SupportedMediaExtensions.videos.contains("mov"))
        XCTAssertTrue(SupportedMediaExtensions.videos.contains("mp4"))
        XCTAssertTrue(SupportedMediaExtensions.sidecars.contains("xmp"))
        XCTAssertTrue(SupportedMediaExtensions.allImages.contains("jpg"))
        XCTAssertTrue(SupportedMediaExtensions.allImages.contains("dng"))
        XCTAssertTrue(SupportedMediaExtensions.allMedia.contains("mov"))
        XCTAssertTrue(SupportedMediaExtensions.allMediaAndSidecars.contains("xmp"))
    }

    func testUniversalMediaAssetWithCopyHelper() {
        let original = UniversalMediaAsset(
            id: "asset-1",
            sourceID: "src-1",
            reference: .file(URL(fileURLWithPath: "/tmp/img.jpg")),
            displayName: "img.jpg",
            mediaKind: .image,
            byteCount: 1024,
            pixelWidth: 1920,
            pixelHeight: 1080,
            duration: nil,
            isFavorite: false,
            requiresNetwork: true
        )

        let modified = original.with(byteCount: 2048, isFavorite: true, requiresNetwork: false)
        XCTAssertEqual(modified.id, original.id)
        XCTAssertEqual(modified.sourceID, original.sourceID)
        XCTAssertEqual(modified.displayName, original.displayName)
        XCTAssertEqual(modified.byteCount, 2048)
        XCTAssertEqual(modified.requiresNetwork, false)
        XCTAssertEqual(modified.isFavorite, true)
        XCTAssertEqual(modified.pixelWidth, 1920)
    }

    func testBundleAppVersionAndStoreConfig() {
        XCTAssertFalse(Bundle.main.appVersionString.isEmpty)
        XCTAssertEqual(AppStoreConfiguration.freeReviewLimit, 100)
        XCTAssertEqual(LaunchArguments.portfolioUITesting, "-portfolioUITesting")
        XCTAssertEqual(AppStorageKeys.appLanguage, "Keptora.AppLanguage")
    }

    func testFixtureLaunchArgumentsRequireExplicitUITestEnvironment() {
        let fixtureArgument = LaunchArguments.thousandsStressUITesting
        let arguments = [fixtureArgument]
        XCTAssertFalse(LaunchArguments.isUITestFixtureEnabled(fixtureArgument, arguments: arguments, environment: [:]))
        XCTAssertFalse(LaunchArguments.isUITestFixtureEnabled(fixtureArgument, arguments: [], environment: ["KEPTORA_UI_TESTING": "1"]))
        XCTAssertTrue(LaunchArguments.isUITestFixtureEnabled(fixtureArgument, arguments: arguments, environment: ["KEPTORA_UI_TESTING": "1"]))

        let scanFixtureArgument = LaunchArguments.syntheticScanUITesting
        XCTAssertFalse(LaunchArguments.isUITestFixtureEnabled(scanFixtureArgument, arguments: [scanFixtureArgument], environment: [:]))
        XCTAssertTrue(LaunchArguments.isUITestFixtureEnabled(scanFixtureArgument, arguments: [scanFixtureArgument], environment: ["KEPTORA_UI_TESTING": "1"]))
    }
}

private actor CountingSourceAdapter: SourceAdapter {
    nonisolated let source = LibrarySource(id: "test", kind: .folder, displayName: "Test")
    nonisolated let capabilities = PlatformCapabilities(
        exactScan: true,
        similarityReview: true,
        cleanupMode: .folderQuarantine,
        canRestoreInApp: true,
        mayRequireNetworkDownload: false,
        canRevealInFileBrowser: false
    )
    let assets: [UniversalMediaAsset]
    private var calls = 0

    init(assets: [UniversalMediaAsset]) { self.assets = assets }
    func authorizationStatus() async -> SourceAuthorization { .authorized }
    func requestAuthorization() async -> SourceAuthorization { .authorized }
    func enumerateAssets() async throws -> [UniversalMediaAsset] { assets }
    func exactFingerprint(for asset: UniversalMediaAsset, allowNetwork: Bool, progress: @escaping @Sendable (Int64) -> Void) async throws -> UniversalExactFingerprint {
        calls += 1
        return UniversalExactFingerprint(digest: asset.id == "unique" ? "unique" : "same", byteCount: 100)
    }
    func hashCount() -> Int { calls }
}


extension KeptoraCoreTests {
    func testCoordinatorCompletesAccessibleStagesAndReportsUnsupportedPreviews() async throws {
        let recorder = AnalysisUpdatesRecorder()
        let coordinator = LibraryAnalysisCoordinator(fingerprintCache: .isolatedForTesting()) { await recorder.record($0) }
        let video = UniversalMediaAsset(id: "video", sourceID: "test", reference: .photoLibrary(localIdentifier: "video"), displayName: "video.mov", mediaKind: .video)
        let adapter = UnifiedLibraryAdapter(adapters: [CountingSourceAdapter(assets: [asset(id: "image"), video])])
        try await coordinator.run(adapter: adapter, allowNetwork: false)
        let events = await recorder.events
        let completions = events.compactMap { event -> AnalysisSessionProgress? in if case .finished(let result) = event { return result }; return nil }
        XCTAssertEqual(completions.count, 1); XCTAssertTrue(completions[0].isFinished); XCTAssertFalse(completions[0].isComplete)
        XCTAssertEqual(completions[0].stages[.exact]?.status, .completed)
        XCTAssertEqual(completions[0].stages[.photos]?.status, .partial)
        XCTAssertEqual(completions[0].stages[.videos]?.status, .partial)
    }
    func testCheckpointTicketRejectsLateWriteAfterCompletion() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = LibraryCheckpointArchive()
        _ = await archive.load(url: url, ticket: 1, sourceID: "test", allowNetwork: false)
        let checkpoint = UniversalScanCheckpoint(sourceID: "test", allowNetwork: false, entries: [])
        try await archive.save(checkpoint, url: url, ticket: 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        await archive.stop(url: url, ticket: 2, preserve: false)
        try await archive.save(checkpoint, url: url, ticket: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
    func testIssueReasonsDoNotCallUnreadableFilesCloudDownloads() {
        let item = asset(id: "image")
        XCTAssertEqual(AnalysisIssue(asset: item, stage: .exact, error: UniversalScanError.networkRequired("image")).reason, .downloadRequired)
        XCTAssertEqual(AnalysisIssue(asset: item, stage: .exact, error: UniversalScanError.inaccessibleAsset("image")).reason, .unreadable)
        XCTAssertEqual(AnalysisIssue(asset: item, stage: .photos, error: UniversalScanError.sourcePermissionDenied).reason, .accessDenied)
        XCTAssertEqual(AnalysisIssue(asset: item, stage: .videos, error: CancellationError()).reason, .cancelled)
    }

    func testUniversalKeeperPolicyDurationComparatorIsTransitiveWithMixedAndNonFiniteValues() {
        let nilDur = asset(id: "nil").with(mediaKind: .video, pixelWidth: 1920, pixelHeight: 1080, duration: .some(nil))
        let nanDur = asset(id: "nan").with(mediaKind: .video, pixelWidth: 1920, pixelHeight: 1080, duration: .some(.nan))
        let infDur = asset(id: "inf").with(mediaKind: .video, pixelWidth: 1920, pixelHeight: 1080, duration: .some(.infinity))
        let shortDur = asset(id: "short").with(mediaKind: .video, pixelWidth: 1920, pixelHeight: 1080, duration: .some(4))
        let longDur = asset(id: "long").with(mediaKind: .video, pixelWidth: 1920, pixelHeight: 1080, duration: .some(12))
        let items = [nilDur, nanDur, infDur, shortDur, longDur]
        for a in items {
            XCTAssertFalse(UniversalKeeperPolicy.prefersAsKeeper(a, a))
            for b in items where UniversalKeeperPolicy.prefersAsKeeper(a, b) {
                XCTAssertFalse(UniversalKeeperPolicy.prefersAsKeeper(b, a))
                for c in items where UniversalKeeperPolicy.prefersAsKeeper(b, c) {
                    XCTAssertTrue(UniversalKeeperPolicy.prefersAsKeeper(a, c))
                }
            }
        }
        XCTAssertTrue(UniversalKeeperPolicy.prefersAsKeeper(longDur, shortDur))
        XCTAssertTrue(UniversalKeeperPolicy.prefersAsKeeper(shortDur, nilDur))
        XCTAssertTrue(UniversalKeeperPolicy.prefersAsKeeper(shortDur, nanDur))
    }

    func testMediaRevisionKeyAndFingerprintAlgorithmSurviveNonIntrinsicAlbumChanges() {
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        let contextA = MediaContext(albums: [MediaAlbum(id: "1", title: "Summer")])
        let contextB = MediaContext(albums: [MediaAlbum(id: "2", title: "Favorites"), MediaAlbum(id: "3", title: "Trip")])
        let itemA = asset(id: "p").with(modificationDate: .some(modified), context: .some(contextA))
        let itemB = asset(id: "p").with(modificationDate: .some(modified), context: .some(contextB))
        XCTAssertEqual(
            MediaRevisionPolicy.key(for: itemA, algorithm: MediaAnalysisVersion.exact, stripNonIntrinsic: true),
            MediaRevisionPolicy.key(for: itemB, algorithm: MediaAnalysisVersion.exact, stripNonIntrinsic: true)
        )
        let entry = MediaFingerprintDiskCache.CacheEntry(
            assetID: "p",
            digest: "abc",
            byteCount: 42,
            fingerprintAlgorithm: "photos-family-sha256-v2"
        )
        XCTAssertEqual(entry.with(featurePrintData: Data([1, 2])).fingerprintAlgorithm, "photos-family-sha256-v2")
    }
}
private actor AnalysisUpdatesRecorder {
    private(set) var events: [LibraryAnalysisUpdate] = []
    func record(_ update: LibraryAnalysisUpdate) { events.append(update) }
}
