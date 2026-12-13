import KeptoraCore
import SwiftUI
import TipKit

// MARK: – Filter Criteria Model

struct MobileLibraryFilterCriteria: Equatable, Sendable {
    var finding: LibraryFindingFilter = .all
    var media: Int = 0 // 0: All, 1: Photos, 2: Videos
    var albumID: String = ""
    var favouritesOnly: Bool = false
    /// Photos the person hid in the Photos app stay out of the grid until they choose to show them.
    var showHidden: Bool = false
    var oldestFirst: Bool = false
    var largestFirst: Bool = false
    var grouping: Int = 2 // 0: All Items, 1: Day, 2: Month
    var smartOrder: Bool = true
    var dateRangeEnabled: Bool = false
    var fromDate: Date = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
    var toDate: Date = Date()

    var activeFilterBadgeCount: Int {
        var count = 0
        if finding != .all { count += 1 }
        if media != 0 { count += 1 }
        if !albumID.isEmpty { count += 1 }
        if favouritesOnly { count += 1 }
        if showHidden { count += 1 }
        if dateRangeEnabled { count += 1 }
        if largestFirst { count += 1 }
        if oldestFirst { count += 1 }
        return count
    }

    var hasActiveFilters: Bool {
        activeFilterBadgeCount > 0
    }

    mutating func reset() {
        finding = .all
        media = 0
        albumID = ""
        favouritesOnly = false
        showHidden = false
        oldestFirst = false
        largestFirst = false
        grouping = 2
        smartOrder = true
        dateRangeEnabled = false
    }
}

struct MobileGalleryProjectionRequest: Equatable {
    let revision: UInt64
    let criteria: MobileLibraryFilterCriteria
    let search: String
}

struct MobileGalleryProjectionInput: Sendable {
    let assets: [UniversalMediaAsset]
    let criteria: MobileLibraryFilterCriteria
    let search: String
    let collectionIDs: Set<String>?
    let collectionKind: String?
    let sortBySize: Bool
    let reviewGroups: [LibraryReviewGroup]
    let qualityAssessments: [String: QualityAssessment]
    let decisions: LibraryReviewDecisions
}

struct MobileGallerySection: Identifiable, Sendable {
    let date: Date
    let assets: [UniversalMediaAsset]
    var id: String { "\(date.timeIntervalSince1970):\(assets.first?.id ?? "")" }
}

struct MobileGalleryReviewProjection: Sendable {
    let blocks: [LibraryReviewBlock]
    let orderedAssets: [UniversalMediaAsset]
    let groups: [LibraryReviewGroup]
    let membership: [String: [LibraryReviewGroup]]
    let keeperBadges: [String: String]
    let candidatesByGroup: [String: [UniversalMediaAsset]]
}

struct MobileGalleryProjection: Sendable {
    static let empty = MobileGalleryProjection(
        visible: [],
        visibleIDs: [],
        sections: [],
        review: .empty
    )

    let visible: [UniversalMediaAsset]
    let visibleIDs: Set<String>
    let sections: [MobileGallerySection]
    let review: MobileGalleryReviewProjection
}

extension MobileGalleryReviewProjection {
    static let empty = MobileGalleryReviewProjection(
        blocks: [],
        orderedAssets: [],
        groups: [],
        membership: [:],
        keeperBadges: [:],
        candidatesByGroup: [:]
    )
}

enum MobileGalleryProjectionBuilder {
    static func build(_ input: MobileGalleryProjectionInput) -> MobileGalleryProjection? {
        let criteria = input.criteria
        let findingIDs = criteria.finding.ids(groups: input.reviewGroups, quality: input.qualityAssessments)
        let lowerDate = criteria.dateRangeEnabled ? Calendar.current.startOfDay(for: criteria.fromDate) : nil
        let upperDate = criteria.dateRangeEnabled
            ? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: criteria.toDate)) ?? criteria.toDate
            : nil
        var filtered: [UniversalMediaAsset] = []
        filtered.reserveCapacity(input.assets.count)

        for (index, asset) in input.assets.enumerated() {
            if index.isMultiple(of: 512), Task.isCancelled { return nil }
            guard
                findingIDs?.contains(asset.id) ?? true,
                criteria.media == 0 || (criteria.media == 1 ? asset.mediaKind == .image : asset.mediaKind == .video),
                criteria.albumID.isEmpty || asset.context?.albums.contains(where: { $0.id == criteria.albumID }) == true,
                !criteria.favouritesOnly || asset.isFavorite,
                criteria.showHidden || !asset.isHidden,
                collectionContains(asset, ids: input.collectionIDs, kind: input.collectionKind),
                dateMatches(asset, lower: lowerDate, upper: upperDate),
                input.search.isEmpty || SmartLibrarySearchMatcher.matches(asset: asset, query: input.search)
            else { continue }
            filtered.append(asset)
        }

        if criteria.largestFirst || input.sortBySize {
            filtered.sort {
                let leftSize = $0.byteCount ?? -1
                let rightSize = $1.byteCount ?? -1
                if leftSize != rightSize { return leftSize > rightSize }
                let leftDate = $0.context?.captureDate ?? $0.creationDate ?? .distantPast
                let rightDate = $1.context?.captureDate ?? $1.creationDate ?? .distantPast
                return leftDate == rightDate ? $0.id < $1.id : leftDate > rightDate
            }
        } else if criteria.oldestFirst {
            filtered.reverse()
        }

        if Task.isCancelled { return nil }
        let sections = criteria.finding == .all && !criteria.smartOrder
            ? makeSections(filtered, criteria: criteria, sortBySize: input.sortBySize)
            : []
        if Task.isCancelled { return nil }
        let needsReviewBlocks = criteria.finding != .all || criteria.smartOrder
        let blocks = needsReviewBlocks
            ? LibraryReviewBlock.make(
                assets: filtered,
                groups: input.reviewGroups,
                quality: input.qualityAssessments,
                smart: true
            )
            : []
        var membership: [String: [LibraryReviewGroup]] = [:]
        for group in input.reviewGroups {
            for asset in group.assets {
                membership[asset.id, default: []].append(group)
            }
        }

        return MobileGalleryProjection(
            visible: filtered,
            visibleIDs: input.reviewGroups.isEmpty ? [] : Set(filtered.map(\.id)),
            sections: sections,
            review: MobileGalleryReviewProjection(
                blocks: blocks,
                orderedAssets: criteria.finding == .all ? [] : blocks.flatMap(\.assets),
                groups: blocks.flatMap(\.groups),
                membership: membership,
                keeperBadges: input.decisions.keeperBadgeKeys(in: input.reviewGroups),
                candidatesByGroup: input.decisions.candidatesByGroup(input.reviewGroups)
            )
        )
    }

    private static func collectionContains(_ asset: UniversalMediaAsset, ids: Set<String>?, kind: String?) -> Bool {
        switch kind {
        case "Screenshots": return asset.context?.isScreenshot == true
        case "Videos by Size": return asset.mediaKind == .video
        case "Live Photos": return asset.context?.isLivePhoto == true
        default: return ids?.contains(asset.id) ?? true
        }
    }

    private static func dateMatches(_ asset: UniversalMediaAsset, lower: Date?, upper: Date?) -> Bool {
        guard let lower, let upper else { return true }
        guard let date = asset.context?.captureDate ?? asset.creationDate else { return false }
        return date >= lower && date < upper
    }

    private static func makeSections(
        _ assets: [UniversalMediaAsset],
        criteria: MobileLibraryFilterCriteria,
        sortBySize: Bool
    ) -> [MobileGallerySection] {
        guard !criteria.largestFirst, !sortBySize, criteria.grouping != 0 else {
            return [.init(date: .distantFuture, assets: assets)]
        }
        let calendar = Calendar.current
        let component: Calendar.Component = criteria.grouping == 1 ? .day : .month
        var sections: [MobileGallerySection] = []
        var sectionDate: Date?
        var sectionAssets: [UniversalMediaAsset] = []
        var currentInterval: DateInterval?
        for asset in assets {
            let rawDate = asset.context?.captureDate ?? asset.creationDate ?? .distantPast
            let date: Date
            if let currentInterval, rawDate >= currentInterval.start, rawDate < currentInterval.end {
                date = currentInterval.start
            } else {
                currentInterval = calendar.dateInterval(of: component, for: rawDate)
                date = currentInterval?.start ?? .distantPast
            }
            if let current = sectionDate, current == date {
                sectionAssets.append(asset)
            } else {
                if let sectionDate {
                    sections.append(.init(date: sectionDate, assets: sectionAssets))
                }
                sectionDate = date
                sectionAssets = [asset]
            }
        }
        if let sectionDate {
            sections.append(.init(date: sectionDate, assets: sectionAssets))
        }
        return sections
    }
}

// MARK: – Liquid Glass Filter Button

struct LiquidGlassFilterButton: View {
    let activeFilterCount: Int
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(activeFilterCount > 0 ? MobileKeptoraDesign.accent : MobileKeptoraDesign.ink)

                Text(L10n.tr("Filters"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MobileKeptoraDesign.ink)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)

                if activeFilterCount > 0 {
                    Text(verbatim: "\(activeFilterCount)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(MobileKeptoraDesign.accentFill))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: MobileKeptoraDesign.minimumTouchTarget)
            .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.85), in: Capsule())
            .glassEffect(.regular.interactive(), in: .capsule)
            .overlay {
                if activeFilterCount > 0 {
                    Capsule()
                        .strokeBorder(MobileKeptoraDesign.accent.opacity(0.70), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .frame(minWidth: MobileKeptoraDesign.minimumTouchTarget, minHeight: MobileKeptoraDesign.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("archive.filtersButton")
        .accessibilityLabel(
            activeFilterCount > 0
                ? L10n.plural("%lld active filters", activeFilterCount)
                : L10n.tr("Filters")
        )
        .accessibilityHint(L10n.tr("Double-tap to open filter criteria"))
    }
}

private struct MobileArchiveSearchField: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISearchBar {
        let searchBar = UISearchBar()
        searchBar.delegate = context.coordinator
        searchBar.searchBarStyle = .minimal
        searchBar.backgroundImage = UIImage()
        searchBar.autocapitalizationType = .none
        searchBar.autocorrectionType = .no
        searchBar.searchTextField.adjustsFontForContentSizeCategory = true
        searchBar.searchTextField.backgroundColor = .clear
        searchBar.searchTextField.accessibilityLabel = L10n.tr("Search library")
        searchBar.searchTextField.accessibilityIdentifier = "archive.search"
        searchBar.placeholder = L10n.tr("Search")
        return searchBar
    }

    func updateUIView(_ searchBar: UISearchBar, context: Context) {
        context.coordinator.parent = self
        if searchBar.text != text {
            searchBar.text = text
        }
        searchBar.searchTextField.font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: searchBar.traitCollection)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISearchBar, context _: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(MobileKeptoraDesign.minimumTouchTarget, fitted.height))
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var parent: MobileArchiveSearchField

        init(_ parent: MobileArchiveSearchField) {
            self.parent = parent
        }

        func searchBar(_ _: UISearchBar, textDidChange searchText: String) {
            parent.text = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.searchTextField.resignFirstResponder()
        }
    }
}

