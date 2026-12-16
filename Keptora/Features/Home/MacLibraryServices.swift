import AppKit
import KeptoraCore
import SwiftUI

/// Checkpoints are captured synchronously from worker callbacks before quit flushes state.
final class MacAnalysisSession: @unchecked Sendable {
    let control = LibraryAnalysisControl()
    private let lock = NSLock()
    private var checkpoint: UniversalScanCheckpoint?
    func capture(_ checkpoint: UniversalScanCheckpoint) { lock.lock(); self.checkpoint = checkpoint; lock.unlock() }
    func snapshot() -> UniversalScanCheckpoint? { lock.lock(); defer { lock.unlock() }; return checkpoint }
}

/// Owns security-scoped access independently of gallery presentation and commands.
@MainActor
final class MacSourceAccessCoordinator {
    let photos: PhotoLibrarySourceAdapter
    var adapters: [String: FolderSourceAdapter] = [:]
    var scopes: [String: URL] = [:]
    var bookmarks: [String: Data] = [:]
    private var directoryObservers: [String: MacSourceDirectoryObserver] = [:]
    init(photos: PhotoLibrarySourceAdapter = PhotoLibrarySourceAdapter()) { self.photos = photos }
    deinit { for url in scopes.values { url.stopAccessingSecurityScopedResource() } }

    /// Resolves each connected folder's bookmark again. A folder that can't be resolved keeps its
    /// previous scope and is reported by ID, so one unavailable drive doesn't block the others.
    @discardableResult
    func revalidate(configuration: LibraryConfiguration) -> Set<String> {
        var unavailable = Set<String>()
        for (id, bookmark) in bookmarks {
            guard scopes[id] != nil else { continue }
            var stale = false
            // No UI and no mounting: an unplugged drive or a server that is offline must not show
            // a dialog or stall the main actor while every other source waits.
            guard let resolved = try? URL(resolvingBookmarkData: bookmark, options: Self.bookmarkResolutionOptions,
                                          relativeTo: nil, bookmarkDataIsStale: &stale),
                  id == "folder:" + LibraryFileIdentity.key(for: resolved) else { unavailable.insert(id); continue }
            if scopes[id]?.standardizedFileURL != resolved.standardizedFileURL {
                guard resolved.startAccessingSecurityScopedResource() else { unavailable.insert(id); continue }
                scopes[id]?.stopAccessingSecurityScopedResource(); scopes[id] = resolved
            }
            adapters[id] = FolderSourceAdapter(rootURL: resolved, cleanupAvailable: true, configuration: configuration)
            if stale, let refreshed = try? resolved.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                bookmarks[id] = refreshed
            }
        }
        return unavailable
    }
    static let bookmarkResolutionOptions: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutImplicitStartAccessing, .withoutUI, .withoutMounting]
    func observeChanges(_ changed: @escaping @Sendable () -> Void) {
        directoryObservers = directoryObservers.filter { scopes[$0.key] == $0.value.presentedItemURL }
        for (id, url) in scopes where directoryObservers[id] == nil {
            directoryObservers[id] = MacSourceDirectoryObserver(url: url, changed: changed)
        }
    }
}

private final class MacSourceDirectoryObserver: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let changed: @Sendable () -> Void
    init(url: URL, changed: @escaping @Sendable () -> Void) {
        self.presentedItemURL = url; self.changed = changed
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1; self.presentedItemOperationQueue = queue
        super.init(); NSFileCoordinator.addFilePresenter(self)
    }
    deinit { NSFileCoordinator.removeFilePresenter(self) }
    func presentedItemDidChange() { changed() }
    func presentedSubitemDidAppear(at url: URL) { if !Self.isRecoveryStorage(url) { changed() } }
    func presentedSubitemDidChange(at url: URL) { if !Self.isRecoveryStorage(url) { changed() } }
    func presentedSubitem(at _: URL, didMoveTo newURL: URL) {
        // Keptora's own cleanup moves files into its recovery folder and updates the library itself.
        if Self.isRecoveryStorage(newURL) { return }
        changed()
    }
    private static func isRecoveryStorage(_ url: URL) -> Bool {
        url.pathComponents.contains(".Keptora Quarantine")
    }
}

