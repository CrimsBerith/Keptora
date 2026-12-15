import Foundation

public actor FolderQuarantineExecutor {
    private var verified: [URL: (LibraryFileRevision, UniversalExactFingerprint)] = [:]
    private let beforeRestoreMove: (@Sendable (FolderQuarantineOperation, Int) async throws -> Void)?
    private let afterRestoreMove: (@Sendable (FolderQuarantineOperation, Int) async throws -> Void)?
    private let beforeQuarantineMove: (@Sendable (FolderQuarantineOperation, Int) async throws -> Void)?
    public init(beforeRestoreMove: (@Sendable (FolderQuarantineOperation, Int) async throws -> Void)? = nil,
                afterRestoreMove: (@Sendable (FolderQuarantineOperation, Int) async throws -> Void)? = nil,
                beforeQuarantineMove: (@Sendable (FolderQuarantineOperation, Int) async throws -> Void)? = nil) {
        self.beforeRestoreMove = beforeRestoreMove; self.afterRestoreMove = afterRestoreMove
        self.beforeQuarantineMove = beforeQuarantineMove
    }

    public func preflight(root: URL) -> Bool {
        let values = try? root.resourceValues(forKeys: [.isWritableKey, .isDirectoryKey])
        return values?.isDirectory == true && values?.isWritable == true
    }

    public func quarantine(
        root: URL,
        selections: [(asset: UniversalMediaAsset, expectedDigest: String)],
        allowPartialFamilies: Bool = false
    ) async throws -> FolderQuarantineRecord {
        guard preflight(root: root) else {
            throw UniversalScanError.cleanupNotPermitted("This Files provider does not currently allow safe coordinated moves. Review is still available.")
        }
        guard !selections.isEmpty else { throw UniversalScanError.cleanupNotPermitted("No files were selected.") }
        if !allowPartialFamilies, !LibraryFileFamilies.omittedCompanions(for: selections.map(\.asset)).isEmpty {
            throw UniversalScanError.cleanupNotPermitted("Linked files remain outside your selection. Review them before removing this photo.")
        }
        if let rootValues = try? root.resourceValues(forKeys: [.isSymbolicLinkKey]), rootValues.isSymbolicLink == true {
            throw UniversalScanError.cleanupNotPermitted("Keptora blocked an item outside the selected source.")
        }
        let quarantineBase = root.appendingPathComponent(".Keptora Quarantine", isDirectory: true)
        if FileManager.default.fileExists(atPath: quarantineBase.path),
           let baseValues = try? quarantineBase.resourceValues(forKeys: [.isSymbolicLinkKey]), baseValues.isSymbolicLink == true {
            throw UniversalScanError.cleanupNotPermitted("Keptora blocked an item outside the selected source.")
        }
        let planID = UUID()
        let quarantineRoot = quarantineBase
            .appendingPathComponent(planID.uuidString, isDirectory: true)
        var operations: [FolderQuarantineOperation] = []
        var paths = Set<String>()
        var prevalidatedRevisions: [URL: LibraryFileRevision] = [:]

        for selection in selections {
            guard !selection.asset.isProtectedFromGlobalSelection else {
                // Localized here with the name as an argument: an interpolated reason is never a catalogue key.
                throw UniversalScanError.cleanupNotPermitted(L10n.format("Keptora blocked removal of protected item: %@", selection.asset.displayName))
            }
            guard case .file(let originalURL) = selection.asset.reference,
                  let relative = LibraryFileIdentity.relativePath(originalURL, root: root),
                  paths.insert(originalURL.standardizedFileURL.path).inserted else {
                throw UniversalScanError.cleanupNotPermitted("Keptora blocked an item outside the selected source.")
            }
            // A move to another volume is a copy followed by deleting the source, so the source would be gone before
            // the quarantined bytes are checked. Only same-volume renames are allowed.
            guard let rootVolume = Self.volumeNumber(of: root), Self.volumeNumber(of: originalURL) == rootVolume else {
                throw UniversalScanError.cleanupNotPermitted("Keptora blocked an item outside the selected source.")
            }
            try validateReviewed([selection.asset])
            let rev = LibraryFileRevision.capture(at: originalURL)
            let fresh = try await StreamingSHA256.file(at: originalURL, progress: { _ in /* not reported */ })
            try validateReviewed([selection.asset])
            guard fresh.digest == selection.expectedDigest else {
                throw UniversalScanError.cleanupNotPermitted("A selected file changed after review. Scan again before cleanup.")
            }
            if let rev { prevalidatedRevisions[originalURL] = rev }
            let destination = quarantineRoot.appendingPathComponent(relative)
            guard LibraryFileIdentity.relativePath(destination, root: quarantineRoot) != nil,
                  !FileManager.default.fileExists(atPath: destination.path) else {
                throw UniversalScanError.cleanupNotPermitted("Keptora blocked a quarantine name collision.")
            }
            operations.append(
                FolderQuarantineOperation(
                    originalURL: originalURL,
                    quarantineURL: destination,
                    expectedDigest: selection.expectedDigest
                )
            )
        }

        var record = FolderQuarantineRecord(id: planID, sourceRoot: root, operations: operations)
        // Persist before moving the first byte. Recovery survives an interrupted app
        // or lost preferences, and never relies solely on an in-memory history entry.
        try saveManifest(record)
        var completed: [FolderQuarantineOperation] = []
        var reviewedAssets = selections.map(\.asset)
        do {
            for (index, operation) in operations.enumerated() {
                try Task.checkCancellation()
                try FileManager.default.createDirectory(
                    at: operation.quarantineURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try await beforeQuarantineMove?(operation, index)
                let currentRev = LibraryFileRevision.capture(at: operation.originalURL)
                if currentRev == nil || currentRev != prevalidatedRevisions[operation.originalURL] {
                    let beforeMove = try await StreamingSHA256.file(at: operation.originalURL, progress: { _ in /* not reported */ })
                    guard beforeMove.digest == operation.expectedDigest else {
                        throw UniversalScanError.cleanupNotPermitted("A selected file changed after review. Scan again before cleanup.")
                    }
                }
                try validateReviewed([reviewedAssets[index]])
                let stampBefore = Self.verifiedStamp(at: operation.originalURL, revision: currentRev)
                try await coordinatedMove(from: operation.originalURL, to: operation.quarantineURL)
                completed.append(operation)
                // A same-volume rename keeps the inode, size and modification time. When all three
                // match the bytes just verified, hashing the file again proves nothing new.
                let movedBytes: Int64
                if beforeQuarantineMove == nil, let stampBefore, let after = LibraryFileContentStamp.capture(at: operation.quarantineURL), after == stampBefore {
                    movedBytes = after.size
                } else {
                    let afterMove = try await StreamingSHA256.file(at: operation.quarantineURL, progress: { _ in /* not reported */ })
                    guard afterMove.digest == operation.expectedDigest else {
                        throw UniversalScanError.cleanupNotPermitted("A selected file changed while moving. The operation was rolled back.")
                    }
                    movedBytes = afterMove.byteCount
                }
                // Renaming one selected hard link changes the shared inode's ctime.
                // The content remains bound to its reviewed digest for every entry.
                if let moved = LibraryFileRevision.capture(at: operation.quarantineURL) {
                    for i in reviewedAssets.indices where i > index && reviewedAssets[i].fileRevision?.physicalIdentity == moved.physicalIdentity {
                        if case .file(let url) = reviewedAssets[i].reference, let revision = LibraryFileRevision.capture(at: url), revision.physicalIdentity == moved.physicalIdentity {
                            reviewedAssets[i] = reviewedAssets[i].with(fileRevision: .some(revision))
                        }
                    }
                }
                record.operations[index].state = .moved
                record.operations[index].byteCount = movedBytes
                try saveManifest(record)
            }
        } catch {
            var rollbackFailed = false
            for operation in completed.reversed() {
                do {
                    let originalDir = operation.originalURL.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at: originalDir, withIntermediateDirectories: true)
                    try await coordinatedMove(from: operation.quarantineURL, to: operation.originalURL)
                } catch {
                    rollbackFailed = true
                }
            }
            await reconcileAfterCompensation(&record, isQuarantineRollback: true)
            if rollbackFailed {
                try? saveManifest(record)
                throw FolderCleanupFailure(record: record, message: L10n.tr("Some files remain in the recovery folder. Reopen this source and restore its recovery record."))
            } else {
                let subpaths = (try? FileManager.default.subpathsOfDirectory(atPath: quarantineRoot.path)) ?? []
                let hasRemainingFiles = subpaths.contains { subpath in
                    guard subpath != "recovery.json" else { return false }
                    var isDir: ObjCBool = false
                    let full = quarantineRoot.appendingPathComponent(subpath).path
                    return FileManager.default.fileExists(atPath: full, isDirectory: &isDir) && !isDir.boolValue
                }
                if !hasRemainingFiles {
                    try? FileManager.default.removeItem(at: quarantineRoot)
                }
            }
            throw error
        }
        return record
    }

    /// Reload disk manifests so interrupted operations can be recovered after relaunch.
    public func recoveryRecords(root: URL) async throws -> [FolderQuarantineRecord] {
        try await recoveryCatalogue(root: root).records
    }

    public func recoveryCatalogue(root: URL, verifyContents: Bool = true) async throws -> FolderRecoveryCatalogue {
        let directory = root.appendingPathComponent(".Keptora Quarantine", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return .init(records: [], issues: []) }
        var records: [FolderQuarantineRecord] = []
        var issues: [FolderRecoveryIssue] = []
        let subdirs = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        for url in subdirs {
            try Task.checkCancellation()
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let manifest = url.appendingPathComponent("recovery.json")
            do {
                let record = try JSONDecoder().decode(FolderQuarantineRecord.self, from: Data(contentsOf: manifest))
                guard url.lastPathComponent == record.id.uuidString else { throw CocoaError(.coderReadCorrupt) }
                var rebased = try record.rebased(to: root)
                // A completed receipt records a past restoration, not a live promise
                // that the user will never edit, rename or move that photo afterwards.
                if record.restoredAt != nil { records.append(rebased); continue }
                for i in rebased.operations.indices {
                    let op = rebased.operations[i]
                    let inRecovery = FileManager.default.fileExists(atPath: op.quarantineURL.path)
                    let atOriginal = FileManager.default.fileExists(atPath: op.originalURL.path)
                    if op.state == .restored && !inRecovery { continue }
                    // Never moved (a rolled-back plan): the original was never in recovery,
                    // so it is not a restored item and need not be checked.
                    if op.state == .planned && !inRecovery && atOriginal { continue }
                    if !verifyContents {
                        if inRecovery { rebased.operations[i].needsAttention = atOriginal }
                        else if op.state == .moved { rebased.operations[i].needsAttention = true }
                        continue
                    }
                    let location = inRecovery ? op.quarantineURL : op.originalURL
                    if (inRecovery || atOriginal), let hash = try? await verifiedFingerprint(at: location), hash.digest == op.expectedDigest {
                        rebased.operations[i].state = inRecovery ? .moved : .restored
                        rebased.operations[i].byteCount = hash.byteCount
                        rebased.operations[i].needsAttention = inRecovery && atOriginal
                    } else { rebased.operations[i].state = .interrupted; rebased.operations[i].needsAttention = true }
                }
                if Self.isFullyRestored(rebased.operations) { rebased.restoredAt = rebased.restoredAt ?? Date() }
                if rebased != record { try saveManifest(rebased) }
                records.append(rebased)
            } catch is CancellationError { throw CancellationError() }
            catch { issues.append(.init(manifestURL: manifest, message: error.localizedDescription)) }
            }
        return .init(records: records, issues: issues)
    }

    public func restore(_ record: FolderQuarantineRecord) async throws -> FolderQuarantineRecord {
        guard record.sourceIdentity == nil || record.sourceIdentity == LibraryFileIdentity.key(for: record.sourceRoot) else {
            throw UniversalScanError.cleanupNotPermitted("Reconnect the original source before restoring these files.")
        }
        var pending: [FolderQuarantineOperation] = []
        var validatedRevisions: [UUID: LibraryFileRevision] = [:]
        let quarantineRoot = record.sourceRoot.appendingPathComponent(".Keptora Quarantine")
            .appendingPathComponent(record.id.uuidString)
        for operation in record.operations {
            try Task.checkCancellation()
            guard LibraryFileIdentity.relativePath(operation.originalURL, root: record.sourceRoot) != nil,
                  LibraryFileIdentity.relativePath(operation.quarantineURL, root: quarantineRoot) != nil else {
                throw UniversalScanError.cleanupNotPermitted("A recovery path is outside its original source.")
            }
            let inRecovery = FileManager.default.fileExists(atPath: operation.quarantineURL.path)
            let atOriginal = FileManager.default.fileExists(atPath: operation.originalURL.path)
            if operation.state == .restored && !inRecovery { continue }
            // Already back at its original path (a never-moved plan or an earlier partial
            // restore): nothing to move, and an edit made there since is the person's own.
            if !inRecovery && atOriginal { continue }
            guard inRecovery != atOriginal else {
                throw UniversalScanError.cleanupNotPermitted("Restore stopped because an original path is occupied or quarantine content is missing.")
            }
            let targetURL = operation.quarantineURL
            let fresh = try await StreamingSHA256.file(at: targetURL, progress: { _ in /* restore verification reports no progress */ })
            guard fresh.digest == operation.expectedDigest else {
                throw UniversalScanError.cleanupNotPermitted("Restore stopped because recovery content changed.")
            }
            if inRecovery {
                if let rev = LibraryFileRevision.capture(at: operation.quarantineURL) {
                    validatedRevisions[operation.id] = rev
                }
                pending.append(operation)
            }
        }
        var completed: [FolderQuarantineOperation] = []
        var restored = record
        restored.restoredAt = Date()
        do {
            for (position, operation) in pending.enumerated() {
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: operation.originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await beforeRestoreMove?(operation, position)
                let currentRevision = LibraryFileRevision.capture(at: operation.quarantineURL)
                let unchangedSincePreflight = beforeRestoreMove == nil && validatedRevisions[operation.id] != nil && validatedRevisions[operation.id] == currentRevision
                if !unchangedSincePreflight {
                    let before = try await StreamingSHA256.file(at: operation.quarantineURL, progress: { _ in /* not reported */ })
                    guard before.digest == operation.expectedDigest,
                          currentRevision == LibraryFileRevision.capture(at: operation.quarantineURL) else {
                        throw UnifiedLibraryError.selectionChanged
                    }
                }
                guard !FileManager.default.fileExists(atPath: operation.originalURL.path) else {
                    throw UnifiedLibraryError.selectionChanged
                }
                let stampBefore = Self.verifiedStamp(at: operation.quarantineURL, revision: currentRevision)
                try await coordinatedMove(from: operation.quarantineURL, to: operation.originalURL)
                completed.append(operation)
                try await afterRestoreMove?(operation, position)
                if afterRestoreMove == nil, let stampBefore, LibraryFileContentStamp.capture(at: operation.originalURL) == stampBefore {
                    // Same inode, size and modification time as the bytes verified before the move.
                } else {
                    let after = try await StreamingSHA256.file(at: operation.originalURL, progress: { _ in /* not reported */ })
                    guard after.digest == operation.expectedDigest else { throw UnifiedLibraryError.selectionChanged }
                }
                if let index = restored.operations.firstIndex(where: { $0.id == operation.id }) { restored.operations[index].state = .restored }
                // A durable partial restore must not claim every operation is complete.
                restored.restoredAt = nil
                try saveManifest(restored)
            }
            // A plan that was never moved stays planned; it was not restored.
            for i in restored.operations.indices {
                let op = restored.operations[i]
                let neverMoved = op.state == .planned && !FileManager.default.fileExists(atPath: op.quarantineURL.path)
                if !neverMoved { restored.operations[i].state = .restored }
                restored.operations[i].needsAttention = false
            }
            restored.restoredAt = Self.isFullyRestored(restored.operations) ? Date() : nil
            try saveManifest(restored)
        } catch {
            var rollbackFailed = false
            for operation in completed.reversed() {
                do {
                    try FileManager.default.createDirectory(at: operation.quarantineURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await coordinatedMove(from: operation.originalURL, to: operation.quarantineURL)
            } catch { rollbackFailed = true }
            }
            await reconcileAfterCompensation(&restored, isQuarantineRollback: false)
            try? saveManifest(restored)
            if rollbackFailed {
                throw UniversalScanError.cleanupNotPermitted("Restore was interrupted. Keep the recovery folder and retry; verified originals will be preserved.")
            }
            throw error
        }
        return restored
    }

    private func verifiedFingerprint(at url: URL) async throws -> UniversalExactFingerprint {
        if verified.count >= 10_000 {
            verified.removeAll(keepingCapacity: true)
        }
        let revision = LibraryFileRevision.capture(at: url)
        if let revision, let cached = verified[url], cached.0 == revision { return cached.1 }
        let hash = try await StreamingSHA256.file(at: url, progress: { _ in /* not reported */ })
        guard revision == LibraryFileRevision.capture(at: url) else { throw UnifiedLibraryError.selectionChanged }
        if let revision { verified[url] = (revision, hash) }
        return hash
    }

    private func reconcileAfterCompensation(_ record: inout FolderQuarantineRecord, isQuarantineRollback: Bool) async {
        record.restoredAt = nil
        for i in record.operations.indices {
            let op = record.operations[i]
            let inRecovery = FileManager.default.fileExists(atPath: op.quarantineURL.path)
            let atOriginal = FileManager.default.fileExists(atPath: op.originalURL.path)
            let location = inRecovery ? op.quarantineURL : op.originalURL
            let hash = try? await Task.detached { try await StreamingSHA256.file(at: location, progress: { _ in /* not reported */ }) }.value
            let valid = hash?.digest == op.expectedDigest
            if isQuarantineRollback && !inRecovery && atOriginal && valid {
                record.operations[i].state = .planned
                record.operations[i].needsAttention = false
            } else {
                if !valid { record.operations[i].state = .interrupted }
                else { record.operations[i].state = inRecovery ? .moved : .restored }
                record.operations[i].needsAttention = !valid || (inRecovery && atOriginal)
            }
        }
        if !isQuarantineRollback && record.operations.allSatisfy({ $0.needsAttention != true }) && Self.isFullyRestored(record.operations) {
            record.restoredAt = Date()
        }
    }

    private func saveManifest(_ record: FolderQuarantineRecord) throws {
        let directory = record.sourceRoot.appendingPathComponent(".Keptora Quarantine", isDirectory: true)
            .appendingPathComponent(record.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: directory.appendingPathComponent("recovery.json"), options: .atomic)
    }
    /// Every item is back where it was, counting never-moved plans, and at least one was restored.
    static func isFullyRestored(_ operations: [FolderQuarantineOperation]) -> Bool {
        operations.allSatisfy { $0.state == .restored || $0.state == .planned } && operations.contains { $0.state == .restored }
    }

    /// The content stamp of a file whose revision still equals the one just verified, or nil.
    private static func verifiedStamp(at url: URL, revision: LibraryFileRevision?) -> LibraryFileContentStamp? {
        guard let revision, let stamp = LibraryFileContentStamp.capture(at: url),
              LibraryFileRevision.capture(at: url) == revision else { return nil }
        return stamp
    }

    static func volumeNumber(of url: URL) -> UInt64? {
        guard let value = try? FileManager.default.attributesOfItem(atPath: url.path)[.systemNumber] else { return nil }
        return (value as? NSNumber)?.uint64Value ?? (value as? UInt64) ?? (value as? Int).map(UInt64.init)
    }

    private func validateReviewed(_ assets: [UniversalMediaAsset]) throws {
        do { try LibraryRevisionValidator.validate(assets) }
        catch UnifiedLibraryError.selectionChanged {
            throw UniversalScanError.cleanupNotPermitted("A selected file changed after review. Scan again before cleanup.")
        }
    }

    private func coordinatedMove(from source: URL, to destination: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            #if os(macOS) || os(iOS)
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var operationError: Error?
            coordinator.coordinate(
                writingItemAt: source,
                options: .forMoving,
                writingItemAt: destination,
                options: [],
                error: &coordinationError
            ) { coordinatedSource, coordinatedDestination in
                do { try FileManager.default.moveItem(at: coordinatedSource, to: coordinatedDestination) }
                catch { operationError = error }
            }
            if let coordinationError { throw coordinationError }
            if let operationError { throw operationError }
            #else
            try FileManager.default.moveItem(at: source, to: destination)
            #endif
        }.value
    }
}