// MARK: – Mobile Library Filter Sheet

struct MobileLibraryFilterSheet: View {
    @Binding var criteria: MobileLibraryFilterCriteria
    let albums: [MediaAlbum]
    let scopeIDs: Set<String>
    let reviewGroups: [LibraryReviewGroup]
    let qualityAssessments: [String: QualityAssessment]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    @State private var draft: MobileLibraryFilterCriteria = MobileLibraryFilterCriteria()

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text(L10n.tr("Finding Mode"))) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(LibraryFindingFilter.allCases) { option in
                                let count = option.ids(groups: reviewGroups, quality: qualityAssessments)?.intersection(scopeIDs).count
                                Button {
                                    draft.finding = option
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(Self.shortTitle(option))
                                        if let count, count > 0 {
                                            Text(count.formatted(.number.locale(L10n.currentLocale)))
                                                .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                                        }
                                    }
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        draft.finding == option
                                            ? AnyShapeStyle(MobileKeptoraDesign.accent.opacity(reduceTransparency ? 0.28 : 0.18))
                                            : (reduceTransparency ? AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground)) : AnyShapeStyle(.ultraThinMaterial)),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().stroke(
                                            draft.finding == option
                                                ? AnyShapeStyle(MobileKeptoraDesign.accent)
                                                : (reduceTransparency ? AnyShapeStyle(Color.secondary.opacity(0.35)) : AnyShapeStyle(Color.white.opacity(colorScheme == .dark ? 0.30 : 0.65))),
                                            lineWidth: 1
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(LocalizedStringKey(option.titleKey)))
                                .accessibilityAddTraits(draft.finding == option ? .isSelected : [])
                                .accessibilityIdentifier("archive.finding." + option.rawValue)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .mobileGlassRow()

                Section(header: Text(L10n.tr("Media Type"))) {
                    Picker("Media type", selection: $draft.media) {
                        Text("All").tag(0)
                        Text("Photos").tag(1)
                        Text("Videos").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                .mobileGlassRow()

                if !albums.isEmpty {
                    Section(header: Text("Album")) {
                        Picker("Album", selection: $draft.albumID) {
                            Text("All Albums").tag("")
                            ForEach(albums) { album in
                                Text(album.title).tag(album.id)
                            }
                        }
                    }
                    .mobileGlassRow()
                }

                Section(header: Text(L10n.tr("Options"))) {
                    Toggle("Favorites Only", isOn: $draft.favouritesOnly)
                    Toggle(isOn: $draft.showHidden) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show Hidden Photos")
                            Text(L10n.tr("Photos you hid in the Photos app. They are never suggested for removal."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("filter.showHidden")
                    Toggle(isOn: $draft.smartOrder) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keep Related Shots Together")
                                .fixedSize(horizontal: false, vertical: true)
                                .layoutPriority(1)
                            Text(L10n.tr("Organizes photo series and burst sequences together."))
                                .font(.caption)
                                .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Toggle("Oldest First", isOn: $draft.oldestFirst)
                    Toggle("Largest First", isOn: $draft.largestFirst)
                    Picker("Group by", selection: $draft.grouping) {
                        Text("All Items").tag(0)
                        Text("Day").tag(1)
                        Text("Month").tag(2)
                    }
                }
                .mobileGlassRow()

                Section(header: Text("Date Range")) {
                    Toggle("Filter by Date", isOn: $draft.dateRangeEnabled)
                    if draft.dateRangeEnabled {
                        DatePicker("From", selection: $draft.fromDate, in: ...draft.toDate, displayedComponents: .date)
                        DatePicker("To", selection: $draft.toDate, in: draft.fromDate..., displayedComponents: .date)
                    }
                }
                .mobileGlassRow()

                Section {
                    Button(role: .destructive) {
                        draft.reset()
                    } label: {
                        HStack {
                            Spacer()
                            Text("Reset Filters")
                            Spacer()
                        }
                    }
                    .accessibilityIdentifier("archive.resetFilters")
                }
                .mobileGlassRow()
            }
            .scrollContentBackground(.hidden)
            .background(MobileAuroraBackground())
            .navigationTitle(L10n.tr("Filters"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Apply")) {
                        criteria = draft
                        dismiss()
                    }
                    .bold()
                    .accessibilityIdentifier("archive.filterSheet.done")
                }
            }
            .onAppear {
                draft = criteria
            }
        }
    }

    private static func shortTitle(_ option: LibraryFindingFilter) -> LocalizedStringKey {
        switch option {
        case .all: return "All"
        case .copies: return "Copies"
        case .verySimilar: return "Very Similar"
        case .bursts: return "Bursts"
        case .review: return "Review"
        }
    }
}

// MARK: – Main Library View

struct MobileLibraryView: View {
    /// iOS 26+ toolbars already draw a glass circle around each item; a circled glyph would draw a second ring.
    private static var toolbarOptionsSymbol: String {
        if #available(iOS 26.0, *) { return "ellipsis" }
        return "ellipsis.circle"
    }
    @EnvironmentObject private var store: MobileKeptoraStore
    @EnvironmentObject private var purchase: MobilePurchaseController
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var visibleAnchor: String?
    @State private var filterCriteria = MobileLibraryFilterCriteria()
    @State private var isFilterSheetPresented = false
    @State private var search = ""
    @State private var debouncedSearch = ""
    @State private var cloudScan = false
    @State private var sources = false
    @State private var pendingFolderPicker = false
    @State private var reviewSelection = false
    @State private var previewAsset: UniversalMediaAsset?
    @State private var isSwipeCleanPresented = false
    @State private var swipeCleanStartingIndex = 0
    @State private var galleryProjection = MobileGalleryProjection.empty
    /// Bumped each time a new projection is shown; the UIKit grid rebuilds its structure only then.
    @State private var galleryProjectionVersion = 0
    @State private var appliedProjectionRequest: MobileGalleryProjectionRequest?

    private var galleryProjectionRequest: MobileGalleryProjectionRequest {
        MobileGalleryProjectionRequest(revision: store.galleryRevision, criteria: filterCriteria, search: debouncedSearch)
    }

    private var isProjectionCurrent: Bool { appliedProjectionRequest == galleryProjectionRequest }
    /// True when the shown projection matches the user's filters and search. Scan results
    /// only change the revision; the previous projection stays visible and usable until the
    /// new one is ready, instead of locking or blanking the gallery every second.
    private var isProjectionFilterCurrent: Bool {
        guard let applied = appliedProjectionRequest else { return false }
        let request = galleryProjectionRequest
        return applied.criteria == request.criteria && applied.search == request.search
    }
    private var visible: [UniversalMediaAsset] { galleryProjection.visible }
    private var sections: [MobileGallerySection] { galleryProjection.sections }
    private var reviewProjection: MobileGalleryReviewProjection { galleryProjection.review }