/// Command-A belongs to the gallery's window and yields to native text editing and sheets.
struct MacGalleryKeyboardMonitor: NSViewRepresentable {
    var selectAll: () -> Void
    var find: () -> Void = { /* set by the view that owns the action */ }
    var undo: () -> Void = { /* set by the view that owns the action */ }
    var redo: () -> Void = { /* set by the view that owns the action */ }
    func makeCoordinator() -> Coordinator { Coordinator(selectAll: selectAll, find: find, undo: undo, redo: redo) }
    func makeNSView(context: Context) -> NSView {
        let view = EventProbe(); context.coordinator.view = view; return view
    }
    func updateNSView(_ _: NSView, context: Context) {
        context.coordinator.selectAll = selectAll; context.coordinator.find = find
        context.coordinator.undo = undo; context.coordinator.redo = redo
    }
    static func dismantleNSView(_ _: NSView, coordinator: Coordinator) { coordinator.stop() }
    // The probe observes its window's keyboard events only. A full-size native
    // background view must let mouse events reach SwiftUI's gallery controls.
    private final class EventProbe: NSView {
        override func hitTest(_ _: NSPoint) -> NSView? { nil }
    }
    @MainActor final class Coordinator {
        weak var view: NSView?
        var selectAll: () -> Void
        var find: () -> Void
        var undo: () -> Void
        var redo: () -> Void
        private var monitor: Any?
        init(selectAll: @escaping () -> Void, find: @escaping () -> Void, undo: @escaping () -> Void, redo: @escaping () -> Void) {
            self.selectAll = selectAll
            self.find = find
            self.undo = undo; self.redo = redo
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.view?.window, NSApp.keyWindow === window,
                      window.attachedSheet == nil else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard flags == .command || flags == [.command, .shift] else { return event }
                if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "f" { self.find(); return nil }
                if !(window.firstResponder is NSTextView), event.charactersIgnoringModifiers?.lowercased() == "z" {
                    if flags.contains(.shift) { self.redo() } else { self.undo() }; return nil
                }
                guard flags == .command, !(window.firstResponder is NSTextView), event.charactersIgnoringModifiers?.lowercased() == "a" else { return event }
                self.selectAll(); return nil
            }
        }
        func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    }
}

struct MacGalleryProjectionInput: Sendable {
    let assets: [UniversalMediaAsset]
    let groups: [LibraryReviewGroup]
    let quality: [String: QualityAssessment]
    let issues: [AnalysisIssue]
    let decisions: LibraryReviewDecisions
    let context: MacGalleryContext
    let search: String
}

struct MacGalleryProjection: Sendable {
    static let empty = MacGalleryProjection(
        visible: [],
        blocks: [],
        ordered: [],
        membership: [:],
        keeperBadges: [:],
        candidates: [:],
        issuesByAsset: [:],
        findingCounts: [:],
        qualityCounts: [:],
        screenshotCount: 0,
        videoCount: 0
    )