    private func updateGalleryProjection(for request: MobileGalleryProjectionRequest) async {
        let input = MobileGalleryProjectionInput(
            assets: store.scopedAssets,
            criteria: request.criteria,
            search: request.search,
            collectionIDs: store.libraryCollectionIDs,
            collectionKind: store.libraryCollectionKind,
            sortBySize: store.libraryCollectionSortBySize,
            reviewGroups: store.reviewGroups,
            qualityAssessments: store.qualityAssessments,
            decisions: store.decisions
        )
        let worker = Task.detached(priority: .userInitiated) {
            MobileGalleryProjectionBuilder.build(input)
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard let result, !Task.isCancelled, request == galleryProjectionRequest else { return }
        galleryProjection = result
        galleryProjectionVersion &+= 1
        appliedProjectionRequest = request
    }

    var body: some View {
        Group {
            if showsGalleryGrid {
                galleryGrid
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        libraryContent
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 16)
                }
                .refreshable { await store.loadCatalogue() }
            }
        }
        .task(id: galleryProjectionRequest) {
            await updateGalleryProjection(for: galleryProjectionRequest)
        }
        .background {
            MobileAuroraBackground()
        }
        .overlay(alignment: .top) {
            if !isProjectionCurrent {
                ProgressView().padding(8)
            }
        }
        .navigationTitle(store.libraryCollectionKind.map { L10n.tr(String.LocalizationValue($0)) } ?? store.libraryCollectionTitle ?? L10n.tr("Photo Library"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button("Sources") { sources = true }
                    Button("Settings", systemImage: "gearshape") { store.present(.settings) }.accessibilityIdentifier("ios.library.settings")
                    Button("Refresh Library", systemImage: "arrow.clockwise") { Task { await store.loadCatalogue() } }
                } label: { Image(systemName: Self.toolbarOptionsSymbol).frame(minWidth: 44, minHeight: 44) }
                .accessibilityLabel("Library options").accessibilityIdentifier("ios.library.options")
            }
            ToolbarItem(placement: .topBarTrailing) {
                if purchase.isUnlocked {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(typeSize.isAccessibilitySize ? .title3.weight(.bold) : .caption.weight(.bold))
                            .foregroundStyle(MobileKeptoraDesign.accent)
                        if !typeSize.isAccessibilitySize {
                            Text("PRO")
                                .font(.callout.weight(.bold))
                                .foregroundStyle(MobileKeptoraDesign.ink)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .overlay(Capsule().strokeBorder(MobileKeptoraDesign.accent.opacity(0.55), lineWidth: 1))
                    .accessibilityLabel("Keptora Pro Unlocked")
                    .accessibilityIdentifier("ios.topbar.proBadge")
                } else {
                    Button {
                        store.present(.paywall)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(typeSize.isAccessibilitySize ? .title3.weight(.bold) : .callout.weight(.bold))
                            if !typeSize.isAccessibilitySize {
                                Text("PRO")
                                    .font(.callout.weight(.bold))
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(MobileKeptoraDesign.brandGradient, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Unlock Keptora Pro")
                    .accessibilityIdentifier("ios.topbar.proButton")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !store.selectedLibraryIDs.isEmpty || store.canUndoLibrarySelection {
                selectionBar
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottom)))
            }
        }
        .animation(.snappy(duration: 0.28), value: store.selectedLibraryIDs.isEmpty && !store.canUndoLibrarySelection)
        .confirmationDialog("Download cloud originals?", isPresented: $cloudScan) {
            Button("Download and Scan") { store.startScan(allowNetwork: true) }
        } message: { Text("This may use network data and device storage. You can cancel the scan at any time.") }
        .sheet(isPresented: $sources, onDismiss: { if pendingFolderPicker { pendingFolderPicker = false; store.present(.filePicker) } }) {
            NavigationStack {
                MobileSourceLibraryView(onChooseFolder: { pendingFolderPicker = true; sources = false })
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { sources = false } } }
            }
        }
        .sheet(isPresented: $reviewSelection) { MobileSelectionReviewSheet() }
        .fullScreenCover(isPresented: $isSwipeCleanPresented) {
            MobileSwipeCleanView(
                assets: swipeCleanStartingIndex < visible.count ? Array(visible[swipeCleanStartingIndex...]) : visible
            )
        }
        .fullScreenCover(item: $previewAsset) { asset in
            MobileFullAssetViewer(
                asset: asset,
                sourceLabel: store.sourceLabel(asset),
                isSelected: store.selectedLibraryIDs.contains(asset.id),
                onToggleSelection: { store.toggleLibrarySelection(asset) },
                onDismiss: { previewAsset = nil }
            )
        }
        .sheet(isPresented: $isFilterSheetPresented) {
            MobileLibraryFilterSheet(
                criteria: $filterCriteria,
                albums: store.albums,
                scopeIDs: store.scopedAssetIDs,
                reviewGroups: store.reviewGroups,
                qualityAssessments: store.qualityAssessments
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: store.scanSourceSelection) { _, _ in filterCriteria.reset(); search = "" }
        .onChange(of: store.connectedFolders) { _, _ in filterCriteria.albumID = ""; filterCriteria.media = 0; search = ""; filterCriteria.dateRangeEnabled = false; filterCriteria.favouritesOnly = false }
        .onChange(of: store.source) { _, _ in filterCriteria.dateRangeEnabled = false; filterCriteria.albumID = ""; search = "" }
        .onChange(of: store.libraryCollectionIDs) { _, ids in
            if ids != nil { filterCriteria.albumID = ""; search = ""; filterCriteria.media = 0; filterCriteria.favouritesOnly = false; filterCriteria.dateRangeEnabled = false; filterCriteria.largestFirst = false }
        }
        .sensoryFeedback(.selection, trigger: store.selectedLibraryIDs.count)
        .sensoryFeedback(.impact(weight: .medium), trigger: store.decisions)
        .alert("Photos Access Needed", isPresented: Binding(get: { store.isShowingPhotosPermissionHelp && !sources }, set: { if !$0 { DispatchQueue.main.async { store.isShowingPhotosPermissionHelp = false } } })) {
            if store.canOpenPhotosSettings { Button("Open Settings") { store.openPhotosSettings() }.accessibilityIdentifier("ios.photosPermission.openSettings") }
            Button("Not Now", role: .cancel) { /* the binding hides the alert */ }.accessibilityIdentifier("ios.photosPermission.notNow")
        } message: { Text(store.photosPermissionHelpMessage) }
        .task(id: search) {
            if search.isEmpty {
                debouncedSearch = ""
                return
            }
            do {
                try await Task.sleep(nanoseconds: 120_000_000)
                debouncedSearch = search
            } catch {
                // Cancelled by a newer keystroke; that task applies its own search.
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ios.page.archive")
    }

    // MARK: UIKit gallery grid

    private enum GalleryMode: Int { case review, blocks, dates }

    private var galleryMode: GalleryMode {
        if filterCriteria.finding != .all { return .review }
        return filterCriteria.smartOrder ? .blocks : .dates
    }

    /// Same conditions under which `libraryContent` shows one of the photo grids.
    private var showsGalleryGrid: Bool {
        store.source != .none && store.catalogueError == nil && !(store.isLoadingCatalogue && store.assets.isEmpty)
            && !store.selectedSourceIDs.isEmpty
    }

    private var galleryStructureVersion: Int {
        var hasher = Hasher()
        hasher.combine(galleryProjectionVersion)
        hasher.combine(galleryMode.rawValue)
        hasher.combine(visible.isEmpty)
        hasher.combine(isProjectionFilterCurrent)
        hasher.combine(store.scanState.isScanning || store.isAnalyzing)
        return hasher.finalize()
    }

    /// Gallery block title: large label with a quiet item count, like Photos' section headers.
    private static func blockTitle(_ title: LocalizedStringKey, count: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(MobileKeptoraDesign.ink)
            if let count, count > 0 {
                Text(count.formatted(.number.locale(L10n.currentLocale)))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(MobileKeptoraDesign.secondaryInk)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private static func dateBlockID(_ section: MobileGallerySection) -> String {
        "date:\(section.id)"
    }

    /// SwiftUI rows hosted inside UIKit do not inherit environment objects.
    private func hosted<Content: View>(_ content: Content) -> AnyView {
        AnyView(content.environmentObject(store).environmentObject(purchase))
    }

    private func smartOrderedEntries(projection: MobileGalleryReviewProjection) -> [MobileGalleryEntry] {
        var seen = Set<String>()
        var entries: [MobileGalleryEntry] = []
        for block in projection.blocks {
            for asset in block.assets where seen.insert(asset.id).inserted {
                entries.append(MobileGalleryEntry(
                    asset: asset,
                    groups: projection.membership[asset.id] ?? [],
                    keeperBadge: projection.keeperBadges[asset.id]
                ))
            }
        }
        return entries
    }

    private var galleryGrid: some View {
        let projection = reviewProjection
        let sections = self.sections
        let visibleIDs = galleryProjection.visibleIDs
        let mode = galleryMode
        let visibleAssets = visible
        let showGroupFooters = filterCriteria.finding == .verySimilar || filterCriteria.finding == .bursts
        let showKeepOnTile = filterCriteria.finding == .verySimilar || filterCriteria.finding == .bursts || filterCriteria.finding == .review
        return MobileGalleryCollectionView(
            top: { hosted(catalogueHeader) },
            blocks: {
                if visibleAssets.isEmpty {
                    return [MobileGalleryBlock(id: "empty-state", hasHeader: true, entries: [], footerIDs: [])]
                }
                switch mode {
                case .review:
                    return [MobileGalleryBlock(
                        id: "review", hasHeader: true,
                        entries: projection.orderedAssets.map { MobileGalleryEntry(asset: $0, groups: projection.membership[$0.id] ?? [], keeperBadge: projection.keeperBadges[$0.id]) },
                        footerIDs: showGroupFooters ? projection.groups.map(\.id) : [])]
                case .blocks:
                    let entries = smartOrderedEntries(projection: projection)
                    return entries.isEmpty ? [] : [MobileGalleryBlock(id: "smart", hasHeader: false, entries: entries, footerIDs: [])]
                case .dates:
                    return MobileGalleryBlock.dateSections(sections)
                }
            },
            structureVersion: galleryStructureVersion,
            blockHeader: { blockID in
                if blockID == "empty-state" {
                    return hosted(emptyGalleryState.padding(.vertical, 24).frame(maxWidth: .infinity))
                }
                switch mode {
                case .review:
                    return hosted(Self.blockTitle(LocalizedStringKey(filterCriteria.finding.titleKey), count: projection.orderedAssets.count))
                case .blocks:
                    return AnyView(EmptyView())
                case .dates:
                    guard let section = sections.first(where: { Self.dateBlockID($0) == blockID }) else { return AnyView(EmptyView()) }
                    return hosted(sectionHeader(section).padding(.top, 10).padding(.bottom, 4)
                        .frame(maxWidth: .infinity, alignment: .leading))
                }
            },
            footer: { blockID, groupID in
                guard showGroupFooters else { return AnyView(EmptyView()) }
                let groups = projection.groups
                guard let group = groups.first(where: { $0.id == groupID }) else { return AnyView(EmptyView()) }
                let candidates = (projection.candidatesByGroup[group.id] ?? []).filter { visibleIDs.contains($0.id) }
                return hosted(groupActions(group, candidates: candidates)
                    .frame(maxWidth: .infinity, alignment: .leading))
            },
            minimumCellWidth: typeSize.isAccessibilitySize ? 150 : 106,
            cellContext: MobileGalleryCellContext(
                selectedIDs: store.selectedLibraryIDs,
                protectedIDs: store.decisions.protectedIDs,
                quality: store.qualityAssessments,
                showKeepActionOnTile: showKeepOnTile,
                isBusy: store.scanState.isScanning || store.isAnalyzing,
                isCleaningUp: store.isCleaningUp,
                sourceLabel: { store.sourceLabel($0) }
            ),
            actions: MobileGalleryActions(
                toggleSelection: { asset in
                    MobileTips.recordSelectionChange()
                    store.toggleLibrarySelection(asset)
                },
                selectFromMenu: { asset in
                    PreviewPhotoTip().invalidate(reason: .actionPerformed)
                    MobileTips.recordSelectionChange()
                    store.toggleLibrarySelection(asset)
                },
                keep: { asset, groups in store.keep(asset, in: groups) },
                showLarge: { asset in previewAsset = asset },
                swipeCleanFrom: { asset in
                    swipeCleanStartingIndex = visibleAssets.firstIndex(where: { $0.id == asset.id }) ?? 0
                    isSwipeCleanPresented = true
                },
                unprotectAndSelect: { asset in
                    MobileTips.recordSelectionChange()
                    store.unprotectAndSelect(asset)
                },
                toggleProtection: { asset in store.toggleProtection(asset) },
                protectGroup: { group in store.protect(group) },
                refresh: { await store.loadCatalogue() }
            )
        )
    }

    @ViewBuilder private var emptyGalleryState: some View {
        if !isProjectionFilterCurrent && store.assets.isEmpty {
            ProgressView("Updating gallery…").frame(maxWidth: .infinity, minHeight: 160)
        } else if store.scanState.isScanning || store.isAnalyzing {
            Text("Results appear as they become available.")
                .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                .multilineTextAlignment(.center)
                .padding(.vertical, 24)
        } else {
            ContentUnavailableView {
                Label(search.isEmpty ? "No items in this view" : "No results for \"\(search)\"", systemImage: search.isEmpty ? "photo" : "magnifyingglass")
            } description: {
                Text(search.isEmpty ? "Change the filters or choose another source." : "Check the spelling or try searching another camera or date.")
            } actions: {
                if !search.isEmpty {
                    Button("Clear Search") { search = "" }.buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent))
                }
                Button("Reset Filters") { resetFilters() }.buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent)).accessibilityIdentifier("archive.resetFilters")
            }
        }
    }

    @ViewBuilder private var libraryContent: some View {
        if store.source == .none {
            welcome
        } else {
            catalogueHeader
            if let error = store.catalogueError {
                ContentUnavailableView {
                    Label("Library could not be loaded", systemImage: "exclamationmark.triangle")
                } description: { Text(error) } actions: {
                    Button("Try Again") { Task { await store.loadCatalogue() } }.buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent))
                }
            } else if store.isLoadingCatalogue && store.assets.isEmpty {
                ProgressView("Loading your library…").frame(maxWidth: .infinity, minHeight: 180)
            } else if store.selectedSourceIDs.isEmpty {
                ContentUnavailableView {
                    Label("Select at least one source", systemImage: "checklist")
                } description: { Text("Open Sources and select at least one source.") }
                actions: { Button("Sources") { sources = true }.buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent)) }
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image("onboarding_privacy").resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 22)).accessibilityHidden(true)
            Text("Your Photos").font(.largeTitle.bold())
            Text("Browse every photo, select what you no longer need, and review before removing anything.").foregroundStyle(MobileKeptoraDesign.secondaryInk)
            Button("Open Photos") { Task { await store.connectPhotos() } }
                .accessibilityIdentifier("library.source.photos")
                .buttonStyle(MobilePrimaryButtonStyle(fillsWidth: true))
            Button("Choose a Folder") { store.present(.filePicker) }.accessibilityIdentifier("library.source.files").buttonStyle(MobileActionButtonStyle(fillsWidth: true))
            Text("Private processing on your device. No account required.").font(.footnote).foregroundStyle(MobileKeptoraDesign.secondaryInk)
        }.padding(8)
    }

    private var searchField: some View {
        MobileArchiveSearchField(text: $search)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
            .background(MobileKeptoraDesign.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(MobileKeptoraDesign.hairline, lineWidth: 1).allowsHitTesting(false))
    }

    // Header: one status card, one liquid glass filter button, and active filter chips only when active.
    private var catalogueHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchField
            statusCard
            if store.authorization == .limited {
                limitedAccessBanner
            }
            filterBar
            if hasActiveFilters {
                activeFilterChips
            }
            if filterCriteria.finding == .copies {
                exactBatchSelection
            }
            if filterCriteria.finding == .verySimilar || filterCriteria.finding == .review {
                similarBatchSelection
            }
            if hasActiveFilters && filterCriteria.finding == .all { selectListButton }
            attentionRows
            TipView(PreviewPhotoTip())
        }
    }

    private var filterBar: some View {
        GlassEffectContainer(spacing: 8) {
            if typeSize.isAccessibilitySize {
                // Side by side, large titles break mid-word; give each chip the full width.
                VStack(alignment: .leading, spacing: 8) { filterChips; resetFiltersButton }
            } else {
                // Chip titles never wrap ("Fil-ters"); Reset Filters moves to its own line when the row is full.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { filterChips; Spacer(minLength: 8); resetFiltersButton }
                    VStack(alignment: .leading, spacing: 4) { HStack(spacing: 8) { filterChips }; resetFiltersButton }
                }
            }
        }
    }

    @ViewBuilder private var filterChips: some View {
        LiquidGlassFilterButton(activeFilterCount: filterCriteria.activeFilterBadgeCount) {
            isFilterSheetPresented = true
        }
        if !visible.isEmpty {
            Button {
                swipeCleanStartingIndex = 0
                isSwipeCleanPresented = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "hand.draw.fill")
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    Text(L10n.tr("Swipe Clean"))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                }
                .foregroundStyle(MobileKeptoraDesign.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: MobileKeptoraDesign.minimumTouchTarget)
                .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.85), in: Capsule())
                .glassEffect(.regular.interactive(), in: .capsule)
                .overlay {
                    Capsule()
                        .strokeBorder(MobileKeptoraDesign.accent.opacity(0.60), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("archive.swipeClean")
        }
    }

    @ViewBuilder private var resetFiltersButton: some View {
        if hasActiveFilters {
            Button(action: resetFilters) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(.caption, design: .rounded).weight(.semibold))
                    Text(L10n.tr("Reset Filters"))
                        .font(.system(.caption, design: .rounded).weight(.semibold))
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                }
                .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                .padding(.horizontal, 10)
                .frame(minWidth: MobileKeptoraDesign.minimumTouchTarget, minHeight: MobileKeptoraDesign.minimumTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("Reset Filters"))
            .accessibilityHint(L10n.tr("Clears active filters and restores full list view"))
            .accessibilityIdentifier("archive.resetFilters")
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 10))) {
                VStack(alignment: .leading, spacing: 2) {
                    Button { sources = true } label: {
                        HStack(spacing: 4) {
                            Text(store.connectedSources.filter { store.selectedSourceIDs.contains($0.id) }.map(\.localizedScanTitle).joined(separator: " · "))
                                .font(typeSize.isAccessibilitySize ? .body.weight(.semibold) : .subheadline.weight(.semibold))
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                                .accessibilityHidden(true)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // Combining the children drops the button role; keep it so VoiceOver (and UI tests) see a button.
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { sources = true }
                    .accessibilityLabel(Text("Sources"))
                    .accessibilityValue(Text(
                        store.connectedSources
                            .filter { store.selectedSourceIDs.contains($0.id) }
                            .map(\.localizedScanTitle)
                            .joined(separator: ", ") + ", "
                            + L10n.format("%lld selected", store.selectedSourceIDs.count)
                    ))
                    .accessibilityIdentifier("archive.sourcesSummary")
                    catalogueCount
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) { scanButtons }
                    .disabled(store.isCleaningUp || store.isLoadingCatalogue)
            }
            if case .scanning(let processed, let total, let current) = store.scanState {
                ProgressView(value: Double(processed), total: Double(max(total, 1)))
                    .accessibilityIdentifier("archive.scanProgress")
                    .accessibilityValue(Text("\(current): \(processed) of \(total)"))
                Text("Scanning your photos. You can select ready results.")
                    .font(.caption)
                    .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                    .accessibilityIdentifier("archive.scanStatus")
            } else if store.isAnalyzing {
                Text("Scanning your photos. You can select ready results.").font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk)
            } else if case .paused = store.scanState {
                Text("Scan paused.").font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk)
            } else if store.scanState == .completed && store.sessionProgress.isComplete {
                scanResults
            }
        }
        .padding(14)
        .keptoraMobileGlass(cornerRadius: 18, tint: MobileKeptoraDesign.accent)
    }

    private var scanResults: some View {
        let summary = store.suggestionSummary
        let scope = store.scopedAssetIDs
        let extraCopies = summary.exactCopies
        let extraBytes = summary.exactBytes
        let similarCandidates = summary.similar
        let similarBytes = summary.similarBytes
        let anyFinding = summary.hasFindings
        let allCandidates = summary.allCandidates
        let selected = store.selectedLibraryIDs
        let allRemaining = allCandidates.reduce(0) { selected.contains($1.id) ? $0 : $0 + 1 }
        return VStack(alignment: .leading, spacing: 8) {
            Label("Scan complete. Choose what to keep.", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk)
            if !anyFinding {
                Text("No copies or similar photos found.").font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk)
            }
            if !extraCopies.isEmpty {
                let copiesLabel = extraBytes > 0
                    ? L10n.format("Extra copies: %lld · %@", extraCopies.count, ByteCountFormatter.string(fromByteCount: extraBytes, countStyle: .file))
                    : L10n.format("Extra copies: %lld", extraCopies.count)
                Button { filterCriteria.finding = .copies } label: {
                    HStack {
                        Label(copiesLabel, systemImage: "square.on.square")
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }.frame(maxWidth: .infinity, minHeight: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(MobileKeptoraDesign.accent)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("archive.results.copies")
            }
            if !similarCandidates.isEmpty {
                let similarLabel = similarBytes > 0
                    ? L10n.format("Similar photos: %lld · %@", similarCandidates.count, ByteCountFormatter.string(fromByteCount: similarBytes, countStyle: .file))
                    : L10n.format("Similar photos: %lld", similarCandidates.count)
                Button { filterCriteria.finding = .verySimilar } label: {
                    HStack {
                        Label(similarLabel, systemImage: "photo.stack")
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }.frame(maxWidth: .infinity, minHeight: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(MobileKeptoraDesign.accent)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("archive.results.similar")
            }
            if allRemaining > 0 {
                Button {
                    if !store.selectAllSuggestions(isUnlocked: purchase.isUnlocked, visibleIDs: scope) {
                        store.requireProUnlock {
                            _ = store.selectAllSuggestions(isUnlocked: purchase.isUnlocked, visibleIDs: scope)
                        }
                    }
                } label: {
                    Label(L10n.format("Select All Suggestions (%lld)", allRemaining), systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(MobilePrimaryButtonStyle(fillsWidth: true))
                .accessibilityIdentifier("archive.results.selectAllSuggestions")
            } else if !allCandidates.isEmpty {
                Label(L10n.format("All Suggestions Selected (%lld)", allCandidates.count), systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MobileKeptoraDesign.mint)
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("archive.results.allSuggestionsSelected")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("archive.results")
    }

    @ViewBuilder private var scanButtons: some View {
        if store.scanState.isScanning || store.isAnalyzing {
            Button("Pause Scan") { store.suspendScanForBackground() }.buttonStyle(.glass)
            Menu { Button("Cancel Scan") { store.cancelScan() } } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Scan Options")
        } else if store.scanState == .paused {
            Button("Resume Scan") { store.startScan(allowNetwork: store.lastScanAllowedNetwork) }
                .buttonStyle(.glassProminent).disabled(!store.canScanSelectedSources)
        } else {
            if store.scanState == .completed {
                Button("Scan Again") { store.startScan() }
                    .buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent))
                    .accessibilityIdentifier("archive.scanAll").disabled(!store.canScanSelectedSources)
            } else {
                Button("Start Scan") { store.startScan() }.buttonStyle(.glassProminent)
                    .accessibilityIdentifier("archive.scanAll").disabled(!store.canScanSelectedSources)
            }
            if store.skippedCloudItems > 0 {
                Menu { Button("Include Cloud Originals") { cloudScan = true } } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Scan Options").disabled(!store.canScanSelectedSources)
            }
        }
    }

    private var catalogueCount: some View {
        HStack {
            Text(L10n.plural("In this list: %lld items", visible.count))
                .font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk).accessibilityIdentifier("archive.visibleCount")
                .contentTransition(.numericText())
                .animation(.snappy, value: visible.count)
            if store.isLoadingCatalogue { ProgressView() }
        }
    }

    private var selectListButton: some View {
        Button { bulkSelect(visible) } label: { Text(L10n.format("Select This List (%lld)", visible.count)) }
            .buttonStyle(.glass)
            // Until the filtered projection is rebuilt, `visible` still holds the previous, wider list.
            .disabled(visible.isEmpty || store.isCleaningUp || !isProjectionFilterCurrent).accessibilityIdentifier("archive.selectAll")
    }

    private func bulkSelect(_ items: [UniversalMediaAsset]) {
        if !store.bulkSelectLibraryItems(items, isUnlocked: purchase.isUnlocked) {
            store.requireProUnlock { _ = store.bulkSelectLibraryItems(items, isUnlocked: purchase.isUnlocked) }
        }
    }

    private var activeFilterChips: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
            if filterCriteria.finding != .all {
                filterChip(Self.shortTitle(filterCriteria.finding), id: "finding") {
                    filterCriteria.finding = .all
                }
            }
            if filterCriteria.media != 0 {
                filterChip(L10n.tr(filterCriteria.media == 1 ? "Photos" : "Videos"), id: "media") {
                    filterCriteria.media = 0
                }
            }
            if !filterCriteria.albumID.isEmpty {
                filterChip(store.albums.first { $0.id == filterCriteria.albumID }?.title ?? L10n.tr("Album"), id: "album") {
                    filterCriteria.albumID = ""
                }
            }
            if filterCriteria.favouritesOnly {
                filterChip(L10n.tr("Favorites Only"), id: "favorites") {
                    filterCriteria.favouritesOnly = false
                }
            }
            if filterCriteria.showHidden {
                filterChip(L10n.tr("Hidden Photos"), id: "hidden") {
                    filterCriteria.showHidden = false
                }
            }
            if filterCriteria.dateRangeEnabled {
                filterChip(L10n.tr("Date Range"), id: "date") {
                    filterCriteria.dateRangeEnabled = false
                }
            }
            if !search.isEmpty {
                filterChip(L10n.format("Search: %@", search), id: "search") {
                    search = ""
                }
            }
            if filterCriteria.largestFirst || store.libraryCollectionSortBySize {
                filterChip(L10n.tr("Largest First"), id: "size") {
                    filterCriteria.largestFirst = false
                    store.libraryCollectionSortBySize = false
                }
            }
            if filterCriteria.oldestFirst {
                filterChip(L10n.tr("Oldest First"), id: "oldest") {
                    filterCriteria.oldestFirst = false
                }
            }
            if store.libraryCollectionIDs != nil {
                filterChip(store.libraryCollectionTitle ?? L10n.tr("Suggestions"), id: "collection") {
                    store.libraryCollectionIDs = nil
                    store.libraryCollectionTitle = nil
                    store.libraryCollectionKind = nil
                    store.libraryCollectionSortBySize = false
                }
            }
        }
    }

    private var hasActiveFilters: Bool {
        filterCriteria.hasActiveFilters || !search.isEmpty || store.libraryCollectionSortBySize || store.libraryCollectionIDs != nil
    }

    private func filterChip(_ title: String, id: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "xmark.circle.fill")
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minWidth: 44, minHeight: 44)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(MobileKeptoraDesign.accent.opacity(0.55), lineWidth: 1).allowsHitTesting(false))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(L10n.format("Remove Filter: %@", title)))
        .accessibilityIdentifier("archive.filter.remove." + id)
    }

    private func resetFilters() {
        filterCriteria.reset()
        search = ""
        store.libraryCollectionIDs = nil
        store.libraryCollectionTitle = nil
        store.libraryCollectionKind = nil
        store.libraryCollectionSortBySize = false
    }

    private static func shortTitle(_ option: LibraryFindingFilter) -> String {
        switch option {
        case .all: return L10n.tr("All")
        case .copies: return L10n.tr("Copies")
        case .verySimilar: return L10n.tr("Very Similar")
        case .bursts: return L10n.tr("Bursts")
        case .review: return L10n.tr("Review")
        }
    }

    @ViewBuilder private var attentionRows: some View {
        if let error = store.similarityError ?? store.videoSimilarityError {
            Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(MobileKeptoraDesign.warning)
        }
        if store.skippedCloudItems > 0 {
            Text(L10n.plural("%lld originals could not be analyzed. They remain in the library.", store.skippedCloudItems)).font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk)
        }
        if store.scanState == .completed && store.sessionProgress.isFinished && !store.sessionProgress.isComplete {
            Label("Analysis partially completed. Some items need attention.", systemImage: "exclamationmark.triangle").font(.caption)
        }
        if !store.analysisIssues.isEmpty {
            DisclosureGroup("Items needing attention") {
                ForEach(AnalysisIssueReason.allCases, id: \.rawValue) { reason in
                    let count = Set(store.analysisIssues.filter { $0.reason == reason }.map(\.assetID)).count
                    if count > 0 { HStack { Text(LocalizedStringKey(reason.titleKey)); Spacer(); Text(count.formatted()) }.font(.caption) }
                }
            }
        }
        if store.authorization == .limited {
            Button("Limited Photos access · Manage Access") { store.manageLimitedPhotosAccess() }.buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent))
        }
    }

    private var exactBatchSelection: some View {
        let scope = galleryProjection.visibleIDs
        let candidates = store.suggestionSummary.exactCopies.filter { scope.contains($0.id) }
        let remaining = candidates.filter { !store.selectedLibraryIDs.contains($0.id) }.count
        return Group {
            if !candidates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        if !store.selectExactSuggestions(isUnlocked: purchase.isUnlocked, visibleIDs: scope) {
                            store.requireProUnlock {
                                _ = store.selectExactSuggestions(isUnlocked: purchase.isUnlocked, visibleIDs: scope)
                            }
                        }
                    } label: {
                        if remaining == 0 { Text("Extra Copies Selected") }
                        else { Text(L10n.format("Select Extra Copies (%lld)", remaining)) }
                    }.buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent)).disabled(remaining == 0)
                        .accessibilityIdentifier("archive.selectExtraCopies")
                    Text("Items suggested to keep and protected items stay unselected.").font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                }
            }
        }.disabled(store.isCleaningUp || store.isLoadingCatalogue || store.scanState.isScanning || store.isAnalyzing)
    }

    private var similarBatchSelection: some View {
        let scope = galleryProjection.visibleIDs
        let candidates = store.suggestionSummary.similar.filter { scope.contains($0.id) }
        let remaining = candidates.filter { !store.selectedLibraryIDs.contains($0.id) }.count
        return Group {
            if !candidates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        if !store.selectSimilarSuggestions(isUnlocked: purchase.isUnlocked, visibleIDs: scope) {
                            store.requireProUnlock {
                                _ = store.selectSimilarSuggestions(isUnlocked: purchase.isUnlocked, visibleIDs: scope)
                            }
                        }
                    } label: {
                        if remaining == 0 { Text("Similar Photos Selected") }
                        else { Text(L10n.format("Select Similar Photos (%lld)", remaining)) }
                    }.buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent)).disabled(remaining == 0)
                        .accessibilityIdentifier("archive.selectSimilarPhotos")
                    Text("Items suggested to keep and protected items stay unselected.").font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                }
            }
        }.disabled(store.isCleaningUp || store.isLoadingCatalogue || store.scanState.isScanning || store.isAnalyzing)
    }

    private func sectionHeader(_ section: MobileGallerySection) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MobileKeptoraDesign.actionSpacing) { sectionHeaderContents(section) }
            VStack(alignment: .leading, spacing: MobileKeptoraDesign.stackedActionSpacing) { sectionHeaderContents(section) }
        }
    }

    @ViewBuilder private func sectionHeaderContents(_ section: MobileGallerySection) -> some View {
        Text(section.date == .distantFuture ? L10n.tr(filterCriteria.largestFirst || store.libraryCollectionSortBySize ? "Largest First" : "All Items") : section.date == .distantPast ? L10n.tr("Date unknown") : (filterCriteria.grouping == 1 ? section.date.formatted(Date.FormatStyle(date: .complete, time: .omitted, locale: L10n.currentLocale)) : section.date.formatted(.dateTime.locale(L10n.currentLocale).month(.wide).year())))
            .font(.headline)
        Button(section.date == .distantFuture ? "Select All in This View" : filterCriteria.grouping == 1 ? "Select Day" : "Select Month") { bulkSelect(section.assets) }
            .buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent))
    }

    private func cell(_ asset: UniversalMediaAsset, groups: [LibraryReviewGroup] = [], keeperBadge: String? = nil, showsKeepButton: Bool = false) -> some View {
        let selected = store.selectedLibraryIDs.contains(asset.id)
        let kept = !selected && keeperBadge != nil
        let keeperLabel = keeperBadge ?? "Suggested Keep"
        var spoken = [asset.displayName, store.sourceLabel(asset)]
        if asset.mediaKind == .video { spoken.append(asset.formattedDuration) }
        if let finding = store.qualityAssessments[asset.id]?.findings.first { spoken.append(L10n.tr(String.LocalizationValue(finding.titleKey))) }
        if kept { spoken.append(L10n.tr(String.LocalizationValue(keeperLabel))) }
        if store.decisions.protectedIDs.contains(asset.id) { spoken.append(L10n.tr("Protected")) }

        return ZStack(alignment: .bottomLeading) {
            Button {
                MobileTips.recordSelectionChange()
                store.toggleLibrarySelection(asset)
            } label: {
                selectionThumbnail(asset, selected: selected, keeperLabel: kept ? keeperLabel : nil)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spoken.joined(separator: ", "))
            .accessibilityValue(Text(selected ? LocalizedStringKey("Selected") : LocalizedStringKey("Not selected")))
            .accessibilityHint(L10n.tr("Tap to change selection"))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("archive.asset.\(asset.id)")

            if !groups.isEmpty && !kept && showsKeepButton {
                Button {
                    store.keep(asset, in: groups)
                } label: {
                    Image(systemName: "star.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.black.opacity(0.68), in: Circle())
                        .overlay(Circle().stroke(MobileKeptoraDesign.mint.opacity(0.60), lineWidth: 0.8))
                        .frame(minWidth: MobileKeptoraDesign.minimumTouchTarget, minHeight: MobileKeptoraDesign.minimumTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.scanState.isScanning || store.isAnalyzing)
                .accessibilityLabel(LocalizedStringKey("Keep This"))
                .accessibilityIdentifier("archive.keep.\(asset.id)")
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(minWidth: 0, maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .clipped()
        .disabled(store.isCleaningUp)
        .contextMenu {
            Button(LocalizedStringKey("View Large"), systemImage: "arrow.up.left.and.arrow.down.right") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    previewAsset = asset
                }
            }
            Button(LocalizedStringKey("Swipe Clean from Here"), systemImage: "hand.draw") {
                if let idx = visible.firstIndex(where: { $0.id == asset.id }) {
                    swipeCleanStartingIndex = idx
                } else {
                    swipeCleanStartingIndex = 0
                }
                isSwipeCleanPresented = true
            }
            if !groups.isEmpty && !kept {
                Button("Keep This", systemImage: "bookmark.fill") {
                    store.keep(asset, in: groups)
                }
            }
            if store.decisions.protectedIDs.contains(asset.id) {
                Button("Unprotect and Select", systemImage: "lock.open") {
                    MobileTips.recordSelectionChange()
                    store.unprotectAndSelect(asset)
                }
            } else {
                Button(selected ? "Deselect" : "Select", systemImage: selected ? "circle" : "checkmark.circle") {
                    PreviewPhotoTip().invalidate(reason: .actionPerformed)
                    MobileTips.recordSelectionChange()
                    store.toggleLibrarySelection(asset)
                }
            }
            Button(store.decisions.protectedIDs.contains(asset.id) ? "Unprotect Photo" : "Protect Photo",
                   systemImage: store.decisions.protectedIDs.contains(asset.id) ? "lock.open" : "lock") { store.toggleProtection(asset) }
            ForEach(groups) { group in
                Button("Protect Group", systemImage: "lock.rectangle.stack") { store.protect(group) }
            }
        } preview: {
            Button {
                previewAsset = asset
            } label: {
                MobileAssetPreview(asset: asset, sourceLabel: store.sourceLabel(asset))
            }
            .buttonStyle(.plain)
        }
    }

    private var limitedAccessBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MobileKeptoraDesign.warning)
                Text(LocalizedStringKey("Limited Photos Access"))
                    .font(.subheadline.weight(.semibold))
            }
            Text(LocalizedStringKey("Allow Keptora full access to find duplicate and similar shots across your whole library."))
                .font(.caption)
                .foregroundStyle(MobileKeptoraDesign.secondaryInk)
            HStack(spacing: 10) {
                Button(LocalizedStringKey("Allow Full Access")) {
                    store.openPhotosSettings()
                }
                .buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent))

                Button(LocalizedStringKey("Select More Photos")) {
                    store.manageLimitedPhotosAccess()
                }
                .buttonStyle(MobileSleekActionButtonStyle(tint: Color.secondary))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .keptoraMobileGlass(cornerRadius: 16, tint: MobileKeptoraDesign.warning)
    }

    private func selectionThumbnail(_ asset: UniversalMediaAsset, selected: Bool, keeperLabel: String?) -> some View {
        let isKeeper = keeperLabel != nil
        return ZStack {
            Color(uiColor: .secondarySystemFill)
            MobileAssetThumbnail(asset: asset, contentMode: .fill, showsRetryButton: false)
                .accessibilityHidden(true)
                .overlay(selected ? Color.black.opacity(0.28) : .clear)
                .allowsHitTesting(false)
            thumbnailOverlay(asset, keeperLabel: keeperLabel, selected: selected)
                .allowsHitTesting(false)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(selected ? MobileKeptoraDesign.accent : (isKeeper ? MobileKeptoraDesign.mint.opacity(0.55) : Color.white.opacity(0.12)),
                        lineWidth: selected ? 3 : (isKeeper ? 2 : 1))
        )
    }

    private func thumbnailOverlay(_ asset: UniversalMediaAsset, keeperLabel: String?, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            // Top Row: Lock and Keeper indicator on leading, media attributes (favorite / video duration) on trailing
            HStack(alignment: .top, spacing: 4) {
                HStack(spacing: 4) {
                    if store.decisions.protectedIDs.contains(asset.id) {
                        Image(systemName: "lock.fill")
                            .font(.caption2.weight(.semibold))
                            .padding(4)
                            .foregroundStyle(.white)
                            .background(.black.opacity(0.70), in: Circle())
                    }
                    if keeperLabel != nil {
                        Image(systemName: "bookmark.fill")
                            .font(.caption2.weight(.semibold))
                            .padding(4)
                            .foregroundStyle(.white)
                            .background(MobileKeptoraDesign.mintFill.opacity(0.90), in: Circle())
                    }
                }

                Spacer(minLength: 4)

                if asset.isFavorite || asset.mediaKind == .video {
                    HStack(spacing: 3) {
                        if asset.isFavorite { Image(systemName: "heart.fill").foregroundStyle(MobileKeptoraDesign.favorite) }
                        if asset.mediaKind == .video { Label(asset.formattedDuration, systemImage: "play.fill") }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2.5)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                }
            }

            Spacer(minLength: 0)

            // Bottom Row: Selection checkmark on trailing
            HStack {
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title2)
                    .foregroundStyle(selected ? MobileKeptoraDesign.accent : .white)
                    .shadow(color: .black.opacity(0.4), radius: 2)
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func groupActions(_ group: LibraryReviewGroup, candidates: [UniversalMediaAsset]) -> some View {
        let remaining = candidates.filter { !store.selectedLibraryIDs.contains($0.id) }.count
        return VStack(alignment: .leading, spacing: 8) {
            if store.decisions.hasUserKeeper(in: group) {
                Text(LocalizedStringKey("Chosen by You"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MobileKeptoraDesign.mint)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: MobileKeptoraDesign.actionSpacing) { groupButtons(group, candidates: candidates, remaining: remaining) }
                VStack(alignment: .leading, spacing: MobileKeptoraDesign.stackedActionSpacing) { groupButtons(group, candidates: candidates, remaining: remaining) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(MobileKeptoraDesign.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(MobileKeptoraDesign.accent.opacity(0.14), lineWidth: 1).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .disabled(store.isCleaningUp || store.scanState.isScanning || store.isAnalyzing)
    }

    @ViewBuilder private func groupButtons(_ group: LibraryReviewGroup, candidates: [UniversalMediaAsset], remaining: Int) -> some View {
        Button {
            if !store.selectOthers(in: group, isUnlocked: purchase.isUnlocked, visibleIDs: Set(candidates.map(\.id))) {
                store.requireProUnlock {
                    _ = store.selectOthers(in: group, isUnlocked: purchase.isUnlocked, visibleIDs: Set(candidates.map(\.id)))
                }
            }
        } label: {
            if candidates.isEmpty { Text("No Other Items to Select") }
            else if remaining == 0 { Text("Others Selected") }
            else { Text(L10n.format("Select Others (%lld)", remaining)) }
        }.buttonStyle(MobileSleekActionButtonStyle(fillsWidth: true, tint: MobileKeptoraDesign.accent)).disabled(remaining == 0).accessibilityIdentifier("archive.others.\(group.id)")
    }

    private var selectionBar: some View {
        VStack(spacing: 10) {
            let summaryLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            summaryLayout {
                let summary = MediaSelectionSummary(store.librarySelection)
                VStack(alignment: .leading, spacing: 4) {
                    Text(typeSize.isAccessibilitySize ? L10n.format("%lld selected", store.selectedLibraryIDs.count)
                         : L10n.format("Selected items: %lld", store.selectedLibraryIDs.count)).font(.headline)
                        .contentTransition(.numericText())
                        .animation(.snappy, value: store.selectedLibraryIDs.count)
                    if !typeSize.isAccessibilitySize {
                        Text(L10n.format("Photos: %lld · Videos: %lld", summary.photos, summary.videos)).font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                    }
                    // One pass over the list instead of building a set of every visible ID per redraw.
                    let selectedIDs = store.selectedLibraryIDs
                    let hidden = selectedIDs.count - visible.reduce(0) { selectedIDs.contains($1.id) ? $0 + 1 : $0 }
                    if hidden > 0 { Text(L10n.format("%lld selected outside this view", hidden)).font(.caption).foregroundStyle(MobileKeptoraDesign.secondaryInk) }
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                    if summary.knownBytes > 0 || (!store.selectedLibraryIDs.isEmpty && summary.unknownSizeCount == 0) {
                        Text(ByteCountFormatter.string(fromByteCount: summary.knownBytes, countStyle: .file)).font(.subheadline.weight(.semibold))
                            .contentTransition(.numericText())
                            .animation(.snappy, value: summary.knownBytes)
                    }
                    if !typeSize.isAccessibilitySize {
                        Text("Space is not freed right away").font(.caption2).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                        if summary.unknownSizeCount > 0 { Text("Some item sizes are unavailable.").font(.caption2).foregroundStyle(MobileKeptoraDesign.secondaryInk) }
                    }
                }
            }
            if typeSize.isAccessibilitySize {
                VStack(spacing: MobileKeptoraDesign.stackedActionSpacing) { secondarySelectionButtons }
            } else {
                HStack(spacing: MobileKeptoraDesign.actionSpacing) { secondarySelectionButtons }
            }
            Button { reviewSelection = true } label: { Text(L10n.format("Review Selection (%lld)", store.selectedLibraryIDs.count)) }
                .buttonStyle(.glassProminent(fillsWidth: true)).disabled(store.selectedLibraryIDs.isEmpty)
                .accessibilityIdentifier("archive.reviewSelection")
        }
        .padding(14)
        // Glass alone let photos, badges and selection rings show through the totals and buttons
        // (worst with real photos and large text); a frosted backing keeps the bar readable.
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .disabled(store.isCleaningUp)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("archive.selectionBar")
    }

    @ViewBuilder private var secondarySelectionButtons: some View {
        if store.canUndoLibrarySelection {
            Button {
                UndoSelectionTip().invalidate(reason: .actionPerformed)
                store.undoLibrarySelection()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(.caption, design: .rounded).weight(.bold))
                    Text(typeSize.isAccessibilitySize ? LocalizedStringKey("Undo") : LocalizedStringKey("Undo Selection"))
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .minimumScaleFactor(0.8)
                }
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
            }
            .buttonStyle(.glass(tint: MobileKeptoraDesign.accent, fillsWidth: true))
            .accessibilityIdentifier("archive.undoSelection")
            .popoverTip(UndoSelectionTip())
        }
        Button {
            store.replaceLibrarySelection([])
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "xmark.circle")
                    .font(.system(.caption, design: .rounded).weight(.bold))
                Text(typeSize.isAccessibilitySize ? LocalizedStringKey("Clear") : LocalizedStringKey("Clear All Selections"))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(0.8)
            }
            .font(.system(.subheadline, design: .rounded).weight(.semibold))
        }
        .buttonStyle(.glass(tint: MobileKeptoraDesign.secondaryInk, fillsWidth: true))
        .disabled(store.selectedLibraryIDs.isEmpty)
        .accessibilityIdentifier("archive.clearSelection")
    }
}