    let visible: [UniversalMediaAsset]
    let blocks: [LibraryReviewBlock]
    let ordered: [UniversalMediaAsset]
    let membership: [String: [LibraryReviewGroup]]
    let keeperBadges: [String: String]
    let candidates: [String: [UniversalMediaAsset]]
    let issuesByAsset: [String: AnalysisIssue]
    let findingCounts: [LibraryFindingFilter: Int]
    let qualityCounts: [LibraryQualityFilter: Int]
    let screenshotCount: Int
    let videoCount: Int
    static func build(_ input: MacGalleryProjectionInput) -> MacGalleryProjection? {
        let assets = input.assets
        let groups = input.groups
        let quality = input.quality
        let issues = input.issues
        let decisions = input.decisions
        let context = input.context
        let findingIDs = context.finding.ids(groups: groups, quality: quality)
        let qualityIDs = (context.quality ?? .all).ids(quality: quality, issues: issues)
        var screenshots = 0
        var videos = 0
        var visible: [UniversalMediaAsset] = []
        visible.reserveCapacity(assets.count)
        for (index, item) in assets.enumerated() {
            if index.isMultiple(of: 512), Task.isCancelled { return nil }
            if item.context?.isScreenshot == true { screenshots += 1 }
            if item.mediaKind == .video { videos += 1 }
            guard
                findingIDs?.contains(item.id) ?? true,
                qualityIDs?.contains(item.id) ?? true,
                !context.isScreenshotsOnly || item.context?.isScreenshot == true,
                context.media == 0 || (context.media == 1 ? item.mediaKind == .image : item.mediaKind == .video),
                context.albumID.isEmpty || item.context?.albums.contains(where: { $0.id == context.albumID }) == true,
                input.search.isEmpty || SmartLibrarySearchMatcher.matches(asset: item, query: input.search)
            else { continue }
            visible.append(item)
        }
        let largestFirst = context.isLargestVideos
        visible.sort {
            if largestFirst, $0.byteCount != $1.byteCount {
                // Largest first; items without a known size go after measured ones.
                guard let a = $0.byteCount else { return false }
                guard let b = $1.byteCount else { return true }
                return a > b
            }
            let a = $0.context?.captureDate ?? $0.creationDate ?? .distantPast
            let b = $1.context?.captureDate ?? $1.creationDate ?? .distantPast
            return a == b ? $0.id < $1.id : a > b
        }
        if Task.isCancelled { return nil }
        let blocks = LibraryReviewBlock.make(assets: visible, groups: groups, quality: quality, smart: context.smartOrder)
        var related: [String: [LibraryReviewGroup]] = [:]
        for group in groups { for item in group.assets { related[item.id, default: []].append(group) } }
        if Task.isCancelled { return nil }
        let scope = Set(assets.map(\.id))
        let findingCounts = Dictionary(uniqueKeysWithValues: LibraryFindingFilter.allCases.map { filter in
            (filter, filter.ids(groups: groups, quality: quality)?.intersection(scope).count ?? assets.count)
        })
        let qualityCounts = Dictionary(uniqueKeysWithValues: LibraryQualityFilter.allCases.map { filter in
            (filter, filter.ids(quality: quality, issues: issues)?.intersection(scope).count ?? assets.count)
        })
        guard !Task.isCancelled else { return nil }
        let ordered = context.smartOrder && !blocks.isEmpty && !(blocks.count == 1 && blocks[0].id == "other")
            ? blocks.flatMap(\.assets)
            : visible
        return MacGalleryProjection(
            visible: visible,
            blocks: blocks,
            ordered: ordered,
            membership: related,
            keeperBadges: decisions.keeperBadgeKeys(in: groups),
            candidates: decisions.candidatesByGroup(groups),
            issuesByAsset: Dictionary(issues.map { ($0.assetID, $0) }, uniquingKeysWith: { first, _ in first }),
            findingCounts: findingCounts,
            qualityCounts: qualityCounts,
            screenshotCount: screenshots,
            videoCount: videos
        )
    }
}

enum MacWindowIdentity {
    static let main = NSUserInterfaceItemIdentifier("Keptora.main")
    @MainActor static func openSettings() {
        if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }
}

struct MacSessionHealthBanner: View {
    @EnvironmentObject private var archive: MacArchiveModel
    var body: some View {
        if let message = archive.persistenceMessage {
            VStack(alignment: .leading, spacing: 8) {
                Label("Your session needs attention", systemImage: "exclamationmark.triangle.fill").font(.headline)
                Text(message).font(.callout).textSelection(.enabled)
                Text("Selection changes and cleanup are paused until your session can be saved.").font(.caption)
                if archive.persistenceHealth == .unreadable {
                    Text("The unreadable session will be kept as a separate file. Saving the current session does not recover missing choices.").font(.caption)
                }
                Button(archive.persistenceHealth == .unreadable ? "Preserve Original and Save Current Session" : "Retry Saving") {
                    Task { await archive.repairPersistence() }
                }.disabled(!archive.canRepairPersistence).accessibilityIdentifier("mac.session.repair")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .keptoraGlass(cornerRadius: 14, tint: KeptoraDesign.warning)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .accessibilityIdentifier("mac.session.health")
        }
    }
}
struct MacMainWindowMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Marker() }
    func updateNSView(_ _: NSView, context _: Context) { /* the view has no state to update */ }
    private final class Marker: NSView {
        override func hitTest(_ _: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); window?.identifier = MacWindowIdentity.main; window?.minSize = NSSize(width: 900, height: 650) }
    }
}

extension MacArchiveModel {
    /// Error alerts lead with what happened (the message's first sentence) instead of a generic title.
    var errorAlertParts: (title: String, detail: String?) { AlertText.split(error ?? "") }
}