struct MobileSelectionReviewSheet: View {
    @EnvironmentObject private var store: MobileKeptoraStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirm = false
    @State private var capturedIDs: Set<String> = []
    @State private var completed = false
    @State private var review = FrozenSelectionReview()
    @State private var captured = false
    @State private var leaveLinkedFiles = false
    @State private var isExecutingCleanup = false
    private var reviewedItems: [UniversalMediaAsset] { review.items }
    /// Split out of the list body: inline, this row made the type checker time out on Xcode 26.
    @ViewBuilder
    private func sourceRemovalRow(_ source: LibrarySource) -> some View {
        let count = reviewedItems.reduce(0) { $1.sourceID == source.id ? $0 + 1 : $0 }
        if count > 0 {
            let countText: String = count.formatted(.number.locale(L10n.currentLocale))
            let destination: LocalizedStringKey = source.kind == .photos ? "Recently Deleted in Photos" : "Recovery Folder"
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: source.localizedScanTitle + " · " + countText)
                    .font(.body)
                Text(destination)
                    .font(.subheadline)
                    .foregroundStyle(MobileKeptoraDesign.secondaryInk)
            }
        }
    }
    private var summary: MediaSelectionSummary { MediaSelectionSummary(reviewedItems) }
    private var hasUnavailableSelection: Bool {
        !store.unresolvedSelectionIDs.intersection(store.selectedLibraryIDs).isEmpty
            || store.pendingSelection.contains { store.selectedLibraryIDs.contains($0.id) }
    }
    private var canRemoveSelection: Bool {
        (leaveLinkedFiles || LibraryFileFamilies.omittedCompanions(for: reviewedItems).isEmpty)
            && !reviewedItems.isEmpty
            && !hasUnavailableSelection
            && !store.isCleaningUp
            && !store.isLoadingCatalogue
            && !store.scanState.isScanning
            && !store.isAnalyzing
    }
    var body: some View {
        NavigationStack {
            List {
                // Order: what is selected, anything blocking removal, the items themselves, then where they go.
                Section {
                    Text(L10n.format("Photos: %lld · Videos: %lld", summary.photos, summary.videos)).font(.title2.bold())
                    Text(ByteCountFormatter.string(fromByteCount: summary.knownBytes, countStyle: .file) + " · " + L10n.tr("Space is not freed right away")).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                    if summary.unknownSizeCount > 0 { Text("Some item sizes are unavailable.").font(.footnote) }
                    if summary.personalItems > 0 { Label("Includes favorites, hidden, edited or shared items you selected manually.", systemImage: "exclamationmark.triangle").font(.footnote) }
                    let reviewedIDs = Set(reviewedItems.map(\.id))
                    if store.exactGroups.contains(where: { $0.assets.allSatisfy { reviewedIDs.contains($0.id) } }) {
                        Label("Every item in a known duplicate group is selected.", systemImage: "exclamationmark.triangle")
                    }
                }
                .mobileGlassRow()

                if hasUnavailableSelection {
                    Section("Unavailable Selected Items") {
                        Text("Reconnect unavailable sources or remove their items from your selection.")
                        Button("Remove Unavailable Items from Selection") {
                            review.discard(Set(store.pendingSelection.map(\.id)).union(store.unresolvedSelectionIDs))
                            store.discardPendingSelection()
                        }.buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.danger))
                    }
                    .mobileGlassRow(tint: MobileKeptoraDesign.danger)
                }

                if !LibraryFileFamilies.omittedCompanions(for: reviewedItems).isEmpty {
                    Section("Linked Files") {
                        Text("Linked files remain outside your selection. Review them before removing this photo.")
                        ForEach(LibraryFileFamilies.omittedCompanions(for: reviewedItems), id: \.self) { url in Text(url.lastPathComponent).font(.caption) }
                        Toggle("Remove only my selected items and leave linked files in place", isOn: $leaveLinkedFiles)
                    }
                    .mobileGlassRow()
                }

                Section {
                    Text("Removing an item from this list keeps it in your library.").font(.footnote).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                    if reviewedItems.isEmpty { Text("No items selected.").foregroundStyle(MobileKeptoraDesign.secondaryInk) }
                    ForEach(reviewedItems) { asset in
                        reviewRow(asset)
                    }
                } header: {
                    Text("Selected Items")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                        .textCase(nil)
                }
                .mobileGlassRow()

                Section {
                    ForEach(store.connectedSources) { source in
                        sourceRemovalRow(source)
                    }
                    DisclosureGroup("Recovery Details") {
                        Text("Photos items move to Recently Deleted and iCloud changes sync across devices. Files move to a recovery folder on the same storage; this does not free disk space. Completed steps appear in History if cleanup stops partway.").font(.footnote).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                    }
                } header: {
                    Text("Removal by Source")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                        .textCase(nil)
                }
                .mobileGlassRow()
            }
            .scrollContentBackground(.hidden)
            .background(MobileAuroraBackground())
            .disabled(store.isCleaningUp)
            .navigationTitle("Review Selection").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(MobileKeptoraDesign.ink)
                                .frame(width: MobileKeptoraDesign.minimumTouchTarget,
                                       height: MobileKeptoraDesign.minimumTouchTarget)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                    }
                    .tint(MobileKeptoraDesign.ink)
                    .disabled(store.isCleaningUp)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("archive.review.close")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if store.isCleaningUp { ProgressView(store.cleanupStatus ?? L10n.tr("Removing selected items…")) }
                    Text(L10n.format("Selected items: %lld", reviewedItems.count))
                        .font(.headline)
                        .foregroundStyle(MobileKeptoraDesign.ink)
                        .contentTransition(.numericText())
                        .animation(.snappy, value: reviewedItems.count)
                    if review.canUndoRemoval {
                        Button("Undo Review Change") {
                            if let asset = review.undoRemoval() { store.replaceLibrarySelection(store.selectedLibraryIDs.union([asset.id])) }
                        }.buttonStyle(MobileSleekActionButtonStyle(fillsWidth: true, tint: MobileKeptoraDesign.accent)).disabled(store.isCleaningUp).accessibilityIdentifier("archive.review.undo")
                    }
                    Button(role: .destructive) {
                        capturedIDs = Set(reviewedItems.map(\.id)); confirm = true
                    } label: {
                        Text(L10n.plural("Remove %lld Items", reviewedItems.count))
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(canRemoveSelection ? Color.white : MobileKeptoraDesign.ink)
                            .frame(maxWidth: .infinity, minHeight: MobileKeptoraDesign.primaryButtonHeight)
                            .background(
                                canRemoveSelection ? MobileKeptoraDesign.dangerFill : Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("archive.review.remove")
                    .disabled(!canRemoveSelection)
                    if store.scanState.isScanning || store.isAnalyzing { Text("Wait for analysis to finish or cancel it before cleanup.").font(.footnote) }
                    else if store.isLoadingCatalogue { Text("Loading your library…").font(.footnote) }
                    else if hasUnavailableSelection { Text("Remove unavailable items from your selection to continue.").font(.footnote) }
                    else if !reviewedItems.isEmpty && !leaveLinkedFiles && !LibraryFileFamilies.omittedCompanions(for: reviewedItems).isEmpty {
                        Text("Review the linked files above to continue.").font(.footnote)
                    }
                }
                .padding(16)
                .background {
                    // Cover the home-indicator area too, so list rows never show below the button.
                    Group {
                        if reduceTransparency {
                            Color(uiColor: .systemBackground)
                        } else {
                            Rectangle().fill(.regularMaterial)
                        }
                    }
                    .ignoresSafeArea(edges: .bottom)
                }
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [Color.white.opacity(colorScheme == .dark ? 0.28 : 0.60), Color.white.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(height: 1)
                }
                .accessibilityElement(children: .contain).accessibilityIdentifier("archive.review.actions")
            }
            .onChange(of: reviewedItems) { _, _ in leaveLinkedFiles = false }
            .onAppear { if !captured { review = FrozenSelectionReview(store.librarySelection); captured = true } }
            .interactiveDismissDisabled(store.isCleaningUp)
            .alert(Text(store.errorAlertParts.title), isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { DispatchQueue.main.async { store.errorMessage = nil } } })) {
                Button("OK") { store.errorMessage = nil }
            } message: { if let detail = store.errorAlertParts.detail { Text(detail) } }
            .alert("Remove selected items?", isPresented: $confirm) {
                Button(role: .destructive) {
                    guard !isExecutingCleanup else { return }
                    isExecutingCleanup = true
                    Task {
                        defer { isExecutingCleanup = false }
                        let didComplete = await store.cleanupLibrarySelection(expectedIDs: capturedIDs, reviewedAssets: reviewedItems, allowPartialFamilies: leaveLinkedFiles)
                        if didComplete {
                            completed = true
                        } else {
                            review = FrozenSelectionReview(store.librarySelection)
                        }
                    }
                } label: { Text(L10n.plural("Remove %lld Items", capturedIDs.count)) }
                .disabled(isExecutingCleanup)
                Button("Cancel", role: .cancel) { /* dismissing the dialog is the action */ }
            } message: { Text("Only the items listed here will be removed. Review the destination and recovery conditions before continuing.") }
            .alert("Cleanup Completed", isPresented: $completed) {
                Button("View in History") { store.selectedTab = .history; dismiss() }
                Button("Done") { dismiss() }
            } message: {
                Text("Photos items move to Recently Deleted and iCloud changes sync across devices. Files move to a recovery folder on the same storage; this does not free disk space. Completed steps appear in History if cleanup stops partway.")
            }
            .sensoryFeedback(.success, trigger: completed) { _, new in new == true }
        }
    }
    @ViewBuilder private func reviewRow(_ asset: UniversalMediaAsset) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) { reviewDetails(asset); excludeButton(asset) }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { reviewDetails(asset); excludeButton(asset) }
                    VStack(alignment: .leading, spacing: 12) { reviewDetails(asset); excludeButton(asset) }
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                if review.remove(asset.id) {
                    store.replaceLibrarySelection(store.selectedLibraryIDs.subtracting([asset.id]))
                }
            } label: {
                Label("Keep in Library", systemImage: "arrow.uturn.backward")
            }
            .tint(MobileKeptoraDesign.mint)
        }
    }
    private func reviewDetails(_ asset: UniversalMediaAsset) -> some View {
        HStack(alignment: .top, spacing: 12) {
            MobileAssetThumbnail(asset: asset, showsRetryButton: false).frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(asset.displayName)
                    .font(.body)
                    .truncationMode(.middle)
                Text(store.sourceLabel(asset))
                    .font(.subheadline)
                    .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                if let date = asset.captureDateDescription {
                    Text(date)
                        .font(.subheadline)
                        .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
    private func excludeButton(_ asset: UniversalMediaAsset) -> some View {
        Button {
            if review.remove(asset.id) { store.replaceLibrarySelection(store.selectedLibraryIDs.subtracting([asset.id])) }
        } label: {
            // The standard iOS remove icon leaves the row's width to the file name.
            Image(systemName: "minus.circle.fill").font(.title2).foregroundStyle(MobileKeptoraDesign.danger)
                .frame(minWidth: 48, minHeight: 48).contentShape(Rectangle())
        }
            .buttonStyle(.plain).accessibilityLabel("Remove from selection")
            .accessibilityHint("This item will stay in your library.")
            .accessibilityIdentifier("archive.review.exclude." + asset.id)
    }
}

struct MobileCleanupHubView: View {
    @EnvironmentObject private var store: MobileKeptoraStore
    @EnvironmentObject private var purchase: MobilePurchaseController
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // The navigation title already names the screen; one short line explains it.
                Text("Open a category to choose photos.").foregroundStyle(MobileKeptoraDesign.secondaryInk)
                if store.connectedSources.isEmpty {
                    NavigationLink { MobileSourceLibraryView() } label: {
                        Label("Connect your library", systemImage: "folder.badge.plus")
                    }.buttonStyle(MobilePrimaryButtonStyle())
                } else {
                    NavigationLink { MobileSourceLibraryView() } label: { Label("Sources", systemImage: "checklist") }.buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.accent))
                }
                if store.scanState.isScanning || store.isAnalyzing {
                    ProgressView("Analyzing your library…")
                    HStack(spacing: 8) {
                        Button("Pause Scan") { store.suspendScanForBackground() }.buttonStyle(MobileSleekActionButtonStyle(fillsWidth: true, tint: MobileKeptoraDesign.accent))
                        Menu { Button("Cancel Scan") { store.cancelScan() } } label: { Label("Cancel", systemImage: "xmark.circle") }
                            .buttonStyle(MobileSleekActionButtonStyle(tint: MobileKeptoraDesign.danger))
                    }
                } else if store.scanState == .paused {
                    Text("Scan paused.").font(.footnote).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                    Button("Resume Scan") { store.startScan(allowNetwork: store.lastScanAllowedNetwork) }.buttonStyle(MobilePrimaryButtonStyle(fillsWidth: true))
                } else if store.scanState == .completed {
                    let candidates = store.suggestionSummary.allCandidates
                    let selected = store.selectedLibraryIDs
                    let remaining = candidates.reduce(0) { selected.contains($1.id) ? $0 : $0 + 1 }
                    if remaining > 0 {
                        Button {
                            if !store.selectAllSuggestions(isUnlocked: purchase.isUnlocked) {
                                store.requireProUnlock {
                                    _ = store.selectAllSuggestions(isUnlocked: purchase.isUnlocked)
                                }
                            }
                        } label: {
                            Label(L10n.format("Select All Suggestions (%lld)", remaining), systemImage: "checkmark.circle.fill")
                        }
                        .buttonStyle(MobilePrimaryButtonStyle(fillsWidth: true))
                        .accessibilityIdentifier("suggestions.selectAll")
                    } else if !candidates.isEmpty {
                        Label(L10n.format("All Suggestions Selected (%lld)", candidates.count), systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MobileKeptoraDesign.mint)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .accessibilityIdentifier("suggestions.allSelected")
                    }
                    // Results exist; scanning again is a secondary action.
                    Button("Scan Again") { store.startScan() }
                        .buttonStyle(MobileSleekActionButtonStyle(fillsWidth: true, tint: MobileKeptoraDesign.accent)).disabled(!store.canScanSelectedSources)
                } else {
                    Button("Start Scan") { store.startScan() }
                        .buttonStyle(MobilePrimaryButtonStyle(fillsWidth: true)).disabled(!store.canScanSelectedSources)
                }
                let collections = store.suggestionCollections
                // Copies first, then categories with results; empty ones sink to the end so the
                // first card is always something to act on.
                let categories = Self.categories(collections)
                ForEach(categories.filter { !$0.items.isEmpty } + categories.filter { $0.items.isEmpty }, id: \.title) { category in
                    collection(category.title, icon: category.icon, items: category.items, needsScan: category.needsScan)
                    if category.title == "Videos by Size", collections.hasUnsizedVideos {
                        Text("Items with unknown size appear after measured items.").font(.footnote).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                    }
                }
                if store.skippedSimilarityPreviews > 0 {
                    Text(L10n.plural("%lld previews could not be analyzed. Results cover only accessible items.", store.skippedSimilarityPreviews)).font(.footnote).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                }
                if let error = store.similarityError ?? store.videoSimilarityError {
                    Label("Some analysis could not be completed", systemImage: "exclamationmark.triangle").font(.headline)
                    Text(error).font(.footnote).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                }
            }.padding(18)
        }
        .background {
            MobileAuroraBackground()
        }
        .navigationTitle("Suggestions")
    }
    private struct Category { let title: String; let icon: String; let items: [UniversalMediaAsset]; let needsScan: Bool }
    private static func categories(_ c: MobileSuggestionCollections) -> [Category] {
        [
            .init(title: "Duplicates & Similar Photos", icon: "square.on.square", items: c.duplicatesAndSimilar, needsScan: true),
            .init(title: "Worth Reviewing", icon: "camera.metering.center.weighted", items: c.worthReviewing, needsScan: true),
            .init(title: "Rapid Bursts", icon: "square.stack.3d.down.right.fill", items: c.bursts, needsScan: true),
            .init(title: "Screenshots", icon: "viewfinder", items: c.screenshots, needsScan: false),
            .init(title: "Screen Recordings", icon: "record.circle", items: c.screenRecordings, needsScan: false),
            .init(title: "Videos by Size", icon: "video", items: c.videosBySize, needsScan: false),
            .init(title: "Live Photos", icon: "livephoto", items: c.livePhotos, needsScan: false)
        ]
    }
    /// Scan-based categories stay empty until analysis runs; say so instead of showing a bare 0.
    private var hasAnalysisResults: Bool {
        store.scanState == .completed || store.scanState.isScanning || store.isAnalyzing || !store.reviewGroups.isEmpty || !store.qualityAssessments.isEmpty
    }
    private func collectionSubtitle(_ count: Int, needsScan: Bool) -> String {
        if count > 0 { return count.formatted(.number.locale(L10n.currentLocale)) }
        return needsScan && !hasAnalysisResults ? L10n.tr("Start a scan to find these.") : L10n.tr("None found")
    }
    private func collection(_ title: String, icon: String, items: [UniversalMediaAsset], needsScan: Bool = false) -> some View {
        Button { store.openCollection(items, title: L10n.tr(String.LocalizationValue(title)), sortBySize: title == "Videos by Size", kind: title) } label: {
            HStack(spacing: 14) {
                // At accessibility sizes the icon would squeeze long titles into mid-word breaks.
                if !typeSize.isAccessibilitySize {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(items.isEmpty ? AnyShapeStyle(Color.secondary.opacity(0.12)) : AnyShapeStyle(MobileKeptoraDesign.iconGradient))
                        Image(systemName: icon)
                            .font(.system(.title3, design: .rounded).weight(.semibold))
                            .foregroundStyle(items.isEmpty ? Color.secondary : Color.white)
                    }
                    .frame(width: 42, height: 42)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(title)).font(.headline)
                    Text(collectionSubtitle(items.count, needsScan: needsScan)).font(.subheadline).foregroundStyle(MobileKeptoraDesign.secondaryInk)
                }
                Spacer(); if !items.isEmpty { Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(MobileKeptoraDesign.secondaryInk) }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .keptoraMobileGlass(cornerRadius: 18, tint: MobileKeptoraDesign.accent)
        }.buttonStyle(.plain).disabled(store.isCleaningUp || items.isEmpty).accessibilityIdentifier("cleanup.collection." + title)
    }
}
